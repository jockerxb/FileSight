import Foundation
import SearchCore

enum LauncherResult: Equatable {
    case application(ApplicationEntry)
    case file(FileEntry)

    var path: String {
        switch self {
        case .application(let entry): entry.path
        case .file(let entry): entry.path
        }
    }
}

/// Use only the current result metadata. Selecting folders must never walk their contents.
enum SelectionSummary {
    static func text(rows: [LauncherResult], indexes: IndexSet) -> String {
        let count = L10n.format("已选 %@ 项", L10n.number(indexes.count))
        var files = 0
        var bytes: Int64 = 0
        var unknown = 0
        for i in indexes where rows.indices.contains(i) {
            guard case .file(let file) = rows[i], file.kind != "文件夹" else { continue }
            files += 1
            guard let size = file.sizeBytes, size >= 0 else { unknown += 1; continue }
            let sum = bytes.addingReportingOverflow(size)
            if sum.overflow { return count + " · " + L10n.text("大小未知") }
            bytes = sum.partialValue
        }
        guard files > 0 else { return count }
        if unknown > 0 {
            return count + " · " + L10n.text(unknown == files ? "大小未知" : "部分大小未知")
        }
        let size = bytes == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return count + " · " + (files == indexes.count ? size : L10n.format("文件共 %@", size))
    }
}

/// User edits cancel the previous request. Only index changes and midnight
/// can invalidate its results without an edit.
struct SearchRevision: Equatable {
    let index: Int
    let day: Date
}

struct SearchRequest {
    let query: ParsedSearchQuery
    let root: String?
    let order: SearchOrder
    let ascending: Bool
    let limit: Int
    let catalog: [ApplicationEntry]
    let apps: [ApplicationEntry]
    let cancellation: SearchCancellation
    let continuation: SearchContinuation?

    enum Update {
        case page(DatabaseSearchResult)
        case count(Int, FileTypeCounts, Double)
        case memory(QuickSearchResult, final: Bool)
        case unavailable
    }

    func run(database: IndexDatabase?, view: IndexView,
             deliver: @escaping (Update, [ApplicationEntry], Bool) -> Void) {
        guard !cancellation.cancelled else { return }
        let parsed = query.withinRoot(root)
        let fallback = apps.isEmpty ? ApplicationSearch.spellingFallback(catalog, queries: query.applicationQueries) : []
        if let database {
            guard view.databaseReady else { deliver(.unavailable, apps, false); return }
            do {
                var shown = apps
                var approximate = false
                let counts = try database.searchWithCounts(parsed: parsed, order: order, ascending: ascending,
                    limit: limit, allowSpellingFallback: apps.isEmpty, cancellation: cancellation,
                    continuing: continuation) { page in
                    let useFallback = page.rows.isEmpty || page.usedSpellingFallback
                    if useFallback && apps.isEmpty { shown = fallback }
                    approximate = (page.usedSpellingFallback && !page.rows.isEmpty) || (useFallback && !fallback.isEmpty)
                    deliver(.page(page), shown, approximate)
                }
                if let counts { deliver(.count(counts.total, counts.types, counts.milliseconds), shown, approximate) }
            } catch {
                deliver(.unavailable, apps, false)
            }
            return
        }

        guard let exact = QuickSearch.search(pages: view.pages, parsed: parsed, order: order, ascending: ascending,
            limit: limit, cancellation: cancellation, timeLimit: 1.8, collectTypeCounts: true, progress: { partial in
                deliver(.memory(partial, final: false), apps, false)
            }) else { return }
        let useFallback = apps.isEmpty && exact.isComplete && exact.typeCounts?.count(for: .all) == 0
        var output = exact
        if useFallback, !SpellingFallback.adjacentSwaps(for: parsed.text).isEmpty,
           let corrected = QuickSearch.search(pages: view.pages, parsed: parsed, order: order, ascending: ascending,
               limit: limit, cancellation: cancellation, timeLimit: 0.3, spellingFallback: true, collectTypeCounts: true) {
            output = corrected
        }
        let approximate = useFallback && (!output.rows.isEmpty || !fallback.isEmpty)
        deliver(.memory(output, final: true), useFallback ? fallback : apps, approximate)
    }
}
