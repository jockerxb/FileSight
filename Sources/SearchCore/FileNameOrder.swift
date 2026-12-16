import Foundation

/// One total order for SQLite's bounded and full sorts and the in-memory heap.
/// Names have already been folded. Compare decimal runs by magnitude without
/// integer overflow; equal runs (e.g. 02 and 2) leave ties to the full path.
enum FileNameOrder {
    static func compare(_ lhs: String, _ rhs: String) -> Int32 {
        var a = lhs, b = rhs
        return a.withUTF8 { left in b.withUTF8 { right in compare(left, right) } }
    }

    static func compare(_ left: UnsafeBufferPointer<UInt8>, _ right: UnsafeBufferPointer<UInt8>) -> Int32 {
        func digit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
        func magnitude(_ bytes: UnsafeBufferPointer<UInt8>, _ index: inout Int) -> Range<Int> {
            while index < bytes.count && bytes[index] == 48 { index += 1 }
            let first = index
            while index < bytes.count && digit(bytes[index]) { index += 1 }
            return first..<index
        }
        var i = 0, j = 0
        while i < left.count && j < right.count {
            let a = left[i], b = right[j]
            if digit(a) && digit(b) {
                let x = magnitude(left, &i), y = magnitude(right, &j)
                if x.count != y.count { return x.count < y.count ? -1 : 1 }
                for offset in 0..<x.count {
                    let l = left[x.lowerBound + offset], r = right[y.lowerBound + offset]
                    if l != r { return l < r ? -1 : 1 }
                }
            } else {
                if a != b { return a < b ? -1 : 1 }
                i += 1
                j += 1
            }
        }
        if i < left.count { return 1 }
        return j < right.count ? -1 : 0
    }
}
