import Foundation
import CSQLite

// FTS5's trigram tokenizer cannot serve one- and two-character queries.
// Encode each whole grapheme or pair as a single ASCII word, including
// punctuation and emoji. Separate namespaces let ranking probe names alone.
enum ShortSearchKeys {
    private static let hex = Array("0123456789abcdef".utf8)
    private static let name: UInt8 = 110 // n
    private static let phonetic: UInt8 = 112 // p

    static func match(_ term: String, namesOnly: Bool = false) -> String {
        var bytes = [UInt8]()
        for byte in term.utf8 {
            bytes.append(hex[Int(byte >> 4)])
            bytes.append(hex[Int(byte & 15)])
        }
        let key = String(decoding: bytes, as: UTF8.self)
        return namesOnly ? "n" + key : "n" + key + " OR p" + key
    }

    private static func append(_ text: String, prefix: UInt8, to words: inout [UInt8]) {
        var previous: Range<Int>?
        var start = text.startIndex
        while start < text.endIndex {
            let end = text.index(after: start)
            defer { start = end }
            if text[start].isWhitespace { previous = nil; continue }
            words.append(prefix)
            let first = words.count
            for byte in text.utf8[start..<end] {
                words.append(hex[Int(byte >> 4)])
                words.append(hex[Int(byte & 15)])
            }
            let current = first..<words.count
            words.append(32)
            if let previous {
                words.append(prefix)
                for i in previous { words.append(words[i]) }
                for i in current { words.append(words[i]) }
                words.append(32)
            }
            previous = current
        }
    }

    static func registerWriter(_ db: OpaquePointer) throws {
        let status = sqlite3_create_function_v2(db, "filesight_keys", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC,
            nil, { context, _, values in
                guard let values, let n = sqlite3_value_text(values[0]), let p = sqlite3_value_text(values[1]) else {
                    sqlite3_result_error(context, "Missing search text", -1)
                    return
                }
                var bytes = [UInt8]()
                bytes.reserveCapacity(1 + 10 * (Int(sqlite3_value_bytes(values[0])) + Int(sqlite3_value_bytes(values[1]))))
                ShortSearchKeys.append(String(cString: n), prefix: ShortSearchKeys.name, to: &bytes)
                ShortSearchKeys.append(String(cString: p), prefix: ShortSearchKeys.phonetic, to: &bytes)
                bytes.append(0)
                bytes.withUnsafeBytes { buffer in
                    sqlite3_result_text(context, buffer.baseAddress?.assumingMemoryBound(to: CChar.self),
                                        Int32(buffer.count - 1), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
            }, nil, nil, nil)
        guard status == SQLITE_OK else { throw IndexDatabaseError.sqlite(code: status, message: "无法注册短词索引") }
    }

    // When a small time/path window is cheaper than reading a whole posting
    // list, check only its candidates. Never match part of a joined emoji.
    static func registerReader(_ db: OpaquePointer) throws {
        let status = sqlite3_create_function_v2(db, "filesight_short_match", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC,
            nil, { context, _, values in
                guard let values, let s = sqlite3_value_text(values[0]), let t = sqlite3_value_text(values[1]) else {
                    sqlite3_result_int(context, 0)
                    return
                }
                let text = String(cString: s), term = String(cString: t)
                let found = text.firstRange(of: term) != nil
                sqlite3_result_int(context, found ? 1 : 0)
            }, nil, nil, nil)
        guard status == SQLITE_OK else { throw IndexDatabaseError.sqlite(code: status, message: "无法注册短词查询") }
    }
}
