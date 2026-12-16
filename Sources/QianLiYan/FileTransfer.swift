import AppKit
import SearchCore

/// Only pass local file URLs to the receiving app. Never export the search
/// root itself or turn an inaccessible item into a partial batch.
enum FileTransfer {
    static func urls(for results: [LauncherResult], roots: [String]) -> [NSURL]? {
        guard !results.isEmpty else { return nil }
        var urls: [NSURL] = []
        for result in results {
            guard case .file(let file) = result, file.kind != "文件夹",
                  let file = LocalFiles.authorizedFile(at: file.path, roots: roots) else { return nil }
            urls.append(file.url as NSURL)
        }
        return urls
    }

    enum Outcome { case copied, unavailable, failed }

    static func copy(_ results: [LauncherResult], roots: [String], to board: NSPasteboard) -> Outcome {
        guard let urls = urls(for: results, roots: roots) else { return .unavailable }
        board.clearContents()
        return board.writeObjects(urls) ? .copied : .failed
    }
}

final class ResultsTable: NSTableView {
    var onCopyFiles: (() -> Void)?
    var validateDrag: ((IndexSet) -> Bool)?

    @objc func copy(_ sender: Any?) { onCopyFiles?() }

    override func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool {
        super.canDragRows(with: rowIndexes, at: mouseDownPoint) && validateDrag?(rowIndexes) == true
    }
}
