import Foundation
import SearchCore

struct SavedSearch: Codable {
    struct Criteria: Codable {
        let query: String
        let rootPath: String?
        let folderPath: String?
        let type: FileTypeScope
        let filters: FileSearchFilters
        let order: SearchOrder
        let ascending: Bool

        func isAuthorized(in roots: [ScanRoot]) -> Bool {
            if let rootPath, !roots.contains(where: { $0.path == rootPath }) { return false }
            guard let folderPath else { return true }
            return roots.contains { root in
                (rootPath == nil || rootPath == root.path) &&
                    (folderPath == root.path || folderPath.hasPrefix(root.path == "/" ? "/" : root.path + "/"))
            }
        }

        func matches(_ other: Self) -> Bool {
            guard query == other.query, rootPath == other.rootPath, folderPath == other.folderPath,
                  type == other.type, order == other.order, order == .relevance || ascending == other.ascending else {
                return false
            }
            let today = Date()
            var left = filters, right = other.filters
            left.date = left.date?.resolved(on: today)
            right.date = right.date?.resolved(on: today)
            return left == right
        }

        var scopePath: String? { folderPath ?? rootPath }

        func menuSummary(named name: String, labels: [String: String]) -> String {
            let parsed = ParsedSearchQuery.parse(query)
            var parts: [String] = []
            if !parsed.text.isEmpty, name.localizedCaseInsensitiveCompare(query) != .orderedSame,
               name.localizedCaseInsensitiveCompare(parsed.text) != .orderedSame {
                parts.append(parsed.text)
            }
            if let scopePath { parts.append(labels[scopePath] ?? L10n.folderName(scopePath)) }
            return (parts + filterDescriptions(parsed)).joined(separator: " · ")
        }

        func confirmationSummary(defaultScope: String, sorting: String, labels: [String: String]) -> String {
            let scope = scopePath.map { labels[$0] ?? L10n.folderName($0) } ?? defaultScope
            var lines = [
                L10n.format("关键词：%@", query.isEmpty ? L10n.text("无") : query),
                L10n.format("搜索范围：%@", scope),
                L10n.format("排序：%@", sorting)
            ]
            let refinements = filterDescriptions(ParsedSearchQuery.parse(query))
            if !refinements.isEmpty { lines.append(L10n.format("筛选条件：%@", refinements.joined(separator: " · "))) }
            return lines.joined(separator: "\n")
        }

        private func filterDescriptions(_ parsed: ParsedSearchQuery) -> [String] {
            var parts: [String] = []
            if let folder = parsed.folder { parts.append(L10n.format("目录含 %@", folder)) }
            if type != .all { parts.append(L10n.text(type.title)) }
            if !parsed.categories.isEmpty {
                parts.append(FileCategory.allCases.filter(parsed.categories.contains).map { L10n.text($0.title) }.joined(separator: ", "))
            }
            if let date = parsed.date { parts.append(L10n.dateFilterTitle(date)) }
            var advanced = filters
            advanced.date = advanced.date?.resolved()
            return parts + L10n.advancedFilterLabels(advanced)
        }
    }

    let id: UUID
    let name: String
    let criteria: Criteria
}

enum SavedSearchStore {
    private static let key = "filesight.saved-searches.v1"

    static func load(from defaults: UserDefaults = .standard) -> [SavedSearch] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SavedSearch].self, from: data)) ?? []
    }

    static func save(_ searches: [SavedSearch], to defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(searches), forKey: key)
    }
}
