import SearchCore

/// Offer one reversible change at a time. Do not claim a wider search has
/// matches unless we already counted them in this same search snapshot.
enum SearchRecovery: Equatable {
    case allTypes(Int), clearFilters, filename, removeFolder, allRoots, addFolder, authorizePath, retry

    static func suggestion(for query: ParsedSearchQuery, otherMatches: Int,
                           scopedRoot: Bool) -> Self {
        var remaining = query.filters
        remaining.types = []
        if otherMatches > 0 && (query.typeScope != .all || !query.filters.types.isEmpty)
            && (!query.rawText.isEmpty || !query.exactDirectories.isEmpty || !remaining.isEmpty) {
            return .allTypes(otherMatches)
        }
        if query.typeScope != .all || !query.filters.isEmpty { return .clearFilters }
        if !query.exactDirectories.isEmpty || query.folder != nil { return .removeFolder }
        if query.date != nil || query.hasTypeTokens { return .filename }
        return scopedRoot ? .allRoots : .addFolder
    }

    var message: String {
        switch self {
        case .allTypes: return L10n.text("所选类型中没有匹配项")
        case .clearFilters: return L10n.text("当前筛选条件下没有匹配项")
        case .filename: return L10n.text("按日期或类型筛选后没有匹配项")
        case .removeFolder, .allRoots: return L10n.text("当前目录中没有匹配项")
        case .authorizePath: return L10n.text("路径不在已授权目录内")
        case .addFolder: return L10n.text("已授权目录中没有匹配项，试试更短的文件名")
        case .retry: return L10n.text("本地索引暂时不可用")
        }
    }

    var title: String {
        switch self {
        case .allTypes(let count): return L10n.format("查看全部 %@ 项", L10n.number(count))
        case .clearFilters: return L10n.text("清除筛选")
        case .filename: return L10n.text("按文件名搜索")
        case .removeFolder: return L10n.text("移除目录限制")
        case .allRoots: return L10n.text("搜索全部目录")
        case .addFolder, .authorizePath: return L10n.text("添加目录…")
        case .retry: return L10n.text("重试")
        }
    }
}
