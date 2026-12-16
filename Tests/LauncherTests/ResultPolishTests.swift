import AppKit
import SearchCore
import XCTest
@testable import QianLiYan

final class ResultPolishTests: XCTestCase {
    private func file(_ path: String, _ bytes: Int64? = nil) -> LauncherResult {
        let ext = (path as NSString).pathExtension
        return .file(FileEntry(path: path, modified: .now, created: .now,
                               kind: ext.isEmpty ? "文件夹" : ext, sizeBytes: bytes))
    }

    func testNoncontiguousSelectionTotalsAndFolders() {
        let rows = [file("/a.txt", 1200), file("/folder"), file("/b.txt", 800), file("/c.txt")]
        let count = L10n.format("已选 %@ 项", "2")
        let size = ByteCountFormatter.string(fromByteCount: 2000, countStyle: .file)
        XCTAssertEqual(SelectionSummary.text(rows: rows, indexes: [0, 2]), count + " · " + size)
        XCTAssertEqual(SelectionSummary.text(rows: rows, indexes: [0, 1, 2]),
                       L10n.format("已选 %@ 项", "3") + " · " + L10n.format("文件共 %@", size))
        XCTAssertEqual(SelectionSummary.text(rows: rows, indexes: [2, 3]), count + " · " + L10n.text("部分大小未知"))
        XCTAssertEqual(SelectionSummary.text(rows: [file("/a"),file("/b")], indexes: [0, 1]), count)
    }

    func testEmptyAndUnknownAreDifferent() {
        for (a, b, expected) in [(Int64?(0),Int64?(0),"0 B"), (nil,nil,L10n.text("大小未知")),
                                 (.max,1,L10n.text("大小未知"))] {
            XCTAssertTrue(SelectionSummary.text(rows: [file("/one.txt", a),file("/two.txt", b)],
                                                indexes: [0, 1]).hasSuffix(expected))
        }
    }

    func testPreloadingFollowsPreviewNavigation() {
        let rows = [file("/a.jpg"),file("/folder"),file("/b.png"),file("/c.heic"),file("/d.mov"),file("/e.jpg")]
        XCTAssertEqual(PreviewImages.neighbors(in: rows, at: 2), ["/c.heic", "/a.jpg"])
        XCTAssertEqual(PreviewImages.neighbors(in: rows, at: 0), ["/b.png"])
        XCTAssertEqual(PreviewImages.neighbors(in: rows, at: 3), ["/b.png"])
        XCTAssertEqual(PreviewImages.neighbors(in: rows, at: 4), [])
        XCTAssertEqual(PreviewImages.neighbors(in: rows, at: 5), [])
        XCTAssertEqual(PreviewImages.neighbors(in: [], at: 0), [])
    }
}
