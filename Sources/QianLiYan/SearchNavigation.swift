import AppKit
import SearchCore

/// One entry per deliberate navigation, never per typed character. Not persisted.
struct SearchLocation {
    let criteria: SavedSearch.Criteria
    let grid: Bool
    let limit: Int
    let selected: PathSelection
    let offset: CGFloat
}

// Encode independent blocks so neither saving nor cancelling a restore
// requires a second, contiguous copy of every path. POSIX paths exclude NUL.
enum PathSelection {
    case small(Set<String>)
    case compressed([NSData], count: Int)

    init(_ paths: [String]) {
        self.init(paths, count: paths.count)
    }

    init(rows: [LauncherResult], indexes: IndexSet) {
        let valid = indexes.intersection(IndexSet(integersIn: rows.indices))
        self.init(valid.lazy.map { rows[$0].path }, count: valid.count)
    }

    private init<C: Collection>(_ paths: C, count: Int) where C.Element == String {
        guard count >= 256 else { self = .small(Set(paths)); return }
        var blocks = [NSData]()
        var bytes = [UInt8]()
        bytes.reserveCapacity(65536)
        for path in paths {
            bytes.append(contentsOf: path.utf8)
            bytes.append(0)
            if bytes.count >= 65536 {
                guard let block = Self.pack(bytes) else { self = .small(Set(paths)); return }
                blocks.append(block)
                bytes.removeAll(keepingCapacity: true)
            }
        }
        if !bytes.isEmpty {
            guard let block = Self.pack(bytes) else { self = .small(Set(paths)); return }
            blocks.append(block)
        }
        self = .compressed(blocks, count: count)
    }

    private static func pack(_ bytes: [UInt8]) -> NSData? {
        autoreleasepool { try? (Data(bytes) as NSData).compressed(using: .lz4) }
    }

    // A partial selection must never escape an interrupted traversal.
    private func visit(_ token: SearchCancellation?, _ consume: (String) -> Bool) -> Bool {
        switch self {
        case .small(let paths):
            for path in paths where !consume(path) { return false }
        case .compressed(let blocks, let count):
            var seen = 0
            for block in blocks {
                guard token?.cancelled != true else { return false }
                let complete = autoreleasepool { () -> Bool in
                    guard let raw = try? block.decompressed(using: .lz4) else { return false }
                    return (raw as Data).withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                        let bytes = buffer.bindMemory(to: UInt8.self)
                        var start = 0
                        while start < bytes.count {
                            if seen % 128 == 0 && token?.cancelled == true { return false }
                            guard let end = bytes[start...].firstIndex(of: 0),
                                  consume(String(decoding: bytes[start..<end], as: UTF8.self)) else { return false }
                            start = end + 1
                            seen += 1
                        }
                        return true
                    }
                }
                guard complete else { return false }
            }
            return seen == count
        }
        return true
    }

    var paths: Set<String> {
        if case .small(let paths) = self { return paths }
        var result = Set<String>()
        return visit(nil) { result.insert($0); return true } ? result : []
    }

    func indexes(for update: SearchRequest.Update, apps: [ApplicationEntry],
                 cancellation: SearchCancellation) -> IndexSet? {
        let files: [FileEntry]
        switch update {
        case .page(let page) where page.offset == 0: files = page.rows
        case .memory(let output, final: true): files = output.rows
        default: return nil
        }
        return indexes(apps: apps, files: files, cancellation: cancellation)
    }

    func indexes(apps: [ApplicationEntry], files: [FileEntry], cancellation: SearchCancellation) -> IndexSet? {
        guard !cancellation.cancelled else { return nil }
        let total = apps.count + files.count
        func path(_ i: Int) -> String { i < apps.count ? apps[i].path : files[i - apps.count].path }
        var matches = IndexSet()
        guard total > 0 else { return matches }
        switch self {
        case .small(let wanted):
            guard !wanted.isEmpty else { return matches }
            for i in 0..<total {
                if i % 128 == 0 && cancellation.cancelled { return nil }
                if wanted.contains(path(i)) {
                    matches.insert(i)
                    if matches.count == wanted.count { break }
                }
            }
        case .compressed(_, let count):
            // For sparse selections bound the lookup by the smaller side.
            if count < total / 4 {
                var wanted = Set<String>()
                guard visit(cancellation, { wanted.insert($0); return true }) else { return nil }
                return Self.small(wanted).indexes(apps: apps, files: files, cancellation: cancellation)
            }
            // A stable selection is a subsequence of the new results. If a
            // path moved or disappeared, index the existing strings just once.
            var next = 0
            var positions = [String: Int]()
            let complete = visit(cancellation) { saved in
                if positions.isEmpty {
                    while next < total {
                        if next % 128 == 0 && cancellation.cancelled { return false }
                        let i = next
                        next += 1
                        if path(i) == saved { matches.insert(i); return true }
                    }
                    positions.reserveCapacity(total)
                    for i in 0..<total {
                        if i % 128 == 0 && cancellation.cancelled { return false }
                        positions[path(i)] = i
                    }
                }
                if let i = positions[saved] { matches.insert(i) }
                return true
            }
            guard complete else { return nil }
        }
        return cancellation.cancelled ? nil : matches
    }
}

enum ResultPaging {
    static let pageSize = 100

    static func needsNextPage(visible: CGRect, height: CGFloat) -> Bool {
        visible.height > 0 && visible.minY > 0 && height > visible.height &&
            height - visible.maxY <= visible.height
    }
}

extension ScanRoot {
    static func covering(_ folder: String, in roots: [ScanRoot], preferring current: String?) -> ScanRoot? {
        let candidates = roots.filter { $0.contains(folder) }
        return candidates.first { $0.path == current } ?? candidates.max { $0.path.count < $1.path.count }
    }
}

enum PathLookup {
    case found(FileEntry)
    case outsideRoots, excluded, unavailable

    // Only parse a single explicit local path. Never resolve hosts or interpret shell commands.
    static func path(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains("\0"), value.rangeOfCharacter(from: .newlines) == nil else { return nil }
        if value.count > 1, value.first == value.last, value.first == "\"" || value.first == "'" {
            value = String(value.dropFirst().dropLast())
        }
        if value.hasPrefix("~/") {
            value = LocalFiles.userHome.path + value.dropFirst()
        } else if value.lowercased().hasPrefix("file:") {
            guard let parts = URLComponents(string: value), parts.user == nil, parts.password == nil,
                  parts.port == nil, parts.query == nil, parts.fragment == nil,
                  ["", "localhost"].contains(parts.host?.lowercased() ?? "") else { return nil }
            value = parts.path
        }
        guard value.hasPrefix("/"), !value.hasPrefix("//"), !value.contains("\0"),
              value.rangeOfCharacter(from: .newlines) == nil else { return nil }
        let segments = value.split(separator: "/")
        guard !segments.contains("..") else { return nil }
        return "/" + segments.filter { $0 != "." }.joined(separator: "/")
    }

    static func resolve(_ path: String, roots: [String], excluded: [String]) -> Self {
        guard roots.contains(where: { path == $0 || path.hasPrefix($0 == "/" ? "/" : $0 + "/") }) else {
            return .outsideRoots
        }
        let item = LocalFiles.authorizedFile(at: path, roots: roots)
            ?? LocalFiles.authorizedFile(at: path, roots: roots, directory: true)
        guard let url = item?.url,
              let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey,
                                                             .isDirectoryKey, .fileSizeKey]) else { return .unavailable }
        let entry = FileEntry(url: url, values: values)
        return ParsedSearchQuery.parse("", excludedFolders: excluded).matches(entry) ? .found(entry) : .excluded
    }
}
