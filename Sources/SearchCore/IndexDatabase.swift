import Foundation
import CSQLite
import Darwin

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private extension ParsedSearchQuery {
    // Every matching path is a strict descendant of every exact scope.
    // A folder token satisfied by an ancestor needs no second path scan.
    var remainingFolder: String? {
        guard let folder else { return nil }
        return exactDirectories.contains { Self.pathContainsFolder($0, folder, partial: true) } ? nil : folder
    }
}

fileprivate enum SearchRoute {
    case standard, frequent, phonetic, scoped(String)

    var isFrequent: Bool {
        if case .frequent = self { return true }
        return false
    }

    var directory: String? {
        if case .scoped(let path) = self { return path }
        return nil
    }
}

/// A bounded slice of ordered IDs, never a live SQLite cursor or an open read transaction.
public struct SearchContinuation {
    fileprivate let readerID: UUID
    fileprivate let version: Int
    fileprivate let query: ParsedSearchQuery
    fileprivate let order: SearchOrder
    fileprivate let ascending: Bool
    fileprivate let allowFallback: Bool
    fileprivate let usedFallback: Bool
    public let offset: Int
    fileprivate let pending: ArraySlice<Int64>
    // Slices retain the already-consumed prefix of the ID window.
    fileprivate var bufferCost: Int { 64 + pending.endIndex * MemoryLayout<Int64>.stride }
    fileprivate let anchor: FileEntry?
    fileprivate let route: SearchRoute
}

public struct DatabaseSearchResult {
    public fileprivate(set) var continuation: SearchContinuation? = nil
    public let offset: Int
    public let rows: [FileEntry]
    public let hasMore: Bool
    public let milliseconds: Double
    public let usedSpellingFallback: Bool
    fileprivate var pageIDs: [Int64] = []
    fileprivate var lookahead: ArraySlice<Int64> = []

    // Include spare array capacity and heap allocations, but do not charge
    // twice for inline strings or the identical values shared by fileEntry.
    fileprivate var storageCost: Int {
        func heap(_ text: String) -> Int {
            let n = text.utf8.count
            return n <= 15 ? 0 : malloc_good_size(32 + n + 1)
        }
        let base = 64 + rows.capacity * MemoryLayout<FileEntry>.stride
        return rows.reduce(base) { bytes, entry in
            var cost = bytes + heap(entry.path) + heap(entry.kind) + heap(entry.searchableName)
            if !entry.name.utf8.elementsEqual(entry.searchableName.utf8) { cost += heap(entry.name) }
            if !entry.searchablePhonetic.isEmpty {
                cost += heap(entry.searchablePhonetic) + heap(entry.searchableText)
            }
            return cost
        }
    }
}

public enum IndexDatabaseError: LocalizedError {
    case sqlite(code: Int32, message: String)
    public var errorDescription: String? {
        switch self { case .sqlite(_, let message): "本地索引错误：\(message)" }
    }
    var isCorruption: Bool {
        switch self {
        case .sqlite(let code, _): return code == SQLITE_CORRUPT || code == SQLITE_NOTADB
        }
    }
}

/// Local-only metadata database. File contents are never read or stored.
public final class IndexDatabase {
    private enum Bind: Equatable { case text(String), double(Double), int(Int64), bitmap(Data), null }
    private static let schemaVersion = 8
    private var pendingUpgrade = false
    private let lock = NSLock()
    private let readLock = NSLock()
    private let readerID = UUID()
    private let countLock = NSLock()
    private var handle: OpaquePointer?
    private var regularCheckpointPages: Int32?
    private var readHandle: OpaquePointer?
    // Only the active snapshot, first page and a few recent searches. No disk history.
    private struct CachedPage {
        let query: ParsedSearchQuery
        let order: SearchOrder
        let ascending: Bool
        let limit: Int
        let allowFallback: Bool
        let result: DatabaseSearchResult
        let counts: FileTypeCounts
        let countPlan: QueryPlan
    }
    private var recentPages: [CachedPage] = []
    // Only retain the last paginated prefix. Pages share their immutable
    // FileEntry strings with the panel. Bound both row count and string cost.
    private struct BrowsedPages {
        let first: CachedPage
        var continuation: SearchContinuation?
        var pages: [[FileEntry]] = []
        var tail: [[Int64]] = []
        var count: Int
        var bytes: Int

        // Keep the hot prefix and use only ordered IDs for later pages. The
        // same snapshot guard covers IDs, cached rows and the final cursor.
        mutating func append(_ page: DatabaseSearchResult, limit: Int) -> Bool {
            let cost = tail.isEmpty && limit <= 8192 ? page.storageCost : nil
            if let cost, bytes + cost <= 3 * 1024 * 1024 {
                pages.append(page.rows)
                bytes += cost
            } else {
                guard page.pageIDs.count == page.rows.count else { return false }
                bytes += 64 + page.pageIDs.capacity * MemoryLayout<Int64>.stride
                tail.append(page.pageIDs)
            }
            // The tail owns IDs only. Retaining the last result would also
            // pin a page of strings outside the budget.
            continuation = page.continuation
            guard bytes + (continuation?.bufferCost ?? 0) <= 4 * 1024 * 1024 else { return false }
            count = limit
            return true
        }
    }
    private var browsed: BrowsedPages?
    package var cachedPrefixCount: Int { readLock.withLock { browsed?.count ?? 0 } }
    private var sizeIDs: String?
    private var sizeCache: (version: Int, min: Int64?, max: Int64?, count: Int, ids: String?)?
    private var wideScope: String?
    private var lastScope: (version: Int, path: String, wide: Bool, members: Data?)?

    private var lastCounts: (version: Int, plan: QueryPlan, counts: FileTypeCounts)?
    private var cacheVersion: Int?
    // Valid only under readLock, within the current reader transaction.
    private var coveringScope: String?
    private var activeSelection: SearchDirectoryFilter.Selection?
    private struct FolderSelection {
        let folder: String?
        let excluded: [String]
        let selection: SearchDirectoryFilter.Selection
    }
    private var selectionVersion: Int?
    private var selections: [FolderSelection] = []
    public func releaseSearchCache() {
        readLock.lock(); defer { readLock.unlock() }
        recentPages.removeAll()
        browsed = nil
        lastScope = nil
        sizeCache = nil
        lastCounts = nil
        selections.removeAll()
        if let readHandle { sqlite3_db_release_memory(readHandle) }
    }

    private var cachedStatements: [String: OpaquePointer] = [:]
    private var storedCount = 0
    public let url: URL

    public init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var database: OpaquePointer?
        // The writer and all its statements are serialized by lock. Readers own separate connections.
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let openStatus = sqlite3_open_v2(url.path, &database, flags, nil)
        guard openStatus == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "无法创建数据库"
            let code = database.map(sqlite3_extended_errcode) ?? openStatus
            if let database { sqlite3_close(database) }
            throw IndexDatabaseError.sqlite(code: code, message: message)
        }
        handle = database
        do {
            try Self.registerNameOrder(database)
            try NameRelevance.register(database)
            // Set the pointer-map format before SQLite allocates the first page.
            if try scalarInt("PRAGMA page_count") == 0 {
                try execute("PRAGMA auto_vacuum=INCREMENTAL")
            }
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA synchronous=NORMAL")
            try execute("PRAGMA journal_size_limit=8388608")
            try execute("PRAGMA foreign_keys=ON")
            try execute("PRAGMA temp_store=MEMORY")
            try execute("PRAGMA cache_size=-6144")
            try execute("PRAGMA busy_timeout=2000")
            try ShortSearchKeys.registerWriter(database)
            try ensureSchema()
            storedCount = try scalarInt(pendingUpgrade ? "SELECT COUNT(*) FROM files" : "SELECT COUNT(*) FROM items")
            if !pendingUpgrade { readHandle = try Self.openReadConnection(url: url) }
            Self.protectFiles(at: url)
        } catch {
            if let readHandle { sqlite3_close(readHandle); self.readHandle = nil }
            for statement in cachedStatements.values { sqlite3_finalize(statement) }
            cachedStatements.removeAll()
            sqlite3_close(database); handle = nil
            throw error
        }
    }

    deinit {
        for statement in cachedStatements.values { sqlite3_finalize(statement) }
        if let readHandle { sqlite3_close(readHandle) }
        if let handle { sqlite3_close(handle) }
    }

    public static func openRecovering(url: URL) throws -> IndexDatabase {
        do { return try IndexDatabase(url: url) }
        catch let error as IndexDatabaseError where error.isCorruption {
            for path in [url.path, url.path + "-wal", url.path + "-shm"] { try? FileManager.default.removeItem(atPath: path) }
            return try IndexDatabase(url: url)
        }
        catch { throw error }
    }
    public var fileCount: Int { countLock.withLock { storedCount } }
    public var storageBytes: Int64 {
        [url.path, url.path + "-wal", url.path + "-shm"].reduce(0) { total, path in
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
            return total + size
        }
    }

    /// Returns true when every selected root already has a completed index.
    public func prepare(roots: [ScanRoot], forceRebuild: Bool = false) throws -> Bool {
        try prepareForScan(roots: roots, forceRebuild: forceRebuild).isEmpty
    }

    func prepareForScan(roots: [ScanRoot], forceRebuild: Bool) throws -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        restoreCheckpointLocked()
        try upgradeLocked()
        let expected = Dictionary(roots.map {
            ($0.path, (Int64($0.identity?.device ?? 0), String($0.identity?.inode ?? 0)))
        }, uniquingKeysWith: { _, latest in latest })
        var actual: [String: (Int64, String)] = [:]
        try rows("SELECT path,device,inode FROM roots") { statement in
            actual[columnText(statement, 0)] = (sqlite3_column_int64(statement, 1), columnText(statement, 2))
        }
        var pending: Set<String> = []
        try rows("SELECT path FROM pending_roots") { pending.insert(columnText($0, 0)) }
        let cacheValid = try meta("complete") == "1"
        // Revoking the last grant must also discard the event checkpoint.
        let reset = forceRebuild || !cacheValid || expected.isEmpty
        let removed = actual.compactMap { path, identity in expected[path].map { $0 == identity } == true ? nil : path }
        let added = expected.compactMap { path, identity in actual[path].map { $0 == identity } == true ? nil : path }
        let backfill = try meta("sizeBackfill") == "1"
        pending.formIntersection(expected.keys)
        pending.formUnion(reset || backfill ? Array(expected.keys) : added)
        var removedCount = 0
        if reset || !removed.isEmpty || !added.isEmpty || backfill {
            try transaction {
                if reset { try clearDataLocked(deferTimeIndexes: !expected.isEmpty) }
                else {
                    for path in removed {
                        removedCount += try deleteSubtree(path)
                        try run("DELETE FROM roots WHERE path=?", [.text(path)])
                    }
                }
                for path in reset ? Array(expected.keys) : added {
                    guard let (device, inode) = expected[path] else { continue }
                    try run("INSERT INTO roots(path,device,inode) VALUES(?,?,?)", [.text(path), .int(device), .text(inode)])
                }
                try execute("DELETE FROM pending_roots")
                for path in pending { try run("INSERT INTO pending_roots(path) VALUES(?)", [.text(path)]) }
            }
            countLock.withLock { storedCount = reset ? 0 : storedCount - removedCount }
            // Only an empty rebuild can trade a larger temporary WAL for fewer
            // checkpoints. Keep the normal policy for incremental scans.
            if reset && !expected.isEmpty {
                // Existing NONE databases require a one-time rewrite to enable
                // pointer maps. Only do this after the old rows are gone.
                if try scalarInt("PRAGMA auto_vacuum") == 0 {
                    try? execute("PRAGMA auto_vacuum=INCREMENTAL; VACUUM")
                }
                let previous = Int32(try scalarInt("PRAGMA wal_autocheckpoint"))
                guard sqlite3_wal_autocheckpoint(handle, 2048) == SQLITE_OK else { throw failure() }
                regularCheckpointPages = previous
            }
            Self.protectFiles(at: url)
        }
        return pending
    }

    public var checkpoint: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return UInt64((try? meta("checkpoint")) ?? "0") ?? 0
    }

    public var needsSizeBackfill: Bool {
        lock.lock(); defer { lock.unlock() }
        return (pendingUpgrade && ((try? scalarInt("PRAGMA user_version")) ?? 5) <= 4) || (try? meta("sizeBackfill")) == "1"
    }

    private func restoreCheckpointLocked() {
        guard let pages = regularCheckpointPages else { return }
        sqlite3_wal_autocheckpoint(handle, pages)
        regularCheckpointPages = nil
    }

    // Sort the full table once, off the FileIndex progress lock. The cache
    // remains incomplete until finishUpdate commits the event checkpoint.
    func finishBuildIndexes() throws {
        lock.lock(); defer { lock.unlock() }
        guard regularCheckpointPages != nil else { return }
        defer { restoreCheckpointLocked() }
        try transaction { try execute(CompactIndex.timeIndexes) }
    }

    public func finishUpdate(checkpoint: UInt64, complete: Bool, scheduleCompaction: Bool = false) throws {
        lock.lock(); defer { lock.unlock() }
        defer { restoreCheckpointLocked() }
        try transaction {
            // Only a fully drained pass can retire a resumed subtree.
            try run("DELETE FROM scan_errors WHERE ordinal=?", [.int(Self.resumingTree)])
            try setMeta("checkpoint", String(checkpoint))
            if complete {
                // Also cover clients that finish a rebuild directly.
                try execute(CompactIndex.timeIndexes)
                try execute("DELETE FROM pending_roots")
                try setMeta("complete", "1")
                try setMeta("sizeBackfill", "0")
                // A searchable snapshot can still have outstanding FTS work.
                if scheduleCompaction { try setMeta("pendingFTSMerge", Maintenance.merge.rawValue) }
            }
        }
        Self.protectFiles(at: url)
    }

    // Keep the old key and its 0/1 values readable across upgrades.
    private enum Maintenance: String { case idle = "0", merge = "1", reclaim }

    private func maintenance() throws -> Maintenance {
        try meta("pendingFTSMerge").flatMap(Maintenance.init(rawValue:)) ?? .idle
    }

    // The writer lock also waits for maintenance already in progress.
    package func hasPendingCompaction() throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        return try maintenance() != .idle
    }

    func compactAfterBuild() {
        lock.lock(); defer { lock.unlock() }
        do {
            let stage = try maintenance()
            guard stage != .idle, try meta("complete") == "1" else { return }
            if stage == .merge {
                try execute(CompactIndex.optimize)
                // Record the next stage before returning any pages to the OS.
                try setMeta("pendingFTSMerge", Maintenance.reclaim.rawValue)
            }
            try execute("PRAGMA wal_checkpoint(PASSIVE)")
            if try scalarInt("PRAGMA auto_vacuum") == 2 {
                var free = try scalarInt("PRAGMA freelist_count")
                while free > 0 {
                    try execute("PRAGMA incremental_vacuum(512)")
                    let remaining = try scalarInt("PRAGMA freelist_count")
                    guard remaining < free else { return }
                    free = remaining
                }
            }
            try setMeta("pendingFTSMerge", Maintenance.idle.rawValue)
        } catch {
            // Leave unfinished work resumable. Search can use the snapshot.
            return
        }
        sqlite3_busy_timeout(handle, 0)
        defer { sqlite3_busy_timeout(handle, 2000) }
        try? execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    /// A failed database write means the persisted snapshot and the event
    /// checkpoint no longer describe the same filesystem state. Keep the old
    /// checkpoint and force a clean rebuild on the next launch.
    public func invalidateCache() throws {
        lock.lock(); defer { lock.unlock() }
        restoreCheckpointLocked()
        try transaction { try setMeta("complete", "0") }
    }

    public func clearAll() throws {
        lock.lock(); defer { lock.unlock() }
        restoreCheckpointLocked()
        try transaction { try clearDataLocked() }
        countLock.withLock { storedCount = 0 }
    }

    /// Diffs one directory listing. Unchanged rows keep their FTS and short-token
    /// records, so a filesystem event cannot stall readers by rebuilding a
    /// whole large directory.
    package func replaceDirectory(path: String, entries: [FileEntry], children: [String: DirectoryIdentity],
                                  errors: [String] = [], directoryDates: DirectoryDates? = nil,
                                  interrupted: Bool = false, resumingTree: Bool = false) throws -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        var delta = 0
        var changed = Set<String>()
        try transaction {
            changed = try replaceLocked(path: path, entries: entries, children: children, errors: errors,
                                        delta: &delta, interrupted: interrupted)
            // Commit each newly discovered subtree with its parent listing.
            // After a stop, replaying the parent sees the same inode and
            // cannot rediscover this work. The child's own listing consumes
            // its marker and records any new descendants in one transaction.
            for child in changed {
                try run("INSERT OR IGNORE INTO scan_errors(scan_dir,ordinal,message) VALUES(?,?,?)",
                        [.text(child), .int(Self.pendingChild), .text("")])
            }
            if resumingTree && !children.isEmpty {
                // Replacing this listing clears the transport error, but its
                // children have not run yet. Survive a second stop in that gap.
                try run("INSERT INTO scan_errors(scan_dir,ordinal,message) VALUES(?,?,?)",
                        [.text(path), .int(Self.resumingTree), .text("目录补扫尚未完成")])
            }
            if let directoryDates { try syncDirectoryDates(path, directoryDates) }
        }
        countLock.withLock { storedCount += delta }
        Self.protectFiles(at: url)
        return changed
    }

    // A non-root directory is an item in its parent. Only touch that one
    // item when the directory descriptor still matches our stored identity.
    private func syncDirectoryDates(_ path: String, _ dates: DirectoryDates) throws {
        let name = (path as NSString).lastPathComponent
        let norm = FileEntry.normalize(name)
        let variant = norm.utf8.elementsEqual(name.utf8) ? "" : name
        try run("""
            UPDATE items SET modified=?,created=?
            WHERE dir_id=(SELECT parent_id FROM dirs WHERE path=? AND device=? AND inode=?)
              AND name_id=(SELECT id FROM names WHERE name_norm=? AND variant=?)
              AND path_override='' AND kind_id=(SELECT id FROM kinds WHERE kind='文件夹')
              AND (modified<>? OR created<>?)
            """, [.double(dates.modified.timeIntervalSince1970), .double(dates.created.timeIntervalSince1970),
                  .text(path), .int(Int64(dates.identity.device)), .text(String(dates.identity.inode)),
                  .text(norm), .text(variant), .double(dates.modified.timeIntervalSince1970),
                  .double(dates.created.timeIntervalSince1970)])
    }

    // A partial listing can never replace a directory. Check its owner,
    // old item kinds and resulting entry count before changing any rows.
    enum DeltaResult { case applied, countMismatch, rescan }

    func applyChanges(_ job: DirectoryJob, _ changes: ScanResponse) throws -> DeltaResult {
        guard let identity = changes.owner, let count = changes.directCount else { return .rescan }
        lock.lock(); defer { lock.unlock() }
        let root = job.path == job.root.path
        let owner = try existingID("""
            SELECT id FROM dirs WHERE path=? AND NOT EXISTS (SELECT 1 FROM scan_errors WHERE scan_dir=?)
            AND (? OR (device=? AND inode=?))
            """, [.text(job.path), .text(job.path), .int(root ? 1 : 0),
                  .int(Int64(identity.device)), .text(String(identity.inode))])
        guard let owner, !root || identity == job.root.identity else { return .rescan }
        var names = Set(job.names.map { Data($0.utf8) })
        var additions = [FileEntry]()
        var updates = [(Int64, FileEntry)]()
        var removals = [Int64]()
        func stored(_ name: String) throws -> Int64? {
            let normalized = FileEntry.normalize(name)
            let variant = normalized.utf8.elementsEqual(name.utf8) ? "" : name
            return try existingID("""
                SELECT i.id FROM items i JOIN kinds k ON k.id=i.kind_id WHERE i.dir_id=?
                AND i.name_id=(SELECT id FROM names WHERE name_norm=? AND variant=?)
                AND i.path_override='' AND k.kind<>'文件夹'
                """, [.int(owner), .text(normalized), .text(variant)])
        }
        for entry in changes.entries {
            if root, entry.path.utf8.elementsEqual(job.path.utf8) {
                guard let id = try existingID("SELECT id FROM items WHERE dir_id=? AND path_override=?",
                                              [.int(owner), .text(job.path)]) else { return .rescan }
                updates.append((id, entry))
                continue
            }
            guard names.remove(Data(entry.name.utf8)) != nil,
                  entry.path.utf8.elementsEqual((job.path + "/" + entry.name).utf8) else { return .rescan }
            if let id = try stored(entry.name) { updates.append((id, entry)) }
            else { additions.append(entry) }
        }
        for name in names {
            guard let id = try stored(String(decoding: name, as: UTF8.self)) else { return .rescan }
            removals.append(id)
        }
        let delta = additions.count - removals.count
        guard try scalarInt("SELECT direct_n FROM dirs WHERE id=?", [.int(owner)]) + delta == count else { return .countMismatch }
        try transaction {
            if let dates = changes.directoryDates { try syncDirectoryDates(job.path, dates) }
            for id in removals { try run("DELETE FROM items WHERE id=?", [.int(id)]) }
            for (id, entry) in updates {
                try run("UPDATE items SET modified=?,created=?,size_bytes=? WHERE id=?",
                        [.double(entry.modified.timeIntervalSince1970), .double(entry.created.timeIntervalSince1970),
                         entry.sizeBytes.map(Bind.int) ?? .null, .int(id)])
            }
            _ = try insertEntries(additions, directoryID: owner, scanDirectory: job.path)
        }
        countLock.withLock { storedCount += delta }
        return .applied
    }

    // Only recursive builds can ignore the per-directory change set. Never
    // keep a transaction open while a worker is reading the filesystem.
    func replaceBuildBatch(_ listings: [DirectoryListing]) throws {
        lock.lock(); defer { lock.unlock() }
        var delta = 0
        try transaction {
            let batch = InsertBatch()
            for item in listings {
                if item.failed {
                    try replaceScanErrorsLocked(path: item.job.path, errors: item.errors, interrupted: item.interrupted, recursive: item.job.recursive)
                } else {
                    _ = try replaceLocked(path: item.job.path, entries: item.entries, children: item.identities,
                                          errors: item.errors, delta: &delta, batch: batch)
                }
            }
            try flushNames(batch)
        }
        countLock.withLock { storedCount += delta }
        Self.protectFiles(at: url)
    }

    // Pending roots are scanned again after interruption. Only an empty
    // listing may use append-only pages. Existing rows need the full diff.
    func beginFreshDirectory(_ item: DirectoryListing, firstPage: [FileEntry]) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        let path = item.job.path
        try upgradeLocked()
        if !item.publishedPrefix {
            // Never reconcile children against a partial listing.
            let occupied = try scalarInt("""
                SELECT EXISTS(SELECT 1 FROM dirs d WHERE d.path=? AND
                    (EXISTS(SELECT 1 FROM items WHERE dir_id=d.id) OR EXISTS(SELECT 1 FROM dirs WHERE parent_id=d.id)))
                """, [.text(path)])
            guard occupied == 0 else { return false }
        }
        var delta = 0
        try transaction {
            _ = try replaceLocked(path: path, entries: firstPage, children: item.identities,
                                  errors: item.errors, delta: &delta)
        }
        countLock.withLock { storedCount += delta }
        Self.protectFiles(at: url)
        return true
    }

    func appendBuildPage(_ entries: ArraySlice<FileEntry>, to path: String) throws {
        lock.lock(); defer { lock.unlock() }
        try transaction {
            let owner = try directoryID(path)
            _ = try insertEntries(entries, directoryID: owner, scanDirectory: path)
        }
        countLock.withLock { storedCount += entries.count }
    }

    private func replaceLocked(path: String, entries: [FileEntry], children: [String: DirectoryIdentity],
                               errors: [String], delta: inout Int, batch: InsertBatch? = nil, interrupted: Bool = false) throws -> Set<String> {
        let owner = try directoryID(path)
        var previous: [String: String] = [:]
        try writerRows("SELECT path,device,inode FROM dirs WHERE parent_id=?", [.int(owner)]) { statement in
            previous[columnText(statement, 0)] = "\(sqlite3_column_int64(statement, 1)):\(columnText(statement, 2))"
        }
        let removedOrReplaced = previous.compactMap { child, inode in
            children[child].map { "\($0.device):\($0.inode)" } == inode ? nil : child
        }
        let changed = Set(children.compactMap { child, identity in
            previous[child] == "\(identity.device):\(identity.inode)" ? nil : child
        })
        var removed = 0, added = 0
        if !removedOrReplaced.isEmpty, let batch { try flushNames(batch) }
        for child in removedOrReplaced { removed += try deleteSubtree(child) }
        for (child, identity) in children where changed.contains(child) {
            try run("""
                INSERT INTO dirs(path,parent_id,device,inode) VALUES(?,?,?,?)
                ON CONFLICT(path) DO UPDATE SET parent_id=excluded.parent_id,device=excluded.device,inode=excluded.inode
                """, [.text(child), .int(owner), .int(Int64(identity.device)), .text(String(identity.inode))])
        }
        // Match one stored row at a time. Retain only changed IDs and indexes,
        // and never mutate the table while its SELECT statement is live.
        var incoming: [Data: Int] = [:]
        incoming.reserveCapacity(entries.count)
        for i in entries.indices { incoming[Data(entries[i].path.utf8)] = i }
        var deletions: [Int64] = []
        var updates: [(id: Int64, index: Int, metadataOnly: Bool)] = []
        try writerRows("SELECT id,path,name_norm,phonetic,search_text,kind,modified,created,size_bytes FROM files WHERE dir_id=?", [.int(owner)]) { statement in
            let id = sqlite3_column_int64(statement, 0)
            guard let i = incoming.removeValue(forKey: Data(columnText(statement, 1).utf8)) else {
                deletions.append(id)
                return
            }
            let entry = entries[i]
            let sameFields = columnText(statement, 2) == entry.searchableName &&
                columnText(statement, 3) == entry.searchablePhonetic && columnText(statement, 4) == entry.searchableText &&
                columnText(statement, 5) == entry.kind
            if !sameFields || sqlite3_column_double(statement, 6) != entry.modified.timeIntervalSince1970 ||
                sqlite3_column_double(statement, 7) != entry.created.timeIntervalSince1970 ||
                nullableInteger(statement, 8) != entry.sizeBytes {
                updates.append((id, i, sameFields))
            }
        }
        if (!deletions.isEmpty || !updates.isEmpty), let batch { try flushNames(batch) }
        // Bounded statements let FTS coalesce deletes, without splitting
        // the directory transaction or bypassing reference-count triggers.
        if deletions.count < 32 {
            for id in deletions {
                try run("DELETE FROM items WHERE id=?", [.int(id)])
                removed += Int(sqlite3_changes(handle))
            }
        } else {
            let batchSize = 1024
            for start in stride(from: 0, to: deletions.count, by: batchSize) {
                let ids = deletions[start..<min(start + batchSize, deletions.count)]
                let payload = "[" + ids.map(String.init).joined(separator: ",") + "]"
                try run("DELETE FROM items WHERE id IN (SELECT value FROM json_each(?))", [.text(payload)])
                removed += Int(sqlite3_changes(handle))
            }
        }
        for change in updates {
            let entry = entries[change.index]
            if change.metadataOnly {
                try run("UPDATE items SET modified=?,created=?,size_bytes=? WHERE id=?",
                        [.double(entry.modified.timeIntervalSince1970), .double(entry.created.timeIntervalSince1970),
                         entry.sizeBytes.map(Bind.int) ?? .null, .int(change.id)])
            } else {
                let name = try nameID(entry, onInsert: indexNewNames)
                let kind = try kindID(entry.kind)
                try run("UPDATE items SET name_id=?,kind_id=?,modified=?,created=?,size_bytes=? WHERE id=?",
                        [.int(name), .int(kind), .double(entry.modified.timeIntervalSince1970),
                         .double(entry.created.timeIntervalSince1970), entry.sizeBytes.map(Bind.int) ?? .null, .int(change.id)])
            }
        }
        if !incoming.isEmpty {
            let additions = entries.indices.lazy.filter { incoming[Data(entries[$0].path.utf8)] == $0 }
            added = try insertEntries(additions.map { entries[$0] }, directoryID: owner, scanDirectory: path, batch: batch)
        }
        try replaceScanErrorsLocked(path: path, errors: errors, interrupted: interrupted)
        delta += added - removed
        return changed
    }

    public func replaceScanErrors(path: String, errors: [String], interrupted: Bool = false,
                                  recursive: Bool = true) throws {
        lock.lock(); defer { lock.unlock() }
        try transaction {
            try replaceScanErrorsLocked(path: path, errors: errors, interrupted: interrupted, recursive: recursive)
        }
    }

    // Negative ordinals are transport markers. Older indexes only stored -1,
    // so conservatively include children when recovering those interruptions.
    private static let interruptedTree: Int64 = -1
    private static let interruptedListing: Int64 = -2
    private static let resumingTree: Int64 = -3

    // Internal work is not a user-visible failure.
    private static let pendingChild: Int64 = -4

    package struct ScanState {
        var errors: [String: [String]] = [:]
        package var interrupted: [String: Bool] = [:]
    }

    package func scanState(restoring: Bool) throws -> ScanState {
        lock.lock(); defer { lock.unlock() }
        var state = ScanState()
        try rows("SELECT scan_dir,message,ordinal FROM scan_errors ORDER BY scan_dir,ordinal") { statement in
            let path = columnText(statement, 0)
            let ordinal = sqlite3_column_int64(statement, 2)
            if ordinal == Self.resumingTree && !restoring { return }
            if ordinal < 0 {
                state.interrupted[path] = state.interrupted[path] == true || ordinal != Self.interruptedListing
            }
            if ordinal == Self.pendingChild || ordinal == Self.resumingTree { return }
            let message = columnText(statement, 1)
            // Previous preview builds reused the worker failure marker for queued children.
            if ordinal == Self.interruptedTree && message == "子目录尚未扫描" { return }
            state.errors[path, default: []].append(message)
        }
        return state
    }

    public func scanErrors() throws -> [String: [String]] {
        try scanState(restoring: true).errors
    }

    public func search(parsed: ParsedSearchQuery, order: SearchOrder, ascending: Bool, limit: Int,
                       allowSpellingFallback: Bool = false,
                       cancellation: SearchCancellation = SearchCancellation()) throws -> DatabaseSearchResult? {
        try withReadConnection(cancellation, query: parsed) { reader in
            let route = try searchRoute(parsed, order: order, cancellation: cancellation, on: reader)
            return try readSearchPage(parsed: parsed, order: order, ascending: ascending, limit: limit,
                                      allowSpellingFallback: allowSpellingFallback, route: route,
                                      cancellation: cancellation, on: reader)
        }
    }

    /// Delivers the first page before counting, using the same SQLite snapshot
    /// for both even if a background scan commits new metadata in between.
    public func searchWithCounts(parsed: ParsedSearchQuery, order: SearchOrder, ascending: Bool, limit: Int,
                                 allowSpellingFallback: Bool = false, cancellation: SearchCancellation,
                                 continuing cursor: SearchContinuation? = nil,
                                 didReadPage: (DatabaseSearchResult) throws -> Void) throws -> (total: Int, types: FileTypeCounts, milliseconds: Double)? {
        // With exclusions alone a time window usually fills the first page
        // cheaply. Build the full directory match only after delivering it.
        let deferExclusions = cursor == nil && (1...100).contains(limit) &&
            (order == .relevance || order == .modified || order == .created) &&
            parsed.folder == nil && !parsed.excludedFolders.isEmpty && parsed.typeScope == .all &&
            parsed.filters.isEmpty && parsed.date == nil && !parsed.hasTypeTokens && (1...2).contains(parsed.text.count)
        return try withReadConnection(cancellation, query: parsed, cachedOnly: deferExclusions) { reader in
            let requested = ProcessInfo.processInfo.systemUptime
            // Reuse ordering only inside the same database generation. A writer commit
            // invalidates both the facet counts and any previously returned prefix.
            let version = try scalarInt("PRAGMA data_version", on: reader)
            if cacheVersion != version {
                recentPages.removeAll(keepingCapacity: true)
                browsed = nil
                lastCounts = nil
                cacheVersion = version
            }
            func sameQuery(_ hit: CachedPage) -> Bool {
                hit.query == parsed && hit.order == order && hit.ascending == ascending &&
                    hit.allowFallback == allowSpellingFallback
            }
            if cursor == nil, let saved = browsed, saved.count == limit, sameQuery(saved.first) {
                let hit = saved.first
                var rows = hit.result.rows
                if rows.count < limit { rows.reserveCapacity(limit) }
                for part in saved.pages {
                    guard !cancellation.cancelled else { return nil }
                    rows.append(contentsOf: part)
                }
                for ids in saved.tail {
                    guard !cancellation.cancelled else { return nil }
                    try appendEntries(ids[...], to: &rows, on: reader)
                }
                guard !cancellation.cancelled else { return nil }
                lastCounts = (version, hit.countPlan, hit.counts)
                try didReadPage(DatabaseSearchResult(continuation: saved.continuation, offset: 0, rows: rows,
                    hasMore: saved.continuation != nil, milliseconds: (ProcessInfo.processInfo.systemUptime - requested) * 1000,
                    usedSpellingFallback: hit.result.usedSpellingFallback))
                return cancellation.cancelled ? nil : (hit.counts.count(matching: parsed.visibleKinds), hit.counts, 0)
            }
            if cursor == nil, let i = recentPages.firstIndex(where: {
                sameQuery($0) && $0.limit == limit
            }) {
                let hit = recentPages.remove(at: i)
                recentPages.append(hit)
                lastCounts = (version, hit.countPlan, hit.counts)
                guard !cancellation.cancelled else { return nil }
                let page = hit.result
                try didReadPage(DatabaseSearchResult(continuation: page.continuation, offset: 0, rows: page.rows,
                    hasMore: page.hasMore, milliseconds: (ProcessInfo.processInfo.systemUptime - requested) * 1000,
                    usedSpellingFallback: page.usedSpellingFallback))
                guard !cancellation.cancelled else { return nil }
                return (hit.counts.count(matching: parsed.visibleKinds), hit.counts, 0)
            }
            // A nonempty exact search rules out spelling fallback, even on an empty tab.
            if cursor == nil, (parsed.typeScope != .all || !parsed.filters.types.isEmpty),
               let cached = lastCounts, cached.version == version,
               cached.plan == queryPlan(parsed: parsed, spellingFallback: false, includeTypeScope: false),
               cached.counts.count(for: .all) > 0, cached.counts.count(matching: parsed.visibleKinds) == 0 {
                guard !cancellation.cancelled else { return nil }
                try didReadPage(DatabaseSearchResult(offset: 0, rows: [], hasMore: false,
                    milliseconds: (ProcessInfo.processInfo.systemUptime - requested) * 1000, usedSpellingFallback: false))
                return cancellation.cancelled ? nil : (0, cached.counts, 0)
            }
            var page: DatabaseSearchResult
            var supplement: String?
            let route: SearchRoute
            if let cursor, cursor.readerID == readerID, cursor.version == version,
               cursor.query == parsed, cursor.order == order, cursor.ascending == ascending,
               cursor.allowFallback == allowSpellingFallback, cursor.offset < limit,
               limit - cursor.offset <= 500 {
                if let saved = browsed, sameQuery(saved.first), cursor.offset != saved.count,
                   limit > saved.count { browsed = nil }
                route = cursor.route
                guard let next = try readNextPage(cursor, limit: limit, cancellation: cancellation, on: reader)
                    else { return nil }
                page = next
            } else {
                // Evict before materializing a larger replacement, including
                // prefixes too large to cache. Keep unrelated back navigation.
                if let saved = browsed, sameQuery(saved.first), limit > saved.count {
                    browsed = nil
                }
                route = try searchRoute(parsed, order: order, cancellation: cancellation, on: reader)
                if order == .relevance, (1...100).contains(limit), parsed.categories == [.pdf],
                   parsed.text.isEmpty, parsed.folder == nil, parsed.date == nil,
                   parsed.typeScope == .all, parsed.filters.isEmpty, parsed.extensions.isEmpty,
                   parsed.excludedFolders.isEmpty, let literal = parsed.filenameAlternative {
                    supplement = try withCancellation(cancellation, on: reader) {
                        try literalIDs(parsed, literal: literal, on: reader)
                    }
                    guard !cancellation.cancelled else { return nil }
                }
                guard let first = try readSearchPage(parsed: parsed, order: order, ascending: ascending, limit: limit,
                                                     allowSpellingFallback: allowSpellingFallback,
                                                     route: route, cancellation: cancellation, on: reader, supplement: supplement) else { return nil }
                page = first
                if page.hasMore && limit > 0 {
                    page.continuation = SearchContinuation(readerID: readerID, version: version, query: parsed,
                        order: order, ascending: ascending, allowFallback: allowSpellingFallback,
                        usedFallback: page.usedSpellingFallback, offset: limit, pending: page.lookahead, anchor: page.rows.last, route: route)
                    page.lookahead = []
                }
            }
            try didReadPage(page)
            guard !cancellation.cancelled else { return nil }
            let started = ProcessInfo.processInfo.systemUptime
            if deferExclusions, activeSelection == nil, page.hasMore, case .frequent = route,
               parsed.exactDirectories.allSatisfy(coversAllOwners) {
                activeSelection = try withCancellation(cancellation, on: reader) {
                    try directorySelection(parsed, on: reader, cancellation: cancellation)
                }
                guard !cancellation.cancelled else { return nil }
            }
            let plan = queryPlan(parsed: parsed, spellingFallback: page.usedSpellingFallback, includeTypeScope: false)
            let types: FileTypeCounts
            if let cached = lastCounts, cached.version == version, cached.plan == plan {
                types = cached.counts
            } else if page.offset == 0 && !page.hasMore && parsed.typeScope == .all && parsed.filters.types.isEmpty {
                // All matches are already materialized and no tab has hidden any kinds.
                var complete = FileTypeCounts()
                for item in page.rows { complete.add(1, kind: item.kind) }
                types = complete
                lastCounts = (version, plan, types)
            } else {
                let counting = route.directory == nil && supplement == nil ? plan : queryPlan(parsed: parsed,
                    spellingFallback: page.usedSpellingFallback, includeTypeScope: false, directory: route.directory, supplement: supplement)
                types = try readTypeCounts(plan: counting, frequent: route.isFrequent, cancellation: cancellation, on: reader)
                guard !cancellation.cancelled else { return nil }
                lastCounts = (version, plan, types)
            }
            let total = types.count(matching: parsed.visibleKinds)
            guard !cancellation.cancelled else { return nil }
            // Keep the four small pages within a separate 1 MiB budget.
            if page.offset == 0 && limit > 0 && limit <= 100,
               page.storageCost + (page.continuation?.bufferCost ?? 0) <= 256 * 1024 {
                if recentPages.count == 4 { recentPages.removeFirst() }
                recentPages.append(CachedPage(query: parsed, order: order, ascending: ascending,
                    limit: limit, allowFallback: allowSpellingFallback, result: page, counts: types, countPlan: plan))
            }
            // A cursor invalidated by a commit returns a fresh prefix. Seed
            // the one bounded history slot again, never the four-page cache.
            if page.offset == 0, page.hasMore, (101..<12288).contains(limit) {
                let bytes = page.storageCost + (page.continuation?.bufferCost ?? 0)
                if bytes <= 3 * 1024 * 1024 {
                    let hit = CachedPage(query: parsed, order: order, ascending: ascending, limit: limit,
                        allowFallback: allowSpellingFallback, result: page, counts: types, countPlan: plan)
                    browsed = BrowsedPages(first: hit, continuation: page.continuation, count: limit, bytes: bytes)
                }
            }
            if page.offset > 0 {
                if let first = recentPages.last(where: { $0.limit == page.offset && sameQuery($0) }) {
                    browsed = BrowsedPages(first: first, continuation: first.result.continuation, count: page.offset,
                                           bytes: first.result.storageCost + (first.result.continuation?.bufferCost ?? 0))
                }
                if browsed?.count == page.offset, let first = browsed?.first, sameQuery(first),
                   browsed?.append(page, limit: limit) == false {
                    browsed = nil
                }
            }
            return (total, types, (ProcessInfo.processInfo.systemUptime - started) * 1000)
        }
    }

    private static let resultColumns = "f.path,f.modified,f.created,f.kind,f.name_norm,f.phonetic,f.search_text,f.size_bytes"

    private func fileEntry(_ statement: OpaquePointer) -> FileEntry {
        let normalized = columnText(statement, 4)
        let phonetic = columnText(statement, 5)
        // CompactIndex generates search_text from name_norm alone in this case.
        return FileEntry(path: columnText(statement, 0),
                  modified: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                  created: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                  kind: columnText(statement, 3), sizeBytes: nullableInteger(statement, 7),
                  searchableName: normalized, searchablePhonetic: phonetic,
                  searchableText: phonetic.isEmpty ? normalized : columnText(statement, 6))
    }

    // Probe both existing indexes with bounded reads. A small path range beats
    // walking a common token's entire posting list, but not a rare token's.
    private func searchRoute(_ parsed: ParsedSearchQuery, order: SearchOrder? = nil, cancellation: SearchCancellation,
                             on reader: OpaquePointer) throws -> SearchRoute {
        guard parsed.literalName == nil, fileCount > 8192, !cancellation.cancelled else { return .standard }
        // A small size shortlist already bounds all lookups. On larger lists
        // the newest window can fill page one without expanding every ID.
        if sizeIDs != nil, let cached = sizeCache, cached.count <= 2 * Window.firstDepth { return .standard }
        let term = FileEntry.normalize(parsed.text.trimmingCharacters(in: .whitespacesAndNewlines))
        let tokens = term.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        // Seek/window routes assume only literal tiers then one time-sorted tail.
        if order == .relevance && (parsed.preferredKind != nil || NameRelevance(term).needsFullRanking) { return .standard }
        // A high-volume spelling with no literal matches has a single
        // relevance tier. Prove this on the same snapshot as the page.
        if tokens.count == 1, (3...32).contains(term.utf8.count),
           term.utf8.allSatisfy({ (97...122).contains($0) }) {
            return try withCancellation(cancellation, on: reader) {
                guard try scalarInt("SELECT 1 FROM file_fts WHERE file_fts MATCH ? LIMIT 1 OFFSET 4096",
                                    [.text(term)], on: reader) == 1,
                      try scalarInt("SELECT 1 FROM names WHERE instr(name_norm,?)>0 OR stem_delta=? LIMIT 1",
                                    [.text(term), .text(term)], on: reader) == 0 else { return .standard }
                return .phonetic
            }
        }
        guard (1...8).contains(tokens.count), tokens.allSatisfy({ $0.count <= 2 }) else { return .standard }
        let expression = Self.shortExpression(tokens)
        return try withCancellation(cancellation, on: reader) {
            guard try scalarInt("SELECT 1 FROM short_fts WHERE short_fts MATCH ? LIMIT 1 OFFSET 4096",
                                [.text(expression)], on: reader) == 1 else { return .standard }
            if let directory = parsed.exactDirectories.max(by: { $0.utf8.count < $1.utf8.count }),
               !coversAllOwners(directory) {
                let prefix = ParsedSearchQuery.directoryPrefix(directory)
                let large = try scalarInt("""
                    SELECT (SELECT coalesce(sum(direct_n),0) FROM (
                      SELECT direct_n FROM dirs WHERE (path=? OR (path>=? AND path<?)) AND direct_n>0 LIMIT 2049
                    )) + (SELECT count(*) FROM (
                      SELECT 1 FROM items WHERE path_override<>'' AND path_override>=? AND path_override<? LIMIT 2049
                    )) > 2048
                    """, scopeBounds(prefix), on: reader)
                if large == 0 { return .scoped(directory) }
            }
            return parsed.remainingFolder == nil ? .frequent : .standard
        }
    }

    private static func shortExpression(_ terms: [String]) -> String {
        terms.map { "(" + ShortSearchKeys.match($0) + ")" }.joined(separator: " AND ")
    }

    private enum OlderNames { case prefix, literal }
    private struct Window {
        static let firstDepth = 2048
        let depth: Int
        let ascending: Bool
        let relevance: Bool
        let timeColumn: String

        init?(order: SearchOrder, ascending: Bool, offset: Int, count: Int, fileCount: Int) {
            guard order == .relevance || order == .modified || order == .created else { return nil }
            // Cap speculative reads. Beyond this, or for a small catalogue,
            // sorting the complete candidate set costs less than probing it twice.
            switch offset + count {
            case ...384: depth = Self.firstDepth
            case ...1536: depth = 8192
            case ...6144: depth = 32768
            case ...12288: depth = 65536
            default: return nil
            }
            guard fileCount > depth else { return nil }
            relevance = order == .relevance
            timeColumn = order == .created ? "created" : "modified"
            self.ascending = !relevance && ascending
        }

        // Exclude the complete timestamp at the cutoff. An incomplete
        // window always falls back to full ordering, even for a large tie.
        var range: String {
            let comparison = ascending ? "<" : ">"
            let direction = ascending ? "ASC" : "DESC"
            return "\(timeColumn) \(comparison) (SELECT \(timeColumn) FROM items ORDER BY \(timeColumn) \(direction) LIMIT 1 OFFSET \(depth))"
        }
    }

    private static let rankTieBreak = "f.modified DESC,f.name_norm COLLATE FILESIGHT_NAME ASC,f.path ASC"

    private func relevanceRank(_ needle: String, binds: inout [Bind]) -> String {
        let scorer = NameRelevance(needle)
        if scorer.words.count > 1 {
            binds.append(.text(needle))
            return "filesight_detail_rank(f.name_norm,?)"
        }
        let escaped = escapedLike(needle)
        binds += [.text(needle), .text(needle), .text(escaped + "%"), .text("%" + escaped + "%")]
        if scorer.phonetic { binds.append(.text(needle)) }
        let tail = scorer.phonetic ? "filesight_detail_rank(f.phonetic,?)" : "3"
        return "CASE WHEN f.name_norm=? OR f.stem_norm=? THEN 0 WHEN f.name_norm LIKE ? ESCAPE '\\' THEN 1 " +
            "WHEN f.name_norm LIKE ? ESCAPE '\\' THEN 2 ELSE \(tail) END"
    }

    // Read only IDs until the lookahead proves that this window covers the
    // requested slice. The same proof applies to page one and later refills.
    private func windowIDs(_ parsed: ParsedSearchQuery, order: SearchOrder, ascending: Bool,
                           offset: Int, count: Int, on reader: OpaquePointer) throws -> [Int64]? {
        guard let window = Window(order: order, ascending: ascending, offset: offset, count: count,
                                  fileCount: fileCount) else { return nil }
        let needle = FileEntry.normalize(parsed.text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.contains(where: { $0.isWhitespace }) else { return nil }
        var ids = [Int64]()
        var priority: Int32 = 0
        func collect(adding older: OlderNames? = nil) throws {
            let plan = queryPlan(parsed: parsed, spellingFallback: false, window: window, older: older)
            var binds: [Bind] = []
            let rank = window.relevance ? relevanceRank(needle, binds: &binds) : "0"
            let sort = window.relevance ? "ORDER BY priority," + Self.rankTieBreak
                : ordering(parsed: parsed, order: order, ascending: ascending, binds: &binds)
            let source = plan.prefix + "SELECT f.id,f.name_norm,f.stem_norm,f.modified,f.created,f.path " + plan.from + plan.whereSQL
            binds += plan.binds + [.int(Int64(count)), .int(Int64(offset))]
            ids.removeAll(keepingCapacity: true)
            try rows("SELECT f.id,\(rank) AS priority FROM (\(source)) f \(sort) LIMIT ? OFFSET ?", binds, on: reader) {
                ids.append(sqlite3_column_int64($0, 0))
                priority = sqlite3_column_int($0, 1)
            }
        }
        try collect()
        guard ids.count == count else { return nil }
        // Older names must displace Pinyin-only results, and older prefixes
        // must displace substrings. Neither requires visiting all Pinyin hits.
        if priority == 3 {
            let key = ShortSearchKeys.match(needle, namesOnly: true)
            if try scalarInt("SELECT 1 FROM short_fts WHERE short_fts MATCH ? LIMIT 1", [.text(key)], on: reader) != 0 {
                try collect(adding: .literal)
            }
        } else if priority == 2 {
            if try scalarInt("SELECT 1 FROM names WHERE " + Self.prefixRange + " LIMIT 1",
                             [.text(needle), .text(needle)], on: reader) != 0 {
                try collect(adding: .prefix)
            }
        }
        return ids.count == count ? ids : nil
    }

    // Normalized names use binary collation. No byte of valid UTF-8 can be FF.
    private static let exactNames = """
        SELECT id FROM names WHERE name_norm=?
        UNION ALL SELECT id FROM names WHERE name_norm>=?||'.' AND name_norm<?||'/' AND stem_norm=?
        UNION ALL SELECT id FROM names WHERE stem_delta=?
        """

    private static let prefixRange = "name_norm>=? AND name_norm<(? || X'FF')"

    private func materialize(_ ids: ArraySlice<Int64>, on reader: OpaquePointer) throws -> [FileEntry] {
        var found: [FileEntry] = []
        found.reserveCapacity(ids.count)
        try appendEntries(ids, to: &found, on: reader)
        return found
    }

    private func appendEntries(_ ids: ArraySlice<Int64>, to found: inout [FileEntry], on reader: OpaquePointer) throws {
        var rest = ids
        while !rest.isEmpty {
            let batch = rest.prefix(500)
            let slots = batch.indices.map { "(\($0),?)" }.joined(separator: ",")
            let sql = "WITH page(pos,id) AS (VALUES " + slots + ") SELECT " + Self.resultColumns +
                " FROM page CROSS JOIN files f ON f.id=page.id ORDER BY page.pos"
            try rows(sql, batch.map(Bind.int), on: reader) { found.append(fileEntry($0)) }
            rest = rest.dropFirst(batch.count)
        }
    }

    // Read on from the last visible row within its exact rank. Timestamp
    // ties use the same natural-name and binary-path order as a full query.
    private func seekIDs(_ query: ParsedSearchQuery, order: SearchOrder, ascending: Bool,
                         after last: FileEntry?, count: Int, on reader: OpaquePointer,
                         cancellation: SearchCancellation, initialPriority: Int? = nil,
                         phoneticOnly: Bool = false) throws -> [Int64]? {
        guard order == .modified || order == .created || (order == .relevance && (last != nil || initialPriority != nil || phoneticOnly)) else { return nil }
        let token = FileEntry.normalize(query.text.trimmingCharacters(in: .whitespacesAndNewlines))
        let plan = queryPlan(parsed: query, spellingFallback: false, filtersOnly: true)
        let oldest = order != .relevance && ascending
        let column = order == .created ? "created" : "modified"
        let cmp = oldest ? ">" : "<"
        let direction = oldest ? "ASC" : "DESC"
        let constraint = plan.whereSQL.isEmpty ? "WHERE " : plan.whereSQL + "AND "
        var rankBinds: [Bind] = []
        let rank = relevanceRank(token, binds: &rankBinds)
        let longSpelling = phoneticOnly && token.count > 2
        let capacity = longSpelling ? max(count + 1, 1001) : (last == nil ? count + 1 : max(count + 1, 201))
        var ids: [Int64] = []
        func collect(_ priority: Int?, afterAnchor: Bool, bounded: Bool) throws {
            guard !cancellation.cancelled else { return }
            var args = plan.binds
            var conditions: [String] = []
            let stamp = last.map { (order == .created ? $0.created : $0.modified).timeIntervalSince1970 }
            if afterAnchor, let last, let stamp {
                conditions.append("f.\(column) \(cmp)=?")
                conditions.append("""
                    (f.\(column) \(cmp) ? OR f.name_norm COLLATE FILESIGHT_NAME > ? OR
                        (f.name_norm COLLATE FILESIGHT_NAME = ? AND f.path > ?))
                    """)
                args += [.double(stamp), .double(stamp), .text(last.searchableName),
                         .text(last.searchableName), .text(last.path)]
            }
            if bounded {
                let edge = afterAnchor ? "WHERE \(column) \(cmp)=?" : ""
                conditions.append("""
                    f.\(column) \(oldest ? "<" : ">") coalesce((SELECT \(column) FROM items \(edge)
                        ORDER BY \(column) \(direction) LIMIT 1 OFFSET \(last == nil ? 32768 : 8192)),\(oldest ? "1e999" : "-1e999"))
                    """)
                if afterAnchor, let stamp { args.append(.double(stamp)) }
            }
            if let priority {
                conditions.append(rank + "=?")
                args += rankBinds + [.int(Int64(priority))]
            }
            if longSpelling {
                // Retain trigram tokenizer semantics. Keep the time index
                // driving the scan, even if the posting list is very large.
                conditions.append("+f.name_id IN (SELECT rowid FROM file_fts WHERE file_fts MATCH ?)")
                args.append(.text(token))
            } else {
                for part in token.split(whereSeparator: { $0.isWhitespace }) {
                    conditions.append("instr(f.search_text,?)>0 AND filesight_short_match(f.search_text,?)")
                    args += [.text(String(part)), .text(String(part))]
                }
            }
            let sql = "SELECT f.id FROM files f " + constraint + conditions.joined(separator: " AND ") +
                " ORDER BY f.\(column) \(direction),f.name_norm COLLATE FILESIGHT_NAME,f.path LIMIT ?"
            try rows(sql, args + [.int(Int64(capacity - ids.count))], on: reader) {
                ids.append(sqlite3_column_int64($0, 0))
            }
        }
        var priority: Int? = initialPriority
        if order == .relevance, !phoneticOnly, let last {
            let variant = last.name.utf8.elementsEqual(last.searchableName.utf8) ? "" : last.name
            priority = try scalarInt("SELECT \(rank) FROM names f WHERE name_norm=? AND variant=?",
                                     rankBinds + [.text(last.searchableName), .text(variant)], on: reader)
        }
        try collect(priority, afterAnchor: last != nil, bounded: true)
        if last != nil, ids.count <= count, let priority, priority == 1 || priority == 2 {
            // A bounded probe cannot prove a rank exhausted. Finish that rank
            // before admitting newer substring or phonetic-only hits.
            ids.removeAll(keepingCapacity: true)
            try collect(priority, afterAnchor: true, bounded: false)
            if ids.count <= count { try collect(priority + 1, afterAnchor: false, bounded: true) }
        }
        return ids.count > count ? ids : nil
    }

    private func readNextPage(_ cursor: SearchContinuation, limit: Int, cancellation: SearchCancellation,
                              on reader: OpaquePointer) throws -> DatabaseSearchResult? {
        let started = ProcessInfo.processInfo.systemUptime
        let count = limit - cursor.offset
        var ids = cursor.pending
        var found: [FileEntry] = []
        try withCancellation(cancellation, on: reader) {
            if ids.count <= count {
                let capacity = cursor.offset >= 1000 ? 5001 : 1001
                if case .phonetic = cursor.route, !cursor.usedFallback,
                   let window = try seekIDs(cursor.query, order: cursor.order, ascending: cursor.ascending,
                                            after: cursor.anchor, count: count, on: reader,
                                            cancellation: cancellation, phoneticOnly: true) {
                    ids = window[...]
                } else if case .frequent = cursor.route, !cursor.usedFallback,
                   let window = try seekIDs(cursor.query, order: cursor.order, ascending: cursor.ascending,
                                            after: cursor.anchor, count: count, on: reader, cancellation: cancellation) ??
                       windowIDs(cursor.query, order: cursor.order, ascending: cursor.ascending,
                                 offset: cursor.offset, count: capacity, on: reader) {
                    ids = window[...]
                } else {
                    guard !cancellation.cancelled else { return }
                    let plan = queryPlan(parsed: cursor.query, spellingFallback: cursor.usedFallback, directory: cursor.route.directory,
                                         page: (cursor.offset + capacity, cursor.order, cursor.ascending))
                    if case .standard = cursor.route, !cursor.usedFallback,
                       let repeated = try repeatedNameIDs(plan, parsed: cursor.query, order: cursor.order,
                            ascending: cursor.ascending, count: capacity, offset: cursor.offset, on: reader) {
                        ids = repeated[...]
                        found = try materialize(ids.prefix(count), on: reader)
                        return
                    }
                    var binds = plan.binds
                    let canSeek = cursor.order == .size || cursor.order == .kind ||
                        plan.scanTime(cursor.order)
                    let anchor = canSeek ? cursor.anchor : nil
                    let skip = anchor == nil ? cursor.offset : 0
                    if (plan.metadataOnly || cursor.route.isFrequent), !cursor.usedFallback,
                       let shortlist = try sortedIDs(plan, order: cursor.order, ascending: cursor.ascending,
                                                     through: skip + max(count + 1, 501), after: anchor, on: reader) {
                        if shortlist.isEmpty { return }
                        let slots = Array(repeating: "?", count: shortlist.count).joined(separator: ",")
                        var args = shortlist.map(Bind.int)
                        let sort = ordering(parsed: cursor.query, order: cursor.order, ascending: cursor.ascending, binds: &args)
                        ids = []
                        try rows("SELECT f.id FROM files f WHERE f.id IN (\(slots)) " + sort + " LIMIT -1 OFFSET ?",
                                 args + [.int(Int64(skip))], on: reader) { ids.append(sqlite3_column_int64($0, 0)) }
                        found = try materialize(ids.prefix(count), on: reader)
                        return
                    }
                    let source = plan.pageSource(through: cursor.offset + capacity, order: cursor.order,
                                                 ascending: cursor.ascending, arguments: &binds)
                    let order = ordering(parsed: cursor.query, order: cursor.order, ascending: cursor.ascending, binds: &binds)
                    binds += [.int(Int64(capacity)), .int(Int64(cursor.offset))]
                    ids = []
                    try rows(plan.prefix + "SELECT f.id " + source + order + " LIMIT ? OFFSET ?",
                             binds, on: reader) { ids.append(sqlite3_column_int64($0, 0)) }
                }
            }
            guard !ids.isEmpty, !cancellation.cancelled else { return }
            found = try materialize(ids.prefix(count), on: reader)
        }
        guard !cancellation.cancelled else { return nil }
        let next = ids.count > count ? SearchContinuation(readerID: readerID, version: cursor.version,
            query: cursor.query, order: cursor.order, ascending: cursor.ascending, allowFallback: cursor.allowFallback,
            usedFallback: cursor.usedFallback, offset: limit, pending: ids.dropFirst(count), anchor: found.last, route: cursor.route) : nil
        return DatabaseSearchResult(continuation: next, offset: cursor.offset,
                                    rows: found, hasMore: next != nil,
                                    milliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1000,
                                    usedSpellingFallback: cursor.usedFallback, pageIDs: Array(ids.prefix(count)))
    }

    // Avoid constructing paths and joining unrelated columns for every hit.
    // A tie across the cut requires the full path tiebreaker; never truncate it.
    private func sortedIDs(_ plan: QueryPlan, order: SearchOrder, ascending: Bool, through end: Int,
                           after anchor: FileEntry? = nil, on reader: OpaquePointer) throws -> [Int64]? {
        let byTime = plan.scanTime(order)
        let raw = plan.metadataOnly && (order == .size || order == .kind || byTime)
        guard raw || plan.canRankNames, end <= 2048 else { return nil }
        let direction = ascending && order != .relevance ? "ASC" : "DESC"
        var arguments = plan.binds
        var seek = ""
        if let anchor, !byTime {
            // Retain SQL's full tie order. Only rows with the exact same primary
            // key and timestamp need the dictionary and binary path comparison.
            let cmp = ascending ? ">" : "<"
            let later: String
            let equal: String
            if order == .kind {
                later = "k.kind \(cmp) ?"
                equal = "k.kind=?"
                arguments += [.text(anchor.kind), .text(anchor.kind)]
            } else if let bytes = anchor.sizeBytes {
                later = "f.size_bytes IS NULL OR f.size_bytes \(cmp) ?"
                equal = "f.size_bytes=?"
                arguments += [.int(bytes), .int(bytes)]
            } else {
                later = "0"
                equal = "f.size_bytes IS NULL"
            }
            seek = """
                AND (\(later) OR ((\(equal)) AND (f.modified<? OR (f.modified=? AND EXISTS(
                  SELECT 1 FROM files t WHERE t.id=f.id AND
                    (t.name_norm COLLATE FILESIGHT_NAME > ? OR
                      (t.name_norm COLLATE FILESIGHT_NAME = ? AND t.path>?)))))))
                """ + " "
            let stamp = Bind.double(anchor.modified.timeIntervalSince1970)
            arguments += [stamp, stamp, .text(anchor.searchableName), .text(anchor.searchableName), .text(anchor.path)]
        }
        let sql: String
        switch order {
        case .modified, .created, .relevance:
            guard byTime else { return nil }
            let column = order == .created ? "created" : "modified"
            if let anchor {
                let cmp = direction == "ASC" ? ">" : "<"
                let date = order == .created ? anchor.created : anchor.modified
                let stamp = Bind.double(date.timeIntervalSince1970)
                seek = """
                    AND (f.\(column) \(cmp) ? OR (f.\(column)=? AND EXISTS(
                      SELECT 1 FROM files t WHERE t.id=f.id AND
                        (t.name_norm COLLATE FILESIGHT_NAME > ? OR
                          (t.name_norm COLLATE FILESIGHT_NAME = ? AND t.path>?)))))
                    """
                arguments += [stamp, stamp, .text(anchor.searchableName), .text(anchor.searchableName), .text(anchor.path)]
            }
            sql = "SELECT f.id,NULL,f.\(column) FROM items f NOT INDEXED " +
                plan.whereSQL + seek + " ORDER BY f.\(column) \(direction)"
        case .name:
            sql = "SELECT f.id,n.name_norm FROM candidates c CROSS JOIN names n ON n.id=c.id " +
                "CROSS JOIN items f ON f.name_id=c.id " + plan.whereSQL +
                "ORDER BY n.name_norm COLLATE FILESIGHT_NAME \(direction)"
        case .size, .kind:
            var conditions = plan.whereSQL
            if !raw {
                conditions += (conditions.isEmpty ? "WHERE " : "AND ") + "+f.name_id IN (SELECT id FROM candidates) "
            }
            if !seek.isEmpty {
                if conditions.isEmpty { conditions = "WHERE 1 " }
                conditions += seek
            }
            if order == .size {
                sql = "SELECT f.id,f.size_bytes,f.modified FROM items f NOT INDEXED " + conditions +
                    "ORDER BY f.size_bytes IS NULL,f.size_bytes \(direction),f.modified DESC"
            } else {
                sql = "SELECT f.id,f.kind_id,f.modified FROM kinds k CROSS JOIN items f ON f.kind_id=k.id " +
                    conditions + "ORDER BY k.kind \(direction),f.modified DESC"
            }
        }

        var ids = [Int64]()
        var name = ""
        var key: Int64?
        var modified = 0.0
        var tied = false
        var readPastTie = false
        try rows(plan.prefix + sql + " LIMIT ?", arguments + [.int(Int64(end + 65))], on: reader) { row in
            if ids.count >= end {
                if readPastTie { return }
                if order == .name {
                    tied = FileNameOrder.compare(name, columnText(row, 1)) == 0
                } else {
                    tied = key == nullableInteger(row, 1) && modified == sqlite3_column_double(row, 2)
                }
                if !tied { readPastTie = true; return }
            }
            ids.append(sqlite3_column_int64(row, 0))
            if ids.count == end {
                if order == .name {
                    name = columnText(row, 1)
                } else {
                    key = nullableInteger(row, 1)
                    modified = sqlite3_column_double(row, 2)
                }
            }
        }
        return tied && ids.count == end + 65 ? nil : ids
    }

    // Format priority comes before name rank. For a bare extension, keep
    // every possible exact/prefix match plus the newest items of that kind,
    // including the entire boundary timestamp. Reapply the full candidate
    // and scope predicates. Only a full page of literal hits proves that no
    // older substring, phonetic result or other format can displace a row.
    private func formatPageIDs(_ parsed: ParsedSearchQuery, kind: String, limit: Int,
                               on reader: OpaquePointer) throws -> [Int64]? {
        let plan = queryPlan(parsed: parsed, spellingFallback: false)
        let scope = plan.whereSQL.isEmpty ? "WHERE " : plan.whereSQL + "AND "
        var args = Array(plan.binds.prefix(plan.candidateBindCount))
        args += [.text(kind), .int(Int64(limit)), .text(kind), .text(kind), .text(kind)]
        args += plan.binds.dropFirst(plan.candidateBindCount)
        args += [.text(kind), .text(kind)]
        let rank = relevanceRank(kind, binds: &args)
        args.append(.int(Int64(limit + 1)))
        let sql = plan.prefix + """
            , preferred AS (SELECT id FROM kinds WHERE kind=?),
            shortlist AS (
                SELECT id FROM items WHERE kind_id=(SELECT id FROM preferred)
                  AND modified >= (SELECT modified FROM items WHERE kind_id=(SELECT id FROM preferred)
                                   ORDER BY modified DESC LIMIT 1 OFFSET ?)
                UNION
                SELECT i.id FROM (
                    SELECT id FROM names WHERE \(Self.prefixRange)
                    UNION ALL SELECT id FROM names WHERE stem_delta=?
                ) n CROSS JOIN items i ON i.name_id=n.id WHERE i.kind_id=(SELECT id FROM preferred)
            )
            SELECT f.id FROM shortlist s CROSS JOIN files f ON f.id=s.id
            \(scope) f.name_id IN (SELECT id FROM candidates)
            AND (instr(f.name_norm,?)>0 OR f.stem_norm=?)
            ORDER BY \(rank),\(Self.rankTieBreak) LIMIT ?
            """
        var ids = [Int64]()
        try rows(sql, args, on: reader) { ids.append(sqlite3_column_int64($0, 0)) }
        return ids.count > limit ? ids : nil
    }

    private func rankedIDs(_ plan: QueryPlan, parsed: ParsedSearchQuery, order: SearchOrder,
                           ascending: Bool, limit: Int, route: SearchRoute, on reader: OpaquePointer) throws -> [Int64]? {
        guard (1...100).contains(limit) else { return nil }
        if plan.metadataOnly, order == .size || order == .kind || plan.scanTime(order) {
            return try sortedIDs(plan, order: order, ascending: ascending, through: limit + 1, on: reader)
        }
        guard plan.canRankNames else { return nil }
        if order != .relevance && order != .modified {
            guard case .frequent = route else { return nil }
            return try sortedIDs(plan, order: order, ascending: ascending, through: limit + 1, on: reader)
        }
        var binds: [Bind] = []
        let needle = FileEntry.normalize(parsed.text.trimmingCharacters(in: .whitespacesAndNewlines))
        let priority = order == .relevance ? relevanceRank(needle, binds: &binds) : "0"
        let direction = order == .modified && ascending ? "ASC" : "DESC"
        let source = plan.prefix + """
            SELECT f.id,f.modified,n.name_norm,n.stem_norm,n.phonetic
            FROM candidates c CROSS JOIN names n ON n.id=c.id CROSS JOIN items f ON f.name_id=n.id
            """ + " " + plan.whereSQL
        let sql = """
            SELECT f.id,\(priority) AS priority,f.modified,f.name_norm FROM (\(source)) f
            ORDER BY priority,f.modified \(direction),f.name_norm COLLATE FILESIGHT_NAME LIMIT ?
            """
        binds += plan.binds + [.int(Int64(limit + 2))]
        var result: [Int64] = []
        var boundary: (Int32, Double, String)?
        var ambiguous = false
        try rows(sql, binds, on: reader) { row in
            if result.count >= limit {
                let rank = sqlite3_column_int(row, 1), modified = sqlite3_column_double(row, 2)
                let name = columnText(row, 3)
                if let boundary {
                    ambiguous = rank == boundary.0 && modified == boundary.1 &&
                        FileNameOrder.compare(name, boundary.2) == 0
                    return
                }
                boundary = (rank, modified, name)
            }
            result.append(sqlite3_column_int64(row, 0))
        }
        return ambiguous ? nil : result
    }

    // A large refreshed prefix can span far more than the recent time
    // window. Read exact names and prefixes by dictionary key, then take
    // only the required substring hits in timestamp order.
    private func refreshedIDs(_ query: ParsedSearchQuery, limit: Int, on reader: OpaquePointer,
                              cancellation: SearchCancellation) throws -> [Int64]? {
        let term = FileEntry.normalize(query.text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !term.contains(where: { $0.isWhitespace }) else { return nil }
        if term.utf8.allSatisfy({ (97...122).contains($0) }),
           try scalarInt("SELECT 1 FROM short_fts WHERE short_fts MATCH ? LIMIT 1",
                         [.text(ShortSearchKeys.match(term, namesOnly: true))], on: reader) == 0,
           try scalarInt("SELECT 1 FROM names WHERE stem_delta=? LIMIT 1", [.text(term)], on: reader) == 0 {
            return try seekIDs(query, order: .relevance, ascending: false, after: nil,
                               count: limit, on: reader, cancellation: cancellation, phoneticOnly: true)
        }
        let plan = queryPlan(parsed: query, spellingFallback: false, filtersOnly: true)
        let constraint = plan.whereSQL.isEmpty ? "WHERE " : plan.whereSQL + "AND "
        func collect(exactOnly: Bool) throws -> [Int64] {
            let names = exactOnly ? Self.exactNames :
                "SELECT id FROM names WHERE \(Self.prefixRange) UNION ALL SELECT id FROM names WHERE stem_delta=?"
            let priority = exactOnly ? "" : "CASE WHEN f.name_norm=? OR f.stem_norm=? THEN 0 ELSE 1 END,"
            let sql = """
                SELECT f.id FROM files f \(constraint) f.name_id IN (\(names))
                AND instr(f.search_text,?)>0 AND filesight_short_match(f.search_text,?)
                ORDER BY \(priority)\(Self.rankTieBreak) LIMIT ?
                """
            var ids = [Int64]()
            var args = plan.binds + Array(repeating: Bind.text(term), count: exactOnly ? 5 : 3)
            args += [.text(term), .text(term)] // literal and token-boundary checks
            if !exactOnly { args += [.text(term), .text(term)] }
            args.append(.int(Int64(limit + 1)))
            try rows(sql, args, on: reader) { ids.append(sqlite3_column_int64($0, 0)) }
            return ids
        }
        // Batch-named files can share a prefix across the whole volume.
        // Exact hits always come first. Only stop early if the timestamp
        // index proves there are enough prefix hits including the lookahead.
        if try scalarInt("SELECT 1 FROM names WHERE " + Self.prefixRange + " LIMIT 1 OFFSET 8192",
                         [.text(term), .text(term)], on: reader) == 1 {
            let exact = try collect(exactOnly: true)
            if exact.count > limit { return exact }
            if let prefixes = try seekIDs(query, order: .relevance, ascending: false, after: nil,
                                          count: limit - exact.count, on: reader, cancellation: cancellation,
                                          initialPriority: 1) {
                return exact + prefixes
            }
        }
        guard !cancellation.cancelled else { return nil }
        let ids = try collect(exactOnly: false)
        if ids.count > limit { return ids }
        guard !cancellation.cancelled,
              let rest = try seekIDs(query, order: .relevance, ascending: false, after: nil,
                                     count: limit - ids.count, on: reader, cancellation: cancellation,
                                     initialPriority: 2) else { return nil }
        return ids + rest
    }

    // A few dictionary matches may expand to thousands of identically
    // named files. Compute the natural sort key once per distinct name.
    private func repeatedNameIDs(_ plan: QueryPlan, parsed: ParsedSearchQuery, order: SearchOrder,
                                 ascending: Bool, count: Int, offset: Int = 0, on reader: OpaquePointer) throws -> [Int64]? {
        guard plan.canRankNames, fileCount > 8192,
              try scalarInt(plan.prefix + """
                SELECT 1 FROM (SELECT id FROM candidates LIMIT 32) c
                WHERE EXISTS(SELECT 1 FROM items WHERE name_id=c.id LIMIT 1 OFFSET 31) LIMIT 1
                """, Array(plan.binds.prefix(plan.candidateBindCount)), on: reader) == 1,
              try scalarInt(plan.prefix + "SELECT 1 FROM candidates LIMIT 1 OFFSET 4096",
                            Array(plan.binds.prefix(plan.candidateBindCount)), on: reader) == 0 else { return nil }
        var args = [Bind]()
        let rank = order == .relevance ? relevanceRank(FileEntry.normalize(parsed.text.trimmingCharacters(in: .whitespacesAndNewlines)), binds: &args) : "0"
        let sort = ordering(parsed: parsed, order: order, ascending: ascending, binds: &args, ranked: true)
        let sql = plan.prefix + """
            , ranked AS (
                SELECT f.id,\(rank) AS priority,
                       dense_rank() OVER (ORDER BY f.name_norm COLLATE FILESIGHT_NAME) AS pos
                FROM candidates c CROSS JOIN names f ON f.id=c.id
            )
            SELECT f.id FROM ranked n CROSS JOIN files f ON f.name_id=n.id
            \(plan.whereSQL) \(sort) LIMIT ? OFFSET ?
            """
        let split = plan.candidateBindCount
        let binds = Array(plan.binds.prefix(split)) + args + Array(plan.binds.dropFirst(split)) + [.int(Int64(count)), .int(Int64(offset))]
        var ids = [Int64]()
        try rows(sql, binds, on: reader) { ids.append(sqlite3_column_int64($0, 0)) }
        return ids
    }

    // Missing kind IDs make the primary predicate NULL. IS NOT TRUE keeps
    // those filename hits in both the bounded and unrestricted queries.
    // Only the current read transaction shares this payload between page
    // and facets. Overflow must fall back to the unrestricted query.
    private func literalIDs(_ parsed: ParsedSearchQuery, literal: ParsedSearchQuery,
                            on reader: OpaquePointer) throws -> String? {
        let primary = singlePlan(parsed: parsed, spellingFallback: false, includeTypeScope: true)
        let extra = singlePlan(parsed: literal, spellingFallback: false, includeTypeScope: true, filenameOnly: true)
        let sql = extra.prefix + "SELECT CASE WHEN count(*)<=2048 THEN json_group_array(id) END FROM (" +
            "SELECT f.id " + extra.countFrom + extra.whereSQL +
            "AND (" + primary.whereSQL.dropFirst("WHERE ".count) + ") IS NOT TRUE LIMIT 2049)"
        var ids: String?
        try rows(sql, extra.binds + primary.binds, on: reader) {
            if sqlite3_column_type($0, 0) != SQLITE_NULL { ids = columnText($0, 0) }
        }
        return ids
    }

    private func hasFilenameHit(_ literal: ParsedSearchQuery, on reader: OpaquePointer) throws -> Bool {
        let extra = singlePlan(parsed: literal, spellingFallback: false, includeTypeScope: true, filenameOnly: true)
        return try scalarInt(extra.prefix + "SELECT 1 " + extra.countFrom + extra.whereSQL + " LIMIT 1",
                             extra.binds, on: reader) != 0
    }

    private func readSearchPage(parsed: ParsedSearchQuery, order: SearchOrder, ascending: Bool, limit: Int,
                                allowSpellingFallback: Bool, route: SearchRoute, cancellation: SearchCancellation,
                                on reader: OpaquePointer, supplement: String? = nil) throws -> DatabaseSearchResult? {
        let started = ProcessInfo.processInfo.systemUptime
        func readPage(spellingFallback: Bool) throws -> [FileEntry] {
            var found: [FileEntry] = []
            try withCancellation(cancellation, on: reader) {
                if let supplement, !spellingFallback, parsed.preferredKind == nil {
                    // Only fetch paths for the newest IDs. An extra lookahead
                    // detects ties crossing the cutoff, which require full ordering.
                    let primary = singlePlan(parsed: parsed, spellingFallback: false, includeTypeScope: true)
                    let sql = """
                        WITH newest AS MATERIALIZED (
                            SELECT f.id,f.modified \(primary.countFrom)\(primary.whereSQL)
                            UNION ALL SELECT i.id,i.modified FROM json_each(?) j CROSS JOIN items i ON i.id=j.value
                            ORDER BY 2 DESC LIMIT ?
                        ) SELECT \(Self.resultColumns) FROM newest h CROSS JOIN files f ON f.id=h.id
                        ORDER BY \(Self.rankTieBreak)
                        """
                    try rows(sql, primary.binds + [.text(supplement), .int(Int64(limit + 2))], on: reader) {
                        found.append(fileEntry($0))
                    }
                    guard found.count == limit + 2 else { return }
                    let edge = found.removeLast()
                    if edge.modified != found.last?.modified || cancellation.cancelled { return }
                    found.removeAll(keepingCapacity: true)
                }
                let plan: QueryPlan
                let directDate: Bool
                if !spellingFallback, parsed.date?.basis == .modified, order == .relevance, parsed.text.isEmpty,
                   parsed.folder == nil, !parsed.hasTypeTokens, let literal = parsed.filenameAlternative,
                   try !hasFilenameHit(literal, on: reader) {
                    directDate = true
                    // This reader snapshot proves that the date branch is sufficient.
                    plan = singlePlan(parsed: parsed, spellingFallback: false, includeTypeScope: true)
                } else {
                    directDate = false
                    plan = queryPlan(parsed: parsed, spellingFallback: spellingFallback, directory: route.directory,
                                     page: (limit + 1, order, ascending), supplement: supplement)
                }
                let ids = try rankedIDs(plan, parsed: parsed, order: order, ascending: ascending, limit: limit,
                                        route: spellingFallback ? .standard : route, on: reader)
                guard !cancellation.cancelled && ids?.isEmpty != true else { return }
                var binds = ids?.map(Bind.int) ?? plan.binds
                let source: String
                if let ids {
                    let slots = Array(repeating: "?", count: ids.count).joined(separator: ",")
                    source = "FROM files f WHERE f.id IN (\(slots)) "
                } else if directDate {
                    source = plan.from + plan.whereSQL
                } else {
                    source = plan.pageSource(through: limit + 1, order: order, ascending: ascending, arguments: &binds)
                }
                let orderSQL = ordering(parsed: parsed, order: order, ascending: ascending, binds: &binds)
                binds.append(.int(Int64(limit + 1)))
                let sql = (ids == nil ? plan.prefix : "") + "SELECT " + Self.resultColumns + " " +
                    source + orderSQL + " LIMIT ?"
                // Reserve only for known IDs or once a broad query proves dense.
                if let ids { found.reserveCapacity(min(ids.count, limit + 1)) }
                try rows(sql, binds, on: reader) {
                    if found.count == 4096 && limit > 4096 && ids == nil {
                        found.reserveCapacity(min(limit + 1, 32768))
                    }
                    found.append(fileEntry($0))
                }
            }
            return found
        }
        var found: [FileEntry]
        var shortlist: [Int64]?
        // A refresh or an expired cursor asks for the whole prefix, not
        // just page one. Re-prove its ordering against the current snapshot.
        if case .phonetic = route, (1..<32768).contains(limit) {
            shortlist = try withCancellation(cancellation, on: reader) {
                try seekIDs(parsed, order: order, ascending: ascending, after: nil,
                            count: limit, on: reader, cancellation: cancellation, phoneticOnly: true)
            }
        }
        if case .frequent = route, (1..<12288).contains(limit) {
            shortlist = try withCancellation(cancellation, on: reader) {
                // A subtree can start far from the global oldest entry. Probe the
                // same ordered index as continuation pages before ranking every hit.
                if order == .modified || order == .created {
                    return try seekIDs(parsed, order: order, ascending: ascending, after: nil,
                                       count: limit, on: reader, cancellation: cancellation)
                }
                if order == .relevance, limit > 384 {
                    return try refreshedIDs(parsed, limit: limit, on: reader, cancellation: cancellation)
                }
                return try windowIDs(parsed, order: order, ascending: ascending, offset: 0, count: limit + 1, on: reader)
            }
        }
        if order == .relevance, (1...100).contains(limit), let kind = parsed.preferredKind {
            shortlist = try withCancellation(cancellation, on: reader) {
                if parsed.literalName == nil, kind.utf8.count >= 3, FileEntry.normalize(parsed.text) == kind {
                    return try formatPageIDs(parsed, kind: kind, limit: limit, on: reader)
                }
                // All preferred items outrank every other format. Only use
                // this prefix if no inferred date, folder or text constraint
                // could exclude a preferred item from the primary branch.
                guard parsed.literalName != nil, parsed.text.isEmpty, parsed.date == nil,
                      parsed.folder == nil, parsed.matchingKinds.included?.contains(kind) == true else { return nil }
                let plan = singlePlan(parsed: parsed, spellingFallback: false, includeTypeScope: true)
                let sql = "SELECT f.id " + plan.from + plan.whereSQL +
                    "AND f.kind_id=(SELECT id FROM kinds WHERE kind=?) ORDER BY " + Self.rankTieBreak + " LIMIT ?"
                var ids = [Int64]()
                try rows(sql, plan.binds + [.text(kind), .int(Int64(limit + 1))], on: reader) {
                    ids.append(sqlite3_column_int64($0, 0))
                }
                // Require the lookahead too. Otherwise the literal and family
                // branches must participate in the page and hasMore decision.
                return ids.count > limit ? ids : nil
            }
        }
        if shortlist == nil, case .standard = route, (1...2048).contains(limit) {
            shortlist = try withCancellation(cancellation, on: reader) {
                try repeatedNameIDs(queryPlan(parsed: parsed, spellingFallback: false), parsed: parsed, order: order,
                                    ascending: ascending, count: limit + 4097, on: reader)
            }
        }
        guard !cancellation.cancelled else { return nil }
        if let shortlist {
            found = try withCancellation(cancellation, on: reader) { try materialize(shortlist.prefix(limit + 1), on: reader) }
        } else {
            found = try readPage(spellingFallback: false)
        }
        var usedSpellingFallback = found.isEmpty && !cancellation.cancelled && allowSpellingFallback &&
            !SpellingFallback.adjacentSwaps(for: parsed.text).isEmpty
        // An empty tab must not switch the other tabs from exact to approximate matches.
        if usedSpellingFallback && (parsed.typeScope != .all || !parsed.filters.types.isEmpty) {
            let plan = queryPlan(parsed: parsed, spellingFallback: false, includeTypeScope: false)
            let sql = plan.prefix + "SELECT EXISTS(SELECT 1 " + plan.from + plan.whereSQL + ")"
            usedSpellingFallback = try withCancellation(cancellation, on: reader) {
                try scalarInt(sql, plan.binds, on: reader) == 0
            }
        }
        guard !cancellation.cancelled else { return nil }
        if usedSpellingFallback { found = try readPage(spellingFallback: true) }
        guard !cancellation.cancelled else { return nil }
        let more = found.count > limit
        if more { found.removeLast(found.count - limit) }
        return DatabaseSearchResult(offset: 0, rows: found, hasMore: more,
                                    milliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1000,
                                    usedSpellingFallback: usedSpellingFallback, lookahead: more && !usedSpellingFallback ? (shortlist?.dropFirst(limit) ?? []) : [])
    }

    public func count(parsed: ParsedSearchQuery, spellingFallback: Bool = false,
                      cancellation: SearchCancellation = SearchCancellation()) throws -> Int? {
        try withReadConnection(cancellation, query: parsed) { reader in
            let result = try readCount(parsed: parsed, spellingFallback: spellingFallback, cancellation: cancellation, on: reader)
            return cancellation.cancelled ? nil : result
        }
    }

    private func readCount(parsed: ParsedSearchQuery, spellingFallback: Bool,
                           cancellation: SearchCancellation, on reader: OpaquePointer) throws -> Int {
        let route = try searchRoute(parsed, cancellation: cancellation, on: reader)
        let plan = queryPlan(parsed: parsed, spellingFallback: spellingFallback, directory: route.directory)
        return try withCancellation(cancellation, on: reader) {
            try scalarInt(plan.prefix + "SELECT COUNT(*) " + plan.countFrom + plan.whereSQL, plan.binds, on: reader)
        }
    }

    public func typeCounts(parsed: ParsedSearchQuery, cancellation: SearchCancellation = SearchCancellation()) throws -> FileTypeCounts? {
        try withReadConnection(cancellation, query: parsed) { reader in
            let route = try searchRoute(parsed, cancellation: cancellation, on: reader)
            let plan = queryPlan(parsed: parsed, spellingFallback: false, includeTypeScope: false, directory: route.directory)
            let result = try readTypeCounts(plan: plan, frequent: route.isFrequent, cancellation: cancellation, on: reader)
            return cancellation.cancelled ? nil : result
        }
    }

    public func directoryCandidates(matching fragment: String, within directory: String? = nil,
                                    excluding excluded: [String] = [], limit: Int = 5,
                                    cancellation: SearchCancellation = SearchCancellation()) throws -> [String] {
        // Autocomplete must not queue a foreground search behind its scan.
        // Give this infrequent, cancellable operation its own short-lived WAL reader.
        guard !cancellation.cancelled, limit > 0 else { return [] }
        try prepareSearchIndex()
        let reader = try Self.openReadConnection(url: url)
        defer { sqlite3_close(reader) }
        let needle = FileEntry.normalize(fragment)
        var binds: [Bind] = [.text(needle), .text(needle)]
        var conditions = ["kind_id=(SELECT id FROM kinds WHERE kind='文件夹')", "(?='' OR instr(name_norm,?)>0)"]
        if let directory {
            let prefix = ParsedSearchQuery.directoryPrefix(directory)
            conditions.append("path>=? AND path<?")
            binds += [.text(prefix), .text(String(prefix.dropLast()) + "0")]
        }
        for name in excluded {
            conditions.append("NOT filesight_folder(path,?,0)")
            binds.append(.text(name))
        }
        binds += [.text(needle), .int(Int64(limit))]
        var found: [String] = []
        try withCancellation(cancellation, on: reader) {
            try rows("SELECT path FROM files WHERE " + conditions.joined(separator: " AND ") +
                     " ORDER BY name_norm=? DESC,length(path),path LIMIT ?", binds, on: reader) { statement in
                found.append(columnText(statement, 0))
            }
        }
        return cancellation.cancelled ? [] : found
    }

    private func readTypeCounts(plan: QueryPlan, frequent: Bool, cancellation: SearchCancellation,
                                on reader: OpaquePointer) throws -> FileTypeCounts {
        var counts = FileTypeCounts()
        try withCancellation(cancellation, on: reader) {
            // A wide subtree is cheaper to count in table order than by
            // visiting the full kind index and probing the owner per hit.
            let group = wideScope == nil && !plan.broadSize ? "GROUP BY f.kind_id" : "GROUP BY +f.kind_id"
            let source: String
            if frequent, plan.canRankNames, wideScope != nil || plan.broadSize {
                source = "FROM items f NOT INDEXED " + plan.whereSQL + "AND +f.name_id IN (SELECT id FROM candidates) "
            } else {
                source = plan.countFrom + plan.whereSQL
            }
            let grouped = "SELECT f.kind_id, COUNT(*) AS hits " + source + group
            try rows(plan.prefix + "SELECT k.kind,g.hits FROM (" + grouped + ") g JOIN kinds k ON k.id=g.kind_id",
                     plan.binds, on: reader) { statement in
                counts.add(Int(sqlite3_column_int64(statement, 1)), kind: columnText(statement, 0))
            }
        }
        return counts
    }

    // Broad searches would otherwise rebuild the same parent path for every
    // candidate, once for the first page and again for each category count.
    private func directorySelection(_ query: ParsedSearchQuery, on reader: OpaquePointer,
                                    cancellation: SearchCancellation, cachedOnly: Bool = false) throws -> SearchDirectoryFilter.Selection? {
        guard query.remainingFolder != nil || !query.excludedFolders.isEmpty else { return nil }
        // Narrow indexed candidates before evaluating @scope. Building a
        // directory-wide ID set for each interpretation dominates small hits.
        if query.folder != nil && (query.date != nil || query.hasTypeTokens) { return nil }
        let version = try scalarInt("PRAGMA data_version", on: reader)
        if selectionVersion != version {
            selections.removeAll(keepingCapacity: true)
            selectionVersion = version
        }
        if let i = selections.firstIndex(where: { $0.folder == query.folder && $0.excluded == query.excludedFolders }) {
            let hit = selections.remove(at: i)
            selections.append(hit)
            return hit.selection
        }
        guard !cachedOnly, fileCount > 8192 else { return nil }
        let token = FileEntry.normalize(query.text.trimmingCharacters(in: .whitespacesAndNewlines))
        if !token.isEmpty {
            guard token.count <= 2, !token.contains(where: { $0.isWhitespace }),
                  try scalarInt("SELECT 1 FROM short_fts WHERE short_fts MATCH ? LIMIT 1 OFFSET 8192",
                                [.text(ShortSearchKeys.match(token))], on: reader) != 0 else { return nil }
        }
        // Flattened catalogues have few shared parents. Keep their literal-path
        // checks, and bound the temporary working set on unusually large trees.
        guard try scalarInt("SELECT 1 FROM items WHERE path_override<>'' LIMIT 1 OFFSET 2048", on: reader) == 0,
              try scalarInt("SELECT 1 FROM dirs LIMIT 1 OFFSET 100000", on: reader) == 0 else { return nil }
        func utf8(_ row: OpaquePointer, _ column: Int32) -> UnsafeBufferPointer<UInt8> {
            let start = sqlite3_column_text(row, column)
            return UnsafeBufferPointer(start: start, count: Int(sqlite3_column_bytes(row, column)))
        }
        var filter = SearchDirectoryFilter(query)
        try rows("SELECT id,path FROM dirs ORDER BY path", on: reader) { row in
            filter.addDirectory(id: sqlite3_column_int64(row, 0), path: utf8(row, 1))
        }
        guard !cancellation.cancelled else { return nil }
        // On dense trees visit item pages in row order, not random
        // modification order. Keep the kind index for sparse trees.
        let dense = try scalarInt("SELECT 1 FROM dirs LIMIT 1 OFFSET 4096", on: reader) == 1 &&
            fileCount <= 500000
        let scan = dense ? "NOT INDEXED CROSS JOIN" : "JOIN"
        try rows("""
            SELECT i.id,i.dir_id,n.name FROM items i \(scan) names n ON n.id=i.name_id
            WHERE i.kind_id=(SELECT id FROM kinds WHERE kind='文件夹') AND i.path_override=''
            """, on: reader) { row in
            filter.addFolder(id: sqlite3_column_int64(row, 0), owner: sqlite3_column_int64(row, 1),
                             name: utf8(row, 2))
        }
        try rows("""
            SELECT i.id,i.dir_id,i.path_override,k.kind FROM items i JOIN kinds k ON k.id=i.kind_id
            WHERE i.path_override<>''
            """, on: reader) { row in
            filter.addOverride(id: sqlite3_column_int64(row, 0), owner: sqlite3_column_int64(row, 1),
                               path: columnText(row, 2), isFolder: columnText(row, 3) == "文件夹")
        }
        guard !cancellation.cancelled else { return nil }
        let selection = filter.selection()
        // Retain only a few small ID sets. A large set replaces all others,
        // as in the single-entry cache. Never retain paths or name tables.
        if selections.count == 6 { selections.removeFirst() }
        while !selections.isEmpty && selections.reduce(selection.storageCost, { $0 + $1.selection.storageCost }) > 65536 {
            selections.removeFirst()
        }
        selections.append(FolderSelection(folder: query.folder, excluded: query.excludedFolders, selection: selection))
        return selection
    }

    // A selective byte range is cheap to collect in table order, without
    // another on-disk index. Reuse it for counts, pages and subsequent terms.
    // For common ranges or rare names keep the ordinary predicates instead.
    private func sizeSelection(_ query: ParsedSearchQuery, on reader: OpaquePointer,
                               cancellation: SearchCancellation) throws -> String? {
        let low = query.filters.minimumBytes, high = query.filters.maximumBytes
        let version = try scalarInt("PRAGMA data_version", on: reader)
        let needle = FileEntry.normalize(query.text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard fileCount > 8192, needle.count <= 2, !needle.contains(where: { $0.isWhitespace }) else { return nil }
        if !needle.isEmpty, try scalarInt("SELECT 1 FROM short_fts WHERE short_fts MATCH ? LIMIT 1 OFFSET 4096",
                                        [.text(ShortSearchKeys.match(needle))], on: reader) == 0 { return nil }
        if let saved = sizeCache, saved.version == version, saved.min == low, saved.max == high { return saved.ids }
        // Only ship a compact ID list when it prunes most of the catalogue.
        // For a dense range, stay on items and page by sort key instead.
        // SQLite builds the list once, without allocating a Swift String per hit.
        let budget = min(16384, fileCount / 12)
        var selected: String?
        var count = 0
        try rows("""
            SELECT CASE WHEN count(*)<=? THEN json_group_array(id) END, count(*) FROM
              (SELECT id FROM items NOT INDEXED WHERE size_bytes BETWEEN ? AND ? LIMIT ?)
            """, [.int(Int64(budget)), .int(low ?? .min), .int(high ?? .max), .int(Int64(budget + 1))],
                 on: reader) { stmt in
            count = Int(sqlite3_column_int64(stmt, 1))
            if sqlite3_column_type(stmt, 0) != SQLITE_NULL { selected = columnText(stmt, 0) }
        }
        guard !cancellation.cancelled else { return nil }
        sizeCache = (version, low, high, count, selected)
        return selected
    }

    private func withReadConnection<T>(_ cancellation: SearchCancellation, query: ParsedSearchQuery,
                                       cachedOnly: Bool = false, _ body: (OpaquePointer) throws -> T?) throws -> T? {
        readLock.lock(); defer { readLock.unlock() }
        if readHandle == nil {
            try prepareSearchIndex()
            readHandle = try Self.openReadConnection(url: url)
        }
        guard let readHandle else { throw IndexDatabaseError.sqlite(code: SQLITE_MISUSE, message: "读取连接未就绪") }
        guard !cancellation.cancelled else { return nil }
        // Keep probes, window refills, materialization and counts on one snapshot.
        try execute("BEGIN", on: readHandle)
        defer {
            coveringScope = nil
            wideScope = nil
            sizeIDs = nil
            activeSelection = nil
            try? execute("ROLLBACK", on: readHandle)
        }
        // Prove the scope against the same snapshot as the search, even when
        // adding/revoking grants. The three index probes exclude siblings too.
        if let scope = query.exactDirectories.first {
            let prefix = ParsedSearchQuery.directoryPrefix(scope)
            let owner = String(prefix.dropLast())
            let outside = try scalarInt("""
                SELECT EXISTS(SELECT 1 FROM dirs WHERE path<? OR (path>? AND path<?) OR path>=?)
                """, [.text(owner), .text(owner), .text(prefix), .text(owner+"0")], on: readHandle)
            if outside == 0 { coveringScope = scope }
        }
        // Avoid SQLite's multi-index OR plan for a large subtree. It would
        // sort the entire union of direct rows and literal paths on every page.
        if let scope = query.exactDirectories.last, !coversAllOwners(scope), fileCount > 8192 {
            let version = try scalarInt("PRAGMA data_version", on: readHandle)
            if lastScope?.version != version || lastScope?.path.utf8.elementsEqual(scope.utf8) != true {
                let bounds = scopeBounds(ParsedSearchQuery.directoryPrefix(scope))
                let large = try withCancellation(cancellation, on: readHandle) {
                    try scalarInt("""
                        SELECT coalesce(sum(direct_n),0)>8192 FROM (
                            SELECT direct_n FROM dirs WHERE (path=? OR (path>=? AND path<?)) AND direct_n>0 LIMIT 8193
                        )
                        """, Array(bounds.prefix(3)), on: readHandle)
                }
                guard !cancellation.cancelled else { return nil }
                // Cache one byte per directory, only for dense, bounded row IDs.
                // Sparse catalogues use the ordinary range plan. Never publish
                // a partially filled mask when a newer search cancels this one.
                var members: Data?
                if large == 1 {
                    let upper = try scalarInt("SELECT max(id) FROM dirs", on: readHandle)
                    if (1...262144).contains(upper), try scalarInt("SELECT min(id) FROM dirs", on: readHandle) > 0 {
                        var mask = Data(count: upper)
                        try withCancellation(cancellation, on: readHandle) {
                            try rows("SELECT id FROM dirs WHERE path=? OR (path>=? AND path<?)",
                                     Array(bounds.prefix(3)), on: readHandle) {
                                mask[Int(sqlite3_column_int64($0, 0)) - 1] = 1
                            }
                        }
                        guard !cancellation.cancelled else { return nil }
                        members = mask
                    }
                }
                lastScope = (version, scope, large == 1, members)
            }
            if lastScope?.wide == true { wideScope = scope }
        }
        if query.filters.minimumBytes != nil || query.filters.maximumBytes != nil {
            sizeIDs = try withCancellation(cancellation, on: readHandle) {
                try sizeSelection(query, on: readHandle, cancellation: cancellation)
            }
        }
        if query.exactDirectories.allSatisfy(coversAllOwners) {
            activeSelection = try withCancellation(cancellation, on: readHandle) {
                try directorySelection(query, on: readHandle, cancellation: cancellation, cachedOnly: cachedOnly)
            }
        }
        guard !cancellation.cancelled else { return nil }
        return try body(readHandle)
    }

    private struct QueryPlan: Equatable {
        let prefix: String
        let candidateBindCount: Int
        let from: String
        let countFrom: String
        let canRankNames: Bool
        let canBoundTime: Bool
        let metadataOnly: Bool
        let broadSize: Bool
        let createdFilter: Bool
        let modifiedFilter: Bool
        func scanTime(_ order: SearchOrder) -> Bool {
            guard metadataOnly else { return false }
            switch order {
            case .created: return broadSize || (modifiedFilter && !createdFilter)
            case .modified, .relevance: return broadSize || (createdFilter && !modifiedFilter)
            default: return false
            }
        }
        let whereSQL: String
        let binds: [Bind]

        // For broad time-ordered results find the boundary using items alone, then join
        // names and paths for every tie. Keep the very same filters in both
        // passes, including the look-ahead row used to decide whether to page.
        func pageSource(through end: Int, order: SearchOrder, ascending: Bool,
                        idsOnly: Bool = false, arguments: inout [Bind]) -> String {
            let source = (idsOnly ? countFrom : from) + whereSQL
            guard canBoundTime, order == .relevance || order == .modified || order == .created else { return source }
            let column = order == .created ? "created" : "modified"
            let oldestFirst = order != .relevance && ascending
            let edge = oldestFirst ? "<= (SELECT max(\(column))" : ">= (SELECT min(\(column))"
            let direction = oldestFirst ? "ASC" : "DESC"
            arguments += binds
            arguments.append(.int(Int64(end)))
            return source + "AND f." + column + " " + edge + " FROM (SELECT f." + column + " " +
                countFrom + whereSQL + "ORDER BY f." + column + " " + direction + " LIMIT ?)) "
        }
    }

    private func coversAllOwners(_ path: String) -> Bool {
        guard let coveringScope else { return false }
        return path.utf8.elementsEqual(coveringScope.utf8)
    }

    private func scopeBounds(_ prefix: String) -> [Bind] {
        let upper = String(prefix.dropLast()) + "0"
        return [.text(String(prefix.dropLast())), .text(prefix), .text(upper), .text(prefix), .text(upper)]
    }

    private func queryPlan(parsed: ParsedSearchQuery, spellingFallback: Bool, includeTypeScope: Bool = true,
                           directory: String? = nil, window: Window? = nil, older: OlderNames? = nil,
                           filtersOnly: Bool = false, page: (end: Int, order: SearchOrder, ascending: Bool)? = nil,
                           supplement: String? = nil) -> QueryPlan {
        if !spellingFallback, let literal = parsed.filenameAlternative {
            // Union narrow IDs before ordering or paginating. Both branches
            // share the reader snapshot and all explicit scope restrictions.
            let primary = singlePlan(parsed: parsed, spellingFallback: false, includeTypeScope: includeTypeScope)
            let extra = singlePlan(parsed: literal, spellingFallback: false, includeTypeScope: includeTypeScope, filenameOnly: true)
            var args = primary.binds
            var source = primary.countFrom + primary.whereSQL
            // A metadata-only match has no filename predicate. Its complement
            // makes the two sets disjoint without sorting every ID in a month.
            // Bound only the ordered branch, retaining ties; totals are unbounded.
            let disjoint = parsed.text.isEmpty && parsed.folder == nil && !primary.whereSQL.isEmpty
            if disjoint, let page, primary.canBoundTime {
                source = primary.pageSource(through: page.end, order: page.order, ascending: page.ascending,
                                            idsOnly: true, arguments: &args)
            }
            var secondary: String
            if let supplement {
                args.append(.text(supplement))
                secondary = "SELECT f.id,f.kind_id FROM json_each(?) j CROSS JOIN items f ON f.id=j.value"
            } else {
                args += extra.binds
                secondary = extra.prefix + "SELECT f.id,f.kind_id " + extra.countFrom + extra.whereSQL
                if disjoint {
                    secondary += "AND (" + primary.whereSQL.dropFirst("WHERE ".count) + ") IS NOT TRUE "
                    args += primary.binds
                }
            }
            var prefix = "WITH hits AS (SELECT * FROM (" + primary.prefix +
                "SELECT f.id,f.kind_id " + source + ") " + (disjoint ? "UNION ALL" : "UNION") +
                " SELECT * FROM (" + secondary + ")"
            // Union before counting, ordering or taking a page. Overlapping
            // interpretations of a single file must contribute exactly once.
            for match in parsed.scopedNameMatches {
                let branch = singlePlan(parsed: match, spellingFallback: false, includeTypeScope: includeTypeScope, filenameOnly: true)
                prefix += " UNION SELECT * FROM (" + branch.prefix + "SELECT f.id,f.kind_id " + branch.countFrom + branch.whereSQL + ")"
                args += branch.binds
            }
            prefix += ") "
            return QueryPlan(prefix: prefix, candidateBindCount: 0, from: "FROM hits h CROSS JOIN files f ON f.id=h.id ",
                countFrom: "FROM hits f ", canRankNames: false, canBoundTime: false, metadataOnly: false,
                broadSize: false, createdFilter: false, modifiedFilter: false, whereSQL: "", binds: args)
        }
        return singlePlan(parsed: parsed, spellingFallback: spellingFallback, includeTypeScope: includeTypeScope,
                          directory: directory, window: window, older: older, filtersOnly: filtersOnly)
    }

    private func singlePlan(parsed: ParsedSearchQuery, spellingFallback: Bool, includeTypeScope: Bool,
                            directory: String? = nil, window: Window? = nil, older: OlderNames? = nil,
                            filtersOnly: Bool = false, filenameOnly: Bool = false) -> QueryPlan {
        // Folder masks include the inferred @ scope. The filename branch
        // must independently enforce exclusions and explicit directories.
        let activeSelection = filenameOnly && parsed.folder == nil ? nil : self.activeSelection
        let normalized = FileEntry.normalize(parsed.text.trimmingCharacters(in: .whitespacesAndNewlines))
        let sizeIDs = (window == nil && !filtersOnly) ? self.sizeIDs : nil
        let tokens = filtersOnly ? [] : spellingFallback ? SpellingFallback.adjacentSwaps(for: normalized)
            : normalized.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var selects: [String] = [], binds: [Bind] = []
        // Intersect tokens while they still refer to dictionary rows. Expand
        // to files just once. A bounded route instead selects individual items.
        let matchesDirectories = activeSelection?.inverse == false
        let bounded = !spellingFallback && tokens.count == 1 && (tokens.first?.count ?? 0) <= 2 &&
            (directory != nil || window != nil || matchesDirectories || sizeIDs != nil)
        // A single FTS expression intersects postings before producing rows.
        let shortTerms = tokens.filter { $0.count <= 2 }
        let combine = !spellingFallback && shortTerms.count > 1 && shortTerms.count <= 32
        if combine {
            let expression = Self.shortExpression(shortTerms)
            selects.append("SELECT rowid AS id FROM short_fts WHERE short_fts MATCH ?")
            binds.append(.text(expression))
        }
        for token in tokens where !combine || token.count > 2 {
            if bounded {
                var ranges = [String]()
                if matchesDirectories, let filter = activeSelection {
                    ranges.append(filter.itemIDs { binds.append(.text($0)) })
                } else if let directory {
                    ranges.append("""
                        SELECT id FROM items WHERE path_override='' AND dir_id IN
                          (SELECT id FROM dirs WHERE path=? OR (path>=? AND path<?))
                        UNION ALL SELECT id FROM items WHERE path_override<>'' AND path_override>=? AND path_override<?
                        """)
                    binds += scopeBounds(ParsedSearchQuery.directoryPrefix(directory))
                } else if let sizeIDs {
                    ranges.append("SELECT value FROM json_each(?)")
                    binds.append(.text(sizeIDs))
                } else if let window {
                    if window.relevance {
                        ranges.append("SELECT id FROM items WHERE name_id IN (\(Self.exactNames))")
                        binds += Array(repeating: .text(token), count: 5)
                    }
                    if older == .prefix {
                        ranges.append("SELECT id FROM items WHERE name_id IN (SELECT id FROM names WHERE " + Self.prefixRange + ")")
                        binds += [.text(token), .text(token)]
                    }
                    ranges.append("SELECT id FROM items WHERE \(window.range)")
                }
                var select = "SELECT i.id FROM items i JOIN names n ON n.id=i.name_id WHERE i.id IN (" +
                    ranges.joined(separator: " UNION ALL ") + ") AND instr(n.search_text,?)>0 AND filesight_short_match(n.search_text,?)"
                binds += [.text(token), .text(token)]
                if older == .literal {
                    select += " UNION SELECT i.id FROM short_fts JOIN items i ON i.name_id=short_fts.rowid WHERE short_fts MATCH ?"
                    binds.append(.text(ShortSearchKeys.match(token, namesOnly: true)))
                }
                selects.append(select)
            } else if token.count <= 2 {
                selects.append("SELECT rowid AS id FROM short_fts WHERE short_fts MATCH ?")
                binds.append(.text(ShortSearchKeys.match(token)))
            } else {
                selects.append("SELECT rowid AS id FROM file_fts WHERE file_fts MATCH ?")
                binds.append(.text("\"" + token.replacingOccurrences(of: "\"", with: "\"\"") + "\""))
            }
        }
        let separator = spellingFallback ? " UNION " : " INTERSECT "
        let prefix = selects.isEmpty ? "" : "WITH candidates(id) AS (" + selects.joined(separator: separator) + ") "
        let candidateBindCount = binds.count
        let key = bounded ? "id" : "name_id"
        let join = selects.isEmpty ? "" : "JOIN candidates c ON c.id=f.\(key) "
        let needsPaths = activeSelection == nil && (parsed.remainingFolder != nil || !parsed.excludedFolders.isEmpty)
        // The literal branch emits IDs only. Keep the covering item index
        // ahead of the name lookup so overlapping kinds are rejected first.
        let narrowNames = filenameOnly && !needsPaths && !selects.isEmpty && !bounded
        let from = narrowNames
            ? "FROM candidates c CROSS JOIN items f ON f.name_id=c.id CROSS JOIN names n ON n.id=c.id "
            : "FROM files f " + join
        var clauses: [String] = []
        let kindFilter = parsed.matchingKinds(includingSelection: includeTypeScope)
        if let kinds = kindFilter.included {
            if kinds.isEmpty { clauses.append("0") }
            else if kinds.count == 1, let kind = kinds.first {
                // Equality lets SQLite stream item_kind_mod in timestamp order.
                clauses.append("f.kind_id=(SELECT id FROM kinds WHERE kind=?)")
                binds.append(.text(kind))
            } else {
                clauses.append("f.kind_id IN (SELECT id FROM kinds WHERE kind IN (" + Array(repeating: "?", count: kinds.count).joined(separator: ",") + "))")
                binds.append(contentsOf: kinds.sorted().map(Bind.text))
            }
        }
        if !kindFilter.excluded.isEmpty {
            clauses.append("f.kind_id NOT IN (SELECT id FROM kinds WHERE kind IN (" + Array(repeating: "?", count: kindFilter.excluded.count).joined(separator: ",") + "))")
            binds.append(contentsOf: kindFilter.excluded.sorted().map(Bind.text))
        }
        for date in parsed.dateFilters {
            let column = date.basis == .modified ? "f.modified" : "f.created"
            clauses.append("\(column)>=? AND \(column)<?")
            binds.append(.double(date.start.timeIntervalSince1970)); binds.append(.double(date.end.timeIntervalSince1970))
        }
        if let sizeIDs {
            if !bounded || matchesDirectories || directory != nil {
                clauses.append("f.id IN (SELECT value FROM json_each(?))")
                binds.append(.text(sizeIDs))
            }
        } else {
            if let minimum = parsed.filters.minimumBytes { clauses.append("f.size_bytes>=?"); binds.append(.int(minimum)) }
            if let maximum = parsed.filters.maximumBytes { clauses.append("f.size_bytes<=?"); binds.append(.int(maximum)) }
        }
        for path in parsed.exactDirectories {
            if bounded, let directory, directory.utf8.elementsEqual(path.utf8) { continue }
            let prefix = ParsedSearchQuery.directoryPrefix(path)
            // A strictly narrower descendant already enforces its ancestor.
            if parsed.exactDirectories.contains(where: {
                !$0.utf8.elementsEqual(path.utf8) && $0.utf8.starts(with: prefix.utf8)
            }) { continue }
            if wideScope?.utf8.elementsEqual(path.utf8) == true, let members = lastScope?.members {
                clauses.append("""
                    (CASE WHEN f.path_override='' THEN substr(?,f.dir_id,1)=X'01'
                     ELSE f.path_override>=? AND f.path_override<? END)
                    """)
                binds += [.bitmap(members), .text(prefix), .text(String(prefix.dropLast())+"0")]
                continue
            }
            if coversAllOwners(path) {
                // The root itself is not a descendant. Always check literal
                // paths independently, even in a single-directory catalogue.
                clauses.append("f.id NOT IN (SELECT id FROM items WHERE path_override<>'' AND (path_override<? OR path_override>=?))")
                binds += [.text(prefix), .text(String(prefix.dropLast())+"0")]
                continue
            }
            let probe = wideScope?.utf8.elementsEqual(path.utf8) == true ? "+" : ""
            clauses.append("""
                ((\(probe)f.dir_id IN (SELECT id FROM dirs WHERE path=? OR (path>=? AND path<?)) AND f.path_override='')
                 OR \(probe)f.id IN (SELECT id FROM items WHERE path_override<>'' AND path_override>=? AND path_override<?))
                """)
            binds += scopeBounds(prefix)
        }
        if filenameOnly {
            for token in tokens {
                clauses.append(narrowNames ? "instr(n.name_norm,?)>0" : "instr(f.name_norm,?)>0")
                binds.append(.text(token))
            }
        }
        if let selection = activeSelection {
            if !(bounded && matchesDirectories) && !selection.matchesEverything {
                let ids = selection.itemIDs { binds.append(.text($0)) }
                clauses.append("f.id \(selection.inverse ? "NOT IN" : "IN") (\(ids))")
            }
        } else if needsPaths {
            let parentPath = "substr(f.path,1,length(f.path)-length(f.name))"
            let directoryPath = "CASE WHEN f.kind='文件夹' THEN f.path WHEN f.path_override='' THEN f.scan_dir ELSE \(parentPath) END"
            if let folder = parsed.remainingFolder {
                clauses.append("filesight_folder(\(directoryPath),?,1)")
                binds.append(.text(folder))
            }
            for excluded in parsed.excludedFolders {
                clauses.append("NOT filesight_folder(\(directoryPath),?,0)")
                binds.append(.text(excluded))
            }
        }
        if spellingFallback && tokens.isEmpty { clauses.append("0") }
        let broadSize = sizeIDs == nil && kindFilter.included == nil && (parsed.filters.minimumBytes != nil || parsed.filters.maximumBytes != nil)
        let preferFormat = parsed.preferredKind != nil
        let metadataOnly = !preferFormat && !needsPaths && normalized.isEmpty && !spellingFallback && selects.isEmpty
        return QueryPlan(prefix: prefix, candidateBindCount: candidateBindCount, from: from, countFrom: needsPaths || filenameOnly ? from : "FROM items f " + join,
                         canRankNames: !preferFormat && !needsPaths && !bounded && !selects.isEmpty,
                         canBoundTime: !preferFormat && !needsPaths && !spellingFallback && normalized.isEmpty &&
                             ((parsed.literalName != nil && !clauses.isEmpty) || broadSize || (kindFilter.included?.count ?? 0) > 1 ||
                               (kindFilter.included == nil && parsed.filters.minimumBytes == nil &&
                                parsed.filters.maximumBytes == nil && parsed.dateFilters.isEmpty &&
                                (wideScope != nil || parsed.exactDirectories.allSatisfy(coversAllOwners)) &&
                                !clauses.isEmpty)),
                         metadataOnly: metadataOnly, broadSize: broadSize,
                         createdFilter: sizeIDs == nil && parsed.dateFilters.contains { $0.basis == .created },
                         modifiedFilter: sizeIDs == nil && parsed.dateFilters.contains { $0.basis == .modified },
                         whereSQL: clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ") + " ", binds: binds)
    }

    private func ordering(parsed: ParsedSearchQuery, order: SearchOrder, ascending: Bool,
                          binds: inout [Bind], ranked: Bool = false) -> String {
        let direction = ascending ? "ASC" : "DESC"
        let name = ranked ? "n.pos" : "f.name_norm COLLATE FILESIGHT_NAME"
        let tie = "\(name) ASC,f.path ASC"
        switch order {
        case .relevance:
            let needle = FileEntry.normalize(parsed.text.trimmingCharacters(in: .whitespacesAndNewlines))
            var format = ""
            if let kind = parsed.preferredKind {
                binds.append(.text(kind))
                format = "CASE WHEN f.kind=? THEN 0 "
                let close = parsed.closeKinds
                if !close.isEmpty {
                    format += "WHEN f.kind IN (" + Array(repeating: "?", count: close.count).joined(separator: ",") + ") THEN 1 "
                    binds += close.map(Bind.text)
                }
                format += "ELSE 2 END,"
            }
            if needle.isEmpty { return "ORDER BY " + format + "f.modified DESC," + tie }
            let rank = ranked ? "n.priority" : relevanceRank(needle, binds: &binds)
            return "ORDER BY \(format)\(rank),f.modified DESC," + tie
        case .modified: return "ORDER BY f.modified \(direction)," + tie
        case .created: return "ORDER BY f.created \(direction)," + tie
        case .kind: return "ORDER BY f.kind \(direction),f.modified DESC," + tie
        case .name: return "ORDER BY \(name) \(direction),f.path ASC"
        case .size: return "ORDER BY f.size_bytes IS NULL,f.size_bytes \(direction),f.modified DESC," + tie
        }
    }

    private func directoryID(_ path: String) throws -> Int64 {
        try run("INSERT INTO dirs(path) VALUES(?) ON CONFLICT(path) DO NOTHING", [.text(path)])
        return try lookupID("SELECT id FROM dirs WHERE path=?", [.text(path)])
    }

    private func lookupID(_ sql: String, _ args: [Bind]) throws -> Int64 {
        guard let id = try existingID(sql, args) else { throw failure() }
        return id
    }

    private func existingID(_ sql: String, _ args: [Bind]) throws -> Int64? {
        let statement = try writeStatement(sql)
        defer { sqlite3_reset(statement) }
        try bind(args, to: statement)
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return sqlite3_column_int64(statement, 0)
        case SQLITE_DONE: return nil
        default: throw failure()
        }
    }

    private func indexNewNames(from firstID: Int64) throws {
        try run("INSERT INTO file_fts(rowid,search_text) SELECT id,search_text FROM names WHERE id>=? ORDER BY id",
                [.int(firstID)])
        try run("""
            INSERT INTO short_fts(rowid,keys)
            SELECT id,filesight_keys(name_norm,phonetic) FROM names WHERE id>=? ORDER BY id
            """, [.int(firstID)])
    }

    private func nameID(_ entry: FileEntry, onInsert: (Int64) throws -> Void) throws -> Int64 {
        // SQLite compares raw UTF-8. Do not collapse canonically equivalent names.
        let variant = entry.name.utf8.elementsEqual(entry.searchableName.utf8) ? "" : entry.name
        if let id = try existingID("SELECT id FROM names WHERE name_norm=? AND variant=?",
                                   [.text(entry.searchableName), .text(variant)]) {
            return id
        }
        let stem = FileEntry.normalize((entry.name as NSString).deletingPathExtension)
        try run(CompactIndex.insertName, [.text(entry.name), .text(entry.searchableName), .text(stem), .text(entry.searchablePhonetic)])
        guard sqlite3_changes(handle) == 1 else { throw failure() }
        let newID = sqlite3_last_insert_rowid(handle)
        try onInsert(newID)
        return newID
    }

    private func kindID(_ kind: String) throws -> Int64 {
        try run("INSERT INTO kinds(kind) VALUES(?) ON CONFLICT(kind) DO NOTHING", [.text(kind)])
        return try lookupID("SELECT id FROM kinds WHERE kind=?", [.text(kind)])
    }

    // Only shared within a single BEGIN IMMEDIATE transaction. Newly inserted
    // names form a suffix until an update or deletion can release their IDs.
    private final class InsertBatch {
        var firstID: Int64?
        var kinds = [Data: Int64]()
        var names = [Data: Int64]()
    }

    private func flushNames(_ batch: InsertBatch) throws {
        if let firstID = batch.firstID { try indexNewNames(from: firstID) }
        batch.firstID = nil
        batch.kinds.removeAll(keepingCapacity: true)
        batch.names.removeAll(keepingCapacity: true)
    }

    private func insertEntries<S: Sequence>(_ entries: S, directoryID: Int64,
                                             scanDirectory: String, batch: InsertBatch? = nil) throws -> Int where S.Element == FileEntry {
        let state = batch ?? InsertBatch()
        let prefix = scanDirectory + "/"
        var directCount: Int64 = 0
        var added = 0
        for entry in entries {
            let nameKey = Data(entry.name.utf8)
            let name: Int64
            if let cached = state.names[nameKey] {
                name = cached
            } else {
                name = try nameID(entry) { if state.firstID == nil { state.firstID = $0 } }
                if state.names.count < 512 { state.names[nameKey] = name }
            }
            let key = Data(entry.kind.utf8)
            let kind: Int64
            if let existing = state.kinds[key] { kind = existing }
            else {
                kind = try kindID(entry.kind)
                state.kinds[key] = kind
            }
            let direct = entry.path.utf8.elementsEqual((prefix + entry.name).utf8)
            if direct { directCount += 1 }
            try run("INSERT INTO items(dir_id,name_id,kind_id,modified,created,size_bytes,path_override) VALUES(?,?,?,?,?,?,?)",
                    [.int(directoryID), .int(name), .int(kind),
                     .double(entry.modified.timeIntervalSince1970), .double(entry.created.timeIntervalSince1970),
                     entry.sizeBytes.map(Bind.int) ?? .null, .text(direct ? "" : entry.path)])
            added += 1
        }
        if batch == nil { try flushNames(state) }
        if directCount > 0 {
            try run("UPDATE dirs SET direct_n=direct_n+? WHERE id=?", [.int(directCount), .int(directoryID)])
        }
        return added
    }

    private func replaceScanErrorsLocked(path: String, errors: [String], interrupted: Bool = false, recursive: Bool = true) throws {
        try run("DELETE FROM scan_errors WHERE scan_dir=?", [.text(path)])
        for (ordinal, message) in errors.prefix(200).enumerated() {
            // The first transport error doubles as the retry marker. Deleting
            // stale warnings on success or revocation also removes the marker.
            let marker = recursive ? Self.interruptedTree : Self.interruptedListing
            let position = interrupted && ordinal == 0 ? marker : Int64(ordinal)
            try run("INSERT INTO scan_errors(scan_dir,ordinal,message) VALUES(?,?,?)",
                    [.text(path), .int(position), .text(message)])
        }
    }

    private func deleteSubtree(_ path: String) throws -> Int {
        // "/" and "0" are consecutive in binary ordering, so only exact
        // descendants fall in this range, even on case-sensitive volumes.
        let bounds: [Bind] = [.text(path), .text(path + "/"), .text(path + "0")]
        try run("DELETE FROM items WHERE dir_id IN (SELECT id FROM dirs WHERE path=? OR (path>=? AND path<?))", bounds)
        let removed = Int(sqlite3_changes(handle))
        try run("DELETE FROM dirs WHERE path=? OR (path>=? AND path<?)", bounds)
        try run("DELETE FROM scan_errors WHERE scan_dir=? OR (scan_dir>=? AND scan_dir<?)", bounds)
        return removed
    }

    private func ensureSchema() throws {
        let version = try scalarInt("PRAGMA user_version")
        guard version != Self.schemaVersion else { return }
        guard version <= Self.schemaVersion else {
            throw IndexDatabaseError.sqlite(code: SQLITE_ERROR, message: "索引版本较新，请使用新版打开")
        }
        if version == 7 {
            try atomicWrite {
                guard try scalarInt("PRAGMA user_version") == 7 else { return }
                try execute(CompactIndex.upgradeFromV7)
                try execute("PRAGMA user_version=\(Self.schemaVersion)")
            }
            return
        }
        // The main thread opens the DB. Keep bulk work on the index queue.
        if (3...6).contains(version) {
            pendingUpgrade = true
            return
        }
        try atomicWrite {
            try execute("""
                DROP TABLE IF EXISTS short_fts; DROP TABLE IF EXISTS short_tokens; DROP TABLE IF EXISTS file_fts;
                DROP TABLE IF EXISTS files; DROP TABLE IF EXISTS directories; DROP TABLE IF EXISTS scan_errors;
                DROP TABLE IF EXISTS roots; DROP TABLE IF EXISTS pending_roots; DROP TABLE IF EXISTS meta;
                CREATE TABLE meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
                CREATE TABLE roots(path TEXT PRIMARY KEY,device INTEGER NOT NULL,inode TEXT NOT NULL);
                CREATE TABLE pending_roots(path TEXT PRIMARY KEY);
                CREATE TABLE scan_errors(scan_dir TEXT NOT NULL,ordinal INTEGER NOT NULL,message TEXT NOT NULL,
                    PRIMARY KEY(scan_dir,ordinal));
                """)
            try execute(CompactIndex.tables)
            try execute(CompactIndex.triggers)
            try setMeta("complete", "0")
            try setMeta("checkpoint", "0")
            try execute("PRAGMA user_version=\(Self.schemaVersion)")
        }
    }

    func prepareSearchIndex() throws {
        lock.lock(); defer { lock.unlock() }
        try upgradeLocked()
    }

    private func upgradeLocked() throws {
        guard pendingUpgrade else { return }
        try atomicWrite {
            let version = try scalarInt("PRAGMA user_version")
            guard version != Self.schemaVersion else { return }
            if version == 3 { try execute("ALTER TABLE files ADD COLUMN size_bytes INTEGER") }
            if version <= 4 { try setMeta("sizeBackfill", "1") }
            try execute("""
                CREATE TABLE IF NOT EXISTS pending_roots(path TEXT PRIMARY KEY);
                DROP TRIGGER IF EXISTS files_ai; DROP TRIGGER IF EXISTS files_ad; DROP TRIGGER IF EXISTS files_au;
                DROP TABLE IF EXISTS short_fts; DROP TABLE IF EXISTS short_tokens; DROP TABLE IF EXISTS file_fts;
                ALTER TABLE files RENAME TO legacy_files;
                """)
            try execute(CompactIndex.tables)
            try execute(CompactIndex.migrate)
            guard try scalarInt(CompactIndex.mismatch) == 0 else {
                throw IndexDatabaseError.sqlite(code: SQLITE_ERROR, message: "索引转换校验失败，已保留原索引")
            }
            try execute("DROP TABLE legacy_files; DROP TABLE directories;")
            try execute(CompactIndex.optimize)
            try execute(CompactIndex.triggers)
            try execute("PRAGMA user_version=\(Self.schemaVersion)")
        }
        pendingUpgrade = false
        // Reclaim the retired B-trees outside the transaction. A reader or a
        // full disk may defer compaction without invalidating the new snapshot.
        try? execute("PRAGMA wal_checkpoint(TRUNCATE)")
        if let free = try? scalarInt("PRAGMA freelist_count"), free > 0 {
            try? execute("VACUUM")
            try? execute("PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    private func clearDataLocked(deferTimeIndexes: Bool = false) throws {
        try execute(CompactIndex.clear)
        try setMeta("pendingFTSMerge", Maintenance.idle.rawValue)
        // Only defer after clearing all data. ORDER BY still works during
        // a partial build, and an interruption leaves complete=0.
        try execute(deferTimeIndexes ? CompactIndex.dropTimeIndexes : CompactIndex.timeIndexes)
        try execute(CompactIndex.triggers)
        try setMeta("complete", "0"); try setMeta("checkpoint", "0")
    }


    private func meta(_ key: String) throws -> String? {
        var result: String?
        try rows("SELECT value FROM meta WHERE key=?", [.text(key)]) { result = columnText($0, 0) }
        return result
    }
    private func setMeta(_ key: String, _ value: String) throws {
        try run("INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", [.text(key), .text(value)])
    }

    private func transaction(_ body: () throws -> Void) throws {
        try upgradeLocked()
        try atomicWrite(body)
    }

    private func atomicWrite(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        // A scan worker can write many batches before its queue drains.
        do { try autoreleasepool(invoking: body); try execute("COMMIT") }
        catch { try? execute("ROLLBACK"); throw error }
    }

    private func withCancellation<T>(_ cancellation: SearchCancellation, on database: OpaquePointer,
                                     _ body: () throws -> T) throws -> T {
        sqlite3_progress_handler(database, 1000, { context in
            guard let context else { return 0 }
            return Unmanaged<SearchCancellation>.fromOpaque(context).takeUnretainedValue().cancelled ? 1 : 0
        }, Unmanaged.passUnretained(cancellation).toOpaque())
        defer { sqlite3_progress_handler(database, 0, nil, nil) }
        return try body()
    }

    private func scalarInt(_ sql: String, _ binds: [Bind] = [], on database: OpaquePointer? = nil) throws -> Int {
        var result = 0
        try rows(sql, binds, on: database) { result = Int(sqlite3_column_int64($0, 0)) }
        return result
    }

    private func rows(_ sql: String, _ binds: [Bind] = [], on supplied: OpaquePointer? = nil,
                      row: (OpaquePointer) throws -> Void) throws {
        guard let database = supplied ?? handle else {
            throw IndexDatabaseError.sqlite(code: SQLITE_MISUSE, message: "数据库连接未就绪")
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure(on: database) }
        defer { sqlite3_finalize(statement) }
        try bind(binds, to: statement)
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_ROW { try row(statement) }
            else if code == SQLITE_DONE { return }
            else if code == SQLITE_INTERRUPT { return }
            else { throw failure(on: database) }
        }
    }

    private func writerRows(_ sql: String, _ binds: [Bind], row: (OpaquePointer) throws -> Void) throws {
        let stmt = try writeStatement(sql)
        defer { sqlite3_reset(stmt) }
        try bind(binds, to: stmt)
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: try row(stmt)
            case SQLITE_DONE: return
            default: throw failure()
            }
        }
    }

    private func writeStatement(_ sql: String) throws -> OpaquePointer {
        let statement: OpaquePointer
        if let cached = cachedStatements[sql] {
            statement = cached
            sqlite3_reset(statement); sqlite3_clear_bindings(statement)
        } else {
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else { throw failure() }
            cachedStatements[sql] = prepared; statement = prepared
        }
        return statement
    }

    private func run(_ sql: String, _ binds: [Bind] = []) throws {
        let statement = try writeStatement(sql)
        try bind(binds, to: statement)
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE else { throw failure() }
    }

    private func bind(_ values: [Bind], to statement: OpaquePointer) throws {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1), code: Int32
            switch value {
            case .text(let text): code = sqlite3_bind_text(statement, index, text, -1, sqliteTransient)
            case .double(let value): code = sqlite3_bind_double(statement, index, value)
            case .int(let value): code = sqlite3_bind_int64(statement, index, value)
            case .bitmap(let data):
                code = data.withUnsafeBytes {
                    sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), sqliteTransient)
                }
            case .null: code = sqlite3_bind_null(statement, index)
            }
            if code != SQLITE_OK { throw failure(on: sqlite3_db_handle(statement)) }
        }
    }

    private func execute(_ sql: String, on supplied: OpaquePointer? = nil) throws {
        guard let database = supplied ?? handle else { throw failure() }
        var message: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(database, sql, nil, nil, &message)
        guard code == SQLITE_OK else {
            let text = message.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(database))
            sqlite3_free(message); throw IndexDatabaseError.sqlite(code: sqlite3_extended_errcode(database), message: text)
        }
    }

    private func failure(on supplied: OpaquePointer? = nil) -> IndexDatabaseError {
        let database = supplied ?? handle
        return .sqlite(code: database.map(sqlite3_extended_errcode) ?? SQLITE_MISUSE,
                       message: database.map { String(cString: sqlite3_errmsg($0)) } ?? "数据库连接未就绪")
    }
    private func columnText(_ statement: OpaquePointer, _ index: Int32) -> String {
        sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
    }
    private func nullableInteger(_ statement: OpaquePointer, _ index: Int32) -> Int64? {
        sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, index)
    }
    private func escapedLike(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
    private static func protectFiles(at url: URL) {
        for path in [url.path, url.path + "-wal", url.path + "-shm"] where FileManager.default.fileExists(atPath: path) {
            _ = chmod(path, S_IRUSR | S_IWUSR)
        }
    }

    // SQLite owns this memo for one call site with a constant folder argument.
    // Siblings can share the match without retaining directory paths across searches.
    private final class FolderMatches {
        let folder: String
        let partial: Bool
        var results: [String: Bool] = [:]

        init(folder: String, partial: Bool) {
            self.folder = folder
            self.partial = partial
        }

        func contains(_ path: String) -> Bool {
            if let result = results[path] { return result }
            let result = ParsedSearchQuery.pathContainsFolder(path, folder, partial: partial)
            if results.count >= 256 { results.removeAll(keepingCapacity: true) }
            results[path] = result
            return result
        }
    }

    private static func registerNameOrder(_ database: OpaquePointer) throws {
        let collation = sqlite3_create_collation_v2(database, "FILESIGHT_NAME", SQLITE_UTF8, nil, { _, leftCount, leftBytes, rightCount, rightBytes in
            guard let leftBytes, let rightBytes else { return leftBytes == nil ? (rightBytes == nil ? 0 : -1) : 1 }
            let left = UnsafeRawBufferPointer(start: leftBytes, count: Int(leftCount)).bindMemory(to: UInt8.self)
            let right = UnsafeRawBufferPointer(start: rightBytes, count: Int(rightCount)).bindMemory(to: UInt8.self)
            return FileNameOrder.compare(left, right)
        }, nil)
        guard collation == SQLITE_OK else { throw IndexDatabaseError.sqlite(code: collation, message: "无法注册文件名排序规则") }
    }

    private static func openReadConnection(url: URL) throws -> OpaquePointer {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &database, flags, nil) == SQLITE_OK, let database else {
            let code = database.map(sqlite3_extended_errcode) ?? SQLITE_CANTOPEN
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开索引读取连接"
            if let database { sqlite3_close(database) }
            throw IndexDatabaseError.sqlite(code: code, message: message)
        }
        do {
            try Self.registerNameOrder(database)
            try NameRelevance.register(database)
            try ShortSearchKeys.registerReader(database)
            let folderMatch = sqlite3_create_function_v2(database, "filesight_folder", 3, SQLITE_UTF8 | SQLITE_DETERMINISTIC,
                nil, { context, _, values in
                    guard let values, let path = sqlite3_value_text(values[0]), let folder = sqlite3_value_text(values[1]) else {
                        sqlite3_result_int(context, 0)
                        return
                    }
                    let directory = String(cString: path)
                    if let cached = sqlite3_get_auxdata(context, 1) {
                        let memo = Unmanaged<FolderMatches>.fromOpaque(cached).takeUnretainedValue()
                        sqlite3_result_int(context, memo.contains(directory) ? 1 : 0)
                        return
                    }
                    let memo = FolderMatches(folder: String(cString: folder), partial: sqlite3_value_int(values[2]) != 0)
                    sqlite3_result_int(context, memo.contains(directory) ? 1 : 0)
                    sqlite3_set_auxdata(context, 1, Unmanaged.passRetained(memo).toOpaque()) { pointer in
                        if let pointer { Unmanaged<FolderMatches>.fromOpaque(pointer).release() }
                    }
                }, nil, nil, nil)
            guard folderMatch == SQLITE_OK else {
                throw IndexDatabaseError.sqlite(code: folderMatch, message: "无法注册目录筛选")
            }
            guard sqlite3_busy_timeout(database, 2000) == SQLITE_OK else {
                throw IndexDatabaseError.sqlite(code: sqlite3_extended_errcode(database), message: "无法设置读取等待时间")
            }
            return database
        } catch {
            sqlite3_close(database)
            throw error
        }
    }
}
