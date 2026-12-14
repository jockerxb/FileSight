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
resumeBuild.signal()
try wait("大目录未完成索引") { !denseIndex.view().scanning }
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

// A failed SQLite update must not acknowledge newer filesystem events. The
// previous checkpoint is intentionally retained so replay can repair the gap.
try warningDatabase.finishUpdate(checkpoint: 1234, complete: true)
try warningDatabase.invalidateCache()
try require(warningDatabase.checkpoint == 1234, "失效缓存错误推进了 FSEvents checkpoint")
try require(!(try warningDatabase.prepare(roots: [warningRoot])), "失效缓存没有触发下次启动重建")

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
    try require(sqlite3_exec(oldDatabase, "UPDATE files SET size_bytes=NULL; PRAGMA user_version=4;", nil, nil, nil) == SQLITE_OK,
                "无法准备带有旧目录记录的迁移测试库")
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
