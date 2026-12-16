import Foundation
import SearchCore

// Opt-in local benchmark. No user files, production database or preferences.
setbuf(stdout, nil)
let fm = FileManager.default
let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: folder) }
let db = try IndexDatabase(url: folder.appendingPathComponent("temp.sqlite3"))
func ms() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
func rss() -> Int {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Int(usage.ru_maxrss) / 1024
}
let terms = ["合同","发票","项目","照片","notes","demo","report","image","budget","合同"]
let kinds = ["pdf","pdf","docx","jpg","txt","swift","md","png","xlsx","docx"]
let epoch = Date(timeIntervalSince1970: 1700000000)
func sample(_ i: Int) -> FileEntry {
    let kind = kinds[i % kinds.count]
    let path = "/demo/目录\(i / 1000)/\(terms[i % terms.count])-\(i).\(kind)"
    return FileEntry(path: path, modified: epoch.addingTimeInterval(Double(i)), created: epoch,
                     kind: kind, sizeBytes: Int64(i * 29))
}
func verify(_ term: String, _ expected: Int, repeats: Int = 1) throws {
    let query = ParsedSearchQuery.parse(term)
    var previous: [String]?
    for i in 0..<repeats {
        let start = ms()
        var first = 0.0
        let counts = try db.searchWithCounts(parsed: query, order: .relevance, ascending: true, limit: 100,
                                             cancellation: SearchCancellation()) { page in
            first = ms() - start
            let paths = page.rows.map(\.path)
            if paths.count != min(100, expected) || (previous != nil && previous != paths) { print(term,paths.count,"expected", expected); exit(2) }
            previous = paths
        }
        if counts?.total != expected { print(term, counts?.total ?? -1,"expected",expected); exit(3) }
        print(term, i, expected, "first_ms", first, "total_ms", ms()-start)
    }
}
guard let batches = Int(CommandLine.arguments.dropFirst().first ?? "100"), (10...1000).contains(batches) else {
    print("Usage: swift run -c release PerformanceVerification [10...1000] (thousands of entries)")
    exit(1)
}
var generation = 0.0, writes = 0.0
for batch in 0..<batches {
    let start = ms()
    let entries = (0..<1000).map { sample(1000 * batch + $0) }
    let split = ms()
    _ = try db.replaceDirectory(path: "/demo/目录\(batch)", entries: entries, children: [:])
    generation += split - start
    writes += ms() - split
    let n = db.fileCount
    guard [100_000,500_000,1_000_000].contains(n) || batch + 1 == batches else { continue }
    precondition(n == (batch+1)*1000)
    print("N", n, "gen_ms", generation, "write_ms", writes, "bytes", db.storageBytes, "peak_KiB", rss())
    try verify("合同", n/5, repeats: 3)
    try verify("发票", n/10)
    try verify("合同-9999.pdf", 0)
    try verify("合同-9999.docx", 1)
    try verify("合同-9999.docx", 1)
    try verify("合同@目录1", (0...batch).filter{ String($0).hasPrefix("1") }.count * 200)
    try verify("合同", n/5)
    var cursor: SearchContinuation?
    var seen = Set<String>()
    let pageStart = ms()
    for page in 1...min(50,n/500) {
        _ = try db.searchWithCounts(parsed: .parse("合同"), order: .relevance, ascending: true, limit: page*100,
                                     cancellation: SearchCancellation(), continuing: cursor) { delta in
            precondition(delta.offset == seen.count && delta.rows.count == 100)
            seen.formUnion(delta.rows.map(\.path))
            cursor = delta.continuation
        }
        precondition(seen.count == page*100)
    }
    print("pages_ms", ms()-pageStart, "rows", seen.count, "peak_KiB", rss())
    fflush(stdout)
}
