import Foundation
import CSQLite
import Darwin

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct DatabaseSearchResult {
    public let rows: [FileEntry]
    public let hasMore: Bool
    public let milliseconds: Double
    public let usedSpellingFallback: Bool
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
    private enum Bind: Equatable { case text(String), double(Double), int(Int64), null }
    private static let schemaVersion = 5
    private let lock = NSLock()
    private let readLock = NSLock()
    private let countLock = NSLock()
    private var handle: OpaquePointer?
    private var readHandle: OpaquePointer?
    // Only accessed under readLock. Keep one set of facets for tab/sort/page changes.
    private var lastCounts: (version: Int, plan: QueryPlan, counts: FileTypeCounts)?
    private var cachedStatements: [String: OpaquePointer] = [:]
    private var storedCount = 0
    public let url: URL

    public init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let openStatus = sqlite3_open_v2(url.path, &database, flags, nil)
        guard openStatus == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "无法创建数据库"
            let code = database.map(sqlite3_extended_errcode) ?? openStatus
            if let database { sqlite3_close(database) }
            throw IndexDatabaseError.sqlite(code: code, message: message)
        }
        handle = database
        do {
            let collation = sqlite3_create_collation_v2(database, "FILESIGHT_NAME", SQLITE_UTF8, nil, { _, leftCount, leftBytes, rightCount, rightBytes in
                guard let leftBytes, let rightBytes else { return leftBytes == nil ? (rightBytes == nil ? 0 : -1) : 1 }
                let left = UnsafeRawBufferPointer(start: leftBytes, count: Int(leftCount)).bindMemory(to: UInt8.self)
                let right = UnsafeRawBufferPointer(start: rightBytes, count: Int(rightCount)).bindMemory(to: UInt8.self)
                switch String(decoding: left, as: UTF8.self).compare(String(decoding: right, as: UTF8.self), options: .numeric) {
                case .orderedAscending: return -1
                case .orderedDescending: return 1
                case .orderedSame: return 0
                }
            }, nil)
            guard collation == SQLITE_OK else { throw IndexDatabaseError.sqlite(code: collation, message: "无法注册文件名排序规则") }
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA synchronous=NORMAL")
            try execute("PRAGMA foreign_keys=ON")
            try execute("PRAGMA temp_store=MEMORY")
            try execute("PRAGMA busy_timeout=2000")
            try ensureSchema()
            storedCount = try scalarInt("SELECT COUNT(*) FROM files")
            readHandle = try Self.openReadConnection(url: url)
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
                if reset { try clearDataLocked() }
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
        return (try? meta("sizeBackfill")) == "1"
    }

    public func finishUpdate(checkpoint: UInt64, complete: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        try transaction {
            try setMeta("checkpoint", String(checkpoint))
            if complete {
                try execute("DELETE FROM pending_roots")
                try setMeta("complete", "1")
                try setMeta("sizeBackfill", "0")
            }
        }
        Self.protectFiles(at: url)
    }

    /// A failed database write means the persisted snapshot and the event
    /// checkpoint no longer describe the same filesystem state. Keep the old
    /// checkpoint and force a clean rebuild on the next launch.
    public func invalidateCache() throws {
        lock.lock(); defer { lock.unlock() }
        try transaction { try setMeta("complete", "0") }
    }

    public func clearAll() throws {
        lock.lock(); defer { lock.unlock() }
        try transaction { try clearDataLocked() }
        countLock.withLock { storedCount = 0 }
    }

    /// Diffs one directory listing. Unchanged rows keep their FTS and short-token
    /// records, so a filesystem event cannot stall readers by rebuilding a
    /// whole large directory.
    package func replaceDirectory(path: String, entries: [FileEntry], children: [String: DirectoryIdentity],
                                  errors: [String] = []) throws -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        var delta = 0
        var changed = Set<String>()
        try transaction {
            changed = try replaceLocked(path: path, entries: entries, children: children, errors: errors, delta: &delta)
        }
        countLock.withLock { storedCount += delta }
        Self.protectFiles(at: url)
        return changed
    }

    // Only recursive builds can ignore the per-directory change set. Never
    // keep a transaction open while a worker is reading the filesystem.
    func replaceBuildBatch(_ listings: [DirectoryListing]) throws {
        lock.lock(); defer { lock.unlock() }
        var delta = 0
        try transaction {
            for item in listings {
                if item.failed {
                    try replaceScanErrorsLocked(path: item.job.path, errors: item.errors)
                } else {
                    _ = try replaceLocked(path: item.job.path, entries: item.entries, children: item.identities,
                                          errors: item.errors, delta: &delta)
                }
            }
        }
        countLock.withLock { storedCount += delta }
        Self.protectFiles(at: url)
    }

    // Pending roots are scanned again after interruption. Only an empty
    // listing may use append-only pages. Existing rows need the full diff.
    func beginFreshDirectory(_ item: DirectoryListing, firstPage: [FileEntry]) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        let path = item.job.path
        guard try scalarInt("SELECT EXISTS(SELECT 1 FROM files WHERE scan_dir=?)", [.text(path)]) == 0 else { return false }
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
            for entry in entries { try insert(entry, scanDirectory: path) }
        }
        countLock.withLock { storedCount += entries.count }
    }

    private func replaceLocked(path: String, entries: [FileEntry], children: [String: DirectoryIdentity],
                               errors: [String], delta: inout Int) throws -> Set<String> {
        var previous: [String: String] = [:]
        try rows("SELECT path,device,inode FROM directories WHERE parent=?", [.text(path)]) { statement in
            previous[columnText(statement, 0)] = "\(sqlite3_column_int64(statement, 1)):\(columnText(statement, 2))"
        }
        let removedOrReplaced = previous.compactMap { child, inode in
            children[child].map { "\($0.device):\($0.inode)" } == inode ? nil : child
        }
        let changed = Set(children.compactMap { child, identity in
            previous[child] == "\(identity.device):\(identity.inode)" ? nil : child
        })
        var removed = 0, added = 0
        for child in removedOrReplaced { removed += try deleteSubtree(child) }
        for (child, identity) in children where changed.contains(child) {
            try run("INSERT OR REPLACE INTO directories(path,parent,device,inode) VALUES(?,?,?,?)",
                    [.text(child), .text(path), .int(Int64(identity.device)), .text(String(identity.inode))])
        }
        var existing: [String: StoredFile] = [:]
        try rows("SELECT id,path,name_norm,phonetic,search_text,kind,modified,created,size_bytes FROM files WHERE scan_dir=?", [.text(path)]) { statement in
            let item = StoredFile(id: sqlite3_column_int64(statement, 0), path: columnText(statement, 1),
                                  name: columnText(statement, 2), phonetic: columnText(statement, 3),
                                  searchText: columnText(statement, 4), kind: columnText(statement, 5),
                                  modified: sqlite3_column_double(statement, 6), created: sqlite3_column_double(statement, 7),
                                  sizeBytes: nullableInteger(statement, 8))
            existing[item.path] = item
        }
        var incoming: [String: FileEntry] = [:]
        for entry in entries { incoming[entry.path] = entry }
        for (oldPath, old) in existing where incoming[oldPath] == nil {
            try run("DELETE FROM files WHERE id=?", [.int(old.id)]); removed += 1
        }
        for entry in incoming.values {
            if let old = existing[entry.path] {
                if !old.matchesSearchFields(entry) {
                    try update(entry, id: old.id, scanDirectory: path)
                } else if !old.matchesMetadata(entry) {
                    try run("UPDATE files SET modified=?,created=?,size_bytes=? WHERE id=?",
                            [.double(entry.modified.timeIntervalSince1970), .double(entry.created.timeIntervalSince1970),
                             entry.sizeBytes.map(Bind.int) ?? .null, .int(old.id)])
                }
            } else {
                try insert(entry, scanDirectory: path); added += 1
            }
        }
        try replaceScanErrorsLocked(path: path, errors: errors)
        delta += added - removed
        return changed
    }

    public func replaceScanErrors(path: String, errors: [String]) throws {
        lock.lock(); defer { lock.unlock() }
        try transaction { try replaceScanErrorsLocked(path: path, errors: errors) }
    }

    public func scanErrors() throws -> [String: [String]] {
        lock.lock(); defer { lock.unlock() }
        var result: [String: [String]] = [:]
        try rows("SELECT scan_dir,message FROM scan_errors ORDER BY scan_dir,ordinal") { statement in
            result[columnText(statement, 0), default: []].append(columnText(statement, 1))
        }
        return result
    }

    public func search(parsed: ParsedSearchQuery, order: SearchOrder, ascending: Bool, limit: Int,
                       allowSpellingFallback: Bool = false,
                       cancellation: SearchCancellation = SearchCancellation()) throws -> DatabaseSearchResult? {
        try withReadConnection(cancellation) { reader in
            try readSearchPage(parsed: parsed, order: order, ascending: ascending, limit: limit,
                               allowSpellingFallback: allowSpellingFallback, cancellation: cancellation, on: reader)
        }
    }

    /// Delivers the first page before counting, using the same SQLite snapshot
    /// for both even if a background scan commits new metadata in between.
    public func searchWithCounts(parsed: ParsedSearchQuery, order: SearchOrder, ascending: Bool, limit: Int,
                                 allowSpellingFallback: Bool = false, cancellation: SearchCancellation,
                                 didReadPage: (DatabaseSearchResult) throws -> Void) throws -> (total: Int, types: FileTypeCounts, milliseconds: Double)? {
        try withReadConnection(cancellation) { reader in
            try execute("BEGIN", on: reader)
            defer { try? execute("ROLLBACK", on: reader) }
            guard let page = try readSearchPage(parsed: parsed, order: order, ascending: ascending, limit: limit,
                                                allowSpellingFallback: allowSpellingFallback,
                                                cancellation: cancellation, on: reader) else { return nil }
            try didReadPage(page)
            guard !cancellation.cancelled else { return nil }
            let started = ProcessInfo.processInfo.systemUptime
            // This read-only connection sees a new data_version when the writer
            // commits. Check it inside the same snapshot as the result page.
            let version = try scalarInt("PRAGMA data_version", on: reader)
            let plan = queryPlan(parsed: parsed, spellingFallback: page.usedSpellingFallback, includeTypeScope: false)
            let types: FileTypeCounts
            if let cached = lastCounts, cached.version == version, cached.plan == plan {
                types = cached.counts
            } else {
                types = try readTypeCounts(plan: plan, cancellation: cancellation, on: reader)
                guard !cancellation.cancelled else { return nil }
                lastCounts = (version, plan, types)
            }
            let total = types.count(matching: parsed.matchingKinds)
            guard !cancellation.cancelled else { return nil }
            return (total, types, (ProcessInfo.processInfo.systemUptime - started) * 1000)
        }
    }

    private func readSearchPage(parsed: ParsedSearchQuery, order: SearchOrder, ascending: Bool, limit: Int,
                                allowSpellingFallback: Bool, cancellation: SearchCancellation,
                                on reader: OpaquePointer) throws -> DatabaseSearchResult? {
        let started = ProcessInfo.processInfo.systemUptime
        func readPage(spellingFallback: Bool) throws -> [FileEntry] {
            let plan = queryPlan(parsed: parsed, spellingFallback: spellingFallback)
            var binds = plan.binds
            let orderSQL = ordering(parsed: parsed, order: order, ascending: ascending, binds: &binds)
            binds.append(.int(Int64(limit + 1)))
            let sql = plan.prefix + "SELECT f.path,f.modified,f.created,f.kind,f.name_norm,f.phonetic,f.search_text,f.size_bytes " +
                plan.from + plan.whereSQL + orderSQL + " LIMIT ?"
            var found: [FileEntry] = []
            try withCancellation(cancellation, on: reader) {
                try rows(sql, binds, on: reader) { statement in
                    found.append(FileEntry(path: columnText(statement, 0),
                                           modified: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                                           created: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                                           kind: columnText(statement, 3), sizeBytes: nullableInteger(statement, 7),
                                           searchableName: columnText(statement, 4),
                                           searchablePhonetic: columnText(statement, 5), searchableText: columnText(statement, 6)))
                }
            }
            return found
        }
        var found = try readPage(spellingFallback: false)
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
        return DatabaseSearchResult(rows: found, hasMore: more,
                                    milliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1000,
                                    usedSpellingFallback: usedSpellingFallback)
    }

    public func count(parsed: ParsedSearchQuery, spellingFallback: Bool = false,
                      cancellation: SearchCancellation = SearchCancellation()) throws -> Int? {
        try withReadConnection(cancellation) { reader in
            let result = try readCount(parsed: parsed, spellingFallback: spellingFallback, cancellation: cancellation, on: reader)
            return cancellation.cancelled ? nil : result
        }
    }

    private func readCount(parsed: ParsedSearchQuery, spellingFallback: Bool,
                           cancellation: SearchCancellation, on reader: OpaquePointer) throws -> Int {
        let plan = queryPlan(parsed: parsed, spellingFallback: spellingFallback)
        return try withCancellation(cancellation, on: reader) {
            try scalarInt(plan.prefix + "SELECT COUNT(*) " + plan.from + plan.whereSQL, plan.binds, on: reader)
        }
    }

    public func typeCounts(parsed: ParsedSearchQuery, cancellation: SearchCancellation = SearchCancellation()) throws -> FileTypeCounts? {
        try withReadConnection(cancellation) { reader in
            let plan = queryPlan(parsed: parsed, spellingFallback: false, includeTypeScope: false)
            let result = try readTypeCounts(plan: plan, cancellation: cancellation, on: reader)
            return cancellation.cancelled ? nil : result
        }
    }

    public func directoryCandidates(matching fragment: String, within directory: String? = nil,
                                    excluding excluded: [String] = [], limit: Int = 5) throws -> [String] {
        try withReadConnection(SearchCancellation()) { reader in
            let needle = FileEntry.normalize(fragment)
            var binds: [Bind] = [.text(needle), .text(needle)]
            var conditions = ["kind='文件夹'", "(?='' OR instr(name_norm,?)>0)"]
            if let directory {
                let prefix = ParsedSearchQuery.directoryPrefix(directory)
                conditions.append("path>=? AND path<?")
                binds += [.text(prefix), .text(String(prefix.dropLast()) + "0")]
            }
            for name in excluded {
                conditions.append("NOT filesight_folder(path,?,0)")
                binds.append(.text(name))
            }
            binds += [.text(needle), .int(Int64(max(0, limit)))]
            var found: [String] = []
            try rows("SELECT path FROM files WHERE " + conditions.joined(separator: " AND ") +
                     " ORDER BY name_norm=? DESC,length(path),path LIMIT ?", binds, on: reader) { statement in
                found.append(columnText(statement, 0))
            }
            return found
        } ?? []
    }

    private func readTypeCounts(plan: QueryPlan, cancellation: SearchCancellation,
                                on reader: OpaquePointer) throws -> FileTypeCounts {
        var counts = FileTypeCounts()
        try withCancellation(cancellation, on: reader) {
            try rows(plan.prefix + "SELECT f.kind, COUNT(*) " + plan.from + plan.whereSQL + "GROUP BY f.kind",
                     plan.binds, on: reader) { statement in
                counts.add(Int(sqlite3_column_int64(statement, 1)), kind: columnText(statement, 0))
            }
        }
        return counts
    }

    private func withReadConnection<T>(_ cancellation: SearchCancellation,
                                       _ body: (OpaquePointer) throws -> T?) throws -> T? {
        readLock.lock(); defer { readLock.unlock() }
        guard let readHandle else { throw IndexDatabaseError.sqlite(code: SQLITE_MISUSE, message: "读取连接未就绪") }
        guard !cancellation.cancelled else { return nil }
        return try body(readHandle)
    }

    private struct QueryPlan: Equatable { let prefix: String; let from: String; let whereSQL: String; let binds: [Bind] }

    private func queryPlan(parsed: ParsedSearchQuery, spellingFallback: Bool, includeTypeScope: Bool = true) -> QueryPlan {
        let normalized = FileEntry.normalize(parsed.text.trimmingCharacters(in: .whitespacesAndNewlines))
        let tokens = spellingFallback ? SpellingFallback.adjacentSwaps(for: normalized)
            : normalized.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var selects: [String] = [], binds: [Bind] = []
        for token in tokens {
            if token.count <= 2 {
                selects.append("SELECT file_id AS id FROM short_tokens WHERE token=?")
                binds.append(.text(token))
            } else {
                selects.append("SELECT rowid AS id FROM file_fts WHERE file_fts MATCH ?")
                binds.append(.text("\"" + token.replacingOccurrences(of: "\"", with: "\"\"") + "\""))
            }
        }
        let separator = spellingFallback ? " UNION " : " INTERSECT "
        let prefix = selects.isEmpty ? "" : "WITH candidates(id) AS (" + selects.joined(separator: separator) + ") "
        let from = selects.isEmpty ? "FROM files f " : "FROM files f JOIN candidates c ON c.id=f.id "
        var clauses: [String] = []
        let kindFilter = parsed.matchingKinds(includingSelection: includeTypeScope)
        if let kinds = kindFilter.included {
            if kinds.isEmpty { clauses.append("0") }
            else {
                clauses.append("f.kind IN (" + Array(repeating: "?", count: kinds.count).joined(separator: ",") + ")")
                binds.append(contentsOf: kinds.sorted().map(Bind.text))
            }
        }
        if !kindFilter.excluded.isEmpty {
            clauses.append("f.kind NOT IN (" + Array(repeating: "?", count: kindFilter.excluded.count).joined(separator: ",") + ")")
            binds.append(contentsOf: kindFilter.excluded.sorted().map(Bind.text))
        }
        for date in parsed.dateFilters {
            let column = date.basis == .modified ? "f.modified" : "f.created"
            clauses.append("\(column)>=? AND \(column)<?")
            binds.append(.double(date.start.timeIntervalSince1970)); binds.append(.double(date.end.timeIntervalSince1970))
        }
        if let minimum = parsed.filters.minimumBytes { clauses.append("f.size_bytes>=?"); binds.append(.int(minimum)) }
        if let maximum = parsed.filters.maximumBytes { clauses.append("f.size_bytes<=?"); binds.append(.int(maximum)) }
        for directory in parsed.exactDirectories {
            let prefix = ParsedSearchQuery.directoryPrefix(directory)
            clauses.append("f.path>=? AND f.path<?")
            binds += [.text(prefix), .text(String(prefix.dropLast()) + "0")]
        }
        let parentPath = "substr(f.path,1,length(f.path)-length(f.name))"
        let directoryPath = "CASE WHEN f.kind='文件夹' THEN f.path ELSE \(parentPath) END"
        if let folder = parsed.folder {
            clauses.append("filesight_folder(\(directoryPath),?,1)")
            binds.append(.text(folder))
        }
        for excluded in parsed.excludedFolders {
            clauses.append("NOT filesight_folder(\(directoryPath),?,0)")
            binds.append(.text(excluded))
        }
        if spellingFallback && tokens.isEmpty { clauses.append("0") }
        return QueryPlan(prefix: prefix, from: from,
                         whereSQL: clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ") + " ", binds: binds)
    }

    private func ordering(parsed: ParsedSearchQuery, order: SearchOrder, ascending: Bool, binds: inout [Bind]) -> String {
        let direction = ascending ? "ASC" : "DESC"
        switch order {
        case .relevance:
            let needle = FileEntry.normalize(parsed.text.trimmingCharacters(in: .whitespacesAndNewlines))
            if needle.isEmpty { return "ORDER BY f.modified DESC,f.name_norm COLLATE FILESIGHT_NAME ASC,f.path ASC" }
            binds.append(.text(needle)); binds.append(.text(needle)); binds.append(.text(escapedLike(needle) + "%")); binds.append(.text("%" + escapedLike(needle) + "%"))
            return "ORDER BY CASE WHEN f.name_norm=? OR f.stem_norm=? THEN 0 WHEN f.name_norm LIKE ? ESCAPE '\\' THEN 1 " +
                "WHEN f.name_norm LIKE ? ESCAPE '\\' THEN 2 ELSE 3 END,f.modified DESC,f.name_norm COLLATE FILESIGHT_NAME ASC,f.path ASC"
        case .modified: return "ORDER BY f.modified \(direction),f.name_norm COLLATE FILESIGHT_NAME ASC,f.path ASC"
        case .created: return "ORDER BY f.created \(direction),f.name_norm COLLATE FILESIGHT_NAME ASC,f.path ASC"
        case .kind: return "ORDER BY f.kind \(direction),f.modified DESC,f.name_norm COLLATE FILESIGHT_NAME ASC,f.path ASC"
        case .name: return "ORDER BY f.name_norm COLLATE FILESIGHT_NAME \(direction),f.path ASC"
        case .size: return "ORDER BY f.size_bytes IS NULL,f.size_bytes \(direction),f.modified DESC,f.name_norm COLLATE FILESIGHT_NAME ASC,f.path ASC"
        }
    }

    private func insert(_ entry: FileEntry, scanDirectory: String) throws {
        let stem = FileEntry.normalize((entry.name as NSString).deletingPathExtension)
        try run("INSERT INTO files(path,scan_dir,name,name_norm,stem_norm,phonetic,search_text,kind,modified,created,size_bytes) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                [.text(entry.path), .text(scanDirectory), .text(entry.name), .text(entry.searchableName),
                 .text(stem), .text(entry.searchablePhonetic), .text(entry.searchableText), .text(entry.kind),
                 .double(entry.modified.timeIntervalSince1970), .double(entry.created.timeIntervalSince1970), entry.sizeBytes.map(Bind.int) ?? .null])
        try insertTokens(for: entry, identifier: sqlite3_last_insert_rowid(handle))
    }

    private struct StoredFile {
        let id: Int64
        let path: String
        let name: String
        let phonetic: String
        let searchText: String
        let kind: String
        let modified: Double
        let created: Double
        let sizeBytes: Int64?

        func matchesSearchFields(_ entry: FileEntry) -> Bool {
            name == entry.searchableName && phonetic == entry.searchablePhonetic && searchText == entry.searchableText &&
                kind == entry.kind
        }

        func matchesMetadata(_ entry: FileEntry) -> Bool {
            modified == entry.modified.timeIntervalSince1970 && created == entry.created.timeIntervalSince1970 && sizeBytes == entry.sizeBytes
        }
    }

    private func update(_ entry: FileEntry, id: Int64, scanDirectory: String) throws {
        let stem = FileEntry.normalize((entry.name as NSString).deletingPathExtension)
        try run("UPDATE files SET path=?,scan_dir=?,name=?,name_norm=?,stem_norm=?,phonetic=?,search_text=?,kind=?,modified=?,created=?,size_bytes=? WHERE id=?",
                [.text(entry.path), .text(scanDirectory), .text(entry.name), .text(entry.searchableName), .text(stem),
                 .text(entry.searchablePhonetic), .text(entry.searchableText), .text(entry.kind),
                 .double(entry.modified.timeIntervalSince1970), .double(entry.created.timeIntervalSince1970),
                 entry.sizeBytes.map(Bind.int) ?? .null, .int(id)])
        try run("DELETE FROM short_tokens WHERE file_id=?", [.int(id)])
        try insertTokens(for: entry, identifier: id)
    }

    private func insertTokens(for entry: FileEntry, identifier: Int64) throws {
        for token in Self.shortTokens(entry.searchableText) {
            try run("INSERT OR IGNORE INTO short_tokens(token,file_id) VALUES(?,?)", [.text(token), .int(identifier)])
        }
    }

    private func replaceScanErrorsLocked(path: String, errors: [String]) throws {
        try run("DELETE FROM scan_errors WHERE scan_dir=?", [.text(path)])
        for (ordinal, message) in errors.prefix(200).enumerated() {
            try run("INSERT INTO scan_errors(scan_dir,ordinal,message) VALUES(?,?,?)",
                    [.text(path), .int(Int64(ordinal)), .text(message)])
        }
    }

    private static func shortTokens(_ text: String) -> Set<String> {
        var result = Set<String>()
        for word in text.split(whereSeparator: { $0.isWhitespace }) {
            let characters = Array(word)
            for index in characters.indices {
                result.insert(String(characters[index]))
                if index + 1 < characters.count { result.insert(String(characters[index...index + 1])) }
            }
        }
        return result
    }

    private func deleteSubtree(_ path: String) throws -> Int {
        // "/" and "0" are consecutive in binary ordering, so only exact
        // descendants fall in this range, even on case-sensitive volumes.
        let bounds: [Bind] = [.text(path), .text(path + "/"), .text(path + "0")]
        try run("DELETE FROM files WHERE path=? OR (path>=? AND path<?)", bounds)
        let removed = Int(sqlite3_changes(handle))
        try run("DELETE FROM directories WHERE path=? OR (path>=? AND path<?)", bounds)
        try run("DELETE FROM scan_errors WHERE scan_dir=? OR (scan_dir>=? AND scan_dir<?)", bounds)
        return removed
    }

    private func ensureSchema() throws {
        let version = try scalarInt("PRAGMA user_version")
        if version == 3 || version == 4 {
            try transaction {
                if version == 3 { try execute("ALTER TABLE files ADD COLUMN size_bytes INTEGER") }
                try execute("DROP TRIGGER IF EXISTS files_au")
                try setMeta("sizeBackfill", "1")
                try execute("PRAGMA user_version=5")
            }
        } else if version != Self.schemaVersion {
            try execute("DROP TABLE IF EXISTS short_tokens; DROP TABLE IF EXISTS file_fts; DROP TABLE IF EXISTS files; DROP TABLE IF EXISTS directories; DROP TABLE IF EXISTS scan_errors; DROP TABLE IF EXISTS roots; DROP TABLE IF EXISTS pending_roots; DROP TABLE IF EXISTS meta")
        }
        try execute("""
            CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS roots(path TEXT PRIMARY KEY,device INTEGER NOT NULL,inode TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS pending_roots(path TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS directories(path TEXT PRIMARY KEY,parent TEXT NOT NULL,device INTEGER NOT NULL,inode TEXT NOT NULL);
            CREATE INDEX IF NOT EXISTS directories_parent ON directories(parent);
            CREATE TABLE IF NOT EXISTS scan_errors(
              scan_dir TEXT NOT NULL,ordinal INTEGER NOT NULL,message TEXT NOT NULL,
              PRIMARY KEY(scan_dir,ordinal));
            CREATE TABLE IF NOT EXISTS files(
              id INTEGER PRIMARY KEY,path TEXT NOT NULL UNIQUE,scan_dir TEXT NOT NULL,name TEXT NOT NULL,
              name_norm TEXT NOT NULL,stem_norm TEXT NOT NULL,phonetic TEXT NOT NULL,search_text TEXT NOT NULL,kind TEXT NOT NULL,
              modified REAL NOT NULL,created REAL NOT NULL,size_bytes INTEGER);
            CREATE INDEX IF NOT EXISTS files_scan_dir ON files(scan_dir);
            CREATE INDEX IF NOT EXISTS files_kind_modified ON files(kind,modified DESC);
            CREATE INDEX IF NOT EXISTS files_modified ON files(modified DESC);
            CREATE INDEX IF NOT EXISTS files_created ON files(created DESC);
            CREATE INDEX IF NOT EXISTS files_name ON files(name_norm);
            CREATE INDEX IF NOT EXISTS files_stem ON files(stem_norm);
            CREATE VIRTUAL TABLE IF NOT EXISTS file_fts USING fts5(search_text,content='files',content_rowid='id',tokenize='trigram');
            CREATE TABLE IF NOT EXISTS short_tokens(token TEXT NOT NULL,file_id INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,PRIMARY KEY(token,file_id)) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS short_tokens_file ON short_tokens(file_id);
            CREATE TRIGGER IF NOT EXISTS files_ai AFTER INSERT ON files BEGIN
              INSERT INTO file_fts(rowid,search_text) VALUES(new.id,new.search_text);
            END;
            CREATE TRIGGER IF NOT EXISTS files_ad AFTER DELETE ON files BEGIN
              INSERT INTO file_fts(file_fts,rowid,search_text) VALUES('delete',old.id,old.search_text);
            END;
            CREATE TRIGGER IF NOT EXISTS files_au AFTER UPDATE OF search_text ON files BEGIN
              INSERT INTO file_fts(file_fts,rowid,search_text) VALUES('delete',old.id,old.search_text);
              INSERT INTO file_fts(rowid,search_text) VALUES(new.id,new.search_text);
            END;
            PRAGMA user_version=5;
            """)
        if try meta("complete") == nil { try setMeta("complete", "0") }
        if try meta("checkpoint") == nil { try setMeta("checkpoint", "0") }
    }

    private func clearDataLocked() throws {
        try execute("DELETE FROM short_tokens; DELETE FROM files; DELETE FROM directories; DELETE FROM scan_errors; DELETE FROM roots; DELETE FROM pending_roots")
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
        try execute("BEGIN IMMEDIATE")
        do { try body(); try execute("COMMIT") }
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

    private func run(_ sql: String, _ binds: [Bind] = []) throws {
        let statement: OpaquePointer
        if let cached = cachedStatements[sql] {
            statement = cached
            sqlite3_reset(statement); sqlite3_clear_bindings(statement)
        } else {
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else { throw failure() }
            cachedStatements[sql] = prepared; statement = prepared
        }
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
            case .null: code = sqlite3_bind_null(statement, index)
            }
            if code != SQLITE_OK { throw failure() }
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
            let collation = sqlite3_create_collation_v2(database, "FILESIGHT_NAME", SQLITE_UTF8, nil, { _, leftCount, leftBytes, rightCount, rightBytes in
                guard let leftBytes, let rightBytes else { return leftBytes == nil ? (rightBytes == nil ? 0 : -1) : 1 }
                let left = UnsafeRawBufferPointer(start: leftBytes, count: Int(leftCount)).bindMemory(to: UInt8.self)
                let right = UnsafeRawBufferPointer(start: rightBytes, count: Int(rightCount)).bindMemory(to: UInt8.self)
                switch String(decoding: left, as: UTF8.self).compare(String(decoding: right, as: UTF8.self), options: .numeric) {
                case .orderedAscending: return -1
                case .orderedDescending: return 1
                case .orderedSame: return 0
                }
            }, nil)
            guard collation == SQLITE_OK else {
                throw IndexDatabaseError.sqlite(code: collation, message: "无法注册读取排序规则")
            }
            let folderMatch = sqlite3_create_function_v2(database, "filesight_folder", 3, SQLITE_UTF8 | SQLITE_DETERMINISTIC,
                nil, { context, _, values in
                    guard let values, let path = sqlite3_value_text(values[0]), let folder = sqlite3_value_text(values[1]) else {
                        sqlite3_result_int(context, 0)
                        return
                    }
                    let matches = ParsedSearchQuery.pathContainsFolder(String(cString: path), String(cString: folder),
                                                                       partial: sqlite3_value_int(values[2]) != 0)
                    sqlite3_result_int(context, matches ? 1 : 0)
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
