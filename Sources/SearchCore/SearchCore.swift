import Foundation
import Darwin
import CoreServices

public struct FileEntry: Equatable, Codable {
    public let path: String
    public let name: String
    public let modified: Date
    public let created: Date
    public let kind: String
    public let sizeBytes: Int64?
    public let searchableName: String
    public let searchablePhonetic: String
    public let searchableText: String

    public init(url: URL, values: URLResourceValues) {
        path = url.path
        name = url.lastPathComponent
        modified = values.contentModificationDate ?? .distantPast
        created = values.creationDate ?? .distantPast
        kind = values.isDirectory == true ? "文件夹" : (url.pathExtension.isEmpty ? "无扩展名" : url.pathExtension.lowercased())
        sizeBytes = values.isDirectory == true ? nil : values.fileSize.map(Int64.init)
        searchableName = Self.normalize(name)
        searchablePhonetic = Self.phoneticText(name)
        searchableText = [searchableName, searchablePhonetic].filter { !$0.isEmpty }.joined(separator: " ")
    }

    public init(path: String, modified: Date, created: Date, kind: String, sizeBytes: Int64? = nil) {
        self.path = path
        self.name = Self.fileName(in: path)
        self.modified = modified
        self.created = created
        self.kind = kind.lowercased()
        self.sizeBytes = sizeBytes
        self.searchableName = Self.normalize(name)
        self.searchablePhonetic = Self.phoneticText(name)
        self.searchableText = [searchableName, searchablePhonetic].filter { !$0.isEmpty }.joined(separator: " ")
    }

    init(path: String, modified: Date, created: Date, kind: String, sizeBytes: Int64?, searchableName: String,
         searchablePhonetic: String, searchableText: String) {
        self.path = path
        self.name = Self.fileName(in: path, matching: searchableName)
        self.modified = modified
        self.created = created
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.searchableName = searchableName
        self.searchablePhonetic = searchablePhonetic
        self.searchableText = searchableText
    }

    // Avoid a filesystem probe and autoreleased NSStrings for each indexed path.
    // Split on the POSIX separator even when a filename starts with a combining mark.
    private static func fileName(in path: String, matching normalized: String? = nil) -> String {
        let bytes = path.utf8
        guard bytes.last != 0x2F, let slash = bytes.lastIndex(of: 0x2F) else {
            return (path as NSString).lastPathComponent
        }
        let suffix = bytes[bytes.index(after: slash)...]
        // Only share storage for byte-identical names. Preserve case and Unicode spelling.
        if let normalized, suffix.elementsEqual(normalized.utf8) { return normalized }
        return String(decoding: suffix, as: UTF8.self)
    }

    private static let searchLocale = Locale(identifier: "en_US_POSIX")

    public static func normalize(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: searchLocale)
    }

    /// Original text plus compact Pinyin and Pinyin initials. Only CJK
    /// characters are transliterated; ordinary Latin filenames keep their
    /// existing deterministic matching behavior.
    public static func searchText(_ text: String) -> String {
        let original = normalize(text)
        let phonetic = phoneticText(text)
        return [original, phonetic].filter { !$0.isEmpty }.joined(separator: " ")
    }

    public static func phoneticText(_ text: String) -> String {
        guard text.utf8.contains(where: { $0 >= 0x80 }) else { return "" }
        var compact = "", initials = ""
        for character in text {
            guard let scalar = character.unicodeScalars.first(where: isCJK) else { continue }
            let syllable = PinyinCache.value(for: scalar)
            if let initial = syllable.first {
                compact += syllable
                initials.append(initial)
            }
        }
        return compact.isEmpty ? "" : compact + " " + initials
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x9FFF, 0x20000...0x2FA1F: true
        default: false
        }
    }

    private enum PinyinCache {
        static let lock = NSLock()
        nonisolated(unsafe) static var values: [UnicodeScalar: String] = [:]

        static func value(for scalar: UnicodeScalar) -> String {
            lock.lock()
            if let cached = values[scalar] { lock.unlock(); return cached }
            lock.unlock()
            let latin = String(scalar).applyingTransform(.toLatin, reverse: false) ?? ""
            let normalized = FileEntry.normalize(latin)
            let ascii = normalized.unicodeScalars.filter { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
            let result = String(String.UnicodeScalarView(ascii))
            lock.lock(); values[scalar] = result; lock.unlock()
            return result
        }
    }

    private enum CodingKeys: String, CodingKey { case path, name, modified, created, kind, sizeBytes, searchableName, searchablePhonetic, searchableText }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        path = try values.decode(String.self, forKey: .path)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? Self.fileName(in: path)
        modified = try values.decode(Date.self, forKey: .modified)
        created = try values.decode(Date.self, forKey: .created)
        kind = try values.decode(String.self, forKey: .kind)
        sizeBytes = try values.decodeIfPresent(Int64.self, forKey: .sizeBytes)
        searchableName = try values.decodeIfPresent(String.self, forKey: .searchableName) ?? Self.normalize(name)
        searchablePhonetic = try values.decodeIfPresent(String.self, forKey: .searchablePhonetic) ?? Self.phoneticText(name)
        searchableText = try values.decodeIfPresent(String.self, forKey: .searchableText) ??
            [searchableName, searchablePhonetic].filter { !$0.isEmpty }.joined(separator: " ")
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(path, forKey: .path)
        try values.encode(name, forKey: .name)
        try values.encode(modified, forKey: .modified)
        try values.encode(created, forKey: .created)
        try values.encode(kind, forKey: .kind)
        try values.encodeIfPresent(sizeBytes, forKey: .sizeBytes)
        try values.encode(searchableName, forKey: .searchableName)
        try values.encode(searchablePhonetic, forKey: .searchablePhonetic)
        try values.encode(searchableText, forKey: .searchableText)
    }
}

public enum SortField: Int { case modified, created, kind, name }

public enum FileSearch {
    public static func results(in entries: [FileEntry], query: String, sort: SortField, ascending: Bool) -> [FileEntry] {
        let needle = FileEntry.normalize(query)
        return entries.filter { needle.isEmpty || $0.searchableName.contains(needle) }.sorted { a, b in
            let order: ComparisonResult
            switch sort {
            case .modified: order = a.modified.compare(b.modified)
            case .created: order = a.created.compare(b.created)
            case .kind:
                let groupOrder = a.kind.localizedStandardCompare(b.kind)
                if groupOrder == .orderedSame && a.modified != b.modified { return a.modified > b.modified }
                order = groupOrder
            case .name: order = a.name.localizedStandardCompare(b.name)
            }
            if order == .orderedSame { return a.path < b.path }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }
}

public struct ScanSnapshot {
    public let entries: [FileEntry]
    public let revision: Int
    public let scanning: Bool
    public let errorCount: Int
    public let errors: [String]
}

public struct IndexView {
    public let pages: [SearchPage]
    public var chunks: [[FileEntry]] { pages.map(\.entries) }
    public let revision: Int
    public let count: Int
    public let scanning: Bool
    public let rebuilding: Bool
    public let databaseReady: Bool
    public let errorCount: Int
    public let errors: [String]


}

final class ScanToken {
    private let lock = NSLock()
    private let writer = NSLock()
    private var stopped = false
    func cancel() {
        lock.withLock { stopped = true }
        // Drain a pending write before another generation changes authorization.
        writer.withLock {}
    }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func withActive(_ work: () throws -> Void) rethrows {
        writer.lock(); defer { writer.unlock() }
        if !cancelled { try work() }
    }
}

// A single timer services independent backoffs. The empty key represents a
// failed final transaction and can never collide with an absolute path.
package struct RepairSchedule {
    private struct Retry {
        var attempts = 0
        var deadline: DispatchTime?
    }
    private static let delays = [3, 15, 60]
    private var retries: [String: Retry] = [:]

    package init() {}

    package mutating func reconcile(_ pending: Set<String>, now: DispatchTime = .now()) -> DispatchTime? {
        retries = retries.filter { pending.contains($0.key) }
        for path in pending {
            var retry = retries[path] ?? Retry()
            if retry.deadline == nil && retry.attempts < Self.delays.count {
                retry.deadline = now + .seconds(Self.delays[retry.attempts])
                retries[path] = retry
            }
        }
        return retries.values.compactMap(\.deadline).min()
    }

    package mutating func takeDue(now: DispatchTime = .now()) -> [String] {
        let due = retries.compactMap { path, retry in
            retry.deadline.map { $0 <= now } == true ? path : nil
        }
        for path in due {
            retries[path]?.attempts += 1
            retries[path]?.deadline = nil
        }
        return due
    }
}

public final class FileIndex {
    private struct Record {
        let pages: [SearchPage]
        let count: Int
        let children: [String: DirectoryIdentity]
        let childPaths: Set<String>
        let errors: [String]
    }
    private let lock = NSLock()
    private var records: [String: Record] = [:]
    private var cachedPages: [SearchPage] = []
    private var pagesDirty = false
    private var count = 0
    private var errorCount = 0
    private var durableErrors: [String: [String]] = [:]
    private var revision = 0
    private var scanning = false
    private var watchFailed = false
    private var roots: [ScanRoot] = []
    // An empty list requires a full reconciliation. A later file event
    // cannot downgrade a pending directory event.
    private var dirty: [String: Set<Data>] = [:]
    // Incremental jobs run serially. Wake a single bounded reconciliation
    // when FSEvents catches up with what the directory reader already saw.
    private var waitingForNames: (path: String, signal: DispatchSemaphore)?
    private static let fileHintLimit = 4096
    private var hintedFiles = 0
    private var nextChangeScan = DispatchTime.now()
    private var nextFileScan = DispatchTime.now()
    private var needsRebuild = false
    private var watcher: FolderEvents?
    private var watchEnabled = false
    private var watchGeneration: UInt64 = 0
    private var committedEventID: UInt64 = 0
    private var token = ScanToken()
    private let workerURL: URL
    private let timeout: TimeInterval
    private let database: IndexDatabase?
    private var pendingEventID: UInt64 = 0
    private var firstFilesHandler: (() -> Void)?
    private var initialJobs: [String: (remaining: Int, completed: Int)] = [:]
    private var databaseBuildInProgress = false
    private var databaseWriteFailed = false
    // Remember the original scope. Only an interrupted recursive job needs
    // to revisit existing children. Ordinary retries use the directory diff.
    private var failedWrites: [String: Bool] = [:]
    private var interruptedScans: [String: Bool] = [:]
    private var repairs = RepairSchedule()
    private var repairDeadline: DispatchTime?

    private func resetRepair() {
        repairs = RepairSchedule()
        repairDeadline = nil
        failedWrites.removeAll()
        interruptedScans.removeAll()
    }

    // Called under lock after writes drain. Reconcile even when an older
    // timer exists so removed directories cannot be reintroduced by a retry.
    private func scheduleRepair(_ current: ScanToken) {
        guard watchEnabled else { return }
        var pending = Set(failedWrites.keys).union(interruptedScans.keys)
        if databaseWriteFailed && failedWrites.isEmpty { pending.insert("") }
        let next = repairs.reconcile(pending)
        guard next != repairDeadline else { return }
        repairDeadline = next
        guard let deadline = next else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: deadline) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard !current.cancelled, self.repairDeadline == deadline else { return }
            self.repairDeadline = nil
            // A running scan will reconcile again without consuming an attempt.
            guard !self.scanning else { return }
            let due = self.repairs.takeDue()
            for path in due where !path.isEmpty && self.roots.contains(where: { $0.contains(path) }) {
                self.dirty[path] = []
            }
            if due.contains("") || !self.dirty.isEmpty { self.enqueueChanges(current) }
        }
    }
    private var databasePreparationError: String?

    public init(workerURL: URL? = nil, timeout: TimeInterval = 15, database: IndexDatabase? = nil) {
        self.workerURL = workerURL ?? URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("ScanWorker")
        self.timeout = timeout
        self.database = database
    }

    public func snapshot() -> ScanSnapshot {
        let current = view()
        return ScanSnapshot(entries: current.pages.flatMap(\.entries), revision: current.revision, scanning: current.scanning,
                            errorCount: current.errorCount, errors: current.errors)
    }

    // Direct path lookups only need to know whether the index changed.
    package var currentRevision: Int { lock.withLock { revision } }

    public func view() -> IndexView {
        let databaseCount = database?.fileCount
        lock.lock(); defer { lock.unlock() }
        if pagesDirty {
            cachedPages = records.values.flatMap(\.pages)
            pagesDirty = false
        }
        var errors = watchFailed ? ["无法监听目录变化；可手动刷新索引。"] : []
        if let databasePreparationError { errors.append(databasePreparationError) }
        if database != nil {
            for messages in durableErrors.values {
                errors.append(contentsOf: messages.prefix(200 - errors.count))
                if errors.count == 200 { break }
            }
        } else if errorCount > 0 {
            for record in records.values where !record.errors.isEmpty {
                errors.append(contentsOf: record.errors.prefix(200 - errors.count))
                if errors.count == 200 { break }
            }
        }
        let directoryErrorCount = database == nil ? errorCount : durableErrors.values.reduce(0) { $0 + $1.count }
        let visibleCount = databasePreparationError == nil ? (databaseCount ?? count) : 0
        return IndexView(pages: cachedPages, revision: revision, count: visibleCount, scanning: scanning,
                         rebuilding: databaseBuildInProgress, databaseReady: databasePreparationError == nil,
                         errorCount: directoryErrorCount + (watchFailed ? 1 : 0) + (databasePreparationError == nil ? 0 : 1), errors: errors)
    }

    /// Number of completed directory listings while the selected root is being built.
    /// Discovery is incremental, so the final number of directories is unknown.
    public func completedFoldersWhileIndexing(in scope: String?) -> Int? {
        lock.lock(); defer { lock.unlock() }
        var completed: Int?
        for (path, progress) in initialJobs where progress.remaining > 0 {
            if let scope, scope != path, !scope.hasPrefix(path + "/"), !path.hasPrefix(scope + "/") { continue }
            completed = (completed ?? 0) + progress.completed
        }
        return completed
    }

    /// Folder settings need the scan result for each source, without constructing search pages.
    package struct FolderStatus: Equatable {
        package let items: Int
        package let scanning: Bool
        package let failed: Bool
        package let watchFailed: Bool
        package let issues: [String: [String]]

        package func warnings(in root: String) -> [String] {
            let prefix = root == "/" ? "/" : root + "/"
            return issues.keys.filter { $0 == root || $0.hasPrefix(prefix) }
                .sorted().flatMap { issues[$0] ?? [] }
        }
    }

    package func folderStatus() -> FolderStatus {
        let indexed = database?.fileCount
        lock.lock(); defer { lock.unlock() }
        var issues = durableErrors
        let failed = issues.removeValue(forKey: "") != nil || databasePreparationError != nil || databaseWriteFailed
        if database == nil && errorCount > 0 {
            for (path, record) in records where !record.errors.isEmpty { issues[path] = record.errors }
        }
        return FolderStatus(items: databasePreparationError == nil ? indexed ?? count : 0,
                            scanning: scanning, failed: failed, watchFailed: watchFailed, issues: issues)
    }

    public struct InitialBuildStatus {
        public let items: Int
        public let building: Bool
        public let activeRoot: String?
        public let issuePath: String?
        public let issue: String?

        public init(items: Int = 0, building: Bool = true, activeRoot: String? = nil,
                    issuePath: String? = nil, issue: String? = nil) {
            self.items = items
            self.building = building
            self.activeRoot = activeRoot
            self.issuePath = issuePath
            self.issue = issue
        }
    }

    // The onboarding timer only needs a count and one representative issue.
    // Avoid rebuilding the fallback search pages or enumerating every warning.
    public func initialBuildStatus() -> InitialBuildStatus {
        let indexed = database?.fileCount
        lock.lock(); defer { lock.unlock() }
        let active = roots.first { (initialJobs[$0.path]?.remaining ?? 0) > 0 }
        var path: String?
        var issue = databasePreparationError ?? durableErrors[""]?.first
        if !databaseBuildInProgress && issue == nil {
            if let entry = durableErrors.first {
                if !databaseWriteFailed { path = entry.key }
                issue = entry.value.first
            } else if errorCount > 0, let entry = records.first(where: { !$0.value.errors.isEmpty }) {
                path = entry.key
                issue = entry.value.errors.first
            }
        }
        return InitialBuildStatus(items: databasePreparationError == nil ? indexed ?? count : 0,
                                  building: databaseBuildInProgress, activeRoot: active?.path,
                                  issuePath: path, issue: issue)
    }

    // Entry point for unsandboxed scanner verification. The App uses the
    // authorized overload, carrying only grants explicitly picked by the user.
    public func start(roots: [URL], watch: Bool = false, forceRebuild: Bool = false) {
        start(authorizedRoots: Self.uniqueRoots(roots).map { ScanRoot(url: $0) }, watch: watch,
              forceRebuild: forceRebuild)
    }

    /// Stops live work without changing the durable database. Authorization
    /// changes decide separately whether cached metadata must be removed.
    public func stop() {
        lock.lock()
        token.cancel()
        token = ScanToken()
        resetRepair()
        let previousWatcher = watcher
        watcher = nil
        watchEnabled = false
        roots = []; records = [:]; cachedPages = []; pagesDirty = false
        count = 0; errorCount = 0; durableErrors = [:]; dirty = [:]; hintedFiles = 0; needsRebuild = false
        initialJobs = [:]
        firstFilesHandler = nil
        databasePreparationError = nil
        scanning = false; watchFailed = false; databaseBuildInProgress = false; databaseWriteFailed = false; revision += 1
        lock.unlock()
        withExtendedLifetime(previousWatcher) {}
    }

    public func start(authorizedRoots: [ScanRoot], watch: Bool = true, forceRebuild: Bool = false,
                      onFirstFiles: (() -> Void)? = nil) {
        var selected: [ScanRoot] = []
        for root in authorizedRoots.sorted(by: { $0.path.count < $1.path.count }) {
            if !selected.contains(where: { $0.contains(root.path) }) { selected.append(root) }
        }
        // Schema conversion runs on the index queue, outside the lock
        // used for progress and cancellation from the main thread.
        let upgrade = Result { try database?.prepareSearchIndex() }
        lock.lock()
        token.cancel()
        let current = ScanToken()
        token = current
        resetRepair()
        let initialPaths: Set<String>
        databasePreparationError = nil
        do {
            _ = try upgrade.get()
            initialPaths = try database?.prepareForScan(roots: selected, forceRebuild: forceRebuild) ?? Set(selected.map(\.path))
        } catch {
            databasePreparationError = "本地索引错误：" + error.localizedDescription
            initialPaths = []
        }
        let ready = databasePreparationError == nil
        let restored = ready ? try? database?.scanState(restoring: true) : nil
        let checkpoint = ready ? database?.checkpoint ?? 0 : 0
        let currentEventID = FolderEvents.currentEventID
        let previousWatcher = watcher
        watcher = nil
        roots = selected
        records = [:]; cachedPages = []; pagesDirty = false; count = 0; errorCount = 0; durableErrors = restored?.errors ?? [:]
        interruptedScans = restored?.interrupted ?? [:]
        dirty = [:]; hintedFiles = 0; needsRebuild = false; watchFailed = false
        // Restore pending interruptions even if no new events arrive.
        // Access warnings are retained without automatically rescanning them.
        for path in interruptedScans.keys {
            guard let root = selected.first(where: { $0.contains(path) }),
                  !initialPaths.contains(root.path) else { continue }
            dirty[path] = []
        }
        nextChangeScan = .now()
        nextFileScan = .now()
        watchEnabled = watch && ready && !selected.isEmpty
        // A completed cache without a checkpoint cannot prove that no
        // changes were missed while the application was closed.
        committedEventID = checkpoint == 0 && initialPaths.count == selected.count ? currentEventID : checkpoint
        pendingEventID = committedEventID
        initialJobs = Dictionary(uniqueKeysWithValues: initialPaths.map { ($0, (remaining: 1, completed: 0)) })
        firstFilesHandler = initialPaths.isEmpty ? nil : onFirstFiles
        databaseBuildInProgress = !initialPaths.isEmpty
        databaseWriteFailed = false
        scanning = databaseBuildInProgress
        if !databaseBuildInProgress && !dirty.isEmpty { enqueueChanges(current) }
        revision += 1
        lock.unlock()
        withExtendedLifetime(previousWatcher) {}
        guard ready, !selected.isEmpty else { return }

        // Start monitoring before scanning so changes during the initial pass
        // are queued and applied after it finishes.
        if watch { armWatcher(for: current) }
        if !initialPaths.isEmpty {
            let jobs = selected.filter { initialPaths.contains($0.path) }
                .map { DirectoryJob(path: $0.path, root: $0, recursive: true) }
            schedule(jobs, token: current, parallelism: 4, initialBuild: true)
        } else if let database, (try? database.hasPendingCompaction()) == true {
            DispatchQueue.global(qos: .utility).async {
                if !current.cancelled { database.compactAfterBuild() }
            }
        }
    }

    // Reconnect without cancelling an in-flight build or discarding its
    // dirty directories. Replay only from a fully applied checkpoint.
    package func resumeWatchingAfterWake() {
        let current = lock.withLock { token }
        armWatcher(for: current)
    }

    private func armWatcher(for current: ScanToken) {
        lock.lock()
        guard watchEnabled, !current.cancelled else { lock.unlock(); return }
        let paths = roots.map(\.path)
        let previous = watcher
        let generation = watchGeneration &+ 1
        let latest = FolderEvents.currentEventID
        let gap = committedEventID == 0 || committedEventID > latest
        let since = gap ? latest : committedEventID
        let events = FolderEvents { [weak self] paths, uncertain, eventID in
            self?.invalidate(paths: paths, uncertain: uncertain, eventID: eventID, token: current, generation: generation)
        }
        // FSEvents delivers asynchronously. Publish the generation before
        // allowing callbacks through, and keep the old stream on failure.
        let started = events.start(paths: paths, since: since > 0 ? since : UInt64(kFSEventStreamEventIdSinceNow), latency: 0.04)
        if started {
            watcher = events
            watchGeneration = generation
            if gap {
                committedEventID = latest
                pendingEventID = latest
                needsRebuild = true
                dirty.removeAll(); hintedFiles = 0
                if !scanning { enqueueChanges(current) }
            }
        }
        let failed = !started && previous == nil
        if watchFailed != failed { watchFailed = failed; revision += 1 }
        lock.unlock()
        withExtendedLifetime(previous) {}
    }

    private func invalidate(paths: [FolderEvents.Change], uncertain: Bool, eventID: UInt64, token current: ScanToken, generation: UInt64) {
        lock.lock()
        guard !current.cancelled, generation == watchGeneration else { lock.unlock(); return }
        pendingEventID = max(pendingEventID, eventID)
        if uncertain {
            needsRebuild = true
            if pendingEventID > FolderEvents.currentEventID { pendingEventID = FolderEvents.currentEventID }
        }
        if !needsRebuild {
            for change in paths {
                let path = change.path
                guard let root = roots.first(where: { $0.contains(path) }) else { continue }
                let parent = path == root.path ? path : (path as NSString).deletingLastPathComponent
                // Coalesce exact spellings, not Swift's canonically equivalent
                // strings. Keep a single budget across the batch. An empty set
                // always wins when the owner needs a complete reconciliation.
                if dirty[parent]?.isEmpty == true { continue }
                if database != nil, change.fileOnly, parent != path {
                    let name = Data((path as NSString).lastPathComponent.utf8)
                    if dirty[parent]?.contains(name) == true { continue }
                    if hintedFiles < Self.fileHintLimit {
                        dirty[parent, default: []].insert(name)
                        hintedFiles += 1
                    } else {
                        hintedFiles -= dirty[parent]?.count ?? 0
                        dirty[parent] = []
                    }
                } else {
                    hintedFiles -= dirty[parent]?.count ?? 0
                    dirty[parent] = []
                }
                if dirty.count > 4096 { needsRebuild = true; break }
            }
        }
        if needsRebuild { dirty.removeAll(); hintedFiles = 0 }
        if let waiter = waitingForNames, needsRebuild || dirty[waiter.path] != nil {
            waiter.signal.signal()
        }
        if !scanning && (needsRebuild || !dirty.isEmpty) { enqueueChanges(current) }
        lock.unlock()
    }

    // Give related file notifications one short, fixed coalescing window.
    // Continuous events cannot postpone work indefinitely.
    // Keep scanning true so no checkpoint can advance past queued changes.
    private func enqueueChanges(_ current: ScanToken) {
        scanning = true
        // A verified file delta reads names only. Pace it independently from
        // full scans, with one fixed deadline even during a stream of events.
        let deltasOnly = !needsRebuild && hintedFiles > 0 && dirty.values.allSatisfy { !$0.isEmpty }
        let deadline = deltasOnly ? max(nextFileScan, .now() + .milliseconds(70)) : nextChangeScan
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: deadline) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard !current.cancelled else { self.lock.unlock(); return }
            let jobs = self.takePending()
            self.nextFileScan = .now() + .milliseconds(120)
            if jobs.contains(where: { $0.names.isEmpty }) {
                self.nextChangeScan = .now() + .milliseconds(650)
            }
            self.lock.unlock()
            self.schedule(jobs, token: current, parallelism: 1)
        }
    }

    // Called with lock held.
    private func takePending() -> [DirectoryJob] {
        let jobs: [DirectoryJob]
        if needsRebuild {
            jobs = roots.map { DirectoryJob(path: $0.path, root: $0, recursive: true) }
        } else {
            var trees = Set<String>()
            jobs = dirty.keys.sorted { $0.count < $1.count }.compactMap { path in
                guard let root = roots.first(where: { $0.contains(path) }) else { return nil }
                // The queue deduplicates paths. Let the ancestor enqueue its
                // descendants so an overlapping shallow event cannot win.
                if !trees.isEmpty {
                    var ancestor = path
                    while ancestor != root.path && ancestor != "/" {
                        ancestor = (ancestor as NSString).deletingLastPathComponent
                        if trees.contains(ancestor) { return nil }
                    }
                }
                // A file event can arrive before the retry deadline. Never
                // allow its narrower scope to consume an unfinished listing.
                if failedWrites[path] != nil || interruptedScans[path] != nil {
                    let recursive = failedWrites[path] == true || interruptedScans[path] == true
                    if recursive { trees.insert(path) }
                    return DirectoryJob(path: path, root: root, recursive: recursive)
                }
                let names = (dirty[path] ?? []).map { String(decoding: $0, as: UTF8.self) }
                return DirectoryJob(path: path, root: root, recursive: false, names: names)
            }
        }
        dirty = [:]; hintedFiles = 0; needsRebuild = false
        if !jobs.isEmpty { scanning = true; revision += 1 }
        return jobs
    }

    // Notifications may lag readdir by one delivery interval. Never
    // advance the checkpoint or hold either the writer or index lock while waiting.
    private func updatedJob(_ job: DirectoryJob, token current: ScanToken, waitUntil deadline: DispatchTime) -> DirectoryJob? {
        lock.lock(); defer { lock.unlock() }
        if !current.cancelled, !needsRebuild, dirty[job.path] == nil, deadline > .now() {
            let signal = DispatchSemaphore(value: 0)
            waitingForNames = (job.path, signal)
            lock.unlock()
            _ = signal.wait(timeout: deadline)
            lock.lock()
            if waitingForNames?.signal === signal { waitingForNames = nil }
        }
        guard !current.cancelled, !needsRebuild, let index = dirty.index(forKey: job.path),
              dirty[index].key.utf8.elementsEqual(job.path.utf8) else { return nil }
        let incoming = dirty[index].value
        guard !incoming.isEmpty, incoming.count + job.names.count <= Self.fileHintLimit else { return nil }
        dirty.remove(at: index)
        hintedFiles -= incoming.count
        var updated = job
        updated.names = incoming.union(job.names.map { Data($0.utf8) }).map { String(decoding: $0, as: UTF8.self) }
        return updated
    }

    private func publishBuildPage(token current: ScanToken, hasFiles: Bool, newRevision: Bool = true) {
        lock.lock()
        guard !current.cancelled else { lock.unlock(); return }
        if newRevision { revision += 1 }
        guard hasFiles else { lock.unlock(); return }
        let handler = firstFilesHandler
        firstFilesHandler = nil
        lock.unlock()
        handler?()
    }

    // A worker owns a directory until jobs.complete. Check cancellation
    // between commits and publish only committed counts to search readers.
    private func writeBuildBatch(_ batch: [DirectoryListing], database: IndexDatabase, token current: ScanToken) throws {
        var small: [DirectoryListing] = []
        for item in batch {
            guard !current.cancelled else { return }
            if item.publishedPrefix && item.failed {
                // The worker stopped before the listing was verified. This
                // directory was empty before the speculative prefix.
                try current.withActive {
                    _ = try database.replaceDirectory(path: item.job.path, entries: [], children: [:], errors: item.errors, interrupted: item.interrupted)
                }
                continue
            }
            guard item.entries.count > 1024 else { small.append(item); continue }
            var seen = Set<String>()
            var first: [FileEntry] = []
            var rest: [Int] = []
            for i in item.entries.indices where seen.insert(item.entries[i].path).inserted {
                let entry = item.entries[i]
                if first.count < 256 && entry.kind != "文件夹" { first.append(entry) }
                else { rest.append(i) }
            }
            guard !first.isEmpty else { small.append(item); continue }
            var fresh = false
            try current.withActive { fresh = try database.beginFreshDirectory(item, firstPage: first) }
            guard fresh else { small.append(item); continue }
            publishBuildPage(token: current, hasFiles: true)
            for offset in stride(from: 0, to: rest.count, by: 2048) {
                guard !current.cancelled else { return }
                let page = rest[offset..<min(offset + 2048, rest.count)].map { item.entries[$0] }[...]
                try current.withActive { try database.appendBuildPage(page, to: item.job.path) }
                publishBuildPage(token: current, hasFiles: false)
            }
        }
        if !small.isEmpty { try current.withActive { try database.replaceBuildBatch(small) } }
    }

    private func schedule(_ initial: [DirectoryJob], token current: ScanToken, parallelism: Int, initialBuild: Bool = false) {
        let recovering = lock.withLock { interruptedScans }
        let jobs = DirectoryJobs(initial)
        let group = DispatchGroup()
        for _ in 0..<parallelism {
            group.enter()
            DispatchQueue.global(qos: .utility).async { [self] in
                let session = ScanWorkerSession(executable: workerURL, timeout: timeout, token: current)
                defer { session.stop(); group.leave() }
                var foundFiles = false
                var firstJob = true
                func listing(_ job: DirectoryJob) -> DirectoryListing {
                    guard initialBuild, !foundFiles, let database else { return session.listing(for: job, refreshOwner: !initialBuild) }
                    return session.listing(for: job) { entries in
                        // ScanWorker already validates each emitted chunk. Let a
                        // very large first directory become searchable while
                        // the rest is still being read. Its root stays pending.
                        let files = Array(entries.lazy.filter { $0.kind != "文件夹" }.prefix(256))
                        guard !files.isEmpty, Set(files.map(\.path)).count == files.count else { return false }
                        var wrote = false
                        do {
                            try current.withActive {
                                wrote = try database.beginFreshDirectory(DirectoryListing(job: job), firstPage: files)
                            }
                        } catch { return false } // Normal complete listing retries the write.
                        if wrote {
                            foundFiles = true
                            self.publishBuildPage(token: current, hasFiles: true)
                        }
                        return wrote
                    }
                }
                while let job = jobs.next(token: current) {
                    if !initialBuild, let database, !job.names.isEmpty,
                       let changes = session.changes(for: job) {
                        var outcome = IndexDatabase.DeltaResult.rescan
                        do {
                            try current.withActive { outcome = try database.applyChanges(job, changes) }
                            // A small directory is cheaper to rescan. For larger ones
                            // limit both the number of reads and total time waiting.
                            let deadline = (changes.directCount ?? 0) >= 2048
                                ? DispatchTime.now() + .milliseconds(85) : .now()
                            var previous = job
                            for _ in 0..<2 {
                                guard outcome == .countMismatch,
                                      let retry = updatedJob(previous, token: current, waitUntil: deadline),
                                      let merged = session.changes(for: retry) else { break }
                                try current.withActive { outcome = try database.applyChanges(retry, merged) }
                                previous = retry
                            }
                        } catch {
                            // The transaction rolled back. Retry through the ordinary
                            // directory diff, including its checkpoint/error handling.
                        }
                        if outcome == .applied {
                            _ = commit(job: job, entries: [], children: [], identities: [:], errors: [],
                                       failed: false, databaseFailed: false, databaseChildren: [], token: current)
                            jobs.complete(children: [])
                            continue
                        }
                    }
                    let first = listing(job)
                    var batch = [first]
                    // Publish the first files promptly. Afterwards coalesce small
                    // siblings without ever waiting for work that we must enqueue.
                    if initialBuild, database != nil, !firstJob {
                        let deadline = ProcessInfo.processInfo.systemUptime + 0.05
                        var items = first.entries.count
                        while items < 512, batch.count < 32, ProcessInfo.processInfo.systemUptime < deadline,
                              let next = jobs.next(token: current, wait: false) {
                            let listing = listing(next)
                            batch.append(listing)
                            items += listing.entries.count
                        }
                    }
                    firstJob = false
                    var changed: Set<String>?
                    var failure: String?
                    if let database {
                        do {
                            if initialBuild {
                                try writeBuildBatch(batch, database: database, token: current)
                                changed = []
                            } else {
                                try current.withActive {
                                    if first.failed {
                                        try database.replaceScanErrors(path: job.path, errors: first.errors, interrupted: first.interrupted,
                                                                       recursive: job.recursive)
                                    } else {
                                        changed = try database.replaceDirectory(path: job.path, entries: first.entries,
                                                                                children: first.identities, errors: first.errors,
                                                                                directoryDates: first.directoryDates,
                                                                                resumingTree: recovering[job.path] == true)
                                    }
                                }
                            }
                        } catch {
                            failure = error.localizedDescription
                        }
                    }
                    for item in batch {
                        let errors = failure.map { item.errors + ["\(item.job.path)：\($0)"] } ?? item.errors
                        let next = commit(job: item.job, entries: item.entries, children: item.children, identities: item.identities,
                                          errors: errors, failed: item.failed || failure != nil, databaseFailed: failure != nil,
                                          databaseChildren: changed, token: current)
                        if initialBuild {
                            lock.lock()
                            if !current.cancelled, let progress = initialJobs[item.job.root.path] {
                                initialJobs[item.job.root.path] = (progress.remaining - 1 + next.count, progress.completed + 1)
                            }
                            lock.unlock()
                            if !foundFiles, failure == nil, item.entries.contains(where: { $0.kind != "文件夹" }) {
                                foundFiles = true
                                publishBuildPage(token: current, hasFiles: true, newRevision: false)
                            }
                        }
                        jobs.complete(children: next)
                    }
                }
            }
        }
        group.notify(queue: .global(qos: .utility)) { [self] in
            var indexFailure: String?
            if initialBuild, let database {
                do { try current.withActive { try database.finishBuildIndexes() } }
                catch { indexFailure = error.localizedDescription }
            }
            let state = current.cancelled ? nil : try? database?.scanState(restoring: initialBuild)
            let refreshedErrors = state?.errors
            lock.lock()
            guard !current.cancelled else { lock.unlock(); return }
            if let state { interruptedScans = state.interrupted }
            if let refreshedErrors, !databaseWriteFailed { durableErrors = refreshedErrors }
            if let indexFailure {
                databaseWriteFailed = true
                durableErrors[""] = ["本地索引错误：" + indexFailure]
            }
            if initialBuild { firstFilesHandler = nil }
            scanning = false; revision += 1
            let checkpoint = pendingEventID
            var compact = false
            let wasBuilding = databaseBuildInProgress
            if needsRebuild || !dirty.isEmpty {
                enqueueChanges(current)
            } else {
                databaseBuildInProgress = false
                if let database {
                    do {
                        if failedWrites.isEmpty && indexFailure == nil {
                            try database.finishUpdate(checkpoint: checkpoint, complete: wasBuilding || databaseWriteFailed,
                                                      scheduleCompaction: wasBuilding)
                            if databaseWriteFailed {
                                durableErrors = refreshedErrors ?? durableErrors
                                durableErrors.removeValue(forKey: "")
                                databaseWriteFailed = false
                            }
                            committedEventID = checkpoint
                            compact = wasBuilding
                        } else { try database.invalidateCache() }
                    } catch {
                        databaseWriteFailed = true
                        durableErrors[""] = ["本地索引错误：" + error.localizedDescription]
                        try? database.invalidateCache()
                    }
                } else {
                    committedEventID = checkpoint
                }
                scheduleRepair(current)
            }
            lock.unlock()
            if compact && !current.cancelled { database?.compactAfterBuild() }
        }
    }

    private func commit(job: DirectoryJob, entries: [FileEntry], children: Set<String>, identities: [String: DirectoryIdentity],
                        errors: [String], failed: Bool, databaseFailed: Bool,
                        databaseChildren: Set<String>?, token current: ScanToken) -> [DirectoryJob] {
        let pages = database == nil ? stride(from: 0, to: entries.count, by: 1024).map { start in
            SearchPage(entries: Array(entries[start..<min(start + 1024, entries.count)]))
        } : []
        lock.lock(); defer { lock.unlock() }
        guard !current.cancelled else { return [] }
        if database != nil {
            if databaseFailed {
                databaseWriteFailed = true
                failedWrites[job.path] = job.recursive || failedWrites[job.path] == true
            } else if !failed && job.names.isEmpty {
                failedWrites.removeValue(forKey: job.path)
            }
            durableErrors[job.path] = errors.isEmpty ? nil : errors
            revision += 1
            guard !failed, let databaseChildren else { return [] }
            let next = job.recursive ? children : databaseChildren
            return next.sorted().map { DirectoryJob(path: $0, root: job.root, recursive: true) }
        }
        let old = records[job.path]
        func remove(_ path: String) {
            if let previous = records.removeValue(forKey: path) {
                count -= previous.count; errorCount -= previous.errors.count
            }
        }
        let outdated = old?.childPaths.filter { !children.contains($0) || old?.children[$0] != identities[$0] } ?? []
        if !outdated.isEmpty {
            let prefixes = outdated.map { $0 + "/" }
            for path in Array(records.keys) where outdated.contains(path) || prefixes.contains(where: { path.hasPrefix($0) }) { remove(path) }
        }
        remove(job.path)
        records[job.path] = Record(pages: failed ? [] : pages, count: failed ? 0 : entries.count,
                                   children: failed ? [:] : identities, childPaths: failed ? [] : children, errors: errors)
        count += failed ? 0 : entries.count; errorCount += errors.count; revision += 1; pagesDirty = true
        if failed { return [] }
        return children.sorted().filter { job.recursive || old?.childPaths.contains($0) != true || old?.children[$0] != identities[$0] }
            .map { DirectoryJob(path: $0, root: job.root, recursive: true) }
    }

    public static func uniqueRoots(_ roots: [URL]) -> [URL] {
        var result: [URL] = []
        for url in roots.map(canonicalRoot).sorted(by: { $0.path.count < $1.path.count }) {
            if !result.contains(where: { $0.path == url.path || $0.path == "/" || url.path.hasPrefix($0.path + "/") }) { result.append(url) }
        }
        return result
    }

    // Foundation may abbreviate /private/var to /var while enumeration returns
    // physical paths. realpath keeps scope de-duplication and result paths aligned.
    public static func canonicalRoot(_ url: URL) -> URL {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }
}
