import Foundation
import Darwin

public enum SearchOrder: Int, CaseIterable, Codable { case relevance, modified, created, kind, name, size }

public final class SearchCancellation {
    private let lock = NSLock()
    private var stopped = false
    public init() {}
    public func cancel() { lock.lock(); stopped = true; lock.unlock() }
    public var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}

public struct QuickSearchResult {
    public let rows: [FileEntry]
    public let total: Int
    public let milliseconds: Double
    public let isComplete: Bool
    public let typeCounts: FileTypeCounts?
}

public enum QuickSearch {
    private struct Match { let entry: FileEntry; let rank: Int }

    private static func before(_ a: Match, _ b: Match, order: SearchOrder, ascending: Bool) -> Bool {
        let x = a.entry, y = b.entry
        switch order {
        case .relevance:
            if a.rank != b.rank { return a.rank < b.rank }
            if x.modified != y.modified { return x.modified > y.modified }
        case .modified:
            if x.modified != y.modified { return ascending ? x.modified < y.modified : x.modified > y.modified }
        case .created:
            if x.created != y.created { return ascending ? x.created < y.created : x.created > y.created }
        case .kind:
            if x.kind != y.kind { return ascending ? x.kind < y.kind : x.kind > y.kind }
            if x.modified != y.modified { return x.modified > y.modified }
        case .size:
            if x.sizeBytes != y.sizeBytes {
                guard let left = x.sizeBytes else { return false }
                guard let right = y.sizeBytes else { return true }
                return ascending ? left < right : left > right
            }
            if x.modified != y.modified { return x.modified > y.modified }
        case .name:
            if x.searchableName != y.searchableName {
                let comparison = FileNameOrder.compare(x.searchableName, y.searchableName)
                if comparison != 0 { return ascending ? comparison < 0 : comparison > 0 }
                return x.path.utf8.lexicographicallyPrecedes(y.path.utf8)
            }
        }
        if x.searchableName != y.searchableName { return x.searchableName < y.searchableName }
        return x.path < y.path
    }

    /// Counts every match but sorts only the requested page prefix. A max heap
    /// keeps the worst retained item at its root: O(N log page), not O(N log N).
    /// Increasing limit exposes every match; nothing is excluded from the index.
    public static func search(chunks: [[FileEntry]], query: String, order: SearchOrder, ascending: Bool, limit: Int,
                              cancellation: SearchCancellation = SearchCancellation(), timeLimit: TimeInterval? = nil,
                              progress: ((QuickSearchResult) -> Void)? = nil) -> QuickSearchResult? {
        if cancellation.cancelled { return nil }
        return search(pages: chunks.map { SearchPage(entries: $0) }, parsed: .parse(query), order: order, ascending: ascending,
                      limit: limit, cancellation: cancellation, timeLimit: timeLimit, progress: progress)
    }

    public static func search(pages: [SearchPage], query: String, order: SearchOrder, ascending: Bool, limit: Int,
                              cancellation: SearchCancellation = SearchCancellation(), timeLimit: TimeInterval? = nil,
                              progress: ((QuickSearchResult) -> Void)? = nil) -> QuickSearchResult? {
        search(pages: pages, parsed: .parse(query), order: order, ascending: ascending, limit: limit,
               cancellation: cancellation, timeLimit: timeLimit, progress: progress)
    }

    public static func search(pages: [SearchPage], parsed: ParsedSearchQuery, order: SearchOrder, ascending: Bool, limit: Int,
                              cancellation: SearchCancellation = SearchCancellation(), timeLimit: TimeInterval? = nil,
                              progressInterval: TimeInterval = 0.15,
                              spellingFallback: Bool = false,
                              collectTypeCounts: Bool = false,
                              progress: ((QuickSearchResult) -> Void)? = nil) -> QuickSearchResult? {
        let started = ProcessInfo.processInfo.systemUptime
        let needle = FileEntry.normalize(parsed.text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.contains("\0"), limit > 0, !needle.isEmpty || parsed.hasFilters else {
            return QuickSearchResult(rows: [], total: 0, milliseconds: 0, isComplete: true,
                                     typeCounts: collectTypeCounts ? FileTypeCounts() : nil)
        }
        let tokens = needle.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let alternatives = spellingFallback ? SpellingFallback.adjacentSwaps(for: needle).map { Array($0.utf8CString) } : []
        if spellingFallback && alternatives.isEmpty {
            return QuickSearchResult(rows: [], total: 0, milliseconds: 0, isComplete: true, typeCounts: nil)
        }
        let relevance = NameRelevance(needle)
        let closeKinds = parsed.closeKinds
        let mask = NameFingerprint(words: tokens)
        let words = tokens.map { Array($0.utf8CString) }
        let names = spellingFallback ? [] : [parsed.filenameAlternative].compactMap { $0 } + parsed.scopedNameMatches
        let nameMatches = names.map { query in
            let words = FileEntry.normalize(query.text).split(whereSeparator: \.isWhitespace).map(String.init)
            return (query, words, NameFingerprint(words: words), query.matchingKinds(includingSelection: !collectTypeCounts))
        }
        let visibleKinds = parsed.visibleKinds
        let candidateKinds = parsed.matchingKinds(includingSelection: !collectTypeCounts)
        var typeCounts = collectTypeCounts ? FileTypeCounts() : nil
        var heap: [Match] = []
        heap.reserveCapacity(min(limit, 4096))
        var total = 0, visited = 0
        var complete = true
        var lastProgress = started
        let deadline = timeLimit.map { started + max(0, $0) }
        func better(_ a: Match, _ b: Match) -> Bool { before(a, b, order: order, ascending: ascending) }
        func result(isComplete: Bool) -> QuickSearchResult {
            QuickSearchResult(rows: heap.sorted(by: better).map(\.entry), total: total,
                              milliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1000,
                              isComplete: isComplete, typeCounts: isComplete ? typeCounts : nil)
        }
        pageLoop: for page in pages {
            for offset in page.entries.indices {
                visited += 1
                if visited & 255 == 0 {
                    if cancellation.cancelled { return nil }
                    if let deadline, ProcessInfo.processInfo.systemUptime >= deadline {
                        complete = false
                        break pageLoop
                    }
                }
                let candidate = spellingFallback || page.fingerprints[offset].canContain(mask)
                if !candidate && nameMatches.isEmpty { continue }
                let entry = page.entries[offset]
                // Both sides are normalized Unicode. UTF-8 literal matching is
                // equivalent here and avoids Foundation's per-record search
                // machinery. POSIX filenames cannot contain a NUL byte.
                let matches = candidate && parsed.matches(entry, kinds: candidateKinds) && entry.searchableText.withCString { name in
                    if spellingFallback {
                        return alternatives.contains { word in word.withUnsafeBufferPointer { strstr(name, $0.baseAddress!) != nil } }
                    }
                    return words.allSatisfy { word in word.withUnsafeBufferPointer { strstr(name, $0.baseAddress!) != nil } }
                }
                if !matches {
                    guard nameMatches.contains(where: { query, words, mask, kinds in
                        page.fingerprints[offset].canContain(mask) &&
                        words.allSatisfy { entry.searchableName.contains($0) } &&
                        query.matches(entry, kinds: kinds)
                    }) else { continue }
                }
                if collectTypeCounts {
                    typeCounts?.add(1, kind: entry.kind)
                    if !visibleKinds.contains(entry.kind) { continue }
                }
                total += 1
                let rank: Int
                if order == .relevance {
                    let formatRank = parsed.preferredKind.map { entry.kind == $0 ? 0 : (closeKinds.contains(entry.kind) ? 1 : 2) } ?? 0
                    rank = formatRank * 1000 + relevance.textRank(entry.searchableName, entry.searchablePhonetic)
                } else { rank = 0 }
                let match = Match(entry: entry, rank: rank)
                if heap.count < limit {
                    heap.append(match)
                    var child = heap.count - 1
                    while child > 0 {
                        let parent = (child - 1) / 2
                        if !better(heap[parent], heap[child]) { break }
                        heap.swapAt(parent, child); child = parent
                    }
                } else if better(match, heap[0]) {
                    heap[0] = match
                    var parent = 0
                    while parent * 2 + 1 < heap.count {
                        var child = parent * 2 + 1
                        if child + 1 < heap.count && better(heap[child], heap[child + 1]) { child += 1 }
                        if !better(heap[parent], heap[child]) { break }
                        heap.swapAt(parent, child); parent = child
                    }
                }
            }
            let now = ProcessInfo.processInfo.systemUptime
            if let progress, now - lastProgress >= progressInterval {
                progress(result(isComplete: false))
                lastProgress = now
            }
        }
        guard !cancellation.cancelled else { return nil }
        return result(isComplete: complete)
    }
}
