import Foundation
import CSQLite

// Candidate selection stays independent of scoring. Smaller values sort first.
final class NameRelevance {
    let words: [String]
    let needle: String
    let phonetic: Bool
    init(_ text: String) {
        needle = text
        words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        phonetic = text.utf8.count >= 2 && text.utf8.allSatisfy { (97...122).contains($0) }
    }

    // A time window cannot rule out older, tighter matches in these groups.
    var needsFullRanking: Bool { words.count > 1 || phonetic }

    func textRank(_ name: String, _ spelling: String) -> Int {
        if words.count > 1 { return phraseRank(name) }
        if needle.isEmpty || name == needle { return 0 }
        if name.hasPrefix(needle) {
            return name.lastIndex(of: ".").map { name[..<$0] == needle } == true ? 0 : 1
        }
        if name.contains(needle) { return 2 }
        return phonetic ? spellingRank(spelling) : 3
    }

    // The index stores Chinese syllables followed by initials, separated by a space.
    func spellingRank(_ spelling: String) -> Int {
        var best = 300
        for form in spelling.split(separator: " ") {
            if form == needle { return 3 }
            if form.hasPrefix(needle) { return 4 }
            if let position = form.range(of: needle, options: .literal)?.lowerBound {
                best = min(best, 5 + form.utf8.distance(from: form.startIndex, to: position))
            }
        }
        return best
    }

    private func phraseRank(_ name: String) -> Int {
        // Scan forward once. For each following token use the latest preceding
        // occurrence, so a repeated first word cannot mask a tighter phrase.
        var cursor = name.startIndex
        var gap = 0
        var previous: Range<String.Index>?
        for (i, word) in words.enumerated() {
            guard let hit = name.range(of: word, options: .literal, range: cursor..<name.endIndex) else {
                return words.allSatisfy { name.contains($0) } ? 600 : 601
            }
            if let previous {
                let between = previous.upperBound..<hit.lowerBound
                let last = name.range(of: words[i-1], options: [.backwards, .literal], range: between)
                gap += name.distance(from: last?.upperBound ?? cursor, to: hit.lowerBound)
            }
            cursor = hit.upperBound
            previous = hit
        }
        return min(gap, 255) * 2 + (name.hasPrefix(words[0]) ? 0 : 1)
    }

    static func register(_ db: OpaquePointer) throws {
        // Only nonliteral spellings and compound queries cross this boundary.
        let code = sqlite3_create_function_v2(db, "filesight_detail_rank", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC,
            nil, { ctx, _, args in
                guard let args, let value = sqlite3_value_text(args[0]) else { return }
                let scorer: NameRelevance
                if let cached = sqlite3_get_auxdata(ctx, 1) {
                    scorer = Unmanaged<NameRelevance>.fromOpaque(cached).takeUnretainedValue()
                } else {
                    guard let query = sqlite3_value_text(args[1]) else { return }
                    scorer = NameRelevance(String(cString: query))
                    sqlite3_set_auxdata(ctx, 1, Unmanaged.passRetained(scorer).toOpaque()) {
                        if let p = $0 { Unmanaged<NameRelevance>.fromOpaque(p).release() }
                    }
                }
                let text = String(cString: value)
                sqlite3_result_int(ctx, Int32(scorer.phonetic ? scorer.spellingRank(text) : scorer.phraseRank(text)))
            }, nil, nil, nil)
        guard code == SQLITE_OK else { throw IndexDatabaseError.sqlite(code: code, message: "无法注册名称匹配排序") }
    }
}
