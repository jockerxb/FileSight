import Foundation
import SearchCore

enum AppLanguage: String, CaseIterable {
    case chinese = "zh-Hans"
    case english = "en"

    static let preferenceKey = "interfaceLanguage"
    static var saved: Self {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .chinese
    }

    var title: String { self == .chinese ? "简体中文" : "English" }

    func applyToNativeControls() {
        let defaults = UserDefaults.standard
        let preferredLanguages = [rawValue]
        if defaults.stringArray(forKey: "AppleLanguages") != preferredLanguages {
            defaults.set(preferredLanguages, forKey: "AppleLanguages")
        }
    }
}

enum L10n {
    static let language = AppLanguage.saved
    static let locale = Locale(identifier: language.rawValue)
    static var settingsTitle: String { language == .english ? "Settings" : "设置" }

    static func text(_ source: String) -> String {
        language == .english ? english[source, default: source] : source
    }

    static func format(_ source: String, _ arguments: String...) -> String {
        String(format: text(source), locale: locale, arguments: arguments)
    }

    static func number(_ value: Int) -> String {
        value.formatted(.number.locale(locale))
    }

    static func appCount(_ count: Int) -> String {
        language == .english && count == 1 ? "1 app" : format("%@ 个应用", number(count))
    }

    static func fileCount(_ count: Int) -> String {
        language == .english && count == 1 ? "1 file" : format("%@ 个文件", number(count))
    }

    static func typeLabels(_ query: ParsedSearchQuery) -> [String] {
        FileCategory.allCases.filter(query.categories.contains).map { text($0.title) }
            + query.extensions.sorted().map { $0.uppercased() }
    }

    static func dateFilterTitle(_ filter: FileDateFilter) -> String {
        guard language == .english else { return filter.title }
        let formatter = DateIntervalFormatter()
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return text(filter.basis.title) + ": " +
            formatter.string(from: filter.start, to: filter.end.addingTimeInterval(-1))
    }

    static func advancedFilterLabels(_ filters: FileSearchFilters) -> [String] {
        var labels: [String] = []
        if let date = filters.date { labels.append(dateFilterTitle(date)) }
        if let minimum = filters.minimumBytes {
            labels.append("≥ " + (Double(minimum) / 1_000_000).formatted(.number.locale(locale)) + " MB")
        }
        if let maximum = filters.maximumBytes {
            labels.append("≤ " + (Double(maximum) / 1_000_000).formatted(.number.locale(locale)) + " MB")
        }
        if !filters.extensions.isEmpty { labels.append(filters.extensions.sorted().joined(separator: ", ")) }
        if !filters.types.isEmpty {
            labels.append(FileTypeScope.allCases.filter(filters.types.contains).map { text($0.title) }.joined(separator: ", "))
        }
        return labels
    }

    static func folderName(_ path: String) -> String {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let parent = url.deletingLastPathComponent().path
        let name = url.lastPathComponent
        guard language == .chinese, parent == userHomePath || (parent == "/" && name == "Applications") else { return name }
        return localizedHomeFolders[name] ?? name
    }

    /// Add context only to ambiguous labels, including localized names.
    static func folderLabels(for paths: [String]) -> [String: String] {
        var labels: [String: String] = [:]
        for (name, group) in Dictionary(grouping: Set(paths), by: folderName) {
            if group.count == 1 {
                labels[group[0]] = name
                continue
            }
            let parents = Dictionary(grouping: group) { folderName(($0 as NSString).deletingLastPathComponent) }
            for (parent, siblings) in parents {
                for path in siblings {
                    labels[path] = siblings.count > 1 || parent == "/" ? displayPath(path) : parent + "/" + name
                }
            }
        }
        return labels
    }

    static func displayPath(_ path: String) -> String {
        if path == userHomePath { return "~" }
        return path.hasPrefix(userHomePath + "/") ? "~" + path.dropFirst(userHomePath.count) : path
    }

    private static let userHomePath = FileIndex.canonicalRoot(LocalFiles.userHome).path
    private static let localizedHomeFolders = [
        "Downloads": "下载", "Documents": "文稿", "Desktop": "桌面", "Pictures": "图片",
        "Movies": "影片", "Music": "音乐", "Applications": "应用程序", "Public": "公共"
    ]

    static func diagnostic(_ message: String) -> String {
        guard language == .english else { return message }
        if let translated = english[message] { return translated }
        // Scanner errors can arrive with a path prefix from the local index.
        for (source, translation) in scanIssueSuffixes where message.hasSuffix(source) {
            return message.dropLast(source.count) + ": " + translation
        }
        let databasePrefix = "本地索引错误："
        if message.hasPrefix(databasePrefix) {
            return "Local index error: " + diagnostic(String(message.dropFirst(databasePrefix.count)))
        }
        return message
    }

    private static let scanIssueSuffixes = [
        ("：云端目录尚未下载，内部未扫描。", "Cloud folder unavailable locally. Its contents were skipped."),
        ("：不跨越挂载点，请单独选择该磁盘。", "Choose this volume separately to index it.")
    ]

    private static let english: [String: String] = [
        "返回上一次搜索": "Back to previous search",
        "按回车键在访达中显示": "Press Return to show in Finder",
        "按 ⇧↩ 在访达中显示": "Press ⇧↩ to show in Finder",
        "路径不在已授权目录内": "This path is outside your authorized folders",
        "此路径位于已排除的目录中": "This path is inside an excluded folder",
        "未找到此路径，或文件在本机不可用": "Path not found or unavailable on this Mac",
        "回车或双击文件时": "Enter or double-click a file",
        "已保存的搜索": "Saved searches",
        "删除已保存的搜索": "Delete saved search",
        "保存当前搜索…": "Save current search…",
        "已保存为「%@」": "Already saved as “%@”",
        "保存搜索": "Save search",
        "搜索名称": "Search name",
        "关键词：%@": "Keywords: %@",
        "搜索范围：%@": "Search in: %@",
        "排序：%@": "Sort by: %@",
        "筛选条件：%@": "Filters: %@",
        "名称匹配度": "Name match",
        "仅搜索 App": "Apps only",
        "无": "None",
        "请输入 1 至 48 个字符的名称。": "Enter a name between 1 and 48 characters.",
        "已有同名搜索，请换个名称。": "A saved search already uses that name. Choose another.",
        "已保存「%@」": "Saved “%@”",
        "请先授权此搜索使用的目录": "Allow access to this search’s folder first",
        "无法更新已保存的搜索": "Could not update saved searches",
        "直接打开": "Open",
        "快速预览快捷键": "Quick Look shortcut",
        "请试其他组合键": "Try another shortcut",
        "按下空格键预览文件": "Press Space to preview the file",
        "按下 %@ 预览文件": "Press %@ to preview the file",
        "将鼠标移到文件上，按空格预览": "Hover over a file and press Space to preview",
        "将鼠标移到文件上，按 %@ 预览": "Hover over a file and press %@ to preview",
        "无法打开此本地文件": "Could not open this local file",
        "最后一步": "Final step",
        "还剩 1 步": "1 step left",
        "还剩 %@ 步": "%@ steps left",
        "第 %@ 步，共 %@ 步": "Step %@ of %@",
        "选择搜索目录": "Choose search folders",
        "可多选，仅在本机建立索引。": "Select one or more folders. Indexing stays on this Mac.",
        "授权并继续": "Allow & Continue",
        "其他目录…": "Other folders…",
        "请授权只读访问「%@」": "Allow read-only access to “%@”",
        "已选 %@ 个目录": "Selected: %@",
        "请选择目录": "Choose a folder",
        "在任意 App 中按下快捷键，即可呼出千里眼。": "Press the shortcut in any app to open FileSight.",
        "改用 %@": "Use %@",
        "%@ 已被占用": "%@ is in use",
        "也可从菜单栏打开千里眼。": "You can also use the menu bar.",
        "暂时只搜索 App，可在设置中授权文件夹。": "Apps only for now. Add folders in Settings.",
        "正在后台索引 · 已找到 %@ 项": "Indexing in the background · Items found: %@",
        "索引已就绪 · %@ 项可搜索": "Index ready · Searchable items: %@",
        "部分内容未能索引，可在下一步查看。": "Some items were skipped. See details in the next step.",
        "正在建立索引": "Indexing files",
        "现在就能搜索，剩余文件会在后台继续索引。": "Search now while indexing continues in the background.",
        "项可搜索": "searchable items",
        "正在扫描「%@」": "Scanning “%@”",
        "已完成 %@ 个目录的索引": "Folders indexed: %@",
        "部分目录无法读取": "Some folders are unavailable",
        "请检查「%@」的访问权限": "Check access to “%@”",
        "重新授权…": "Allow access again…",
        "索引未完成": "Index incomplete",
        "重试": "Retry",
        "按快捷键即可随时呼出千里眼。": "Use the shortcut to open FileSight at any time.",
        "点击菜单栏图标即可呼出千里眼。": "Click the menu bar icon to open FileSight.",
        "已授权": "Authorized",
        "已授权 %@ 个目录": "%@ authorized folders",
        "选择其他目录…": "Choose other folders…",
        "稍后授权": "Allow access later",
        "继续": "Continue",
        "返回": "Back",
        "用快捷键从任何 App 呼出千里眼。": "Use a shortcut to open FileSight from any app.",
        "未设置快捷键": "No shortcut set",
        "修改快捷键": "Change shortcut",
        "按下新的快捷键": "Press a new shortcut",
        "按 Esc 取消": "Press Esc to cancel",
        "设置": "Set",
        "修改": "Change",
        "建立索引": "Build index",
        "本地索引": "Local index",
        "索引可以在后台继续。": "Indexing can continue in the background.",
        "索引有访问提示": "Indexing found access issues",
        "可以进入搜索，查看当前可用的结果。": "Start searching to see the results currently available.",
        "已扫描 %@ 个目录": "Folders scanned: %@",
        "先开始搜索": "Search while indexing",
        "开始搜索": "Start searching",
        "其他": "Other",
        "筛选": "Filters",
        "精细筛选": "Advanced filters",
        "应用筛选": "Apply filters",
        "清除筛选": "Clear filters",
        "不限": "Any time",
        "最近 7 天": "Last 7 days",
        "最近 30 天": "Last 30 days",
        "自定义": "Custom range",
        "日期": "Date",
        "最小": "Min",
        "最大": "Max",
        "日期依据": "Date field",
        "日期范围": "Date range",
        "开始日期": "Start date",
        "结束日期": "End date",
        "开始日期不能晚于结束日期": "The start date must precede the end date",
        "最小大小不能超过最大大小": "The minimum size cannot exceed the maximum",
        "请输入有效的文件大小": "Enter a valid file size",
        "最小 MB": "Min MB",
        "最大 MB": "Max MB",
        "例如 pdf, xlsx": "e.g. pdf, xlsx",
        "文件大小": "File size",
        "大小未知": "Unknown size",
        "扩展名": "Extension",
        "目录候选": "Folder suggestions",
        "全部目录": "All folders",
        "目录：%@": "Folder: %@",
        "下载": "Downloads",
        "正在建立索引…": "Building the index…",
        "正在索引 · 已扫描 %@ 个目录": "Indexing · Folders scanned: %@",
        "添加目录…": "Add folder…",
        "管理目录…": "Manage folders…",
        "授权目录…": "Allow folder access…",
        "撤销全部授权": "Revoke all access",
        "撤销全部目录授权？": "Revoke access to all folders?",
        "撤销「%@」的授权": "Revoke access to %@",
        "搜索工具": "Search tools",
        "已授权目录": "Authorized folders",
        "撤销授权": "Revoke access",
        "撤销授权后，千里眼会停止索引该目录。": "FileSight will stop indexing this folder when you revoke access.",
        "无法撤销授权": "Could not revoke folder access",
        "↑ 最小在前": "↑ Smallest first",
        "↓ 最大在前": "↓ Largest first",
        "仅统计文件和文件夹，不含应用及拼写近似结果": "Counts include exact file and folder matches. Apps and similar spellings are separate.",
        "无法监听目录变化；可手动刷新索引。": "Could not watch folder changes. You can refresh the index manually.",
        "扫描进程提前退出，请重新扫描。": "The scan ended early. Refresh the index to retry.",
        "无法创建数据库": "Could not create the database",
        "无法注册文件名排序规则": "Could not configure file name sorting",
        "读取连接未就绪": "The read connection is unavailable",
        "数据库连接未就绪": "The database connection is unavailable",
        "无法打开索引读取连接": "Could not open the index for reading",
        "无法注册读取排序规则": "Could not configure index sorting",
        "无法注册目录筛选": "Could not configure folder filtering",
        "无法设置读取等待时间": "Could not configure the index read timeout",
        " · 拼写近似": " · Similar spelling",
        " · 正在查找文件…": " · Searching files…",
        " · 索引更新中": " · Updating index",
        "%@ 个应用": "%@ apps",
        "%@ 个文件": "%@ files",
        "↑ 最早在前": "↑ Oldest first",
        "↓ 最新在前": "↓ Newest first",
        "代码": "Code",
        "保存": "Save",
        "保留": "Keep access",
        "修改时间": "Modified",
        "全选": "Select All",
        "全部": "All",
        "所选类型中没有匹配项": "No matches in the selected types",
        "当前筛选条件下没有匹配项": "No matches with these filters",
        "按日期或类型筛选后没有匹配项": "No matches with the date or type in your query",
        "当前目录中没有匹配项": "No matches in this folder",
        "已授权目录中没有匹配项，试试更短的文件名": "No matches in authorized folders. Try a shorter name.",
        "按文件名搜索": "Search as filename",
        "移除目录限制": "Remove folder limit",
        "搜索全部目录": "Search all folders",
        "体验版": "Preview",
        "复制文件": "Copy file",
        "复制 %@ 个文件": "Copy %@ files",
        "已复制 %@ 个文件": "Copied %@ files",
        "已复制文件": "File copied",
        "无法在访达中显示此文件": "Could not reveal this file in Finder",
        "最近使用": "Recent Files",
        "清空记录": "Clear History",
        "记录最近使用": "Record activity",
        "已暂停记录，已有记录仍保留": "Recording paused. Previous entries are kept.",
        "打开、在访达中显示、复制或拖出文件后，会在这里显示": "Open, reveal in Finder, copy or drag out a file to see it here.",
        "最近使用的文件暂时不可用": "Recent files are currently unavailable",
        "清空最近使用记录？": "Clear recent files?",
        "只清空千里眼中的使用记录，原文件会保留。": "This clears FileSight’s history and keeps your files.",
        "从最近使用中移除": "Remove from Recent Files",
        "已选 %@ 项": "%@ selected",
        "文件共 %@": "Files: %@",
        "部分大小未知": "Some sizes unknown",
        "请选择可用的本地文件，移除文件夹或应用": "Select available local files only, without folders or apps.",
        "无法复制文件，请重试": "Could not copy files. Try again.",
        "查看全部 %@ 项": "Show all %@",
        "创建时间": "Created",
        "刷新索引": "Refresh index",
        "已收录 %@ 项": "%@ items indexed",
        "收录中 · %@ 项": "Indexing · %@ items",
        "部分未收录": "Some items skipped",
        "查看「%@」未收录的原因": "See skipped items in “%@”",
        "「%@」有部分内容未收录": "Some items in “%@” were skipped",
        "请检查目录权限或下载云端文件，然后刷新索引。": "Check folder permissions or download cloud files, then refresh the index.",
        "索引更新失败，请重试": "Index update failed. Try again.",
        "自动更新已暂停，请手动刷新": "Auto-update paused. Refresh manually.",
        "剪切": "Cut",
        "匹配数量不含拼写近似结果": "Counts exclude similar spellings",
        "千里眼": "FileSight",
        "其他目录（%@）…": "Other folders (%@)…",
        "千里眼 · 快速搜索": "FileSight · Quick Search",
        "千里眼菜单栏": "FileSight menu bar",
        "千里眼设置": "FileSight Settings",
        "取消": "Cancel",
        "取消授权": "Remove access",
        "取消授权…": "Remove access…",
        "取消目录授权？": "Remove folder access?",
        "只读搜索你选中的本地目录。授权与文件元数据索引仅保存在本机沙盒。": "FileSight searches the folders you choose with read-only access. Permissions and the metadata index stay on this Mac.",
        "同步文件变化…": "Syncing file changes…",
        "名称优先": "Name match",
        "呼出快捷键": "Search shortcut",
        "呼出搜索": "Show search",
        "图片": "Images",
        "在访达中显示": "Show in Finder",
        "复制": "Copy",
        "在此文件夹中搜索": "Search in This Folder",
        "此文件夹已移动或无法访问": "This folder has moved or is unavailable",
        "复制完整路径": "Copy full path",
        "外观": "Appearance",
        "通用": "General",
        "高级": "Advanced",
        "设置分类": "Settings sections",
        "撤销「%@」的授权？": "Revoke access to “%@”?",
        "完成": "Done",
        "优先显示格式和名称更匹配的文件，匹配度相同时最近修改的在前": "Best format and name matches first, then most recently modified",
        "将停止文件搜索并清除已保存的目录凭证。App 搜索不受影响。": "File search will stop and saved folder permissions will be cleared. App search will still work.",
        "尚未授权目录": "No folder access",
        "已占用，请重试": "In use. Try another.",
        "已复制路径": "Path copied",
        "已找到 %@ · 继续查找…": "Found %@ · Still searching…",
        "已显示 %@ · 正在统计…": "Showing %@ · Counting…",
        "已显示 %@ · 请继续输入": "Showing %@ · Refine your query",
        "应用": "App",
        "建立本地索引…": "Building local index…",
        "开发版": "Development",
        "快速查看": "Quick Look",
        "打开应用": "Open app",
        "打开登录项": "Open Login Items",
        "按下快捷键": "Press shortcut",
        "按扩展名分组，同类型内最近修改的文件在前": "Group by extension, then newest modified first",
        "按文件类型筛选": "Filter by file type",
        "授权下载…": "Allow Downloads…",
        "授权只读": "Allow read-only access",
        "排序方式": "Sort by",
        "排除目录": "Excluded folders",
        "编辑…": "Edit…",
        "未排除任何目录": "No excluded folders",
        "编辑排除目录…": "Edit excluded folders…",
        "搜索": "Search",
        "搜索 App 或文件名": "Search apps or file names",
        "搜索 App 或本地文件…": "Search apps or local files…",
        "搜索已停止，请继续输入": "Search stopped. Refine your query.",
        "搜索结果": "Search results",
        "搜索结果预览": "Search result previews",
        "搜索范围": "Search scope",
        "文件列表": "File list",
        "文件名": "File name",
        "文件夹": "Folders",
        "文件目录未授权": "Folder access needed",
        "文件类型": "File type",
        "文件类型筛选": "File type filter",
        "文件：下载": "Downloads",
        "文件：选择目录…": "Choose folders…",
        "文档": "Docs",
        "无法关闭登录启动": "Could not disable launch at login",
        "无法开启登录启动": "Could not enable launch at login",
        "无法授权目录": "Could not grant folder access",
        "日期筛选": "Date filter",
        "时间未知": "Unknown date",
        "未找到应用 · 文件目录未授权": "No apps found · Folder access needed",
        "本地索引暂时不可用": "Local index temporarily unavailable",
        "检查更新": "Check for Updates",
        "当前版本 %@": "Current version %@",
        "正在检查更新…": "Checking for updates…",
        "已是最新版本 %@": "Up to date · %@",
        "发现新版本 %@": "Version %@ available",
        "立即下载": "Download Now",
        "检查失败，请稍后重试": "Check failed. Try again later.",
        "GitHub 主页": "GitHub Homepage",
        "使用指南": "User Guide",
        "无法打开浏览器": "Could not open the browser",
        "正在同步": "Syncing",
        "正在查找文件…": "Searching files…",
        "没有匹配项": "No matching results",
        "「%@」中没有匹配项": "No matches in %@",
        "浅色模式": "Light",
        "深色模式": "Dark",
        "演示文稿": "Presentations",
        "登录后显示在菜单栏": "Show in the menu bar after login",
        "登录时启动": "Launch at login",
        "目录含 %@": "Folder contains %@",
        "目录筛选": "Folder filter",
        "空格": "Space",
        "粘贴": "Paste",
        "索引与目录访问": "Index and access",
        "索引已就绪": "Index ready",
        "索引更新中…": "Updating index…",
        "结果显示方式": "Result view",
        "结果范围较大，请继续输入": "Too many results. Refine your query.",
        "继续查找文件…": "Still searching…",
        "编辑": "Edit",
        "表格": "Spreadsheets",
        "视频": "Videos",
        "设置快捷键": "Set shortcut",
        "语言": "Language",
        "请选择可读取的本地文件夹；未更改原有搜索范围。": "Choose a readable local folder. Your existing search scope is unchanged.",
        "输入要从文件搜索结果隐藏的目录名，用逗号分隔，例如 .venv, node_modules。留空可恢复全部结果。": "Enter folder names to hide from file results, separated by commas, such as .venv, node_modules. Leave blank to show all results.",
        "这个文件无法在本机预览": "This file cannot be previewed locally",
        "退出千里眼": "Quit FileSight",
        "部分目录未读取": "Some folders could not be read",
        "重新打开千里眼后生效": "Reopen FileSight to apply",
        "需 ⌘ / ⌥ / ⌃": "Use ⌘ / ⌥ / ⌃",
        "需在系统设置中允许": "Allow in System Settings",
        "音频": "Audio",
        "预览": "Preview",
    ]
}
