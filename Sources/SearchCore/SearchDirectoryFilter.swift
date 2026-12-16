import Foundation

/// Direct files inherit their owner's match. A folder can also match its own
/// name. Flattened rows must use the actual path, not the scan owner's path.
struct SearchDirectoryFilter {
    private enum Match { case outside, inside, excluded }
    private let needle: String?
    private let excluded: Set<String>
    private let requiresNonASCII: Bool
    private var ancestors: [(prefix: [UInt8], state: Match)] = []
    private var owners: [Int64: Match] = [:]
    private var accepted: [Int64] = []
    private var rejected: [Int64] = []
    private var additions: [Int64] = []
    private var removals: [Int64] = []

    init(_ query: ParsedSearchQuery) {
        needle = query.folder?.lowercased()
        excluded = Set(query.excludedFolders)
        requiresNonASCII = (needle?.utf8.contains { $0 >= 128 } ?? true) &&
            excluded.allSatisfy { $0.utf8.contains { $0 >= 128 } }
    }

    private func descend(_ parent: Match, _ bytes: UnsafeBufferPointer<UInt8>) -> Match {
        if parent == .excluded || (parent == .inside && excluded.isEmpty) { return parent }
        if requiresNonASCII && bytes.allSatisfy({ $0 < 128 }) { return parent }
        let name = String(decoding: bytes, as: UTF8.self).lowercased()
        if excluded.contains(name) { return .excluded }
        if let needle, name.contains(needle) { return .inside }
        return parent
    }

    // Binary path order usually puts parents first. Keep just the ancestor
    // stack, and check every remaining component when a parent is missing.
    mutating func addDirectory(id: Int64, path: UnsafeBufferPointer<UInt8>) {
        while let previous = ancestors.last, !path.starts(with: previous.prefix) {
            ancestors.removeLast()
        }
        let offset = ancestors.last?.prefix.count ?? 0
        var state = ancestors.last?.state ?? (needle == nil ? Match.inside : .outside)
        var start = offset
        for end in offset..<path.count where path[end] == 47 {
            if start < end { state = descend(state, UnsafeBufferPointer(rebasing: path[start..<end])) }
            start = end + 1
        }
        if start < path.count { state = descend(state, UnsafeBufferPointer(rebasing: path[start...])) }
        var prefix = [UInt8]()
        prefix.reserveCapacity(path.count + 1)
        prefix.append(contentsOf: path)
        prefix.append(47)
        ancestors.append((prefix, state))
        owners[id] = state
        if state == .inside { accepted.append(id) } else { rejected.append(id) }
    }

    mutating func addFolder(id: Int64, owner: Int64, name: UnsafeBufferPointer<UInt8>) {
        guard let parent = owners[owner] else { return }
        record(id, parent, descend(parent, name))
    }

    mutating func addOverride(id: Int64, owner: Int64, path: String, isFolder: Bool) {
        guard let parent = owners[owner] else { return }
        let bytes = path.utf8
        let end = isFolder ? bytes.endIndex : bytes.lastIndex(of: 47) ?? bytes.startIndex
        let actual = String(decoding: bytes[..<end], as: UTF8.self)
        let state: Match
        if excluded.contains(where: { ParsedSearchQuery.pathContainsFolder(actual, $0) }) { state = .excluded }
        else if let needle, !ParsedSearchQuery.pathContainsFolder(actual, needle, partial: true) { state = .outside }
        else { state = .inside }
        record(id, parent, state)
    }

    private mutating func record(_ id: Int64, _ parent: Match, _ state: Match) {
        if parent != .inside && state == .inside { additions.append(id) }
        if parent == .inside && state != .inside { removals.append(id) }
    }

    // Bind the smaller side. Never store paths in the reusable SQL plan.
    func selection() -> Selection {
        let inverse = rejected.count < accepted.count
        return Selection(inverse: inverse, directories: inverse ? rejected : accepted,
                         extra: inverse ? removals : additions, omitted: inverse ? additions : removals)
    }

    struct Selection {
        let inverse: Bool
        let directories: [Int64]
        let extra: [Int64]
        let omitted: [Int64]

        var storageCost: Int { (directories.capacity + extra.capacity + omitted.capacity) * MemoryLayout<Int64>.stride }
        var matchesEverything: Bool { inverse && directories.isEmpty && extra.isEmpty }

        func itemIDs(bind: (String) -> Void) -> String {
            func values(_ ids: [Int64]) -> String {
                bind("[" + ids.map(String.init).joined(separator: ",") + "]")
                return "SELECT value FROM json_each(?)"
            }
            var sql = "SELECT id FROM items WHERE dir_id IN (" + values(directories) + ")"
            if !omitted.isEmpty { sql += " AND id NOT IN (" + values(omitted) + ")" }
            if !extra.isEmpty { sql += " UNION ALL " + values(extra) }
            return sql
        }
    }
}
