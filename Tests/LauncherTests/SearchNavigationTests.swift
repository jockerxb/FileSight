import AppKit
import SearchCore
import XCTest
@testable import QianLiYan

final class SearchNavigationTests: XCTestCase {
    func testOneScreenPagingThreshold() {
        let visible = CGRect(x: 0, y: 0, width: 780, height: 420)
        XCTAssertFalse(ResultPaging.needsNextPage(visible: visible, height: 500))
        XCTAssertFalse(ResultPaging.needsNextPage(visible: visible.offsetBy(dx: 0, dy: 1200), height: 2400))
        XCTAssertTrue(ResultPaging.needsNextPage(visible: visible.offsetBy(dx: 0, dy: 1560), height: 2400))
        XCTAssertTrue(ResultPaging.needsNextPage(visible: visible.offsetBy(dx: 0, dy: 1980), height: 2400))
    }

    func testLocalPathForms() {
        XCTAssertEqual(PathLookup.path("  \"~/Downloads/项目 @2x.png\"  "), LocalFiles.userHome.path + "/Downloads/项目 @2x.png")
        XCTAssertEqual(PathLookup.path("file:///tmp/a%20b%23c.pdf"), "/tmp/a b#c.pdf")
        XCTAssertEqual(PathLookup.path("file://localhost/tmp/资料/"), "/tmp/资料")
        XCTAssertEqual(PathLookup.path("/tmp/./资料//图.png"), "/tmp/资料/图.png")
        for invalid in ["~/../other", "file:///tmp/%2E%2E/test", "/one\n/two", "file://remote/share/a", "//remote/f", "https://example.com", "2026/03", "发票@财务"] {
            XCTAssertNil(PathLookup.path(invalid), invalid)
        }
    }

    func testLocalPathScope() throws {
        let fm = FileManager.default
        let root = FileIndex.canonicalRoot(fm.temporaryDirectory).appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("财务")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = folder.appendingPathComponent("项目 @2x.pdf")
        try Data("sample".utf8).write(to: file)
        let link = folder.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        func lookup(_ path: String, _ excluded: [String] = []) -> PathLookup {
            PathLookup.resolve(path, roots: [root.path], excluded: excluded)
        }
        guard case .found(let item) = lookup(file.path), case .found(let directory) = lookup(folder.path),
              case .excluded = lookup(file.path, ["财务"]), case .excluded = lookup(folder.path, ["财务"]),
              case .outsideRoots = lookup(root.path + "2/item"), case .unavailable = lookup(link.path),
              case .unavailable = lookup(root.path + "/missing") else { return XCTFail("path scope") }
        XCTAssertEqual(item.path, file.path)
        XCTAssertEqual(item.kind, "pdf")
        XCTAssertEqual(directory.kind, "文件夹")
    }

    func testFolderSearchUsesCompatibleRootAndHonorsRevocation() {
        let base = FileIndex.canonicalRoot(FileManager.default.temporaryDirectory).appendingPathComponent(UUID().uuidString)
        let a = ScanRoot(url: base.appendingPathComponent("A"))
        let b = ScanRoot(url: base.appendingPathComponent("AB"))
        let nested = ScanRoot(url: base.appendingPathComponent("AB/Work"))
        let folder = nested.path + "/Docs"
        let roots = [a, b, nested]
        XCTAssertEqual(ScanRoot.covering(folder, in: roots, preferring: a.path)?.path, nested.path)
        XCTAssertEqual(ScanRoot.covering(folder, in: roots, preferring: b.path)?.path, b.path)
        XCTAssertEqual(ScanRoot.covering(b.path, in: roots, preferring: a.path)?.path, b.path)
        XCTAssertNil(ScanRoot.covering(folder, in: [a], preferring: a.path))
        func criteria(_ root: String?) -> SavedSearch.Criteria {
            .init(query: "", rootPath: root, folderPath: folder, type: .all,
                  filters: .init(), order: .relevance, ascending: true)
        }
        XCTAssertTrue(criteria(nil).isAuthorized(in: roots))
        XCTAssertTrue(criteria(b.path).isAuthorized(in: roots))
        XCTAssertFalse(criteria(a.path).isAuthorized(in: roots))
        XCTAssertFalse(criteria(b.path).isAuthorized(in: [a, nested]))
    }

    @MainActor
    func testReplacedDirectorySuggestionCannotSelectAnotherPath() throws {
        _ = NSApplication.shared
        let view = DirectorySuggestionsView()
        var selections: [String] = []
        view.onChoose = { selections.append($0) }
        view.show(["/A"])
        let first = try XCTUnwrap(view.arrangedSubviews.first as? NSButton)
        view.show([])
        first.performClick(nil)
        view.chooseSelected()
        view.show(["/B"])
        first.performClick(nil)
        XCTAssertTrue(selections.isEmpty)
        view.chooseSelected()
        XCTAssertEqual(selections, ["/B"])
    }

    func testRevalidatePastedPathOnMoveAndRecreation() throws {
        let fm = FileManager.default
        let root = FileIndex.canonicalRoot(fm.temporaryDirectory).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let item = root.appendingPathComponent("sample.txt")
        func lookup() -> PathLookup { PathLookup.resolve(item.path, roots: [root.path], excluded: []) }
        try Data([1]).write(to: item)
        guard case .found = lookup() else { return XCTFail("missing initial path") }
        try fm.moveItem(at: item, to: root.appendingPathComponent("moved.txt"))
        guard case .unavailable = lookup() else { return XCTFail("stale path") }
        try Data([2, 3]).write(to: item)
        guard case .found(let entry) = lookup() else { return XCTFail("recreated path missing") }
        XCTAssertEqual(entry.sizeBytes, 2)
    }
}

extension SearchNavigationTests {
    func testSelectionSnapshot() {
        let many = (0..<30000).map { "/文稿/😄/换\n行/\($0).txt" }
        let selection = PathSelection(many)
        guard case .compressed(let data, _) = selection else { return XCTFail("未压缩") }
        XCTAssertLessThan(data.reduce(0) { $0 + $1.length }, many.joined().utf8.count)
        XCTAssertEqual(selection.paths, Set(many))
        XCTAssertEqual(PathSelection([]).paths, [])
        XCTAssertEqual(PathSelection(["/a"]).paths, ["/a"])
    }
}

extension SearchNavigationTests {
    func testCompressedRestoreMatchesNewOrderAndSkipsMissingPaths() throws {
        let paths = (0..<3000).map { "/文稿/周报/\($0).txt" }
        let selection = PathSelection(paths + ["/App"])
        let entries = ["/other.txt", paths[2999], paths[0]].map {
            FileEntry(path: $0, modified: .now, created: .now, kind: "txt")
        }
        let apps = [ApplicationEntry(name: "App", path: "/App", searchableText: "app", searchableAliases: [])]
        let token = SearchCancellation()
        let output = try XCTUnwrap(QuickSearch.search(pages: [SearchPage(entries: entries)], parsed: .parse("txt"),
            order: .name, ascending: true, limit: 10, cancellation: token))
        let update = SearchRequest.Update.memory(output, final: true)
        XCTAssertEqual(output.rows.count, 3)
        var expected = IndexSet(integer: 0)
        for (i, entry) in output.rows.enumerated() where entry.path != "/other.txt" { expected.insert(i + 1) }
        XCTAssertEqual(selection.indexes(for: update, apps: apps, cancellation: token), expected)
        XCTAssertNil(selection.indexes(for: .memory(output, final: false), apps: apps, cancellation: token))
        token.cancel()
        XCTAssertNil(selection.indexes(for: update, apps: apps, cancellation: token))
    }
}

extension SearchNavigationTests {
    func testBlockSelectionRestoresExactPathsAcrossEdits() throws {
        let prefix = "/" + String(repeating: "目录", count: 32)
        let files = (0..<2400).map {
            FileEntry(path: prefix + "/\($0)\n📄.txt", modified: .now, created: .now, kind: "txt")
        }
        let rows = files.map(LauncherResult.file)
        for indexes in [IndexSet(integersIn: 0..<2400), IndexSet(stride(from: 0, to: 2400, by: 5))] {
            let selection = PathSelection(rows: rows, indexes: indexes)
            guard case .compressed(let blocks, let count) = selection else { return XCTFail() }
            XCTAssertGreaterThan(blocks.count, 1)
            XCTAssertEqual(count, indexes.count)
            let token = SearchCancellation()
            XCTAssertEqual(selection.indexes(apps: [], files: files, cancellation: token), indexes)
            let edited = [FileEntry(path: "/new", modified: .now, created: .now, kind: "txt")] + files.dropFirst().reversed()
            let expected = IndexSet(indexes.filter { $0 != 0 }.map { files.count - $0 })
            XCTAssertEqual(selection.indexes(apps: [], files: edited, cancellation: token), expected)
            let incomplete = PathSelection.compressed(Array(blocks.dropLast()), count: count)
            XCTAssertNil(incomplete.indexes(apps: [], files: files, cancellation: token))
            token.cancel()
            XCTAssertNil(selection.indexes(apps: [], files: files, cancellation: token))
        }
    }
}
