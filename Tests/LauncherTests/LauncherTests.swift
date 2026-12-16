import AppKit
import XCTest
import SearchCore
@testable import QianLiYan

final class LauncherTests: XCTestCase {
    func testIconCategoriesAndThumbnailEligibility() {
        for (kind, icon) in ["DOCX": ResultIcon.document, "odt": .document, "pages": .document,
                             "csv": .sheet, "xlsx": .sheet, "numbers": .sheet, "key": .slides,
                             "pptx": .slides, "pdf": .pdf, "zip": .archive, "swift": .code,
                             "文件夹": .folder, "mp3": .audio, "无扩展名": .generic] {
            XCTAssertEqual(ResultIcon(kind: kind), icon)
            XCTAssertFalse(ResultIcon.gridIcon(for: kind).usesThumbnail)
        }
        for category in [FileCategory.image, .video] {
            for kind in category.indexedKinds {
                let icon = ResultIcon.gridIcon(for: kind)
                XCTAssertEqual(icon, category == .image ? .image : .video)
                XCTAssertTrue(icon.usesThumbnail)
            }
        }
    }

    @MainActor
    func testFileArtworkAcrossListAndGrid() throws {
        _ = NSApplication.shared
        for kind in ["文件夹", "pdf", "xlsx", "docx", "pptx", "jpg", "mp4", "mp3", "zip", "swift", "unknown"] {
            let small = ResultIcon(kind: kind).artwork(size: .list)
            let large = ResultIcon(kind: kind).artwork(size: .grid)
            XCTAssertEqual(small.size, NSSize(width: 30, height: 30))
            XCTAssertEqual(large.size, NSSize(width: 76, height: 76))
            XCTAssertFalse(large.isTemplate)
            XCTAssertNotNil(large.tiffRepresentation)
        }
        let card = PreviewCard()
        _ = card.view
        let sample = FileEntry(path: "/sample.xlsx", modified: .now, created: .now, kind: "xlsx")
        card.show(.file(sample), roots: [])
        let icon = try XCTUnwrap(card.view.subviews.compactMap { $0 as? NSImageView }.first)
        XCTAssertEqual(icon.imageScaling, .scaleProportionallyDown)
        XCTAssertTrue(icon.image === ResultIcon.sheet.artwork(size: .grid))
        let photo = FileEntry(path: "/photo.jpg", modified: .now, created: .now, kind: "jpg")
        card.show(.file(photo), roots: [])
        XCTAssertTrue(icon.image === ResultIcon.image.artwork(size: .grid))
        card.prepareForReuse()
        XCTAssertNil(icon.image)
    }

    @MainActor
    func testRebuildingScopeMenuAfterRevocation() {
        _ = NSApplication.shared
        let menu = LauncherDropdown(label: "Scope", titles: [])
        for count in 2...6 {
            let paths = (1...count).map { "Folder \($0)" }
            for selection in 0...count {
                for remaining in 0..<count {
                    menu.replaceItems(["All"] + paths + ["Add"], selected: selection)
                    let reduced = remaining > 1 ? ["All"] + paths.prefix(remaining) : ["Default"]
                    let expected = remaining > 1 && selection <= remaining ? selection : 0
                    menu.replaceItems(reduced + ["Add"], selected: expected)
                    XCTAssertEqual(menu.indexOfSelectedItem, expected)
                    XCTAssertEqual(menu.title, reduced[expected])
                }
            }
        }
        menu.replaceItems([])
        XCTAssertEqual(menu.title, "")
        menu.replaceItems(["Only"], selected: 8)
        menu.selectItem(at: -1)
        menu.selectItem(at: 1)
        XCTAssertEqual(menu.indexOfSelectedItem, 0)
    }

    func testOnlyDuplicateFolderNamesNeedContext() {
        let paths = ["/A/资料", "/B/资料", "/C/项目", "/D/A/文档", "/E/A/文档"]
        let labels = L10n.folderLabels(for: paths + ["/C/项目"])
        XCTAssertEqual(labels[paths[0]], "A/资料")
        XCTAssertEqual(labels[paths[1]], "B/资料")
        XCTAssertEqual(labels[paths[2]], "项目")
        XCTAssertEqual(Set(labels.values).count, paths.count)
    }

    @MainActor
    func testPanelReportsKeyboardFocusChanges() {
        _ = NSApplication.shared
        let panel = SearchPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 240),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        let editor = NSTextView()
        final class Rows: NSObject, NSTableViewDataSource {
            func numberOfRows(in tableView: NSTableView) -> Int { 1 }
        }
        let rows = Rows()
        let table = NSTableView()
        table.addTableColumn(NSTableColumn(identifier: .init("result")))
        table.dataSource = rows
        table.reloadData()
        panel.contentView?.addSubview(editor)
        panel.contentView?.addSubview(table)
        var resultFocus: [Bool] = []
        panel.onFocusChange = { [weak panel] in resultFocus.append(panel?.firstResponder === table) }
        withExtendedLifetime(rows) {
            panel.makeFirstResponder(editor)
            panel.makeFirstResponder(table)
            panel.makeFirstResponder(editor)
        }
        XCTAssertEqual(resultFocus, [false, true, false])
    }

    func testAppCatalogRefreshPreservesSearchableAliases() {
        var cache = ApplicationCatalog.Cache()
        let first = ApplicationCatalog.load(reusing: &cache)
        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(ApplicationCatalog.load(reusing: &cache), first)
    }

    func testSystemSafariIsIndexedOnce() throws {
        let safari = URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications/Safari.app").resolvingSymlinksInPath()
        try XCTSkipUnless(FileManager.default.fileExists(atPath: safari.path))
        let results = ApplicationCatalog.search(ApplicationCatalog.load(), queries: ["Safari"])
        XCTAssertEqual(results.filter {
            URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == safari.path
        }.count, 1)
    }
}
