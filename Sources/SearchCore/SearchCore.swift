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
        self.name = URL(fileURLWithPath: path).lastPathComponent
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
        self.name = URL(fileURLWithPath: path).lastPathComponent
        self.modified = modified
        self.created = created
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.searchableName = searchableName
        self.searchablePhonetic = searchablePhonetic
        self.searchableText = searchableText
    }

    public static func normalize(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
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
        var syllables: [String] = []
        for character in text {
            guard let scalar = character.unicodeScalars.first(where: isCJK) else { continue }
            let syllable = PinyinCache.value(for: scalar)
            if !syllable.isEmpty { syllables.append(syllable) }
        }
        guard !syllables.isEmpty else { return "" }
        let compact = syllables.joined()
        let initials = syllables.compactMap(\.first).map(String.init).joined()
        return [compact, initials].joined(separator: " ")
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
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? URL(fileURLWithPath: path).lastPathComponent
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
    private var dirty: Set<String> = []
    private var needsRebuild = false
    private var watcher: FolderEvents?
    private var token = ScanToken()
    private let workerURL: URL
    private let timeout: TimeInterval
    private let database: IndexDatabase?
    private var pendingEventID: UInt64 = 0
    private var firstFilesHandler: (() -> Void)?
    private var initialJobs: [String: (remaining: Int, completed: Int)] = [:]
    private var databaseBuildInProgress = false
    private var databaseWriteFailed = false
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
        let previousWatcher = watcher
        watcher = nil
        roots = []; records = [:]; cachedPages = []; pagesDirty = false
        count = 0; errorCount = 0; durableErrors = [:]; dirty = []; needsRebuild = false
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
        lock.lock()
        token.cancel()
        let current = ScanToken()
        token = current
        let initialPaths: Set<String>
        databasePreparationError = nil
        do { initialPaths = try database?.prepareForScan(roots: selected, forceRebuild: forceRebuild) ?? Set(selected.map(\.path)) }
        catch {
            databasePreparationError = "本地索引错误：" + error.localizedDescription
            initialPaths = []
        }
        let ready = databasePreparationError == nil
        let restoredErrors = ready ? (try? database?.scanErrors()) ?? [:] : [:]
        let checkpoint = ready ? database?.checkpoint ?? 0 : 0
        let currentEventID = FolderEvents.currentEventID
        let previousWatcher = watcher
        watcher = nil
        roots = selected
        records = [:]; cachedPages = []; pagesDirty = false; count = 0; errorCount = 0; durableErrors = restoredErrors
        dirty = []; needsRebuild = false; watchFailed = false
        pendingEventID = checkpoint > 0 ? checkpoint : currentEventID
        initialJobs = Dictionary(uniqueKeysWithValues: initialPaths.map { ($0, (remaining: 1, completed: 0)) })
        firstFilesHandler = initialPaths.isEmpty ? nil : onFirstFiles
        databaseBuildInProgress = !initialPaths.isEmpty
        databaseWriteFailed = false
        scanning = databaseBuildInProgress; revision += 1
        lock.unlock()
        withExtendedLifetime(previousWatcher) {}
        guard ready, !selected.isEmpty else { return }

        // Start monitoring before scanning so changes during the initial pass
        // are queued and applied after it finishes.
        if watch {
            let events = FolderEvents { [weak self, current] paths, uncertain, eventID in
                self?.invalidate(paths: paths, uncertain: uncertain, eventID: eventID, token: current)
            }
            let since = checkpoint > 0 ? checkpoint : UInt64(kFSEventStreamEventIdSinceNow)
            let started = events.start(paths: selected.map(\.path), since: since)
            lock.lock()
            if !current.cancelled {
                if started { watcher = events } else { watchFailed = true; revision += 1 }
            }
            lock.unlock()
        }
        if !initialPaths.isEmpty {
            let jobs = selected.filter { initialPaths.contains($0.path) }
                .map { DirectoryJob(path: $0.path, root: $0, recursive: true) }
            schedule(jobs, token: current, parallelism: 4, initialBuild: true)
        }
    }

    private func invalidate(paths: [String], uncertain: Bool, eventID: UInt64, token current: ScanToken) {
        lock.lock()
        guard !current.cancelled else { lock.unlock(); return }
        pendingEventID = max(pendingEventID, eventID)
        if uncertain { needsRebuild = true }
        for path in paths {
            if let root = roots.first(where: { $0.contains(path) }) {
                // File events refer to either a file or a directory. Refresh
                // its parent listing; new directory identities trigger a walk.
                dirty.insert(path == root.path ? path : (path as NSString).deletingLastPathComponent)
            }
        }
        if dirty.count > 4096 { dirty = []; needsRebuild = true }
        let jobs = scanning ? [] : takePending()
        lock.unlock()
        if !jobs.isEmpty { schedule(jobs, token: current, parallelism: 1) }
    }

    // Called with lock held.
    private func takePending() -> [DirectoryJob] {
        let jobs: [DirectoryJob]
        if needsRebuild {
            jobs = roots.map { DirectoryJob(path: $0.path, root: $0, recursive: true) }
        } else {
            jobs = dirty.sorted { $0.count < $1.count }.compactMap { path in
                roots.first(where: { $0.contains(path) }).map { DirectoryJob(path: path, root: $0, recursive: false) }
            }
        }
        dirty = []; needsRebuild = false
        if !jobs.isEmpty { scanning = true; revision += 1 }
        return jobs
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
            guard item.entries.count > 1024 else { small.append(item); continue }
            var seen = Set<String>()
            var first: [FileEntry] = []
            var rest: [FileEntry] = []
            for entry in item.entries where seen.insert(entry.path).inserted {
                if first.count < 256 && entry.kind != "文件夹" { first.append(entry) }
                else { rest.append(entry) }
            }
            guard !first.isEmpty else { small.append(item); continue }
            var fresh = false
            try current.withActive { fresh = try database.beginFreshDirectory(item, firstPage: first) }
            guard fresh else { small.append(item); continue }
            publishBuildPage(token: current, hasFiles: true)
            for offset in stride(from: 0, to: rest.count, by: 2048) {
                guard !current.cancelled else { return }
                let page = rest[offset..<min(offset + 2048, rest.count)]
                try current.withActive { try database.appendBuildPage(page, to: item.job.path) }
                publishBuildPage(token: current, hasFiles: false)
            }
        }
        if !small.isEmpty { try current.withActive { try database.replaceBuildBatch(small) } }
    }

    private func schedule(_ initial: [DirectoryJob], token current: ScanToken, parallelism: Int, initialBuild: Bool = false) {
        let jobs = DirectoryJobs(initial)
        let group = DispatchGroup()
        for _ in 0..<parallelism {
            group.enter()
            DispatchQueue.global(qos: .utility).async { [self] in
                let session = ScanWorkerSession(executable: workerURL, timeout: timeout, token: current)
                defer { session.stop(); group.leave() }
                var foundFiles = false
                var firstJob = true
                while let job = jobs.next(token: current) {
                    let first = session.listing(for: job)
                    var batch = [first]
                    // Publish the first files promptly. Afterwards coalesce small
                    // siblings without ever waiting for work that we must enqueue.
                    if initialBuild, database != nil, !firstJob {
                        let deadline = ProcessInfo.processInfo.systemUptime + 0.05
                        var items = first.entries.count
                        while items < 512, batch.count < 32, ProcessInfo.processInfo.systemUptime < deadline,
                              let next = jobs.next(token: current, wait: false) {
                            let listing = session.listing(for: next)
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
                                        try database.replaceScanErrors(path: job.path, errors: first.errors)
                                    } else {
                                        changed = try database.replaceDirectory(path: job.path, entries: first.entries,
                                                                                children: first.identities, errors: first.errors)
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
            let refreshedErrors: [String: [String]]?
            if let database, !current.cancelled { refreshedErrors = try? database.scanErrors() }
            else { refreshedErrors = nil }
            lock.lock()
            guard !current.cancelled else { lock.unlock(); return }
            if let refreshedErrors, !databaseWriteFailed { durableErrors = refreshedErrors }
            if initialBuild { firstFilesHandler = nil }
            scanning = false; revision += 1
            let pending = takePending()
            let checkpoint = pendingEventID
            let wasBuilding = databaseBuildInProgress
            let databaseValid = !databaseWriteFailed
            if pending.isEmpty {
                databaseBuildInProgress = false
                if let database {
                    do {
                        if databaseValid { try database.finishUpdate(checkpoint: checkpoint, complete: wasBuilding) }
                        else { try database.invalidateCache() }
                    } catch {
                        durableErrors[""] = ["本地索引错误：" + error.localizedDescription]
                        try? database.invalidateCache()
                    }
                }
            }
            lock.unlock()
            if !pending.isEmpty { schedule(pending, token: current, parallelism: 1) }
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
            if databaseFailed { databaseWriteFailed = true }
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
