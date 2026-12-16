import AppKit
import SearchCore
import XCTest
@testable import QianLiYan

final class SearchTransferTests: XCTestCase {
    private func entry(_ name: String) -> FileEntry {
        .init(path: "/sample/" + name, modified: .distantPast, created: .distantPast,
              kind: (name as NSString).pathExtension)
    }

    func testLiteralFilenameOrSyntax() {
        for name in ["项目封面@2x.png", "封面＠3X.PNG", "2026-03 合同.pdf", "本月汇报.docx", "user@example.com.txt"] {
            let parsed = ParsedSearchQuery.parse(name)
            XCTAssertEqual(parsed.text, name)
            XCTAssertFalse(parsed.hasFilters)
            XCTAssertNil(ParsedSearchQuery.directoryFragment(in: name))
        }
        let syntax = ParsedSearchQuery.parse("本月 发票 pdf@财务")
        XCTAssertEqual(syntax.folder, "财务")
        XCTAssertEqual(syntax.categories, [.pdf])
        XCTAssertNotNil(syntax.date)
        XCTAssertEqual(ParsedSearchQuery.directoryFragment(in: "发票@财务"), "财务")
        XCTAssertEqual(ParsedSearchQuery.parse("发票.pdf@财务").folder, "财务")
        XCTAssertEqual(ParsedSearchQuery.parse("\"2026-03 合同\"").text, "2026-03 合同")
        XCTAssertEqual(ParsedSearchQuery.parse("本月 预算 xlsx@财务").withoutCategories, "本月 预算@财务")
    }

    func testExtensionAndMediaScopes() {
        let items = ["预算.xlsx", "预算.csv", "预算.ods", "封面.tif", "封面.avif",
                     "封面.heif", "封面@2x.png", "2026-03 合同.pdf"].map(entry)
        for (query, scope, expected) in [
            ("预算 XLSX", FileTypeScope.all, 3), ("预算 .xlsx", .document, 1),
            ("预算 .xlsx .csv", .document, 2), ("预算 表格", .document, 3),
            ("封面", .image, 4), ("封面", .other, 0), ("封面@2x.png", .image, 1),
            ("2026-03 合同.pdf", .all, 1), ("2026-03 合同.pdf", .image, 0)
        ] {
            let result = QuickSearch.search(pages: [.init(entries: items)], parsed: .parse(query, typeScope: scope),
                order: .relevance, ascending: true, limit: 10, collectTypeCounts: true)
            XCTAssertEqual(result?.total, expected, query)
            XCTAssertEqual(result?.typeCounts?.count(for: scope), expected, query)
        }
    }

    func testRecoveryOnlyPromisesKnownCounts() {
        let typed = ParsedSearchQuery.parse("发票", typeScope: .video)
        XCTAssertEqual(SearchRecovery.suggestion(for: typed, otherMatches: 8, scopedRoot: true), .allTypes(8))
        XCTAssertEqual(SearchRecovery.suggestion(for: typed, otherMatches: 0, scopedRoot: true), .clearFilters)
        XCTAssertEqual(SearchRecovery.suggestion(for: .parse("发票@财务"), otherMatches: 0, scopedRoot: false), .removeFolder)
        XCTAssertEqual(SearchRecovery.suggestion(for: .parse("本月 发票"), otherMatches: 0, scopedRoot: false), .filename)
        XCTAssertEqual(SearchRecovery.suggestion(for: .parse("发票"), otherMatches: 0, scopedRoot: true), .allRoots)
        XCTAssertEqual(SearchRecovery.suggestion(for: .parse("发票"), otherMatches: 0, scopedRoot: false), .addFolder)
    }

    @MainActor
    func testClipboardFilesAndFailedBatches() throws {
        let fm = FileManager.default
        let base = FileIndex.canonicalRoot(fm.temporaryDirectory).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let files = ["发票 1.pdf","发票 2.pdf"].map { base.appendingPathComponent($0) }
        for url in files { try Data(url.lastPathComponent.utf8).write(to: url) }
        func row(_ url: URL, _ kind: String = "pdf") -> LauncherResult {
            .file(.init(path: url.path, modified: .now, created: .now, kind: kind))
        }
        let batch = files.map { row($0) }
        XCTAssertEqual(FileTransfer.copy(batch, roots: [base.path], to: board), .copied)
        let copied = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly:true]) as? [URL]
        XCTAssertEqual(copied?.map(\.path), files.map(\.path))
        let before = board.changeCount
        let link = base.appendingPathComponent("link.pdf")
        try fm.createSymbolicLink(at: link, withDestinationURL: files[0])
        for bad in [row(link),row(base,"文件夹"),row(base.appendingPathComponent("gone.pdf"))] {
            XCTAssertEqual(FileTransfer.copy(batch + [bad], roots: [base.path], to: board), .unavailable)
        }
        XCTAssertEqual(FileTransfer.copy(batch, roots: [], to: board), .unavailable)
        XCTAssertEqual(board.changeCount, before)
        XCTAssertEqual(FileTransfer.copy([batch[1]], roots: [base.path], to: board), .copied)
        XCTAssertEqual(board.pasteboardItems?.count, 1)
    }

    @MainActor
    func testCopyResponder() {
        _ = NSApplication.shared
        let table = ResultsTable()
        let grid = PreviewGrid()
        var count = 0
        table.onCopyFiles = { count += 1 }
        grid.onCopyFiles = table.onCopyFiles
        for view in [table as NSView, grid as NSView] {
            XCTAssertTrue(view.tryToPerform(#selector(NSText.copy(_:)), with: nil))
        }
        XCTAssertEqual(count, 2)
    }
}
