import Foundation
import SearchCore
import CSQLite

func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw NSError(domain: "DatabaseVerification", code: 1,
                                    userInfo: [NSLocalizedDescriptionKey: message]) }
}

func wait(_ message: String, timeout: TimeInterval = 15, _ condition: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        Thread.sleep(forTimeInterval: 0.04)
    }
    throw NSError(domain: "DatabaseVerification", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
}

let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("filesight-db-\(UUID().uuidString)", isDirectory: true)
let root = base.appendingPathComponent("root", isDirectory: true)
let store = base.appendingPathComponent("store", isDirectory: true)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
try fm.createDirectory(at: store, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: base) }

let now = Date()
// Complete and searchable is distinct from the end of FTS maintenance.
// Model an exit immediately after the completion transaction commits.
do {
    let location = store.appendingPathComponent("pending-merge.sqlite3")
    let owner = root.path
    let sibling = owner + "/retained"
    let stamp = Date(timeIntervalSince1970: 1000)
    func row(_ path: String) -> FileEntry {
        FileEntry(path: path, modified: stamp, created: stamp, kind: "pdf", sizeBytes: 42)
    }
    let entries = (0..<2114).map { row(owner + "/合同-batch-\($0).pdf") }
    let shared = row(sibling + "/合同-batch-0.pdf")
    do {
        let fixture = try IndexDatabase(url: location)
        _ = try fixture.prepare(roots: [ScanRoot(url: root)], forceRebuild: true)
        _ = try fixture.replaceDirectory(path: owner, entries: entries, children: [:])
        _ = try fixture.replaceDirectory(path: sibling, entries: [shared], children: [:])
        try fixture.finishUpdate(checkpoint: 17, complete: true, scheduleCompaction: true)
        try require(try fixture.hasPendingCompaction(), "Missing durable FTS marker")
    }
    let reopened = try IndexDatabase(url: location)
    try require(try reopened.hasPendingCompaction(), "Lost FTS work after restart")
    let resumed = FileIndex(database: reopened)
    resumed.start(roots: [root], watch: false)
    try require(!resumed.view().scanning, "Maintenance must reuse completed data")
    try wait("Unfinished merge not resumed") { (try? reopened.hasPendingCompaction()) == false }
    try require(reopened.checkpoint == 17 && reopened.fileCount == entries.count + 1, "Maintenance changed checkpoint or results")
    resumed.stop()
    for n in [31, 32, 2049] {
        let keep = Array(entries.suffix(reopened.fileCount - 1 - n))
        _ = try reopened.replaceDirectory(path: owner, entries: keep, children: [:])
        let expected = Set((keep + [shared]).map(\.path))
        for word in ["合同", "batch"] {
            let result = try reopened.search(parsed: .parse(word), order: .relevance, ascending: true, limit: 3000)!
            try require(reopened.fileCount == expected.count && result.rows.count == expected.count &&
                        Set(result.rows.map(\.path)) == expected, "Shared name or batch boundary lost for \(n)")
        }
    }
    try require(try !reopened.hasPendingCompaction(), "Ordinary changes scheduled full merge")
    try reopened.finishUpdate(checkpoint: 18, complete: true, scheduleCompaction: true)
    _ = try reopened.prepare(roots: [], forceRebuild: true)
    try require(try !reopened.hasPendingCompaction(), "Revoked index retained pending maintenance")
}

do {
    let db = try IndexDatabase(url: store.appendingPathComponent("literal-overflow.sqlite3"))
    let dir = "/sample/overflow"
    let entries = (0...2049).map { i in
        FileEntry(path: dir + "/pdf-\(i).txt", modified: now, created: now, kind: "txt", sizeBytes: Int64(i))
    }
    let query = ParsedSearchQuery.parse("pdf")
    // No real PDFs. Exercise both sides of the ID reuse bound.
    for count in [1, 2048, entries.count] {
        _ = try db.replaceDirectory(path: dir, entries: Array(entries.prefix(count)), children: [:])
        let all = try db.search(parsed: query, order: .relevance, ascending: true, limit: 3000)!.rows
        var first = [FileEntry]()
        let stats = try db.searchWithCounts(parsed: query, order: .relevance, ascending: true, limit: 100,
            cancellation: SearchCancellation()) { first = $0.rows }
        try require(stats?.total == count && all.count == count && first == Array(all.prefix(100)),
                    "PDF filename-only recall and order at \(count)")
    }
}

// Compare first page and continuation against the full sorted set. Exactly
// 100 preferred rows still need a lookahead from another kind.
do {
    let db = try IndexDatabase(url: store.appendingPathComponent("mixed-formats.sqlite3"))
    let january = Date(timeIntervalSince1970: 1736899200)
    for ext in ["pdf", "ppt", "xlsx", "csv", "docx"] {
        let dir = "/sample/" + ext
        var rows = (0..<120).map { i in
            FileEntry(path: dir + "/report-\(i).\(ext)", modified: january, created: january,
                      kind: ext, sizeBytes: Int64(i))
        }
        rows.append(FileEntry(path: dir + "/2025-01 \(ext).\(ext)", modified: now, created: now, kind: ext, sizeBytes: 120))
        rows.append(FileEntry(path: dir + "/\(ext)教程.txt", modified: now, created: now, kind: "txt", sizeBytes: 121))
        _ = try db.replaceDirectory(path: dir, entries: rows, children: [:])
        var filter = FileSearchFilters()
        filter.minimumBytes = 21
        for q in [
            ParsedSearchQuery.parse(ext, exactDirectories: [dir]),
            ParsedSearchQuery.parse(ext, filters: filter, exactDirectories: [dir]),
            ParsedSearchQuery.parse("2025-01 " + ext, exactDirectories: [dir])
        ] {
            let all = try db.search(parsed: q, order: .relevance, ascending: true, limit: 500)!.rows
            let expected = q.date != nil ? Array(rows.dropLast()) : rows.filter { ($0.sizeBytes ?? 0) >= (q.filters.minimumBytes ?? 0) }
            try require(Set(all.map(\.path)) == Set(expected.map(\.path)), "Mixed format recall: " + ext)
            var cursor: SearchContinuation?
            var seen = [FileEntry]()
            for limit in [100, 200] {
                let stats = try db.searchWithCounts(parsed: q, order: .relevance, ascending: true, limit: limit,
                    cancellation: SearchCancellation(), continuing: cursor) { page in
                        if page.offset == 0 { seen.removeAll() }
                        seen += page.rows
                        cursor = page.continuation
                    }
                try require(stats?.total == expected.count && seen == Array(all.prefix(limit)), "Mixed format order: " + ext)
                try require((cursor != nil) == (limit < expected.count), "Mixed format lookahead: " + ext)
            }
        }
    }
}

// A format-first page must retain older leaders, the whole cutoff tie,
// scoped matches, and non-format hits after the last preferred item.
do {
    let db = try IndexDatabase(url: store.appendingPathComponent("format-window.sqlite3"))
    for dir in ["/sample/a", "/sample/b"] {
        let names = ["png.png", "png-old.png", "png-说明.txt"] + (0..<220).map { "photo-\($0).png" }
        let entries = names.enumerated().map { i, name in
            FileEntry(path: dir + "/" + name, modified: now.addingTimeInterval(Double(i / 15)),
                      created: now, kind: (name as NSString).pathExtension)
        }
        _ = try db.replaceDirectory(path: dir, entries: entries, children: [:])
    }
    for dirs in [[], ["/sample/b"]] as [[String]] {
        for term in ["PNG", "今天"] {
            let q = ParsedSearchQuery.parse(term, now: now, exactDirectories: dirs)
            let all = try db.search(parsed: q, order: .relevance, ascending: true, limit: 1000)!.rows
            try require(all.count == (dirs.isEmpty ? 446 : 223), "Missing format or date hits")
            var received = [FileEntry]()
            var cursor: SearchContinuation?
            for limit in stride(from: 100, through: 500, by: 100) {
                let counts = try db.searchWithCounts(parsed: q, order: .relevance, ascending: true,
                    limit: limit, cancellation: SearchCancellation(), continuing: cursor) { page in
                        if page.offset == 0 { received.removeAll() }
                        received += page.rows
                        cursor = page.continuation
                    }
                try require(counts?.total == all.count && received == Array(all.prefix(limit)), "Format/date page mismatch")
                if cursor == nil { break }
            }
            try require(received == all, "Incomplete format/date pagination")
        }
    }
}

// A recognized type, date or @ must not hide a literal filename hit.
do {
    let db = try IndexDatabase(url: store.appendingPathComponent("literal-recall.sqlite3"))
    var samples = ["PNG转换器.zip","封面.png","PDF转换器.dmg","合同.pdf","xlsx使用说明.txt","预算.xlsx","账单.csv",
                   "Word教程.pdf","合同.doc","图片处理教程.pdf","处理.jpg","客户 PDF 指南.txt","今天的计划.txt",
                   "2025-01发票.pdf","封面@2x.png","2x/封面.png","隐藏/PDF禁止.txt","资料/PDF指南.txt","今日.txt"]
    let originalCount = samples.count
    samples += ["财务/客户 PDF 指南.txt", "财务/发票PDF指南.txt", "财务/项目.pdf", "财务/图片处理教程.pdf",
                "财务/2025-01账单.pdf", "财务/隐藏/PDF指南.txt", "其他/客户 PDF 指南.txt", "财务/本月发票.pdf"]
    var rows = samples.enumerated().map { i, name in
        FileEntry(path: "/sample/" + name, modified: (i == 18 || i == 20 || i == 21) ? now : Date(timeIntervalSince1970: 1600000000),
                  created: now, kind: (name as NSString).pathExtension, sizeBytes: Int64(i))
    }
    let mixed = Array(rows.dropFirst(originalCount))
    rows.removeLast(mixed.count)
    for dir in Set(rows.map { ($0.path as NSString).deletingLastPathComponent }) {
        _ = try db.replaceDirectory(path: dir, entries: rows.filter { ($0.path as NSString).deletingLastPathComponent == dir }, children: [:])
    }
    func checkRecall(_ term: String, _ indices: [Int], _ filters: FileSearchFilters = .init(),
                     scope: FileTypeScope = .all, dirs: [String] = []) throws {
        let q = ParsedSearchQuery.parse(term, now: now, excludedFolders: ["隐藏"], typeScope: scope, filters: filters, exactDirectories: dirs)
        let expected = Set(indices.map { rows[$0].path })
        let memory = QuickSearch.search(pages: [.init(entries: rows)], parsed: q, order: .relevance, ascending: true,
                                        limit: 100, collectTypeCounts: true)!
        let fast = QuickSearch.search(pages: [.init(entries: rows)], parsed: q, order: .relevance, ascending: true, limit: 100)!
        try require(Set(fast.rows.map(\.path)) == expected, "无计数内存搜索错误 " + term)
        let full = try db.search(parsed: q, order: .relevance, ascending: true, limit: 100)!
        try require(Set(full.rows.map(\.path)) == expected && Set(memory.rows.map(\.path)) == expected, "文件名召回错误 " + term)
        try require(try db.count(parsed: q) == expected.count && memory.total == expected.count, "计数错误 " + term)
        var cursor: SearchContinuation?
        var received = [FileEntry]()
        for limit in 1...max(1,expected.count) {
            let counts = try db.searchWithCounts(parsed: q, order: .relevance, ascending: true, limit: limit,
                cancellation: SearchCancellation(), continuing: cursor) { page in
                    received += page.rows
                    cursor = page.continuation
                }
            try require(counts?.total == expected.count && received == Array(full.rows.prefix(limit)), "续页错误 " + term)
            for type in FileTypeScope.allCases {
                try require(counts?.types.count(for: type) == memory.typeCounts?.count(for: type), "分类错误 " + term)
            }
        }
    }
    try checkRecall("png",[0,1,14,15])
    try checkRecall("pdf",[2,3,7,9,11,13,17])
    try checkRecall("xlsx",[4,5,6])
    try checkRecall("word",[7,8])
    try checkRecall("图片 处理",[9,10])
    try checkRecall("客户 PDF 指南",[11])
    try checkRecall("今天",[12,18])
    try checkRecall("2025-01",[13])
    try checkRecall("封面@2x",[14,15])
    try checkRecall(".pdf",[3,7,9,13])
    try checkRecall("pdf",[17],dirs:["/sample/资料"])
    try checkRecall("pdf",[2],scope:.other)
    var filters = FileSearchFilters()
    filters.extensions = ["txt"]
    try checkRecall("pdf",[11,17],filters)
    filters.minimumBytes = 15
    try checkRecall("pdf",[17],filters)
    filters.date = ParsedSearchQuery.parse("今天",now:now).date
    try checkRecall("pdf",[],filters)
    rows += mixed
    for dir in Set(mixed.map { ($0.path as NSString).deletingLastPathComponent }) {
        _ = try db.replaceDirectory(path: dir, entries: mixed.filter { ($0.path as NSString).deletingLastPathComponent == dir }, children: [:])
    }
    try checkRecall("客户 PDF 指南@财务", [19])
    try checkRecall("pdf@财务", [19,20,21,22,23,26])
    try checkRecall("图片 处理@财务", [22])
    try checkRecall("2025-01@财务", [23])
    try checkRecall("今天 发票 pdf", [20])
    try checkRecall("今天 发票 pdf@财务", [20])
    try checkRecall("本月 发票 pdf@财务", [20,26])
    try checkRecall(".pdf@财务", [21,22,23,26])
    try checkRecall("pdf@财务", [], dirs: ["/sample/其他"])
    try checkRecall("pdf@财务", [20], filters)
    print("PASS：原始文件名、智能解析、显式限制、分类和逐条续页")
}
let filterFixture = try IndexDatabase(url: store.appendingPathComponent("filter-fixture.sqlite3"))
func filterEntry(_ path: String) -> FileEntry { FileEntry(path: path, modified: now, created: now, kind: "pdf") }
let report = filterEntry("/fixture/财务 资料/xcode.pdf")
let excluded = filterEntry("/fixture/财务 资料/.venv/xcode-old.pdf")
let similar = filterEntry("/fixture/财务 资料备份/xcode.pdf")
_ = try filterFixture.replaceDirectory(path: "/fixture", entries: [report, excluded, similar], children: [:])
let scoped = ParsedSearchQuery.parse("xcdoe pdf@财务 资料", excludedFolders: [".venv"])
let scopedPage = try filterFixture.search(parsed: scoped, order: .relevance, ascending: true, limit: 10, allowSpellingFallback: true)
try require(Set(scopedPage?.rows.map(\.path) ?? []) == [report.path, similar.path] &&
            scopedPage?.usedSpellingFallback == true, "目录包含匹配、排除规则与拼写候选不能组合")
try require(try filterFixture.count(parsed: scoped, spellingFallback: true) == 2, "拼写候选统计与结果不一致")
try require(scoped.withoutFolder == "xcdoe pdf" && scoped.applicationQueries.isEmpty, "目录筛选无法移除或误搜索 App")
try require(scoped.withoutCategories == "xcdoe@财务 资料", "移除类型筛选时丢失目录条件")
let memoryPage = QuickSearch.search(pages: [SearchPage(entries: [report, excluded, similar])], parsed: scoped,
                                   order: .relevance, ascending: true, limit: 10, spellingFallback: true)
try require(Set(memoryPage?.rows.map(\.path) ?? []) == [report.path, similar.path],
            "内存搜索与 SQLite 的目录或拼写规则不一致")
let previousSyntax = ParsedSearchQuery.parse("xcdoe @\"财务 资料\" pdf")
try require(previousSyntax.folder == "财务 资料" && previousSyntax.text == "xcdoe" && previousSyntax.categories == [.pdf],
            "原有引号写法及尾部类型条件失效")
let chineseScope = ParsedSearchQuery.parse("xcode＠财务", excludedFolders: [".venv"])
try require(try filterFixture.count(parsed: chineseScope) == 2, "中文输入法的全角 @ 无法筛选")
let typeOnlyBrowse = ParsedSearchQuery.parse("", excludedFolders: [".venv"], typeScope: .document)
try require(try filterFixture.count(parsed: typeOnlyBrowse) == 2, "空关键词的文档筛选丢失结果或排除规则")
let typeConflict = ParsedSearchQuery.parse("xcode pdf", typeScope: .image)
try require(try filterFixture.count(parsed: typeConflict) == 0, "界面类型与关键词类型应取交集")
try require(QuickSearch.search(pages: [SearchPage(entries: [report, excluded, similar])], parsed: typeOnlyBrowse,
                               order: .relevance, ascending: true, limit: 10)?.total == 2, "内存搜索的类型选项与 SQLite 不一致")
let exactPage = try filterFixture.search(parsed: .parse("xcode"), order: .relevance, ascending: true,
                                         limit: 10, allowSpellingFallback: true)
try require(exactPage?.rows.count == 3 && exactPage?.usedSpellingFallback == false, "存在准确结果时错误启用容错")
let image = FileEntry(path: "/fixture/财务 资料/xcode.png", modified: now, created: now, kind: "png")
let archive = FileEntry(path: "/fixture/财务 资料/xcode.zip", modified: now, created: now, kind: "zip")
let facetEntries = [report, excluded, similar, image, archive]
_ = try filterFixture.replaceDirectory(path: "/fixture", entries: facetEntries, children: [:])
let emptyCategory = try filterFixture.searchWithCounts(parsed: .parse("xcode", typeScope: .video),
    order: .relevance, ascending: true, limit: 10, allowSpellingFallback: true,
    cancellation: SearchCancellation()) { page in
        try require(page.rows.isEmpty && !page.usedSpellingFallback, "其他分类有精确匹配时不应单独纠错")
    }
try require(emptyCategory?.total == 0 && emptyCategory?.types.count(for: .all) == facetEntries.count,
            "空分类不应覆盖其他分类的精确统计")
for scope in [FileTypeScope.all, .image, .video] {
    let typo = ParsedSearchQuery.parse("xcdoe@财务", excludedFolders: [".venv"], typeScope: scope)
    let memory = QuickSearch.search(pages: [SearchPage(entries: facetEntries)], parsed: typo, order: .relevance,
                                    ascending: true, limit: 1, spellingFallback: true, collectTypeCounts: true)!
    let result = try filterFixture.searchWithCounts(parsed: typo, order: .relevance, ascending: true, limit: 1,
                                                    allowSpellingFallback: true, cancellation: SearchCancellation()) { page in
        try require(page.usedSpellingFallback && page.rows.count == min(1, memory.total), "拼写纠错的分页不一致")
    }
    try require(result?.total == memory.total && result?.total == result?.types.count(for: scope) &&
                result?.types.count(for: .all) == 4 && result?.types.count(for: .image) == 1,
                "纠错匹配的分类、总数与当前结果不一致")
}
let facetQuery = ParsedSearchQuery.parse("xcode@财务", excludedFolders: [".venv"], typeScope: .image)
let databaseFacets = try filterFixture.typeCounts(parsed: facetQuery)
let memoryFacets = QuickSearch.search(pages: [SearchPage(entries: facetEntries)], parsed: facetQuery,
                                     order: .relevance, ascending: true, limit: 1, collectTypeCounts: true)
try require(memoryFacets?.rows.map(\.path) == [image.path], "分类统计应保留当前分段的分页结果")
for counts in [databaseFacets, memoryFacets?.typeCounts] {
    try require(counts?.count(for: .all) == 4 && counts?.count(for: .document) == 2 &&
                counts?.count(for: .image) == 1 && counts?.count(for: .video) == 0,
                "分类计数应遵守目录与排除条件，并独立于当前分段和分页上限")
}
let typedFacets = try filterFixture.typeCounts(parsed: typeConflict)
try require(typedFacets?.count(for: .all) == 3 && typedFacets?.count(for: .image) == 0,
            "分类计数应保留关键词中的文件类型条件")
let addedImage = FileEntry(path: "/fixture/财务 资料/xcode-new.png", modified: now, created: now, kind: "png")
let snapshot = try filterFixture.searchWithCounts(parsed: facetQuery, order: .relevance, ascending: true,
                                                   limit: 10, cancellation: SearchCancellation()) { page in
    try require(page.rows.map(\.path) == [image.path], "应在统计之前交付第一页")
    _ = try filterFixture.replaceDirectory(path: "/fixture", entries: facetEntries + [addedImage], children: [:])
}
try require(snapshot?.total == 1 && snapshot?.types.count(for: .image) == 1 && snapshot?.types.count(for: .all) == 4,
            "后台写入期间，分类数字应和第一页使用同一个索引快照")
for (query, total, all) in [
    (facetQuery, 2, 5),
    (ParsedSearchQuery.parse("xcode@财务", excludedFolders: [".venv"], typeScope: .document), 2, 5),
    (ParsedSearchQuery.parse("xcode@财务", typeScope: .document), 3, 6),
    (ParsedSearchQuery.parse("xcode", exactDirectories: ["/fixture/财务 资料备份"]), 1, 1)
] {
    let counts = try filterFixture.searchWithCounts(parsed: query, order: .modified, ascending: false, limit: 1,
                                                    cancellation: SearchCancellation()) { _ in }
    try require(counts?.total == total && counts?.types.count(for: .all) == all,
                "索引更新、切换分类、排除目录或限定路径后统计错误")
}
let cancelledSnapshot = SearchCancellation()
let interrupted = try filterFixture.searchWithCounts(parsed: facetQuery, order: .relevance, ascending: true,
                                                      limit: 10, cancellation: cancelledSnapshot) { _ in
    cancelledSnapshot.cancel()
}
try require(interrupted == nil && (try filterFixture.count(parsed: facetQuery)) == 2,
            "取消计数后应释放快照，下一次可读取已提交的数据")

// The date filter must include the first instant of December and exclude January.
var utc = Calendar(identifier: .gregorian)
utc.timeZone = TimeZone(secondsFromGMT: 0)!
let december = utc.date(from: DateComponents(year: 2026, month: 12, day: 1))!
let january = utc.date(byAdding: .month, value: 1, to: december)!
let invoices = [
    FileEntry(path: "/fixture/发票甲.pdf", modified: december, created: december.addingTimeInterval(-1), kind: "pdf"),
    FileEntry(path: "/fixture/发票乙.pdf", modified: january, created: january.addingTimeInterval(-1), kind: "pdf")
]
_ = try filterFixture.replaceDirectory(path: "/fixture", entries: invoices, children: [:])
for (input, expected) in [("2026-12 发票", invoices[0]), ("创建于2026-12发票", invoices[1])] {
    let query = ParsedSearchQuery.parse(input, calendar: utc)
    let counts = try filterFixture.searchWithCounts(parsed: query, order: .relevance, ascending: true,
                                                    limit: 10, cancellation: SearchCancellation()) { page in
        try require(page.rows.map(\.path) == [expected.path], "月份筛选结果错误：\(input)")
    }
    try require(counts?.total == 1 && counts?.types.count(for: .document) == 1, "月份筛选统计错误：\(input)")
}

let advancedFixture = try IndexDatabase(url: store.appendingPathComponent("advanced-fixture.sqlite3"))
let expensePath = "/fixture/财务"
let siblingPath = "/fixture/财务备份"
let advancedEntries = [
    FileEntry(path: expensePath, modified: now, created: now, kind: "文件夹"),
    FileEntry(path: siblingPath, modified: now, created: now, kind: "文件夹"),
    FileEntry(path: expensePath + "/样本.pdf", modified: now, created: now, kind: "pdf", sizeBytes: 2_000_000),
    FileEntry(path: expensePath + "/样本.png", modified: now, created: now, kind: "png", sizeBytes: 3_000_000),
    FileEntry(path: expensePath + "/样本.zip", modified: now, created: now, kind: "zip", sizeBytes: 4_000_000),
    FileEntry(path: siblingPath + "/样本.pdf", modified: now, created: now, kind: "pdf", sizeBytes: 5_000_000),
    FileEntry(path: expensePath + "/样本小.pdf", modified: now, created: now, kind: "pdf", sizeBytes: 1)
]
_ = try advancedFixture.replaceDirectory(path: "/fixture", entries: advancedEntries, children: [:])
var filters = FileSearchFilters()
filters.extensions = FileSearchFilters.parseExtensions(".PDF， png")
filters.types = [.document, .image]
filters.minimumBytes = 1_000_000
filters.maximumBytes = 4_000_000
filters.date = FileDateFilter(basis: .created, start: now.addingTimeInterval(-60), end: now.addingTimeInterval(60), phrase: "测试")
let advancedQuery = ParsedSearchQuery.parse("样本", filters: filters, exactDirectories: [expensePath])
let expectedPaths = [advancedEntries[3].path, advancedEntries[2].path]
let advancedPage = try advancedFixture.search(parsed: advancedQuery, order: .size, ascending: false, limit: 10)
try require(advancedPage?.rows.map(\.path) == expectedPaths &&
            advancedPage?.rows.map(\.sizeBytes) == [3_000_000, 2_000_000], "精细筛选、精确目录和大小排序应在 SQLite 同时生效")
let advancedMemory = QuickSearch.search(pages: [SearchPage(entries: advancedEntries)], parsed: advancedQuery,
                                       order: .size, ascending: false, limit: 10, collectTypeCounts: true)
try require(advancedMemory?.rows.map(\.path) == expectedPaths && advancedMemory?.total == 2,
            "内存降级应采用相同的精细筛选和大小排序")
let allFiles = try advancedFixture.typeCounts(parsed: .parse("样本"))
let subcategoryTotal = FileTypeScope.allCases.filter { $0 != .all }.reduce(0) { $0 + (allFiles?.count(for: $1) ?? 0) }
try require(allFiles?.count(for: .other) == 1 && allFiles?.count(for: .all) == subcategoryTotal,
            "其他文件归类后，所有分类计数应加总为全部")
let mixedTypeQuery = ParsedSearchQuery.parse("样本", typeScope: .other, exactDirectories: [expensePath])
try require(try advancedFixture.count(parsed: mixedTypeQuery) == 1, "其他类型应可独立搜索")
let candidates = try advancedFixture.directoryCandidates(matching: "财务", within: "/fixture")
try require(candidates == [expensePath, siblingPath], "目录候选应完整区分相似目录并优先完全命中")
let invoice = root.appendingPathComponent("最近发票.pdf")
let wechat = root.appendingPathComponent("微信输入法.app")
let old = root.appendingPathComponent("旧发票.pdf")
let exact = root.appendingPathComponent("合同.txt")
let numbered2 = root.appendingPathComponent("合同2.txt")
let numbered10 = root.appendingPathComponent("合同10.txt")
for url in [invoice, wechat, old, exact, numbered2, numbered10] { try Data("test".utf8).write(to: url) }
try fm.setAttributes([.modificationDate: now], ofItemAtPath: invoice.path)
try fm.setAttributes([.modificationDate: now], ofItemAtPath: wechat.path)
try fm.setAttributes([.modificationDate: Calendar.current.date(byAdding: .month, value: -3, to: now)!], ofItemAtPath: old.path)

let databaseURL = store.appendingPathComponent("metadata.sqlite3")
var database: IndexDatabase? = try IndexDatabase(url: databaseURL)
var index: FileIndex? = FileIndex(timeout: 5, database: database)
index!.start(roots: [root], watch: false)
try wait("初始 SQLite 索引未完成") { index!.view().scanning == false }
try require(database!.fileCount == 7, "目录元数据计数不正确：\(database!.fileCount)")

func names(_ query: String) throws -> [String] {
    try database!.search(parsed: .parse(query, now: now), order: .relevance, ascending: true, limit: 20)!.rows.map(\.name)
}
try require(try names("微信").contains("微信输入法.app"), "中文短词索引失败")
try require(try names("weixin").contains("微信输入法.app"), "完整拼音索引失败")
try require(try names("wx").contains("微信输入法.app"), "拼音首字母短词索引失败")
try require(try names("最近1个月 发票 pdf").contains("最近发票.pdf"), "类型与日期 SQL 筛选失败")
try require(!(try names("最近1个月 发票 pdf")).contains("旧发票.pdf"), "日期筛选包含了过期文件")
try require(try database!.count(parsed: .parse("发票")) == 2, "异步总数查询不正确")
let relevance = try database!.search(parsed: .parse("合同"), order: .relevance, ascending: true, limit: 20)!.rows.map(\.name)
try require(relevance.first == "合同.txt", "无扩展名完整命中没有排在首位")
let numeric = try database!.search(parsed: .parse("合同"), order: .name, ascending: true, limit: 20)!.rows.map(\.name)
try require(numeric.firstIndex(of: "合同2.txt")! < numeric.firstIndex(of: "合同10.txt")!, "数字文件名排序退化为字典序")

index!.stop(); index = nil; database = nil
try fm.removeItem(at: wechat)
database = try IndexDatabase(url: databaseURL)
index = FileIndex(timeout: 5, database: database)
index!.start(roots: [root], watch: false)
try require(index!.view().scanning == false, "健康缓存启动时仍触发了全量扫描")
try require(database!.fileCount == 7, "健康启动错误修改了缓存计数")
try require(try names("微信").contains("微信输入法.app"), "重启未直接加载持久化索引")

index!.start(roots: [root], watch: true, forceRebuild: true)
try wait("强制重建未完成") { index!.view().scanning == false }
try require(!(try names("微信")).contains("微信输入法.app"), "强制重建未删除过期记录")
try require(database!.fileCount == 6, "强制重建后的增量计数不正确")

// Simulate an app being closed: persist the checkpoint, release the watcher,
// change the filesystem, then reopen and replay the missed FSEvents range.
index!.stop(); index = nil; database = nil
let offline = root.appendingPathComponent("离线新增合同.txt")
try Data("offline".utf8).write(to: offline)
Thread.sleep(forTimeInterval: 0.6)
database = try IndexDatabase(url: databaseURL)
index = FileIndex(timeout: 5, database: database)
index!.start(roots: [root], watch: true)
do {
    try wait("App 关闭期间的 FSEvents 没有补齐", timeout: 20) {
        ((try? names("离线新增")) ?? []).contains("离线新增合同.txt")
    }
    try require(database!.fileCount == 7, "离线事件补齐后的增量计数不正确")
} catch {
    let view = index!.view()
    let found = (try? names("离线新增")) ?? []
    throw NSError(domain: "DatabaseVerification", code: 3,
                  userInfo: [NSLocalizedDescriptionKey: "离线补齐失败：checkpoint=\(database!.checkpoint)，count=\(database!.fileCount)，scanning=\(view.scanning)，errors=\(view.errors)，matches=\(found)"])
}

// Simulate a reset of the system event counter. A future checkpoint
// cannot be passed to the live stream or persisted as its new high-water mark.
index!.stop()
try database!.finishUpdate(checkpoint: UInt64.max, complete: true)
let gapFile = root.appendingPathComponent("唤醒同步.txt")
try Data().write(to: gapFile)
index!.start(roots: [root], watch: true)
index!.resumeWatchingAfterWake()
try wait("事件序号重置后没有补查或回写有效检查点") {
    !index!.view().scanning && database!.checkpoint < UInt64.max &&
        (try? names("唤醒")) == [gapFile.lastPathComponent]
}
try fm.removeItem(at: gapFile)
for _ in 0..<3 { index!.resumeWatchingAfterWake() }
try wait("重复唤醒后删除未生效") {
    !index!.view().scanning && database!.fileCount == 7 && (try? names("唤醒")) == []
}
print("PASS：事件序号失效补查、连续唤醒与删除同步")

// Mix a batch larger than the old per-directory limit with changes in
// flight. A matching total alone cannot prove that renames were applied.
do {
    let start = ProcessInfo.processInfo.systemUptime
    let files = (0..<500).map { root.appendingPathComponent("批量核对-\($0).txt") }
    let token = ParsedSearchQuery.parse("批量核对")
    for url in files { try Data().write(to: url) }
    try wait("批量新增未完成") {
        !index!.view().scanning && database!.fileCount == 507 && (try? database!.count(parsed: token)) == 500
    }
    let added = ProcessInfo.processInfo.systemUptime
    var expected = Set(files.map(\.lastPathComponent))
    for (i, url) in files.prefix(12).enumerated() {
        let target = root.appendingPathComponent("批量核对-改名-\(i).txt")
        try fm.moveItem(at: url, to: target)
        expected.remove(url.lastPathComponent)
        expected.insert(target.lastPathComponent)
        Thread.sleep(forTimeInterval: 0.07)
    }
    try wait("连续改名后结果不一致") {
        guard !index!.view().scanning,
              let page = try? database!.search(parsed: token, order: .modified, ascending: false, limit: 501)
            else { return false }
        return page.rows.count == expected.count && Set(page.rows.map(\.name)) == expected
    }
    let removing = ProcessInfo.processInfo.systemUptime
    for name in expected { try fm.removeItem(at: root.appendingPathComponent(name)) }
    try wait("批量删除未完成") {
        !index!.view().scanning && database!.fileCount == 7 && (try? database!.count(parsed: token)) == 0
    }
    let removed = ProcessInfo.processInfo.systemUptime
    print("PASS：500 个文件新增、连续改名和删除，增删毫秒", Int((added - start) * 1000), Int((removed - removing) * 1000))
}

let permissions = try fm.attributesOfItem(atPath: databaseURL.path)[.posixPermissions] as? NSNumber
try require(permissions?.intValue == 0o600, "SQLite 文件权限不是 0600")
let corruptURL = store.appendingPathComponent("corrupt.sqlite3")
try Data("not a sqlite database".utf8).write(to: corruptURL)
let recovered = try IndexDatabase.openRecovering(url: corruptURL)
try require(recovered.fileCount == 0, "损坏数据库没有自动恢复")

// Non-corruption failures must never erase their target. The previous recovery
// policy deleted any path after any open error, including permission and I/O
// failures.
let nonDatabaseURL = store.appendingPathComponent("must-stay", isDirectory: true)
try fm.createDirectory(at: nonDatabaseURL, withIntermediateDirectories: false)
var rejectedNonDatabase = false
do { _ = try IndexDatabase.openRecovering(url: nonDatabaseURL) }
catch { rejectedNonDatabase = true }
var isDirectory: ObjCBool = false
try require(rejectedNonDatabase && fm.fileExists(atPath: nonDatabaseURL.path, isDirectory: &isDirectory) && isDirectory.boolValue,
            "非损坏类错误没有被拒绝，或导致原目录被删除")

// WAL is useful only if reads use a different SQLite connection. Rewrite a
// large directory while repeatedly searching and prove the foreground query is
// not waiting for the writer transaction.
let concurrentURL = store.appendingPathComponent("concurrent.sqlite3")
let concurrentDatabase = try IndexDatabase(url: concurrentURL)
let concurrentEntries = (0..<8_000).map {
    FileEntry(path: "/virtual/并发合同-\($0).pdf", modified: now, created: now, kind: "pdf")
}
_ = try concurrentDatabase.replaceDirectory(path: "/virtual", entries: concurrentEntries, children: [:])
let writerGroup = DispatchGroup()
let writerStarted = DispatchSemaphore(value: 0)
final class ErrorBox: @unchecked Sendable {
    private let lock = NSLock(); private var stored: Error?
    func set(_ error: Error) { lock.lock(); stored = error; lock.unlock() }
    var value: Error? { lock.lock(); defer { lock.unlock() }; return stored }
}
let writerError = ErrorBox()
writerGroup.enter()
DispatchQueue.global(qos: .utility).async {
    writerStarted.signal()
    do {
        let changed = concurrentEntries.map {
            FileEntry(path: $0.path, modified: now.addingTimeInterval(1), created: now, kind: $0.kind)
        }
        _ = try concurrentDatabase.replaceDirectory(path: "/virtual", entries: changed, children: [:])
    } catch { writerError.set(error) }
    writerGroup.leave()
}
writerStarted.wait()
var foregroundQueries = 0
var longestQuery = 0.0
repeat {
    let started = ProcessInfo.processInfo.systemUptime
    let count = concurrentDatabase.fileCount
    let page = try concurrentDatabase.search(parsed: .parse("并发"), order: .relevance, ascending: true, limit: 5)
    try require(count == concurrentEntries.count, "并发时索引计数应保持可读")
    longestQuery = max(longestQuery, ProcessInfo.processInfo.systemUptime - started)
    try require(page?.rows.count == 5, "并发更新期间搜索丢失结果")
    foregroundQueries += 1
} while writerGroup.wait(timeout: .now()) == .timedOut
if let error = writerError.value { throw error }
try require(foregroundQueries > 0 && longestQuery < 1,
            "索引写入阻塞了前台搜索：\(String(format: "%.0f", longestQuery * 1000)) ms")

// Adding a root keeps existing results available and isolates progress to
// the new scope. Removing it must immediately remove its searchable metadata.
let addedRoot = base.appendingPathComponent("added-folder", isDirectory: true)
for number in 0..<120 {
    try fm.createDirectory(at: addedRoot.appendingPathComponent("sub-\(number)"), withIntermediateDirectories: true)
}
try Data().write(to: addedRoot.appendingPathComponent("独有目录测试.txt"))
let scopeDatabase = try IndexDatabase(url: store.appendingPathComponent("scope.sqlite3"))
let scopeIndex = FileIndex(timeout: 5, database: scopeDatabase)
let originalPath = FileIndex.canonicalRoot(root).path
let addedPath = FileIndex.canonicalRoot(addedRoot).path
scopeIndex.start(roots: [root], watch: false)
try wait("下载目录测试索引未完成") { !scopeIndex.view().scanning }
let previousCount = scopeDatabase.fileCount
let existingMatches = try scopeDatabase.count(parsed: .parse("合同")) ?? 0
try require(existingMatches > 0, "旧目录测试数据未建立")
scopeIndex.start(roots: [root, addedRoot], watch: false)
try require(scopeIndex.completedFoldersWhileIndexing(in: addedPath) != nil &&
            scopeIndex.completedFoldersWhileIndexing(in: originalPath) == nil, "新增目录进度串到已有目录")
try require(scopeDatabase.fileCount >= previousCount && (try scopeDatabase.count(parsed: .parse("合同"))) == existingMatches,
            "新增目录时旧目录索引被清空")
try wait("新增目录没有索引完毕") { !scopeIndex.view().scanning }
try require(try scopeDatabase.count(parsed: .parse("独有目录测试")) == 1, "新增目录结果未入库")
scopeIndex.start(roots: [root], watch: false)
try require(!scopeIndex.view().scanning && scopeDatabase.fileCount == previousCount, "移除目录时重建了保留的索引")
try require(try scopeDatabase.count(parsed: .parse("独有目录测试")) == 0, "移除授权后仍保留了该目录的结果")
scopeIndex.start(roots: [], watch: false)
try require(scopeDatabase.fileCount == 0 && scopeDatabase.checkpoint == 0 &&
            (try scopeDatabase.count(parsed: .parse("合同"))) == 0, "取消全部授权后仍保留索引或事件进度")
scopeIndex.stop()

func timeIndexCount(_ database: IndexDatabase) throws -> Int {
    var reader: OpaquePointer?
    defer { sqlite3_close(reader) }
    try require(sqlite3_open_v2(database.url.path, &reader, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
                "无法打开排序索引验证连接")
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    let sql = "SELECT count(*) FROM sqlite_master WHERE type='index' AND name IN ('item_mod','item_created')"
    try require(sqlite3_prepare_v2(reader, sql, -1, &statement, nil) == SQLITE_OK &&
                sqlite3_step(statement) == SQLITE_ROW, "无法检查排序索引")
    return Int(sqlite3_column_int(statement, 0))
}

// Validate the file header from a second connection, including after reopen.
// Populate a legacy NONE file to prove that a normal start leaves it alone.
do {
    let url = store.appendingPathComponent("incremental-reclaim.sqlite3")
    let roots = [ScanRoot(url: root)]
    func inspect(_ query: String, setup: String = "") throws -> Int {
        var raw: OpaquePointer?
        defer { sqlite3_close(raw) }
        try require(sqlite3_open_v2(url.path, &raw, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, "打开增量回收测试库失败")
        if !setup.isEmpty {
            try require(sqlite3_exec(raw, setup, nil, nil, nil) == SQLITE_OK, "构造增量回收测试数据失败")
        }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        try require(sqlite3_prepare_v2(raw, query, -1, &stmt, nil) == SQLITE_OK &&
                    sqlite3_step(stmt) == SQLITE_ROW, "读取回收状态失败")
        return Int(sqlite3_column_int64(stmt, 0))
    }
    let entry = filterEntry(root.path + "/增量回收检查.pdf")
    do {
        let db = try IndexDatabase(url: url)
        try require(try inspect("PRAGMA auto_vacuum") == 2, "新库未启用增量回收")
        _ = try db.prepare(roots: roots)
        _ = try db.replaceDirectory(path: root.path, entries: [entry], children: [:])
        try db.finishUpdate(checkpoint: 11, complete: true)
    }
    try require(try inspect("PRAGMA auto_vacuum", setup: "PRAGMA auto_vacuum=NONE; VACUUM") == 0, "无法模拟旧库")
    do {
        let db = try IndexDatabase(url: url)
        try require(try db.prepare(roots: roots) && inspect("PRAGMA auto_vacuum") == 0 &&
                    db.checkpoint == 11 && db.fileCount == 1, "正常复用不应转换或重建旧库")
        _ = try db.prepare(roots: roots, forceRebuild: true)
        try require(try inspect("PRAGMA auto_vacuum") == 2 && db.fileCount == 0, "重建时未转换空库")
        _ = try db.replaceDirectory(path: root.path, entries: [entry], children: [:])
        try db.finishUpdate(checkpoint: 12, complete: true, scheduleCompaction: true)
    }
    let free = try inspect("PRAGMA freelist_count", setup: """
        CREATE TABLE scratch(value BLOB);
        INSERT INTO scratch VALUES(zeroblob(6291456));
        DROP TABLE scratch;
        """)
    try require(free > 512, "未构造出多批空闲页")
    let db = try IndexDatabase(url: url)
    let ix = FileIndex(database: db)
    ix.start(roots: [root], watch: false)
    try wait("增量整理未完成") { (try? db.hasPendingCompaction()) == false }
    try require(try inspect("PRAGMA freelist_count") == 0 && inspect("PRAGMA auto_vacuum") == 2 &&
                db.checkpoint == 12 && db.count(parsed: .parse("增量回收")) == 1, "回收未完成或破坏了可搜数据")
    ix.stop()
    // Simulate exit between batches. Reject any attempt to re-enter the
    // completed FTS phase, including writing the reclaim marker twice.
    let remaining = try inspect("PRAGMA freelist_count", setup: """
        CREATE TABLE scratch(value BLOB);
        INSERT INTO scratch VALUES(zeroblob(6291456));
        DROP TABLE scratch;
        UPDATE meta SET value='reclaim' WHERE key='pendingFTSMerge';
        PRAGMA incremental_vacuum(512);
        CREATE TRIGGER rejectRepeatedPhase BEFORE UPDATE ON meta
          WHEN NEW.key='pendingFTSMerge' AND NEW.value!='0'
          BEGIN SELECT RAISE(ABORT,'unexpected merge'); END;
        """)
    try require(remaining > 0 && remaining < free, "未构造分批回收中断")
    let resumed = try IndexDatabase(url: url)
    try require(try resumed.hasPendingCompaction(), "重启后未识别待回收状态")
    let retry = FileIndex(database: resumed)
    retry.start(roots: [root], watch: false)
    try wait("未继续回收剩余页面") { (try? resumed.hasPendingCompaction()) == false }
    try require(try inspect("PRAGMA freelist_count") == 0 && resumed.checkpoint == 12 &&
                resumed.count(parsed: .parse("增量回收")) == 1, "恢复改变了索引或检查点")
    retry.stop()
    print("PASS：增量回收中断后续做，跳过已完成的合并")
    print("PASS：新库增量回收、旧库安全复用、重建切换与跨批次回收")
}

// A process exit can leave the snapshot incomplete. Search must still sort
// correctly, then discard partial rows on restart without disturbing a warm cache.
do {
    let url = store.appendingPathComponent("sort-restart.sqlite3")
    let roots = [ScanRoot(url: root)]
    let first = filterEntry(root.path + "/清单甲.pdf")
    let last = FileEntry(path: root.path + "/清单乙.pdf", modified: now.addingTimeInterval(1),
                         created: now.addingTimeInterval(-1), kind: "pdf")
    do {
        let db = try IndexDatabase(url: url)
        _ = try db.prepare(roots: roots)
        _ = try db.replaceDirectory(path: root.path, entries: [first, last], children: [:])
        try require(try timeIndexCount(db) == 0, "全量建库过早创建排序索引")
        for order in [SearchOrder.modified, .created] {
            for ascending in [false, true] {
                let result = try db.search(parsed: .parse("清单"), order: order, ascending: ascending, limit: 10)
                let expected = (order == .modified) == ascending ? [first.path, last.path] : [last.path, first.path]
                try require(result?.rows.map(\.path) == expected, "建库期间按时间排序错误")
            }
        }
    }
    let db = try IndexDatabase(url: url)
    try require(try !db.prepare(roots: roots) && db.fileCount == 0, "重启后复用了未完成的数据库")
    _ = try db.replaceDirectory(path: root.path, entries: [first], children: [:])
    // Force the second CREATE INDEX to fail. Neither the first index nor
    // the checkpoint may survive the aborted transaction.
    do {
        var raw: OpaquePointer?
        defer { sqlite3_close(raw) }
        try require(sqlite3_open_v2(url.path, &raw, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, "无法打开测试库")
        try require(sqlite3_exec(raw, "CREATE TABLE item_created(dummy)", nil, nil, nil) == SQLITE_OK,
                    "无法构造排序索引冲突")
        do {
            try db.finishUpdate(checkpoint: 41, complete: true)
            try require(false, "缺失时间索引时不应标记建库完成")
        } catch is IndexDatabaseError {}
        try require(try timeIndexCount(db) == 0 && db.checkpoint == 0, "失败的补建仍写入了索引或事件进度")
        try require(sqlite3_exec(raw, "DROP TABLE item_created", nil, nil, nil) == SQLITE_OK, "清理测试冲突失败")
    }
    try db.finishUpdate(checkpoint: 42, complete: true)
    try require(try db.prepare(roots: roots) && timeIndexCount(db) == 2 && db.checkpoint == 42,
                "完成建库后未恢复时间索引或事件进度")
    let extra = base.appendingPathComponent("more-folders")
    try fm.createDirectory(at: extra, withIntermediateDirectories: true)
    _ = try db.prepare(roots: roots + [ScanRoot(url: extra)])
    try require(try timeIndexCount(db) == 2 && db.fileCount == 1, "增量添加目录不应删除现有排序索引")
    _ = try db.prepare(roots: roots, forceRebuild: true)
    try db.clearAll()
    try require(try timeIndexCount(db) == 2 && db.fileCount == 0, "清空授权后未恢复标准表结构")
    print("PASS：建库中时间升降序、中断重开、原库复用、增量授权及清空")
}

// Pause at the first committed page. A separate reader must be able to
// search it before the rest of this large directory is published.
let dense = base.appendingPathComponent("dense")
try fm.createDirectory(at: dense, withIntermediateDirectories: true)
for i in 0..<1600 { try Data().write(to: dense.appendingPathComponent("发票-\(i).pdf")) }
let denseDB = try IndexDatabase(url: store.appendingPathComponent("dense.sqlite3"))
let denseIndex = FileIndex(database: denseDB)
let firstPage = DispatchSemaphore(value: 0)
let resumeBuild = DispatchSemaphore(value: 0)
denseIndex.start(authorizedRoots: [ScanRoot(url: dense)], watch: false, onFirstFiles: {
    firstPage.signal()
    _ = resumeBuild.wait(timeout: .now() + 5)
})
try require(firstPage.wait(timeout: .now() + 10) == .success, "首批索引没有通知搜索面板")
let early = denseIndex.view()
// The root itself is indexed as a folder, but the first page prioritizes files.
try require(early.scanning && early.count > 0 && early.count < 1600 &&
            (try denseDB.count(parsed: .parse("发票"))) == early.count, "首批数据未提交或无法搜索")
try require(try timeIndexCount(denseDB) == 0, "首批可搜时不应已创建时间索引")
resumeBuild.signal()
try wait("大目录未完成索引") { !denseIndex.view().scanning }
try wait("大目录索引尚未完成后台整理") { (try? denseDB.hasPendingCompaction()) == false }
try require(try timeIndexCount(denseDB) == 2, "首次建库完成前未补齐排序索引")
try require(denseIndex.view().revision > early.revision && denseDB.fileCount == 1601 &&
            (try denseDB.count(parsed: .parse("fp"))) == 1600, "首批写入后重复、丢失或未刷新")
denseIndex.stop()
denseIndex.start(roots: [dense], watch: false)
try require(!denseIndex.view().scanning && denseDB.fileCount == 1601, "已完成的大目录应直接复用")
denseIndex.stop()

// Cancelling from a first-page callback must leave a resumable checkpoint.
// Remove a file while interrupted and check that a partial row cannot survive.
let buildInterrupted = DispatchSemaphore(value: 0)
denseIndex.start(authorizedRoots: [ScanRoot(url: dense)], watch: false, forceRebuild: true, onFirstFiles: {
    denseIndex.stop()
    buildInterrupted.signal()
})
try require(buildInterrupted.wait(timeout: .now() + 10) == .success, "取消索引时发生阻塞")
let partial = try denseDB.search(parsed: .parse("发票"), order: .name, ascending: true, limit: 1)
try require(partial?.rows.count == 1, "未能读到中断前的首批文件")
if let path = partial?.rows.first?.path { try fm.removeItem(atPath: path) }
denseIndex.start(roots: [dense], watch: false)
try wait("中断后未能重新建立索引") { !denseIndex.view().scanning }
try require(try timeIndexCount(denseDB) == 2, "中断恢复后缺失时间索引")
try require(denseDB.fileCount == 1600 && (try denseDB.count(parsed: .parse("发票"))) == 1599,
            "中断恢复后残留旧数据或缺失文件")
denseIndex.stop()

// A filesystem access warning is not a database consistency failure. Marking
// the snapshot complete prevents the same inaccessible path from triggering a
// full traversal on every launch.
let missingRoot = base.appendingPathComponent("missing-root", isDirectory: true)
let warningURL = store.appendingPathComponent("warning.sqlite3")
let warningDatabase = try IndexDatabase(url: warningURL)
let warningRoot = ScanRoot(url: missingRoot)
let warningIndex = FileIndex(timeout: 2, database: warningDatabase)
warningIndex.start(authorizedRoots: [warningRoot], watch: false)
try wait("不可读目录扫描未结束") { !warningIndex.view().scanning }
try require(warningIndex.view().errorCount > 0, "首次扫描没有上报访问提示")
try require(try warningDatabase.prepare(roots: [warningRoot, warningRoot]), "重复授权路径不应使已完成的索引再次扫描")
warningIndex.stop()
let restoredWarningIndex = FileIndex(timeout: 2, database: warningDatabase)
restoredWarningIndex.start(authorizedRoots: [warningRoot], watch: false)
try require(!restoredWarningIndex.view().scanning && restoredWarningIndex.view().errorCount > 0,
            "重启后缓存索引丢失了目录访问提示")

let warnings = restoredWarningIndex.folderStatus()
try require(!warnings.scanning && !warnings.failed && !warnings.warnings(in: warningRoot.path).isEmpty,
            "设置页应能在重新打开后报告访问失败的目录")
try require(warnings.warnings(in: String(warningRoot.path.dropLast())).isEmpty,
            "访问提示不应归到名字相似的其它目录")
try require(!warnings.warnings(in: missingRoot.deletingLastPathComponent().path).isEmpty,
            "子目录访问失败应显示在所属的已授权目录旁")

// A failed SQLite update must not acknowledge newer filesystem events. The
// previous checkpoint is intentionally retained so replay can repair the gap.
try warningDatabase.finishUpdate(checkpoint: 1234, complete: true)
try warningDatabase.invalidateCache()
try require(warningDatabase.checkpoint == 1234, "失效缓存错误推进了 FSEvents checkpoint")
try require(!(try warningDatabase.prepare(roots: [warningRoot])), "失效缓存没有触发下次启动重建")

// Downgrade the test snapshot to the actual persisted file/owner layout.
// Do not just change user_version on a dictionary database.
let legacyLayout = """
    CREATE TABLE directories(path TEXT PRIMARY KEY,parent TEXT NOT NULL,device INTEGER NOT NULL,inode TEXT NOT NULL);
    INSERT INTO directories SELECT d.path,p.path,d.device,d.inode FROM dirs d JOIN dirs p ON d.parent_id=p.id;
    CREATE TABLE old_files(id INTEGER PRIMARY KEY,path TEXT NOT NULL UNIQUE,scan_dir TEXT NOT NULL,
      name TEXT NOT NULL,name_norm TEXT NOT NULL,stem_norm TEXT NOT NULL,phonetic TEXT NOT NULL,
      search_text TEXT NOT NULL,kind TEXT NOT NULL,modified REAL NOT NULL,created REAL NOT NULL,size_bytes INTEGER);
    INSERT INTO old_files SELECT id,path,scan_dir,name,name_norm,stem_norm,phonetic,search_text,kind,modified,created,size_bytes FROM files;
    DROP VIEW files; DROP TABLE file_fts; DROP TABLE short_fts;
    DROP TABLE items; DROP TABLE kinds; DROP TABLE names; DROP TABLE dirs;
    ALTER TABLE old_files RENAME TO files;
    """

let migrationRoot = base.appendingPathComponent("migration-root")
let migrationFolder = migrationRoot.appendingPathComponent("existing-folder")
try fm.createDirectory(at: migrationFolder, withIntermediateDirectories: true)
try Data(repeating: 65, count: 2048).write(to: migrationFolder.appendingPathComponent("migration-sample.txt"))
let migrationURL = store.appendingPathComponent("migration.sqlite3")
do {
    let fixture = try IndexDatabase(url: migrationURL)
    let initialIndex = FileIndex(timeout: 3, database: fixture)
    initialIndex.start(roots: [migrationRoot], watch: false)
    try wait("旧索引测试目录未收录") { fixture.fileCount >= 2 && !initialIndex.view().scanning }
    try fixture.finishUpdate(checkpoint: 0, complete: true)
    initialIndex.stop()
}
do {
    var oldDatabase: OpaquePointer?
    try require(sqlite3_open_v2(migrationURL.path, &oldDatabase, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, "无法打开迁移测试库")
    defer { sqlite3_close(oldDatabase) }
    try require(sqlite3_exec(oldDatabase, legacyLayout + "UPDATE files SET size_bytes=NULL; PRAGMA user_version=4;", nil, nil, nil) == SQLITE_OK,
                "无法准备带有旧目录记录的迁移测试库")
}
// A mismatched derived field must abort the whole migration. Repair the
// fixture only after proving the original table and schema version survived.
do {
    var raw: OpaquePointer?
    defer { sqlite3_close(raw) }
    try require(sqlite3_open_v2(migrationURL.path, &raw, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
                "未能打开旧库副本")
    try require(sqlite3_exec(raw, """
        CREATE TABLE saved_text AS SELECT id,search_text FROM files;
        UPDATE files SET search_text='invalid' WHERE id=(SELECT min(id) FROM files);
        """, nil, nil, nil) == SQLITE_OK, "未能注入迁移差异")
    do {
        let invalid = try IndexDatabase(url: migrationURL)
        _ = try invalid.prepare(roots: [ScanRoot(url: migrationRoot)])
        try require(false, "未拒绝损坏的旧索引")
    } catch IndexDatabaseError.sqlite(_, let message) {
        try require(message.contains("索引转换校验失败"), "迁移因非校验原因失败")
    }
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    try require(sqlite3_prepare_v2(raw, """
        SELECT user_version=4 AND (SELECT count(*) FROM files)=(SELECT count(*) FROM saved_text)
          AND EXISTS(SELECT 1 FROM files WHERE search_text='invalid') FROM pragma_user_version
        """, -1, &stmt, nil) == SQLITE_OK && sqlite3_step(stmt) == SQLITE_ROW &&
        sqlite3_column_int(stmt, 0) == 1, "校验失败后原记录或版本未回滚")
    sqlite3_reset(stmt)
    try require(sqlite3_exec(raw, """
        UPDATE files SET search_text=(SELECT search_text FROM saved_text WHERE id=files.id);
        DROP TABLE saved_text;
        """, nil, nil, nil) == SQLITE_OK, "未能恢复迁移测试数据")
    print("PASS：旧索引校验失败完整回滚")
}
let upgraded = try IndexDatabase(url: migrationURL)
try require(upgraded.needsSizeBackfill && upgraded.fileCount >= 2, "升级时应保留可用的文件名索引")
let migrationIndex = FileIndex(timeout: 3, database: upgraded)
migrationIndex.start(roots: [migrationRoot], watch: false)
try wait("升级后旧子目录的大小回填未完成") { !upgraded.needsSizeBackfill }
let migrated = try upgraded.search(parsed: .parse("migration-sample"), order: .size, ascending: false, limit: 10)
try require(migrated?.rows.first?.sizeBytes == 2048, "回填必须读取已存在的子目录，而不是只扫描授权根目录")
migrationIndex.stop()

print("PASS：SQLite 持久化、健康启动、文件大小升级回填、短词/拼音/首字母、数字排序、完整命中、类型/日期、异步总数、强制重建、仅损坏恢复、访问提示跨重启、checkpoint 一致性与离线事件补齐均通过。")

let sampleIndex = try IndexDatabase(url: store.appendingPathComponent("names-and-types.sqlite3"))
let samples = ["项目封面@2x.png", "2026-03 合同.pdf", "项目预算.xlsx", "项目预算.csv", "项目预算.ods",
               "项目图片.tif", "项目图片.heif", "项目图片.avif", "项目视频.mts"].map {
    FileEntry(path: "/sample/" + $0, modified: now, created: now, kind: ($0 as NSString).pathExtension)
}
_ = try sampleIndex.replaceDirectory(path: "/sample", entries: samples, children: [:])
for (query, scope, expected) in [
    ("项目封面@2x.png", FileTypeScope.all, 1), ("2026-03 合同.pdf", .all, 1),
    ("项目 xlsx", .document, 3), ("项目 .xlsx", .document, 1), ("项目 表格", .document, 3), ("项目", .image, 4),
    ("项目", .other, 0), ("项目", .video, 1)
] {
    let parsed = ParsedSearchQuery.parse(query, typeScope: scope)
    var shown = -1
    let counts = try sampleIndex.searchWithCounts(parsed: parsed, order: .relevance, ascending: true, limit: 100,
        allowSpellingFallback: true, cancellation: SearchCancellation()) { page in shown = page.rows.count }
    try require(shown == expected && counts?.total == expected && counts?.types.count(for: scope) == expected,
                "名称、分类或计数不一致 \(query) \(scope)")
}
print("PASS：完整文件名、精准扩展名、媒体分类和 SQLite 计数一致")

do {
    let names = ["封面.png", "PNG转换工具.zip", "照片.jpg", "jpg教程.pdf", "说明.txt", "txt使用说明.pdf",
                 "合同.docx", "合同.doc", "合同.rtf", "合同.pages", "预算.xlsx", "预算.xls", "预算.csv", "预算.numbers"]
    let records = names.map { FileEntry(path: "/recall/" + $0, modified: now, created: now, kind: ($0 as NSString).pathExtension) }
    _ = try sampleIndex.replaceDirectory(path: "/recall", entries: records, children: [:])
    for (word, range) in [("png", 0..<2), ("jpg", 2..<4), ("txt", 4..<6), ("docx", 6..<10), ("xlsx", 10..<14)] {
        for token in [word, "." + word] {
            let parsed = ParsedSearchQuery.parse(token + "@recall")
            let expected = token == word ? Set(names[range]) : Set([names[range.lowerBound]])
            let memory = QuickSearch.search(pages: [.init(entries: records)], parsed: parsed, order: .relevance, ascending: true, limit: 100)
            var disk = Set<String>()
            let counts = try sampleIndex.searchWithCounts(parsed: parsed, order: .relevance, ascending: true, limit: 100,
                allowSpellingFallback: true, cancellation: SearchCancellation()) { disk = Set($0.rows.map(\.name)) }
            try require(Set(memory?.rows.map(\.name) ?? []) == expected && disk == expected && counts?.total == expected.count,
                        "扩展名召回不一致 \(token) \(disk)")
        }
    }
}
print("PASS：五组宽泛搜索与带点精确搜索，内存和 SQLite 一致")

// Timestamps deliberately favour the least relevant candidate.
do {
    let db = try IndexDatabase(url: store.appendingPathComponent("name-relevance.sqlite3"))
    let cases: [(String, [String])] = [
        ("png", ["旧封面.png", "PNG转换工具.zip"]),
        ("账单 XLSX", ["账单.xlsx", "账单.xls", "账单.csv"]),
        ("docx", ["合同.docx", "草案.doc", "归档.pages"]),
        ("项目 合同", ["项目合同.pdf", "项目-合同.pdf", "项目采购合同.pdf", "合同管理项目汇总.pdf"]),
        ("hetong", ["hetong.txt", "合同.pdf", "合同模板.pdf", "采购合同.pdf", "项目采购合同.pdf"]),
        ("ht", ["合同.pdf", "合同模板.pdf", "采购合同.pdf", "项目采购合同.pdf"])
    ]
    for (term, expected) in cases {
        let records = expected.enumerated().map { i, name in
            FileEntry(path: "/rank/" + name, modified: now.addingTimeInterval(Double(i)), created: now,
                      kind: (name as NSString).pathExtension)
        }
        _ = try db.replaceDirectory(path: "/rank", entries: records, children: [:])
        let query = ParsedSearchQuery.parse(term)
        for order in [SearchOrder.relevance, .modified] {
            let names = order == .relevance ? expected : Array(expected.reversed())
            let memory = QuickSearch.search(pages: [SearchPage(entries: records)], parsed: query,
                order: order, ascending: false, limit: 100)
            let disk = try db.search(parsed: query, order: order, ascending: false, limit: 100)
            try require(memory?.rows.map(\.name) == names && disk?.rows.map(\.name) == names,
                        "匹配顺序错误 \(term) \(order) \(String(describing: disk?.rows.map(\.name)))")
        }
    }
    print("PASS：格式优先、同类格式、多词间距、全拼和首字母，保留手动修改时间排序")
}

// A continuation may append rows only while its query and database snapshot match.
do {
    let db = try IndexDatabase(url: store.appendingPathComponent("paging.sqlite3"))
    let root = "/paging"
    let entries = (0..<1235).map { i -> FileEntry in
        let ext = i % 3 == 0 ? "png" : "pdf"
        let folder = i % 2 == 0 ? "财务" : "文档"
        return FileEntry(path: "/paging/\(folder)/xcode-合同-\(i).\(ext)", modified: now, created: now,
                         kind: ext, sizeBytes: Int64(i % 9))
    }
    _ = try db.replaceDirectory(path: root, entries: entries, children: [:])
    func read(_ term: String, _ limit: Int, _ cursor: SearchContinuation?, order: SearchOrder = .relevance,
              ascending: Bool = true, excluded: [String] = []) throws -> DatabaseSearchResult {
        let query = ParsedSearchQuery.parse(term, excludedFolders: excluded)
        var page: DatabaseSearchResult?
        let count = try db.searchWithCounts(parsed: query, order: order, ascending: ascending,
            limit: limit, allowSpellingFallback: true, cancellation: SearchCancellation(), continuing: cursor) { page = $0 }
        guard let page, let count else { throw NSError(domain: "MissingPage", code: 1) }
        try require(page.offset + page.rows.count == min(count.total, limit), "翻页结果与总数不符")
        try require((page.continuation != nil) == (limit < count.total), "翻页结束标记错误")
        return page
    }
    for order in SearchOrder.allCases {
        for ascending in [true, false] {
            let query = order == .name ? "xcdoe" : "合同"
            let expected = try db.search(parsed: .parse(query), order: order, ascending: ascending,
                                         limit: 1500, allowSpellingFallback: true)!.rows
            var items = [FileEntry]()
            var cursor: SearchContinuation?
            repeat {
                let page = try read(query, items.count + 100, cursor, order: order, ascending: ascending)
                try require(page.offset == items.count && page.rows.count <= 100, "翻页重复读取")
                items += page.rows
                cursor = page.continuation
            } while cursor != nil
            try require(items == expected && items.count == entries.count, "翻页顺序、拼写近似或末页不正确")
        }
    }
    let first = try read("合同", 100, nil)
    let second = try read("合同", 200, first.continuation)
    try require(try read("合同", 300, second.continuation, ascending: false).offset == 0, "排序切换后复用旧页")
    let scoped = try read("合同@财", 300, second.continuation, excluded: ["文档"])
    try require(scoped.offset == 0 && scoped.rows.allSatisfy { $0.path.contains("/财务/") }, "切换范围后复用旧页")
    let cancel = SearchCancellation()
    cancel.cancel()
    let result = try db.searchWithCounts(parsed: .parse("合同"), order: .relevance, ascending: true, limit: 300,
        allowSpellingFallback: true, cancellation: cancel, continuing: second.continuation) { _ in
        throw NSError(domain: "CancelledPage", code: 1)
    }
    try require(result == nil, "取消请求仍返回翻页结果")
    let cached = try read("合同", 100, nil)
    try require(cached.rows == first.rows, "缓存首屏顺序错误")
    let cancelled = try db.searchWithCounts(parsed: .parse("合同"), order: .relevance, ascending: true,
        limit: 100, allowSpellingFallback: true, cancellation: cancel) { _ in
        throw NSError(domain: "CancelledCache", code: 1)
    }
    try require(cancelled == nil, "已取消搜索不应返回缓存")
    try require(try db.directoryCandidates(matching: "", cancellation: cancel).isEmpty, "已取消的目录建议应为空")
    let changed = [filterEntry("/paging/合同.pdf")] + Array(entries.dropFirst(40))
    _ = try db.replaceDirectory(path: root, entries: changed, children: [:])
    let updated = try read("合同", 100, nil)
    let fresh = try db.search(parsed: .parse("合同"), order: .relevance, ascending: true, limit: 100)
    try require(updated.rows == fresh?.rows && updated.rows != cached.rows, "写入后仍读到旧的首屏")
    db.releaseSearchCache()
    try require(try read("合同", 100, nil).rows == updated.rows, "释放缓存后首屏错误")
    let refreshed = try read("合同", 300, second.continuation)
    let expected = try db.search(parsed: .parse("合同"), order: .relevance, ascending: true, limit: 300)
    try require(refreshed.offset == 0 && refreshed.rows == expected?.rows, "索引变化未废弃旧分页")
    print("PASS：增量分页、末页、排序、取消、目录筛选及索引变更后刷新")
}
// A commit between the first page and the count must not mix snapshots.
// A second lookup must observe the commit, including metadata-only edits.
do {
    let db = try IndexDatabase(url: store.appendingPathComponent("snapshot.sqlite3"))
    let root = "/snapshot"
    let initial = (0..<5).map { filterEntry("/snapshot/账单-\($0).pdf") }
    let revised = FileEntry(path: initial[0].path, modified: now, created: now, kind: "pdf", sizeBytes: 42)
    let replacement = [initial[0], revised, filterEntry("/snapshot/账单-新.pdf")]
    _ = try db.replaceDirectory(path: root, entries: initial, children: [:])
    let query = ParsedSearchQuery.parse("账单")
    let previous = try db.searchWithCounts(parsed: query, order: .relevance, ascending: true, limit: 1,
                                            cancellation: SearchCancellation()) { page in
        try require(page.rows.count == 1 && page.hasMore, "未获取预期首屏")
        _ = try db.replaceDirectory(path: root, entries: replacement, children: [:])
    }
    try require(previous?.total == 5 && db.fileCount == 2, "同一次搜索的首屏和总数未使用同一快照")
    for limit in [1, 100, 100] {
        let current = try db.searchWithCounts(parsed: query, order: .relevance, ascending: true, limit: limit,
                                              cancellation: SearchCancellation()) { page in
            if limit == 100 {
                try require(Set(page.rows.map(\.path)) == Set(replacement.map(\.path)), "增删或重复路径未正确处理")
                try require(page.rows.first(where: { $0.path == revised.path })?.sizeBytes == 42, "更新元数据失败")
            }
        }
        try require(current?.total == 2 && current?.types.count(for: .document) == 2, "提交后缓存数量未刷新")
    }
    print("PASS：读写快照、首屏缓存失效、路径去重和元数据更新")
}

// Compare accelerated first pages to the full ranking, including older exact
// matches, a tied timestamp, literal wildcard characters and a sparse prefix.
do {
    let db = try IndexDatabase(url: store.appendingPathComponent("common.sqlite3"))
    var entries: [FileEntry] = []
    for i in 0..<9200 {
        let folder = i.isMultiple(of: 7) ? "排除" : "资料"
        let name = i.isMultiple(of: 3) ? "旧合同" : "合同"
        let ext = i.isMultiple(of: 4) ? "jpg" : "pdf"
        let stamp = now.addingTimeInterval(Double(i / 50))
        entries.append(FileEntry(path: "/test/\(folder)/\(name)-\(i)%_.\(ext)", modified: stamp, created: now, kind: ext))
    }
    let exact = FileEntry(path: "/test/资料/合同.pdf", modified: .distantPast, created: now, kind: "pdf")
    entries.append(exact)
    _ = try db.replaceDirectory(path: "/test", entries: entries, children: [:])
    let queries: [ParsedSearchQuery] = [
        .parse("合同"), .parse("合同", excludedFolders: ["排除"], typeScope: .image),
        .parse("合同", exactDirectories: ["/test/排除"]), .parse("合同@资料"),
        .parse("同"), .parse("ht"), .parse("%"), .parse("_"), .parse("合同 pdf")
    ]
    for query in queries {
        let ranked = try db.search(parsed: query, order: .relevance, ascending: true, limit: 250)
        var received: [FileEntry] = []
        var cursor: SearchContinuation?
        for limit in [100, 200] {
            let counts = try db.searchWithCounts(parsed: query, order: .relevance, ascending: true,
                limit: limit, cancellation: SearchCancellation(), continuing: cursor) { page in
                try require(page.offset == received.count, "短词续页位置错误")
                received += page.rows
                cursor = page.continuation
            }
            let expected = try db.count(parsed: query)
            try require(counts?.total == expected && Array(ranked!.rows.prefix(limit)) == received, "高频搜索排序或计数错误 \(query.rawText)")
        }
    }
    let first = try db.search(parsed: .parse("合同"), order: .relevance, ascending: true, limit: 1)
    try require(first?.rows.first?.path == exact.path, "较早的完整匹配被截断")
    print("PASS：高频短词、旧文件、时间并列、拼音、通配字符、范围和续页与全量排序一致")
}

// Match a whole path component tree once, including folder items that
// belong to their parent and literal paths belonging to a different owner.
do {
    let db = try IndexDatabase(url: store.appendingPathComponent("directory-filter.sqlite3"))
    let root = "/项目"
    let finance = root + "/财务资料"
    let ignored = finance + "/Archive"
    let deep = ignored + "/报表"
    let sibling = root + "/财务资料库"
    let alternate = "/其他/财务"
    func folder(_ path: String) -> FileEntry {
        FileEntry(path: path, modified: now, created: now, kind: "文件夹")
    }
    let outside = (0..<9000).map { filterEntry(root + "/report-\($0).pdf") }
    let roots = [folder(finance), folder(sibling), filterEntry(alternate + "/report-1.pdf"),
                 folder(alternate), filterEntry("/其他/不相关.pdf")]
    _ = try db.replaceDirectory(path: root, entries: outside + roots, children: [:])
    let first = (0..<143).map { filterEntry(finance + "/report-\($0).pdf") } +
        [folder(ignored), filterEntry("/其他/report-literal.pdf"), folder(finance + "/Édition")]
    let second = [folder(deep), filterEntry(ignored + "/report-1.pdf")]
    let third = [filterEntry(deep + "/report-2.pdf")]
    let more = [filterEntry(sibling + "/report-2.pdf"), filterEntry(sibling + "/report-3.pdf")]
    _ = try db.replaceDirectory(path: finance, entries: first, children: [:])
    _ = try db.replaceDirectory(path: ignored, entries: second, children: [:])
    _ = try db.replaceDirectory(path: deep, entries: third, children: [:])
    _ = try db.replaceDirectory(path: sibling, entries: more, children: [:])
    var all = roots + outside
    all += first + second + third + more
    func verify(_ text: String, _ excluded: [String] = []) throws {
        let query = ParsedSearchQuery.parse(text, excludedFolders: excluded)
        let expected = all.filter { query.matches($0) && (query.text.isEmpty || $0.searchableText.contains(query.text)) }
        var actual = [String]()
        var next: SearchContinuation?
        repeat {
            let total = try db.searchWithCounts(parsed: query, order: .modified, ascending: true,
                                               limit: actual.count + 100, cancellation: SearchCancellation(),
                                               continuing: next) { page in
                try require(page.offset == actual.count, "目录翻页位置错误")
                actual += page.rows.map(\.path)
                next = page.continuation
            }
            try require(total?.total == expected.count && total?.types.count(for: .all) == expected.count,
                        "目录统计与逐项匹配不符 \(text) \(total?.total ?? -1) / \(expected.count)")
        } while next != nil
        try require(actual.count == expected.count && Set(actual) == Set(expected.map(\.path)),
                    "目录范围、文件夹自身或路径例外不一致")
    }
    try verify("@财务")
    try verify("re@财务", ["archive"])
    try verify("@财务", ["ARCHIVE", "财务资料库"])
    try verify("@e\u{301}di")
    try verify("@项目", ["财务资料"])
    try verify("re", ["财务资料", "资料"])
    try verify("re", ["missing-directory"])
    let extra = filterEntry(finance + "/report-final.pdf")
    _ = try db.replaceDirectory(path: finance, entries: first + [extra], children: [:])
    all.append(extra)
    try verify("@财务")
    try db.clearAll()
    try require(try db.count(parsed: .parse("@财务")) == 0, "清空后仍命中旧目录")
    print("PASS：目录范围、排除、文件夹自身、Unicode、路径例外、计数和快照失效")
}


// Exercise the two refill boundaries on a mixed catalogue. A full search
// with a large limit is the reference implementation without a time window.
do {
    let database = try IndexDatabase(url: store.appendingPathComponent("windows.sqlite3"))
    let path = "/windows"
    var rows: [FileEntry] = []
    for i in 0..<33000 {
        let parent = i < 1000 ? "小目录" : "归档"
        // An early literal substring, prefix and exact stem must outrank
        // newer Pinyin-only matches, even on later pages.
        let name: String
        switch i {
        case 0: name = "ht"
        case 1: name = "ht-旧"
        case 2...129: name = "旧-ht-\(i)"
        case 130: name = "同-较早的前缀"
        case 5500...6009: name = "ab-合同-\(i)"
        case 6010...18500: name = "合同-ab-\(i)"
        default: name = "合同-\(i)"
        }
        let time = now.addingTimeInterval(Double(i / 11))
        rows.append(FileEntry(path: "\(path)/\(parent)/\(name).pdf", modified: time, created: now, kind: "pdf"))
    }
    _ = try database.replaceDirectory(path: path, entries: rows, children: [:])
    func comparePages(_ query: ParsedSearchQuery, _ order: SearchOrder, _ ascending: Bool, _ pages: Int) throws {
        let size = pages * 100
        let expected = try database.search(parsed: query, order: order, ascending: ascending, limit: size + 1)!
        let total = try database.count(parsed: query)!
        let categories = try database.typeCounts(parsed: query)!
        var cursor: SearchContinuation?
        var seen = [FileEntry]()
        for page in 1...pages {
            let count = try database.searchWithCounts(parsed: query, order: order, ascending: ascending, limit: page * 100,
                cancellation: SearchCancellation(), continuing: cursor) { result in
                    try require(result.offset == seen.count, "连续翻页位置丢失")
                    seen += result.rows
                    cursor = result.continuation
                }
            try require(count?.total == total && count?.types.count(for: .all) == categories.count(for: .all),
                        "范围或分类计数发生变化")
            try require((cursor != nil) == (seen.count < total), "末页判断错误")
        }
        _ = try database.searchWithCounts(parsed: query, order: order, ascending: ascending, limit: size,
            cancellation: SearchCancellation()) { restored in
            try require(restored.offset == 0 && restored.rows == seen, "恢复翻页结果时条目顺序发生变化")
        }
        try require(seen == Array(expected.rows.prefix(size)), "窗口排序不一致 \(query.rawText) \(order) \(ascending)")
    }
    let matching = ParsedSearchQuery.parse("合同").withinRoot(path)
    // Exhaust the prefix tier in the middle of a page and continue
    // through older timestamp ties. 'ab' is also a frequent substring.
    try comparePages(.parse("ab").withinRoot(path), .relevance, false, 65)
    for word in ["合同", "ht", "同"] {
        try comparePages(.parse(word).withinRoot(path), .relevance, false, 13)
    }
    for ascending in [true, false] {
        try comparePages(matching, .modified, ascending, 13)
        for order in [SearchOrder.created, .kind, .size, .name] {
            try comparePages(matching, order, ascending, order == .kind || order == .size ? 20 : 4)
        }
    }
    let scoped = ParsedSearchQuery.parse("合同", exactDirectories: [path + "/小目录"]).withinRoot(path)
    try comparePages(scoped, .relevance, false, 9)
    try require(try database.count(parsed: scoped) == 869, "小目录内匹配范围错误")
    let empty = ParsedSearchQuery.parse("合同", typeScope: .image).withinRoot(path)
    func readTab(_ query: ParsedSearchQuery, _ expected: Int) throws {
        var delivered = false
        let count = try database.searchWithCounts(parsed: query, order: .relevance, ascending: false, limit: 100,
            allowSpellingFallback: true, cancellation: SearchCancellation()) { result in
                try require(!delivered && result.rows.count == min(expected,100) && !result.usedSpellingFallback,
                            "切换分类丢失或重复交付")
                delivered = true
            }
        try require(delivered && count?.total == expected, "分类切换复用了失效的计数")
    }
    try readTab(matching, 32869)
    try readTab(empty, 0)
    _ = try database.replaceDirectory(path: "/windows/新目录", entries: [
        FileEntry(path: "/windows/新目录/合同.png", modified: now, created: now, kind: "png")
    ], children: [:])
    try readTab(empty, 1)
    try readTab(.parse("合同", typeScope: .image).withinRoot("/windows/小目录"), 0)
    try readTab(empty, 1)
    // All rows tied at the cutoff must fall back to deterministic ordering.
    let ties = (0..<8300).map { i in
        FileEntry(path: "/windows/同刻/计划-\(i).pdf", modified: now.addingTimeInterval(9000), created: now, kind: "pdf")
    }
    _ = try database.replaceDirectory(path: "/windows/同刻", entries: ties, children: [:])
    try comparePages(.parse("计划"), .modified, false, 3)
    try comparePages(.parse("计划"), .relevance, false, 3)
    print("PASS：小目录、空分类失效、拼音与较早直接命中、修改时间双向排序、跨窗口翻页和时间并列")
}

// Verify the old short-token table can be retired without touching the
// filesystem. The synthetic paths below have never existed.
do {
    let file = store.appendingPathComponent("postings.sqlite3")
    let dir = "/postings"
    let names = ["合同-ht.txt", "合同.pdf", "ht.txt", "a%_b.txt", "👨‍👩‍👧‍👧.jpg", "Ｃａｆｅ́.pdf", "h t.txt"]
    let entries = names.map { filterEntry(dir + "/" + $0) }
    do {
        let db = try IndexDatabase(url: file)
        _ = try db.replaceDirectory(path: dir, entries: entries, children: [:])
        try db.finishUpdate(checkpoint: 71, complete: true)
    }
    do {
        var handle: OpaquePointer?
        try require(sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, "准备短词旧库失败")
        defer { sqlite3_close(handle) }
        let sql = legacyLayout + """
            CREATE TABLE short_tokens(token TEXT,file_id INTEGER REFERENCES files(id) ON DELETE CASCADE,
                PRIMARY KEY(token,file_id)) WITHOUT ROWID;
            CREATE INDEX short_tokens_file ON short_tokens(file_id);
            INSERT INTO short_tokens VALUES('ht',1);
            PRAGMA user_version=5;
            """
        try require(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK, "构建短词旧库失败")
    }
    let db = try IndexDatabase(url: file)
    func verifyNames(_ term: String, _ expected: [String]) throws {
        let query = ParsedSearchQuery.parse(term)
        let results = try db.search(parsed: query, order: .relevance, ascending: true, limit: 20)!
        try require(Set(results.rows.map(\.name)) == Set(expected) && results.rows.count == expected.count,
                    "短词范围、去重或触发器不正确 \(term)：\(results.rows.map(\.name))")
        try require(try db.count(parsed: query) == expected.count, "分类计数不正确 \(term)")
    }
    try verifyNames("ht", Array(names.prefix(3)))
    try verifyNames("合同", Array(names.prefix(2)))
    try verifyNames("%_", [names[3]])
    try verifyNames("👨", [])
    try verifyNames("👨‍👩‍👧‍👧", [names[4]])
    try verifyNames("fé", [names[5]])
    try require(db.checkpoint == 71 && db.fileCount == entries.count, "短词升级丢失检查点或文件")
    _ = try db.replaceDirectory(path: dir, entries: [entries[1]], children: [:])
    try verifyNames("ht", [names[1]])
    try verifyNames("%_", [])
    try db.clearAll()
    try verifyNames("ht", [])
    try verifyNames("hetong", [])
    _ = try db.replaceDirectory(path: dir, entries: [entries[0]], children: [:])
    try verifyNames("ht", [names[0]])
    try verifyNames("hetong", [names[0]])
    print("PASS：v5 原地升级、拼音与原名去重、特殊字符、清空后复用行号")
}

// Names are shared between directories, but deleting one copy must not drop
// another copy's short or long postings. Exercise both fresh and migrated DBs.
do {
    let url = store.appendingPathComponent("dictionary.sqlite3")
    let parent = "/catalog"
    let a = parent + "/a", b = parent + "/b"
    func entry(_ dir: String, _ name: String = "合同-2026.pdf", bytes: Int64 = 7) -> FileEntry {
        FileEntry(path: dir + "/" + name, modified: now, created: now, kind: "pdf", sizeBytes: bytes)
    }
    func inspect(_ sql: String) throws -> Int {
        var h: OpaquePointer?, stmt: OpaquePointer?
        try require(sqlite3_open_v2(url.path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, "读取字典库失败")
        defer { sqlite3_finalize(stmt); sqlite3_close(h) }
        try require(sqlite3_prepare_v2(h, sql, -1, &stmt, nil) == SQLITE_OK && sqlite3_step(stmt) == SQLITE_ROW, "检查字典失败")
        return Int(sqlite3_column_int64(stmt, 0))
    }
    do {
        let db = try IndexDatabase(url: url)
        _ = try db.replaceDirectory(path: a, entries: [entry(a)], children: [:])
        _ = try db.replaceDirectory(path: b, entries: [entry(b,bytes: 99)], children: [:])
        try db.finishUpdate(checkpoint: 9876, complete: true)
        try require(try inspect("SELECT COUNT(*) FROM names") == 1 && db.fileCount == 2, "同名文件没有共享索引")
    }
    func modify(_ sql: String) throws {
        var h: OpaquePointer?
        try require(sqlite3_open_v2(url.path, &h, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, "打开旧库失败")
        defer { sqlite3_close(h) }
        try require(sqlite3_exec(h, sql, nil, nil, nil) == SQLITE_OK, "构造旧库失败")
    }
    try modify(legacyLayout + """
        CREATE VIRTUAL TABLE short_fts USING fts5(keys,content='',columnsize=0,detail=none,tokenize='ascii');
        UPDATE files SET search_text='mismatch' WHERE id=1;
        PRAGMA user_version=6;
        """)
    do {
        let db = try IndexDatabase(url: url)
        var failed = false
        do { _ = try db.count(parsed: .parse("ht")) } catch is IndexDatabaseError { failed = true }
        try require(failed, "不一致的旧库不应提交转换")
        try require(try inspect("PRAGMA user_version") == 6 && inspect("SELECT COUNT(*) FROM files") == 2 &&
                    inspect("SELECT COUNT(*) FROM sqlite_schema WHERE name='short_fts'") == 1 && db.checkpoint == 9876,
                    "转换失败后必须保留旧库和事件检查点")
    }
    try modify("UPDATE files SET search_text=(SELECT search_text FROM files WHERE id=2) WHERE id=1")
    let db = try IndexDatabase(url: url)
    func matches(_ word: String, _ expected: [String], scope: String? = nil) throws {
        let query = ParsedSearchQuery.parse(word).withinRoot(scope)
        guard let reference = try db.search(parsed: query, order: .name, ascending: true, limit: 100) else {
            throw NSError(domain: "DatabaseVerification", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "未取得完整的对照结果"])
        }
        let rows = reference.rows
        try require(rows.map(\.path) == expected, "共享索引路径不正确")
        try require(try db.count(parsed: query) == expected.count && db.typeCounts(parsed: query)?.count(for: .all) == expected.count, "共享索引计数不正确")
    }
    let both = [entry(a).path, entry(b).path]
    try matches("ht 2026", both)
    try matches("合同", [both[0]], scope: a)
    try matches("ht", both, scope: parent)
    try require(try inspect("PRAGMA user_version") == 8 && db.checkpoint == 9876 && inspect("SELECT COUNT(*) FROM names") == 1,
                "v6 迁移后字典或检查点错误")
    _ = try db.replaceDirectory(path: a, entries: [entry(a,bytes: 13)], children: [:])
    let sizes = try db.search(parsed: .parse("ht"), order: .size, ascending: true, limit: 10)!.rows.map(\.sizeBytes)
    try require(sizes == [13,99], "同名文件的大小必须独立更新")
    _ = try db.replaceDirectory(path: a, entries: [entry(a,"改名.pdf")], children: [:])
    try matches("ht", [both[1]])
    try matches("2026", [both[1]])
    _ = try db.replaceDirectory(path: b, entries: [], children: [:])
    try matches("ht", [])
    try matches("2026", [])
    try require(try inspect("SELECT COUNT(*) FROM names") == 1 && inspect("SELECT COUNT(*) FROM pragma_foreign_key_check") == 0, "残留无引用的文件名")
    _ = try db.replaceDirectory(path: a, entries: [], children: [:])
    try require(try inspect("SELECT COUNT(*) FROM names") == 0 && inspect("SELECT COUNT(*) FROM kinds") == 0, "最后一个同名文件被删除后仍残留字典记录")
    let variants = ["CAFÉ.pdf", "cafe.pdf", "Ｃａｆｅ.pdf", "café.png.pdf"]
    _ = try db.replaceDirectory(path: a, entries: variants.map {entry(a,$0)}, children: [:])
    try require(try db.count(parsed: .parse("cafe")) == 4, "大小写、变音或宽度折叠错误地合并了原文件名")
    let many = (0..<420).map { i in entry(a, ["图","图0","图1","图2","图😀","图-","图11","图9"][i%8] + String(i) + String(repeating:"9",count:i%34) + ".pdf") }
    _ = try db.replaceDirectory(path: a, entries: many, children: [:])
    for ascending in [true,false] {
        let query = ParsedSearchQuery.parse("图")
        let full = try db.search(parsed: query, order: .name, ascending: ascending, limit: 500)!.rows
        let first = try db.search(parsed: query, order: .name, ascending: ascending, limit: 100)!.rows
        try require(first == Array(full.prefix(100)) && full.count == many.count, "数字、中文与符号混排的首屏和全量排序不一致")
    }
    print("PASS：v6 失败回滚和重试、共享字典、同名更新/改名/删除、范围、异体拼写、数字排序稳定")
}

// The first-page optimization must not choose an arbitrary subset when
// timestamp, name and relevance are equal across the page boundary.
do {
    let db = try IndexDatabase(url: store.appendingPathComponent("cutoff.sqlite3"))
    let docs = (0..<235).reversed().map { filterEntry("/tie/子目录-\($0)/合同-2026.pdf") }
    _ = try db.replaceDirectory(path: "/tie", entries: docs, children: [:])
    let query = ParsedSearchQuery.parse("ht 2026 pdf").withinRoot("/tie")
    let expected = docs.map(\.path).sorted()
    var cursor: SearchContinuation?
    var paths: [String] = []
    for size in [100,200,300] {
        let counts = try db.searchWithCounts(parsed: query, order: .relevance, ascending: true, limit: size,
            cancellation: SearchCancellation(), continuing: cursor) { page in
                try require(page.offset == paths.count, "同名页偏移错误")
                cursor = page.continuation
                paths += page.rows.map(\.path)
            }
        try require(counts?.total == 235 && paths == Array(expected.prefix(size)), "同名文件分页丢失或重复")
    }
    try require(cursor == nil, "同名文件末页仍有续页")
    print("PASS：235 个同名、同时间文件的组合搜索，含拼音、长词、类型、目录及三页顺序")
}

// Restore the v7 insert triggers on a populated compact index. Reopening
// must preserve its checkpoint without double-indexing subsequent additions.
do {
    let url = store.appendingPathComponent("batch-upgrade.sqlite3")
    let path = "/batch"
    let original = filterEntry(path + "/预算文件.pdf")
    let shared = filterEntry(path + "/nested/预算文件.pdf")
    let added = filterEntry(path + "/报销明细.pdf")
    func sql(_ source: String) throws {
        var raw: OpaquePointer?
        try require(sqlite3_open_v2(url.path, &raw, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, "打开批量写入测试库失败")
        defer { sqlite3_close(raw) }
        try require(sqlite3_exec(raw, source, nil, nil, nil) == SQLITE_OK, "测试库校验失败 \(String(cString: sqlite3_errmsg(raw)))")
    }
    do {
        let db = try IndexDatabase(url: url)
        _ = try db.replaceDirectory(path: path, entries: [original], children: [:])
        try db.finishUpdate(checkpoint: 910, complete: true)
    }
    try sql("""
        CREATE TRIGGER names_ai AFTER INSERT ON names BEGIN
          INSERT INTO file_fts(rowid,search_text) VALUES(new.id,new.search_text);
          INSERT INTO short_fts(rowid,keys) VALUES(new.id,filesight_keys(new.name_norm,new.phonetic));
        END;
        CREATE TRIGGER items_ai AFTER INSERT ON items WHEN new.path_override='' BEGIN
          UPDATE dirs SET direct_n=direct_n+1 WHERE id=new.dir_id;
        END;
        PRAGMA user_version=7;
        """)
    do {
        let db = try IndexDatabase(url: url)
        try require(try db.count(parsed: .parse("预算文件")) == 1 && db.checkpoint == 910, "v7 升级丢失原索引")
        // Abort after the postings have been written but before the commit.
        try sql("""
            CREATE TRIGGER interrupt_batch BEFORE UPDATE OF direct_n ON dirs
            WHEN new.direct_n>old.direct_n BEGIN SELECT RAISE(ABORT,'batch interrupted'); END;
            """)
        var failed = false
        do { _ = try db.replaceDirectory(path: path, entries: [added], children: [:]) }
        catch { failed = true }
        try require(failed && db.fileCount == 1 && db.checkpoint == 910, "失败的批次不应改变计数或检查点")
        try require(try db.count(parsed: .parse("预算")) == 1 && db.count(parsed: .parse("报销明细")) == 0,
                    "中断后可见未提交的索引")
        try sql("DROP TRIGGER interrupt_batch")
    }
    let db = try IndexDatabase(url: url)
    _ = try db.replaceDirectory(path: path, entries: [shared, original, added, added], children: [:])
    try require(try db.count(parsed: .parse("预算文件")) == 2 && db.count(parsed: .parse("报销")) == 1 &&
                db.count(parsed: .parse("报销明细")) == 1 && db.fileCount == 3, "重试后词条、重复路径或同名文件不一致")
    try sql("""
        CREATE TEMP TABLE verify_batch(value INTEGER NOT NULL CHECK(value=1));
        INSERT INTO verify_batch SELECT user_version=8 FROM pragma_user_version;
        INSERT INTO verify_batch SELECT count(*)=0 FROM sqlite_schema WHERE name IN ('names_ai','items_ai');
        INSERT INTO verify_batch SELECT count(*)=2 FROM names;
        INSERT INTO verify_batch SELECT sum(direct_n)=2 FROM dirs;
        INSERT INTO file_fts(file_fts,rank) VALUES('integrity-check',1);
        INSERT INTO short_fts(short_fts) VALUES('integrity-check');
        """)
    _ = try db.replaceDirectory(path: path, entries: [shared, filterEntry(path + "/进度清单.pdf")], children: [:])
    try require(try db.count(parsed: .parse("报销")) == 0 && db.count(parsed: .parse("报销明细")) == 0 &&
                db.count(parsed: .parse("进度清单")) == 1 && db.count(parsed: .parse("预算")) == 1, "复用行号后词条串位")
    print("PASS：v7 原地升级、批量写入失败回滚与重启、重复路径、共享词条、行号复用")
}

// Equal timestamps span both the visible page and the continuation's ID buffer.
// Deliberately insert in the opposite order to the final path tie-break.
do {
    let db = try IndexDatabase(url: store.appendingPathComponent("type-paging.sqlite3"))
    let owner = "/type-paging"
    func photo(_ i: Int) -> FileEntry {
        let ext = i.isMultiple(of: 2) ? "jpg" : "png"
        let path = owner + "/dir-\(i)/same." + ext
        return FileEntry(path: path, modified: now.addingTimeInterval(Double(i % 5)), created: now,
                         kind: ext, sizeBytes: Int64(i))
    }
    let photos = (0..<1457).reversed().map(photo)
    let extra = FileEntry(path: "/outside/image.png", modified: now.addingTimeInterval(1000),
                          created: now, kind: "png", sizeBytes: 1000)
    _ = try db.replaceDirectory(path: owner, entries: photos + [extra, filterEntry(owner + "/document.pdf")], children: [:])
    var filters = FileSearchFilters()
    filters.minimumBytes = 57
    filters.maximumBytes = 1423
    for term in ["image", "png"] {
        let query = ParsedSearchQuery.parse(term, filters: filters).withinRoot(owner)
        let matches = photos.filter { (57...1423).contains($0.sizeBytes!) && (term == "image" || $0.kind == "png") }
        for (order, asc) in [(SearchOrder.relevance, true), (.modified, false), (.modified, true)] {
            let expected = matches.sorted {
                if $0.modified != $1.modified {
                    return order == .modified && asc ? $0.modified < $1.modified : $0.modified > $1.modified
                }
                if $0.name != $1.name { return $0.name < $1.name }
                return $0.path < $1.path
            }.map(\.path)
            var cursor: SearchContinuation?
            var actual: [String] = []
            for limit in stride(from: 100, to: expected.count + 100, by: 100) {
                let counts = try db.searchWithCounts(parsed: query, order: order, ascending: asc, limit: limit,
                    cancellation: SearchCancellation(), continuing: cursor) { page in
                        try require(page.offset == actual.count, "类型分页偏移错误")
                        actual += page.rows.map(\.path)
                        cursor = page.continuation
                    }
                try require(counts?.total == expected.count && actual == Array(expected.prefix(limit)),
                            "\(term) 类型筛选、同时间截断或翻页顺序出错 \(order) \(limit)")
            }
            try require(cursor == nil, "类型搜索末页仍有续页")
        }
    }
    print("PASS：单类型和多类型结合目录、大小筛选，跨 1000 条续页边界，时间正反序和同名并列均一致")
}

// A large scope must not include its sibling, its own record, or any
// foreign literal path. Use mixed sizes, timestamp ties and NULL sizes.
do {
    let db = try IndexDatabase(url: store.appendingPathComponent("deep-window.sqlite3"))
    let folder = "/Downloads/账单"
    let other = folder + "备份"
    let entries = (0..<9300).map { i -> FileEntry in
        let kind = i % 4 == 0 ? "png" : "pdf"
        let time = now.addingTimeInterval(Double(i / 13))
        return FileEntry(path: "\(folder)/ab-\(i).\(kind)", modified: time, created: now, kind: kind,
                         sizeBytes: i % 5 == 0 ? nil : Int64(i % 101))
    }
    let override = filterEntry(other + "/ab-外部.pdf")
    _ = try db.replaceDirectory(path: folder, entries: entries + [override], children: [:])
    let nested = filterEntry(folder + "/ab-内部.pdf")
    _ = try db.replaceDirectory(path: other, entries: [filterEntry(folder), nested], children: [:])
    let scope = ParsedSearchQuery.parse("@Down", exactDirectories: [folder]).withinRoot("/Downloads")
    let first = try db.search(parsed: scope, order: .relevance, ascending: false, limit: 100)!
    let all = try db.search(parsed: scope, order: .relevance, ascending: false, limit: 9500)!
    let expectedPaths = Set(entries.map(\.path) + [nested.path])
    try require(first.rows == Array(all.rows.prefix(100)) && all.rows.count == expectedPaths.count &&
                Set(all.rows.map(\.path)) == expectedPaths, "大目录范围或路径例外错误")
    var filters = FileSearchFilters()
    filters.minimumBytes = 90
    filters.maximumBytes = 95
    let filtered = entries.filter { $0.sizeBytes.map { (90...95).contains($0) } == true }
    for text in ["", "a", "a b", "ab", "a b@Down"] {
        let q = ParsedSearchQuery.parse(text, filters: filters, exactDirectories: [folder]).withinRoot("/Downloads")
        let got = try db.search(parsed: q, order: .modified, ascending: true, limit: 800)!
        try require(Set(got.rows.map(\.path)) == Set(filtered.map(\.path)) &&
                    (try db.count(parsed: q)) == filtered.count, "大小区间或多词交集错误 \(text)")
    }
    // A single uncapped reference query checks the IDs, order and every tie,
    // independently of continuation, shortlist and page restoration.
    func checkPages(_ text: String, _ filter: FileSearchFilters, _ order: SearchOrder,
                    _ asc: Bool, _ label: String, pages: Int = 2) throws {
        let query = ParsedSearchQuery.parse(text, filters: filter, exactDirectories: [folder]).withinRoot("/Downloads")
        guard let reference = try db.search(parsed: query, order: order, ascending: asc, limit: 10000) else {
            throw NSError(domain: "DatabaseVerification", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "未取得完整的对照结果"])
        }
        let baseline = reference.rows
        let images = baseline.filter { $0.kind == "png" }.count
        db.releaseSearchCache()
        var next: SearchContinuation?
        var loaded = 0
        var timings = [Int]()
        for index in 1...pages {
            let start = ProcessInfo.processInfo.systemUptime
            let end = min(index * 100, baseline.count)
            let counts = try db.searchWithCounts(parsed: query, order: order, ascending: asc,
                limit: index * 100, cancellation: SearchCancellation(), continuing: next) { part in
                try require(part.offset == loaded && part.rows.elementsEqual(baseline[loaded..<end]),
                            "分页与全量结果不一致 \(label) \(order) \(asc) 第 \(index) 页")
                next = part.continuation
                loaded = end
            }
            timings.append(Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
            try require(counts?.total == baseline.count && counts?.types.count(for: .image) == images &&
                        (next != nil) == (end < baseline.count), "分页分类数或末页错误 \(label)")
            if next == nil { break }
        }
        let standalone = try db.typeCounts(parsed: query)
        try require(standalone?.count(for: .all) == baseline.count && standalone?.count(for: .image) == images,
                    "独立统计与面板统计不一致 \(label)")
        print("PERF", label, order, asc ? "asc" : "desc", "page_ms", timings)
    }
    var dense = FileSearchFilters()
    dense.minimumBytes = 10
    dense.maximumBytes = 90
    for asc in [false, true] {
        for order in [SearchOrder.modified, .created, .kind, .size, .relevance] {
            if order == .relevance && asc { continue }
            // All entries share a creation timestamp. Exercise oversized ties.
            let pages = order == .created ? 2 : 12
            try checkPages("", .init(), order, asc, "scope", pages: pages)
            try checkPages("a", .init(), order, asc, "short", pages: pages)
            try checkPages("", dense, order, asc, "size", pages: pages)
        }
        var dated = FileSearchFilters()
        dated.date = FileDateFilter(basis: .modified, start: now, end: now.addingTimeInterval(500), phrase: "范围")
        try checkPages("", dated, .created, asc, "modified-created")
        dated.date = FileDateFilter(basis: .created, start: now, end: now.addingTimeInterval(1), phrase: "范围")
        try checkPages("", dated, .modified, asc, "created-modified")
    }
    try checkPages("a b", dense, .size, false, "multi-size", pages: 12)
    try checkPages("a b", dense, .relevance, false, "multi-relevance", pages: 12)
    var media = dense
    media.extensions = ["png", "jpg"]
    try checkPages("", media, .relevance, false, "size-media", pages: 12)
    try checkPages("", media, .created, true, "size-media-created")
    let broad = ParsedSearchQuery.parse("ab").withinRoot("/Downloads")
    for order in [SearchOrder.kind, .size] {
        for asc in [true, false] {
            db.releaseSearchCache()
            let expected = try db.search(parsed: broad, order: order, ascending: asc, limit: 10000)!.rows
            var cursor: SearchContinuation?
            var result = [FileEntry]()
            for page in 1...90 {
                _ = try db.searchWithCounts(parsed: broad, order: order, ascending: asc, limit: page * 100,
                    cancellation: SearchCancellation(), continuing: cursor) { part in
                    try require(part.offset == result.count, "深页偏移错误")
                    result += part.rows
                    cursor = part.continuation
                }
                if [25, 81, 82, 89].contains(page) {
                    _ = try db.searchWithCounts(parsed: scope, order: .modified, ascending: false, limit: 100,
                        cancellation: SearchCancellation()) { _ in }
                    _ = try db.searchWithCounts(parsed: broad, order: order, ascending: asc, limit: result.count,
                        cancellation: SearchCancellation()) { back in
                        try require(back.rows == result && back.offset == 0, "返回后未保留深页")
                        cursor = back.continuation
                    }
                }
            }
            try require(result == Array(expected.prefix(result.count)), "深页排序或空大小并列错误")
        }
    }
    _ = try db.replaceDirectory(path: folder, entries: [], children: [:])
    let fresh = try db.searchWithCounts(parsed: broad, order: .size, ascending: false, limit: 9000,
        cancellation: SearchCancellation()) { try require($0.rows.map(\.path) == [nested.path], "索引变更后未使深页缓存失效") }
    try require(fresh?.total == 1 && (try db.count(parsed: scope)) == 1, "索引变更后未使目录缓存失效")
    // The same predicate must stay correct on both sides of a change of
    // strategy. Use distinct sizes so a single additional hit is observable.
    let edgeRows = (0..<9300).map { i in
        FileEntry(path: "\(folder)/ab-edge-\(i).pdf", modified: now.addingTimeInterval(Double(i)),
                  created: now, kind: "pdf", sizeBytes: Int64(i))
    }
    _ = try db.replaceDirectory(path: folder, entries: edgeRows, children: [:])
    let budget = min(16384, db.fileCount / 12)
    for count in [budget, budget + 1, 4096, 4097] {
        var edge = FileSearchFilters()
        edge.minimumBytes = Int64(edgeRows.count - count)
        let query = ParsedSearchQuery.parse("a", filters: edge, exactDirectories: [folder]).withinRoot("/Downloads")
        try require(try db.count(parsed: query) == count, "大小筛选临界值统计错误 \(count)")
        try checkPages("", edge, .relevance, false, "edge-\(count)", pages: 12)
        try checkPages("a", edge, .size, true, "short-edge-\(count)", pages: 12)
    }
    print("PASS：深页返回、排序续读、大小范围、多词交集、目录边界与缓存失效")
}

// A live index can change between two scroll events. Reject old IDs and
// re-establish the entire prefix, including exact, prefix and interior hits.
do {
    let db = try IndexDatabase(url: store.appendingPathComponent("live-scroll.sqlite3"))
    let source = "/fixture/live"
    let query = ParsedSearchQuery.parse("a")
    let rows = (0..<10000).map { n -> FileEntry in
        let stem = n == 0 ? "a" : (n < 270 ? "a-\(n)" : "doc-a\(n)")
        return FileEntry(path: "\(source)/\(stem).txt", modified: now.addingTimeInterval(Double(n)),
                         created: now, kind: "txt", sizeBytes: Int64(n))
    }
    _ = try db.replaceDirectory(path: source, entries: rows, children: [:])
    var next: SearchContinuation?
    var visible: [FileEntry] = []
    for (step, changed) in ["", "zz", "a", "zz", "", ""].enumerated() {
        let limit = [100, 200, 500, 1700, 1800, 1900][step]
        if !changed.isEmpty {
            _ = try db.replaceDirectory(path: "/fixture/updates", entries: [
                FileEntry(path: "/fixture/updates/\(changed).txt", modified: now, created: now, kind: "txt")
            ], children: [:])
        }
        let reference = try db.search(parsed: query, order: .relevance, ascending: false, limit: 20000)!
        let counts = try db.searchWithCounts(parsed: query, order: .relevance, ascending: false, limit: limit,
                cancellation: SearchCancellation(), continuing: next) { part in
            if part.offset == 0 { visible.removeAll() }
            try require(part.offset == visible.count, "索引变动后续页位置错误")
            visible.append(contentsOf: part.rows)
            next = part.continuation
        }
        try require(counts?.total == reference.rows.count && visible.elementsEqual(reference.rows.prefix(limit)),
                    "翻页期间发生写入后，顺序或总数错误 \(step)")
    }
    print("PASS：翻页途中无关写入、新增命中、移除命中及继续滚动")
}

do {
    let db = try IndexDatabase(url: store.appendingPathComponent("rank-ties.sqlite3"))
    for group in 0..<60 {
        let folder = "/fixture/组\(group)"
        let rows = (0..<160).map { n -> FileEntry in
            let kind = n % 2 == 0 ? "pdf" : "txt"
            return FileEntry(path: "\(folder)/合同-\(n).\(kind)", modified: now, created: now,
                             kind: kind, sizeBytes: n % 3 == 0 ? nil : 1024)
        }
        _ = try db.replaceDirectory(path: folder, entries: rows, children: [:])
    }
    var filter = FileSearchFilters()
    filter.extensions = ["pdf", "txt"]
    let query = ParsedSearchQuery.parse("合同", filters: filter)
    for order in [SearchOrder.relevance, .modified, .created, .size, .kind, .name] {
        for asc in [false, true] {
            let reference = try db.search(parsed: query, order: order, ascending: asc, limit: 20000)!
            try require(reference.rows.count == 9600, "同名样本缺失")
            var next: SearchContinuation?
            var offset = 0
            for end in stride(from: 100, through: 4600, by: 100) {
                let counts = try db.searchWithCounts(parsed: query, order: order, ascending: asc, limit: end,
                        cancellation: SearchCancellation(), continuing: next) { page in
                    try require(page.offset == offset && page.rows.elementsEqual(reference.rows[offset..<end]),
                                "并列值跨页顺序错误 \(order) \(asc) \(end)")
                    next = page.continuation
                    offset = end
                }
                try require(counts?.total == 9600 && offset == end, "同名文件计数或续读错误")
            }
        }
    }
    print("PASS：大批同名并列结果、大小空值和六种排序的双向跨页对照")
}

// Prefixes that fill the window must still follow older exact hits.
do {
    let db = try IndexDatabase(url: store.appendingPathComponent("bulk-prefix.sqlite3"))
    let directory = "/batch"
    let files = (0..<9800).map { n -> FileEntry in
        let name = n == 0 ? "记录" : "记录-\(n)"
        return FileEntry(path: directory + "/" + name + ".txt", modified: now.addingTimeInterval(Double(n)),
                         created: now, kind: "txt")
    }
    _ = try db.replaceDirectory(path: directory, entries: files, children: [:])
    let result = try db.search(parsed: .parse("记录"), order: .relevance, ascending: false, limit: 8200)
    let expected = [files[0]] + files.reversed().prefix(8199)
    try require(result?.rows.map(\.path) == expected.map(\.path) && result?.hasMore == true,
                "共同前缀的深页恢复漏掉较早的完整命中或出现错序")
    // Dates cross the SQLite boundary as Unix seconds. Verify the exact stored
    // representation independently of the path/order assertion.
    try require(zip(result?.rows ?? [], expected).allSatisfy { row, input in
        row.modified == Date(timeIntervalSince1970: input.modified.timeIntervalSince1970) &&
        row.created == Date(timeIntervalSince1970: input.created.timeIntervalSince1970) &&
        row.kind == input.kind && row.name == input.name && row.sizeBytes == input.sizeBytes &&
        row.searchableText == input.searchableText && row.searchableName == input.searchableName &&
        row.searchablePhonetic == input.searchablePhonetic
    }, "深页恢复的文件元数据不一致")
    func prefix(_ limit: Int) throws -> [FileEntry] {
        var rows = [FileEntry]()
        _ = try db.searchWithCounts(parsed: .parse("记录"), order: .relevance, ascending: false,
                                    limit: limit, cancellation: SearchCancellation()) { rows = $0.rows }
        return rows
    }
    let small = try prefix(500)
    try require(try db.cachedPrefixCount == 500 && prefix(500) == small, "小页未命中缓存")
    let deep = try prefix(30000)
    try require(db.cachedPrefixCount == 0 && deep.count == files.count && deep.starts(with: small),
                "超出缓存上限后仍保留被覆盖的旧页")
    try require(try prefix(8200) == result?.rows, "返回深页丢失原顺序")
    db.releaseSearchCache()
    try require(db.cachedPrefixCount == 0, "后台清理残留深页")
    print("PASS：共同前缀深页恢复、完整名称优先、覆盖淘汰和预读边界")
}

// A worker interruption and a persistent access warning must not share
// the same retry policy. Keep the healthy sibling untouched on restart.
do {
    let folder = base.appendingPathComponent("retry")
    let child = folder.appendingPathComponent("项目资料")
    let sibling = folder.appendingPathComponent("sibling")
    for dir in [child, sibling] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1600000000)], ofItemAtPath: child.path)
    let db = try IndexDatabase(url: store.appendingPathComponent("interrupted-directory.sqlite3"))
    let scanner = FileIndex(database: db)
    scanner.start(roots: [folder], watch: false)
    try wait("补扫样本初建未完成") { !scanner.view().scanning }
    scanner.stop()
    let path = FileIndex.canonicalRoot(child).path
    try db.replaceScanErrors(path: path, errors: ["test worker interrupted"], interrupted: true)
    try Data().write(to: child.appendingPathComponent("added.txt"))
    try Data().write(to: sibling.appendingPathComponent("unseen.txt"))
    scanner.start(roots: [folder], watch: false)
    try wait("补扫未完成") { !scanner.view().scanning }
    try require(try db.count(parsed: .parse("added")) == 1 && db.count(parsed: .parse("unseen")) == 0,
                "未能单独补扫失败目录")
    let found = try db.search(parsed: .parse("项目资料"), order: .modified, ascending: false, limit: 10)
    let modified = try child.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
    try require(found?.rows.first.map { abs($0.modified.timeIntervalSince(modified)) < 0.00001 } == true,
                "补扫未同步目录自身修改时间")
    scanner.stop()
    scanner.start(roots: [folder], watch: false)
    try require(!scanner.view().scanning && scanner.view().errorCount == 0, "已恢复目录重复补扫")
    scanner.stop()
    print("PASS：仅补扫中断目录、同步目录日期、成功后清除重试标记")
}

do {
    let db = try IndexDatabase(url: store.appendingPathComponent("phonetic-restore.sqlite3"))
    let folder = "/phonetic"
    let fixture = (0..<9200).map { n in
        FileEntry(path: "\(folder)/合同-\(n).txt", modified: now.addingTimeInterval(Double(n)), created: now, kind: "txt")
    }
    _ = try db.replaceDirectory(path: folder, entries: fixture, children: [:])
    for term in ["ht", "hetong"] {
        let query = ParsedSearchQuery.parse(term)
        let expected = Array(fixture.reversed().prefix(8200)).map(\.path)
        let first = try db.search(parsed: query, order: .relevance, ascending: false, limit: 8200)
        try require(first?.rows.map(\.path) == expected && first?.hasMore == true, "拼音深页无法恢复")
        let older = ["\(term).txt", "\(term)-old.txt", "x-\(term).txt"].map {
            FileEntry(path: "/older/" + $0, modified: now.addingTimeInterval(-3600), created: now, kind: "txt")
        }
        _ = try db.replaceDirectory(path: "/older", entries: older, children: [:])
        let mixed = try db.search(parsed: query, order: .relevance, ascending: false, limit: 8200)
        try require(mixed?.rows.map(\.path) == older.map(\.path) + expected.prefix(8197), "混合搜索遗漏较早的原名")
        _ = try db.replaceDirectory(path: "/older", entries: [], children: [:])
    }
    print("PASS：拼音与首字母深页恢复，混合原名优先")
}

// Fail outside the watched tree so recovery cannot depend on a new file event.
do {
    let folder = base.appendingPathComponent("recover-live")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: folder.appendingPathComponent("retryprobe.txt"))
    let worker = store.appendingPathComponent("worker")
    let url = store.appendingPathComponent("live.sqlite")
    let db = try IndexDatabase(url: url)
    let ix = FileIndex(workerURL: worker, database: db)
    defer { ix.stop() }
    try "#!/bin/sh\nexit 1\n".write(to: worker, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: worker.path)
    ix.start(roots: [folder], watch: true)
    try wait("未捕获扫描中断") { !ix.view().scanning && ix.view().errorCount > 0 }
    let real = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("ScanWorker")
    try fm.removeItem(at: worker)
    try fm.createSymbolicLink(at: worker, withDestinationURL: real)
    try wait("当前会话没有自动补扫") {
        !ix.view().scanning && ix.view().errorCount == 0 && (try? db.count(parsed: .parse("retryprobe"))) == 1
    }
    var conn: OpaquePointer?
    try require(sqlite3_open(url.path, &conn) == SQLITE_OK, "打开故障测试数据库失败")
    defer { sqlite3_close(conn) }
    for n in 0..<128 {
        try fm.createDirectory(at: folder.appendingPathComponent("stable-\(n)"), withIntermediateDirectories: false)
    }
    try wait("子目录收录未完成") { !ix.view().scanning && db.fileCount == 130 }
    let trigger = "CREATE TRIGGER fail_write BEFORE INSERT ON items BEGIN SELECT RAISE(ABORT,'test'); END;"
    try require(sqlite3_exec(conn, trigger, nil, nil, nil) == SQLITE_OK, "注入写入故障失败")
    try Data().write(to: folder.appendingPathComponent("writeprobe.txt"))
    try wait("未捕获写入失败") { !ix.view().scanning && ix.folderStatus().failed }
    let beforeRepair = ix.currentRevision
    try require(sqlite3_exec(conn, "DROP TRIGGER fail_write", nil, nil, nil) == SQLITE_OK, "撤销故障失败")
    try wait("写入恢复未完成") {
        !ix.view().scanning && !ix.folderStatus().failed && ix.view().errorCount == 0 &&
            (try? db.count(parsed: .parse("writeprobe"))) == 1
    }
    try require(ix.currentRevision - beforeRepair < 128, "增量恢复遍历了未变更的子目录")
    ix.stop()
    ix.start(roots: [folder], watch: false)
    // Indexed roots are themselves searchable folders.
    try require(!ix.view().scanning && db.fileCount == 131 &&
                db.count(parsed: .parse("retryprobe")) == 1 &&
                db.count(parsed: .parse("writeprobe")) == 1, "修复后缓存无效")
    print("PASS：进程中断、写入失败在同一会话内恢复，重启复用索引")
}

// Advance a virtual clock, never sleep through the backoff intervals.
do {
    var plan = RepairSchedule()
    var now = DispatchTime.now()
    for seconds in [3, 15, 60] {
        let due = now + .seconds(seconds)
        try require(plan.reconcile(["/a"], now: now) == due, "目录重试间隔错误")
        try require(plan.takeDue(now: now).isEmpty, "提前消耗重试次数")
        try require(plan.takeDue(now: due) == ["/a"], "重试目标错误")
        now = due
    }
    try require(plan.reconcile(["/a"], now: now) == nil, "持续失败未停止")
    try require(plan.reconcile(["/a", "/b"], now: now) == now + .seconds(3), "其他目录没有独立重试机会")
    try require(plan.takeDue(now: now + .seconds(3)) == ["/b"], "跨目录消耗重试次数")
    try require(plan.reconcile([], now: now) == nil, "已恢复目录仍被重试")
    try require(plan.reconcile(["/a"], now: now) == now + .seconds(3), "新故障未恢复预算")
    print("PASS：目录独立重试、退避、上限、恢复后重置")
}

// A nested rename leaves ancestor identities unchanged. A listing-only retry
// will incorrectly report success while keeping the old name searchable.
do {
    let folder = base.appendingPathComponent("recursive-resume")
    let child = folder.appendingPathComponent("child")
    let deep = child.appendingPathComponent("deep")
    try fm.createDirectory(at: deep, withIntermediateDirectories: true)
    let old = deep.appendingPathComponent("oldneedle.txt")
    let new = deep.appendingPathComponent("newneedle.txt")
    try Data().write(to: old)
    let url = store.appendingPathComponent("resume.sqlite")
    let db = try IndexDatabase(url: url)
    let scanner = FileIndex(database: db)
    scanner.start(roots: [folder], watch: false)
    try wait("递归样本初始化超时") { !scanner.view().scanning }
    scanner.stop()
    let path = FileIndex.canonicalRoot(folder).path
    try fm.moveItem(at: old, to: new)
    try db.replaceScanErrors(path: path, errors: ["listing"], interrupted: true, recursive: false)
    scanner.start(roots: [folder], watch: false)
    try wait("普通目录补扫超时") { !scanner.view().scanning }
    try require(try db.count(parsed: .parse("oldneedle")) == 1, "普通目录补扫越过未变化的子目录")
    scanner.stop()
    try db.replaceScanErrors(path: path, errors: ["tree"], interrupted: true, recursive: true)
    try db.replaceScanErrors(path: FileIndex.canonicalRoot(child).path, errors: ["listing"],
                             interrupted: true, recursive: false)
    let reopened = try IndexDatabase(url: url)
    let resumed = FileIndex(database: reopened)
    resumed.start(roots: [folder], watch: false)
    try wait("重启后递归恢复超时") { !resumed.view().scanning }
    try require(try reopened.count(parsed: .parse("oldneedle")) == 0 &&
                reopened.count(parsed: .parse("newneedle")) == 1 && reopened.scanErrors().isEmpty,
                "父目录递归补扫被子目录浅层重试覆盖")
    resumed.stop()
    // Simulate stopping after committing the parent's listing, before
    // descendants finish. A second launch must still visit the subtree.
    try fm.moveItem(at: new, to: old)
    var info = stat()
    let childPath = FileIndex.canonicalRoot(child).path
    try require(lstat(childPath, &info) == 0, "读取子目录身份失败")
    let identity = try JSONDecoder().decode(DirectoryIdentity.self, from:
        Data(#"{"device":\#(info.st_dev),"inode":\#(info.st_ino)}"#.utf8))
    let entry = FileEntry(path: childPath, modified: now, created: now, kind: "文件夹")
    _ = try reopened.replaceDirectory(path: path, entries: [entry],
                                      children: [childPath: identity], resumingTree: true)
    let again = try IndexDatabase(url: url)
    try require(try again.scanErrors().isEmpty, "递归恢复任务误报为权限异常")
    let second = FileIndex(database: again)
    second.start(roots: [folder], watch: false)
    try wait("再次恢复超时") { !second.view().scanning }
    try require(try again.count(parsed: .parse("oldneedle")) == 1 &&
                again.count(parsed: .parse("newneedle")) == 0 && again.scanErrors().isEmpty,
                "父目录提交后再次中断丢失了子树")
    second.stop()
    second.start(roots: [folder], watch: false)
    try require(!second.view().scanning, "完成补扫后重复扫描")
    second.stop()
    print("PASS：区分浅层和递归中断、父子任务重叠、再次中断及重启恢复")
}

// A move into a watched root can produce only a parent event. Simulate
// stopping between successive commits, without any events on relaunch.
do {
    let folder = base.appendingPathComponent("incoming-resume")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = store.appendingPathComponent("incoming.sqlite")
    let db = try IndexDatabase(url: url)
    let seed = FileIndex(database: db)
    seed.start(roots: [folder], watch: false)
    try wait("移入目录样本初始化超时") { !seed.view().scanning }
    seed.stop()
    let source = base.appendingPathComponent("outside")
    let incoming = folder.appendingPathComponent("incoming")
    try fm.createDirectory(at: source.appendingPathComponent("sub"), withIntermediateDirectories: true)
    try Data().write(to: source.appendingPathComponent("sub/movedneedle.txt"))
    try fm.moveItem(at: source, to: incoming)
    func listChild(_ child: URL, in database: IndexDatabase) throws {
        let path = FileIndex.canonicalRoot(child).path
        var info = stat()
        try require(lstat(path, &info) == 0, "读取新增目录身份失败")
        let identity = try JSONDecoder().decode(DirectoryIdentity.self, from:
            Data(#"{"device":\#(info.st_dev),"inode":\#(info.st_ino)}"#.utf8))
        let entry = FileEntry(path: path, modified: now, created: now, kind: "文件夹")
        _ = try database.replaceDirectory(path: (path as NSString).deletingLastPathComponent,
                                          entries: [entry], children: [path: identity])
    }
    try listChild(incoming, in: db)
    let reopened = try IndexDatabase(url: url)
    try listChild(incoming, in: reopened)
    try require(try reopened.scanErrors().isEmpty && reopened.scanState(restoring: true).interrupted == [FileIndex.canonicalRoot(incoming).path: true],
                "父目录重复事件丢失新增目录任务")
    let sub = incoming.appendingPathComponent("sub")
    try listChild(sub, in: reopened)
    let again = try IndexDatabase(url: url)
    try require(try again.scanErrors().isEmpty && again.scanState(restoring: true).interrupted == [FileIndex.canonicalRoot(sub).path: true],
                "子目录任务未随目录提交转移")
    let owner = FileIndex.canonicalRoot(folder).path
    try again.replaceScanErrors(path: owner, errors: ["denied"])
    try require(try again.scanErrors() == [owner: ["denied"]], "待扫状态遮蔽真实访问错误")
    try again.replaceScanErrors(path: owner, errors: [])
    try again.replaceScanErrors(path: FileIndex.canonicalRoot(sub).path, errors: ["子目录尚未扫描"], interrupted: true)
    try require(try again.scanErrors().isEmpty, "旧版待扫任务被当成警告")
    let resumed = FileIndex(database: again)
    resumed.start(roots: [folder], watch: false)
    try wait("移入目录恢复超时") { !resumed.view().scanning }
    try require(try again.count(parsed: .parse("movedneedle")) == 1 && again.scanErrors().isEmpty,
                "重启后未补齐移入目录")
    resumed.stop()
    resumed.start(roots: [folder], watch: false)
    try require(!resumed.view().scanning, "已完成的移入目录重复扫描")
    resumed.stop()
    print("PASS：移入目录、重复父事件、连续中断、无事件重启补齐")
}
