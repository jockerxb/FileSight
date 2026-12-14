import AppKit
import XCTest
@testable import QianLiYan

final class LauncherTests: XCTestCase {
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

    func testSystemSafariIsIndexedOnce() throws {
        let safari = URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications/Safari.app").resolvingSymlinksInPath()
        try XCTSkipUnless(FileManager.default.fileExists(atPath: safari.path))
        let results = ApplicationCatalog.search(ApplicationCatalog.load(), queries: ["Safari"])
        XCTAssertEqual(results.filter {
            URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == safari.path
        }.count, 1)
    }
}
