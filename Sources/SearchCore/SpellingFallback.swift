import Foundation

public enum SpellingFallback {
    /// Bound the work and keep short abbreviations literal. Each candidate is
    /// looked up by the existing index instead of scanning every filename.
    public static func adjacentSwaps(for input: String) -> [String] {
        let bytes = Array(FileEntry.normalize(input).utf8)
        guard (4...16).contains(bytes.count),
              bytes.allSatisfy({ (97...122).contains($0) }) else { return [] }
        return (0..<(bytes.count - 1)).compactMap { index in
            guard bytes[index] != bytes[index + 1] else { return nil }
            var swapped = bytes
            swapped.swapAt(index, index + 1)
            return String(decoding: swapped, as: UTF8.self)
        }
    }
}
