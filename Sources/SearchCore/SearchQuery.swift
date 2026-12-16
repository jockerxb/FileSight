import Foundation

public enum FileCategory: String, CaseIterable, Hashable {
    case pdf, word, spreadsheet, presentation, image, video, audio, folder

    public var title: String {
        switch self {
        case .pdf: "PDF"
        case .word: "Word"
        case .spreadsheet: "表格"
        case .presentation: "演示文稿"
        case .image: "图片"
        case .video: "视频"
        case .audio: "音频"
        case .folder: "文件夹"
        }
    }

    public func contains(kind: String) -> Bool {
        indexedKinds.contains(kind.lowercased())
    }

    public var indexedKinds: Set<String> {
        switch self {
        case .pdf: ["pdf"]
        case .word: ["doc", "docx", "docm", "rtf", "pages", "odt"]
        case .spreadsheet: ["xls", "xlsx", "xlsm", "xlsb", "csv", "tsv", "numbers", "ods"]
        case .presentation: ["ppt", "pptx", "pptm", "key", "odp"]
        case .image: ["jpg", "jpeg", "png", "gif", "heic", "webp", "tif", "tiff", "bmp", "svg",
                      "heif", "hif", "avif", "jpe", "jfif", "jp2", "jxl", "ico", "icns", "psd", "apng",
                      "dng", "cr2", "cr3", "nef", "arw", "raf", "rw2", "orf", "raw"]
        case .video: ["mp4", "mov", "m4v", "avi", "mkv", "webm", "mpg", "mpeg", "mpv", "wmv",
                      "flv", "3gp", "3g2", "mts", "m2ts", "mxf", "vob", "ogv"]
        case .audio: ["mp3", "m4a", "wav", "aac", "flac", "ogg", "aiff", "aif", "caf", "opus", "wma", "alac"]
        case .folder: ["文件夹"]
        }
    }
}

public enum FileTypeScope: Int, CaseIterable, Codable {
    case all, folder, document, image, video, audio, code, other

    public var title: String {
        switch self {
        case .all: "全部"
        case .folder: "文件夹"
        case .document: "文档"
        case .image: "图片"
        case .video: "视频"
        case .audio: "音频"
        case .code: "代码"
        case .other: "其他"
        }
    }

    package var indexedKinds: Set<String>? {
        switch self {
        case .all, .other: nil
        case .folder: FileCategory.folder.indexedKinds
        case .image: FileCategory.image.indexedKinds
        case .video: FileCategory.video.indexedKinds
        case .audio: FileCategory.audio.indexedKinds
        case .document:
            Set([FileCategory.pdf, .word, .spreadsheet, .presentation].flatMap(\.indexedKinds))
                .union(["txt", "md", "markdown", "epub"])
        case .code:
            ["swift", "m", "mm", "h", "hpp", "c", "cpp", "rs", "go", "py", "js", "jsx", "ts", "tsx",
             "java", "kt", "cs", "rb", "php", "sh", "zsh", "html", "css", "scss", "sql", "json", "yaml", "yml", "toml", "vue"]
        }
    }

    static let classifiedKinds = Set(allCases.flatMap { $0.indexedKinds ?? [] })
}

struct FileKindFilter {
    var included: Set<String>?
    var excluded: Set<String> = []

    func contains(_ kind: String) -> Bool {
        (included?.contains(kind) ?? true) && !excluded.contains(kind)
    }

    mutating func restrict(to kinds: Set<String>) {
        included = included.map { $0.intersection(kinds) } ?? kinds
    }
}

public struct FileTypeCounts {
    private var byKind: [String: Int] = [:]

    public func count(for scope: FileTypeScope) -> Int {
        if scope == .other {
            return byKind.reduce(0) { $0 + (FileTypeScope.classifiedKinds.contains($1.key) ? 0 : $1.value) }
        }
        guard let kinds = scope.indexedKinds else { return byKind.values.reduce(0, +) }
        return kinds.reduce(0) { $0 + byKind[$1, default: 0] }
    }

    mutating func add(_ count: Int, kind: String) {
        byKind[kind, default: 0] += count
    }

    func count(matching filter: FileKindFilter) -> Int {
        byKind.reduce(0) { $0 + (filter.contains($1.key) ? $1.value : 0) }
    }
}

public enum FileDateBasis: String, Codable {
    case modified, created
    public var title: String { self == .modified ? "修改时间" : "创建时间" }
}

public struct FileDateFilter: Equatable, Codable {
    public let basis: FileDateBasis
    public let start: Date
    public let end: Date
    public let phrase: String
    private let recentDays: Int?
    public init(basis: FileDateBasis, start: Date, end: Date, phrase: String, recentDays: Int? = nil) {
        self.basis = basis; self.start = start; self.end = end; self.phrase = phrase; self.recentDays = recentDays
    }
    public var title: String { "\(basis.title)：\(phrase)" }

    public func resolved(on date: Date = Date(), calendar: Calendar = .current) -> Self {
        guard let recentDays, recentDays > 0 else { return self }
        let today = calendar.startOfDay(for: date)
        guard let start = calendar.date(byAdding: .day, value: 1 - recentDays, to: today),
              let end = calendar.date(byAdding: .day, value: 1, to: today) else { return self }
        return .init(basis: basis, start: start, end: end, phrase: phrase, recentDays: recentDays)
    }

    public func contains(_ entry: FileEntry) -> Bool {
        let value = basis == .modified ? entry.modified : entry.created
        return value != .distantPast && value >= start && value < end
    }
}

public struct FileSearchFilters: Equatable, Codable {
    public var date: FileDateFilter?
    public var minimumBytes: Int64?
    public var maximumBytes: Int64?
    public var extensions: Set<String> = []
    public var types: Set<FileTypeScope> = []

    public init() {}
    public var isEmpty: Bool { self == Self() }

    public static func parseExtensions(_ input: String) -> Set<String> {
        Set(input.split { $0.isWhitespace || $0 == "," || $0 == "，" }
            .map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty && !$0.contains("/") && !$0.contains("\0") }.prefix(32))
    }
}

public struct ParsedSearchQuery: Equatable {
    public let rawText: String
    public private(set) var text: String
    public private(set) var categories: Set<FileCategory>
    public let extensions: Set<String>
    // Only inferred constraints may be relaxed. Keep the original spelling
    // (including @ and dates) separate from the text consumed by the parser.
    private(set) var literalName: String? = nil
    // Type, date and @scope can each be inferred. Keep the number of
    // interpretations bounded irrespective of how many words were typed.
    private struct NameMatch: Equatable {
        let text: String
        let keepDate: Bool
        let keepType: Bool
    }
    private var mixedNames: [NameMatch] = []
    var scopedNameMatches: [Self] {
        mixedNames.map { match in
            var query = self
            query.text = match.text
            query.literalName = nil
            query.mixedNames = []
            if !match.keepType { query.categories = [] }
            if !match.keepDate { query.date = nil }
            return query
        }
    }
    var filenameAlternative: Self? {
        guard let literalName else { return nil }
        var other = self
        other.text = literalName
        other.literalName = nil
        other.mixedNames = []
        other.categories = []
        other.date = nil
        other.folder = nil
        return other
    }
    var visibleKinds: FileKindFilter { filenameAlternative?.matchingKinds ?? matchingKinds }
    // Ranking hints only. They must never restrict candidates or type counts.
    let preferredKind: String?
    var closeKinds: [String] {
        switch preferredKind {
        case "xls", "xlsx", "xlsm", "xlsb": return ["xls", "xlsx", "xlsm", "xlsb"]
        case "doc", "docx", "docm": return ["doc", "docx", "docm"]
        case "ppt", "pptx", "pptm": return ["ppt", "pptx", "pptm"]
        default: return []
        }
    }
    public var hasTypeTokens: Bool { !categories.isEmpty || !extensions.isEmpty }
    public let typeScope: FileTypeScope
    public private(set) var date: FileDateFilter?
    public let withoutCategories: String
    public let withoutDate: String
    public private(set) var folder: String?
    public let withoutFolder: String
    public let filters: FileSearchFilters
    public private(set) var exactDirectories: [String]
    let excludedFolders: [String]

    public var hasFilters: Bool { hasTypeTokens || typeScope != .all || date != nil || folder != nil || !filters.isEmpty || !exactDirectories.isEmpty }
    var matchingKinds: FileKindFilter { matchingKinds(includingSelection: true) }
    var dateFilters: [FileDateFilter] { [date, filters.date].compactMap { $0 } }

    func matchingKinds(includingSelection: Bool) -> FileKindFilter {
        var filter = FileKindFilter()
        if includingSelection {
            if !filters.types.isEmpty && !filters.types.contains(.all) {
                let selected = Set(filters.types.flatMap { $0.indexedKinds ?? [] })
                if filters.types.contains(.other) { filter.excluded = FileTypeScope.classifiedKinds.subtracting(selected) }
                else { filter.restrict(to: selected) }
            }
            if typeScope == .other { filter.excluded.formUnion(FileTypeScope.classifiedKinds) }
            else if let kinds = typeScope.indexedKinds { filter.restrict(to: kinds) }
        }
        if !extensions.isEmpty { filter.restrict(to: extensions) }
        if !categories.isEmpty { filter.restrict(to: Set(categories.flatMap(\.indexedKinds))) }
        if !filters.extensions.isEmpty { filter.restrict(to: filters.extensions.subtracting(FileCategory.folder.indexedKinds)) }
        return filter
    }
    /// App lookup and file filtering are separate interpretations of the same
    /// input. The literal input preserves apps whose names resemble a date or a
    /// file type; the date-stripped form supports queries such as
    /// "最近1个月 keynote" without making the filter part of the app name.
    public var applicationQueries: [String] {
        guard folder == nil, typeScope == .all, filters.isEmpty, exactDirectories.isEmpty else { return [] }
        var seen = Set<String>()
        return [rawText, withoutDate].filter {
            let normalized = FileEntry.normalize($0.trimmingCharacters(in: .whitespacesAndNewlines))
            return !normalized.isEmpty && seen.insert(normalized).inserted
        }
    }
    /// Apply the toolbar root only to file results. App lookup ignores this scope.
    public func withinRoot(_ path: String?) -> Self {
        guard let path else { return self }
        var scoped = self
        scoped.exactDirectories.insert(path, at: 0)
        return scoped
    }

    public var categoryTitle: String {
        (FileCategory.allCases.filter(categories.contains).map(\.title) + extensions.sorted().map { $0.uppercased() }).joined(separator: "、")
    }

    public static func parse(_ raw: String, now: Date = Date(), calendar original: Calendar = .current,
                             excludedFolders: [String] = [], typeScope: FileTypeScope = .all,
                             filters: FileSearchFilters = .init(), exactDirectories: [String] = []) -> Self {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let quoted = trimmed.count > 2 && trimmed.first == "\"" && trimmed.last == "\""
        let scope = quoted || looksLikeFilename(trimmed) ? nil : splitFolderQuery(trimmed)
        let name = scope?.text ?? trimmed
        let literal = quoted || looksLikeFilename(name)
        let prepared = quoted ? String(trimmed.dropFirst().dropLast()) : (literal ? name : insertDateBoundary(in: name))
        let tokens = prepared.split(whereSeparator: \.isWhitespace).map(String.init)
        var categories = Set<FileCategory>()
        var extensions = Set<String>()
        var preferredKind: String?
        var explicitIndices = Set<Int>()
        var categoryIndices = Set<Int>()
        var dateIndex: Int?
        var dateFilter: FileDateFilter?
        var filename: [String] = []
        let calendar = original
        var filters = filters
        filters.date = filters.date?.resolved(on: now, calendar: calendar)

        for (index, token) in tokens.enumerated() {
            if literal { filename.append(token); continue }
            let kind = token.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            // Bare words retain filename or family matching. A leading dot opts into an exact type.
            if token.hasPrefix(".") && (Self.exactExtensions.contains(kind) || FileTypeScope.classifiedKinds.contains(kind)) {
                extensions.insert(kind); explicitIndices.insert(index); categoryIndices.insert(index); continue
            }
            if exactExtensions.contains(token.lowercased()) { preferredKind = kind }
            if let category = category(for: token) {
                categories.insert(category); categoryIndices.insert(index); continue
            }
            if dateFilter == nil, let found = date(for: token, now: now, calendar: calendar) {
                dateFilter = found; dateIndex = index; continue
            }
            filename.append(token)
        }

        func joining(excluding: Set<Int>) -> String {
            if literal { return trimmed }
            let remaining = tokens.indices.filter { !excluding.contains($0) }.map { tokens[$0] }.joined(separator: " ")
            return scope.map { remaining + "@" + $0.folder } ?? remaining
        }
        var dateSet = Set<Int>()
        if let dateIndex { dateSet.insert(dateIndex) }
        var parsed = Self(rawText: prepared, text: literal ? prepared : filename.joined(separator: " "), categories: categories, extensions: extensions, preferredKind: preferredKind, typeScope: typeScope, date: dateFilter,
                    withoutCategories: joining(excluding: categoryIndices), withoutDate: joining(excluding: dateSet),
                    folder: scope?.folder, withoutFolder: literal ? (scope == nil ? trimmed : name) : tokens.joined(separator: " "),
                    filters: filters, exactDirectories: exactDirectories,
                    excludedFolders: Self.cleanFolderNames(excludedFolders))
        if !quoted && (!categories.isEmpty || dateFilter != nil || scope != nil) {
            let raw = explicitIndices.isEmpty ? trimmed : joining(excluding: explicitIndices)
            if !raw.isEmpty && !raw.contains("\0") { parsed.literalName = raw }
        }
        if parsed.literalName != nil {
            func addName(excluding indices: Set<Int>, keepDate: Bool = false, keepType: Bool = false) {
                let words = tokens.indices.filter { !indices.contains($0) }.map { tokens[$0] }
                guard !words.isEmpty else { return }
                parsed.mixedNames.append(NameMatch(text: words.joined(separator: " "), keepDate: keepDate, keepType: keepType))
            }
            if scope != nil && (!categories.isEmpty || dateFilter != nil) {
                addName(excluding: explicitIndices)
            }
            if dateFilter != nil && !categories.isEmpty {
                addName(excluding: dateSet.union(explicitIndices), keepDate: true)
                addName(excluding: categoryIndices, keepType: true)
            }
        }
        return parsed
    }

    // A pasted basename can contain dates, type words and @. The suggestions UI
    // must interpret the separator in exactly the same way as both search engines.
    private static func looksLikeFilename(_ value: String) -> Bool {
        guard let dot = value.lastIndex(of: "."), dot != value.startIndex,
              !value[value.index(before: dot)].isWhitespace else { return false }
        let suffix = value[value.index(after: dot)...]
        return (1...16).contains(suffix.count) && suffix.first?.isLetter == true &&
            suffix.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    public static func directoryFragment(in raw: String) -> String? {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !looksLikeFilename(query), !query.hasPrefix("\""),
              let separator = query.firstIndex(where: { $0 == "@" || $0 == "＠" }) else { return nil }
        let tail = query[query.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        return tail.hasPrefix("\"") || tail.contains("/") ? nil : tail
    }

    private static let exactExtensions: Set<String> = [
        "doc", "docx", "docm", "odt", "xls", "xlsx", "xlsm", "xlsb", "csv", "tsv", "ods",
        "ppt", "pptx", "pptm", "odp", "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff",
        "avif", "webp", "gif", "mp4", "mov", "mkv", "mp3", "wav", "txt", "zip"
    ]

    private static func splitFolderQuery(_ query: String) -> (text: String, folder: String)? {
        guard let separator = query.firstIndex(where: { $0 == "@" || $0 == "＠" }) else { return nil }
        var text = String(query[..<separator])
        var folder = query[query.index(after: separator)...].trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep accepting the earlier quoted form, including filters after it.
        if folder.first == "\"", let end = folder.dropFirst().firstIndex(of: "\"") {
            text += " " + folder[folder.index(after: end)...]
            folder = String(folder[folder.index(after: folder.startIndex)..<end])
        }
        guard !folder.isEmpty, !folder.contains("/"), !folder.contains("\0") else { return nil }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), folder)
    }

    public func matches(_ entry: FileEntry) -> Bool {
        matches(entry, kinds: matchingKinds)
    }

    func matches(_ entry: FileEntry, kinds: FileKindFilter) -> Bool {
        guard kinds.contains(entry.kind),
              filters.date?.contains(entry) ?? true,
              date?.contains(entry) ?? true else { return false }
        if let minimum = filters.minimumBytes, (entry.sizeBytes ?? -1) < minimum { return false }
        if let maximum = filters.maximumBytes, entry.sizeBytes.map({ $0 <= maximum }) != true { return false }
        guard exactDirectories.allSatisfy({ entry.path.hasPrefix(Self.directoryPrefix($0)) }) else { return false }
        if folder == nil && excludedFolders.isEmpty { return true }
        let parent = String(entry.path.dropLast(entry.name.count))
        let scope = entry.kind == "文件夹" ? entry.path : parent
        if let folder, !Self.pathContainsFolder(scope, folder, partial: true) { return false }
        return !excludedFolders.contains { Self.pathContainsFolder(scope, $0) }
    }

    static func directoryPrefix(_ directory: String) -> String { directory.hasSuffix("/") ? directory : directory + "/" }

    public static func cleanFolderNames(_ names: [String]) -> [String] {
        Array(Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.contains("/") && !$0.contains("\0") && $0 != "." && $0 != ".." }
            .map { $0.lowercased() })).sorted().prefix(32).map { $0 }
    }

    static func pathContainsFolder(_ path: String, _ folder: String, partial: Bool = false) -> Bool {
        let needle = folder.lowercased()
        // A nonempty @ fragment cannot cross a path separator.
        if partial && !needle.isEmpty && !needle.contains("/") {
            return path.lowercased().contains(needle)
        }
        return path.split(separator: "/").contains {
            let name = $0.lowercased()
            return partial ? name.contains(needle) : name == needle
        }
    }

    private static func category(for raw: String) -> FileCategory? {
        let token = FileEntry.normalize(raw).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        switch token {
        case "pdf": return .pdf
        case "word", "doc", "docx": return .word
        case "excel", "xls", "xlsx", "csv", "表格": return .spreadsheet
        case "ppt", "pptx", "keynote", "演示文稿": return .presentation
        case "图片", "image", "images": return .image
        case "视频", "video", "videos": return .video
        case "音频", "audio": return .audio
        case "文件夹", "folder", "folders": return .folder
        default: return nil
        }
    }

    private static let relativePeriod = try! NSRegularExpression(pattern: #"^最近(\d+)(天|周|个月|月|年)$"#)
    private static let chineseMonth = try! NSRegularExpression(pattern: #"^(\d{4})年(\d{1,2})月$"#)
    private static let numericMonth = try! NSRegularExpression(pattern: #"^(\d{4})-(\d{1,2})$"#)

    private static func date(for raw: String, now: Date, calendar: Calendar) -> FileDateFilter? {
        var token = raw
        var basis = FileDateBasis.modified
        for prefix in ["创建时间:", "创建时间：", "创建于"] where token.hasPrefix(prefix) {
            basis = .created; token.removeFirst(prefix.count)
        }
        for prefix in ["修改时间:", "修改时间：", "修改于"] where token.hasPrefix(prefix) {
            basis = .modified; token.removeFirst(prefix.count)
        }
        let startOfToday = calendar.startOfDay(for: now)
        func result(_ interval: DateInterval, _ phrase: String = "") -> FileDateFilter {
            FileDateFilter(basis: basis, start: interval.start, end: interval.end, phrase: phrase.isEmpty ? token : phrase)
        }
        switch token {
        case "今天":
            return result(DateInterval(start: startOfToday, end: calendar.date(byAdding: .day, value: 1, to: startOfToday)!))
        case "昨天":
            let start = calendar.date(byAdding: .day, value: -1, to: startOfToday)!
            return result(DateInterval(start: start, end: startOfToday))
        case "本周":
            return calendar.dateInterval(of: .weekOfYear, for: now).map { result($0) }
        case "本月":
            return calendar.dateInterval(of: .month, for: now).map { result($0) }
        case "今年":
            return calendar.dateInterval(of: .year, for: now).map { result($0) }
        default: break
        }

        if let match = captures(relativePeriod, in: token), let amount = Int(match[0]), amount > 0, amount <= 999 {
            let unit: Calendar.Component
            let count: Int
            switch match[1] {
            case "天": unit = .day; count = amount
            case "周": unit = .day; count = amount * 7
            case "个月", "月": unit = .month; count = amount
            default: unit = .year; count = amount
            }
            guard let start = calendar.date(byAdding: unit, value: -count, to: now) else { return nil }
            return result(DateInterval(start: start, end: now.addingTimeInterval(0.001)))
        }
        if let match = captures(chineseMonth, in: token), let year = Int(match[0]), let month = Int(match[1]) {
            return monthInterval(year: year, month: month, basis: basis, phrase: token, calendar: calendar)
        }
        if let match = captures(numericMonth, in: token), let year = Int(match[0]), let month = Int(match[1]) {
            return monthInterval(year: year, month: month, basis: basis, phrase: token, calendar: calendar)
        }
        return nil
    }

    private static func monthInterval(year: Int, month: Int, basis: FileDateBasis, phrase: String, calendar: Calendar) -> FileDateFilter? {
        guard (1...12).contains(month), let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let end = calendar.date(byAdding: .month, value: 1, to: start) else { return nil }
        return FileDateFilter(basis: basis, start: start, end: end, phrase: phrase)
    }

    private static let leadingDate = try! NSRegularExpression(
        pattern: #"^(?:(?:创建|修改)(?:于|时间[:：]))?(?:今天|昨天|本周|本月|今年|最近\d+(?:天|周|个月|月|年)|\d{4}年\d{1,2}月|\d{4}-\d{1,2}(?!\d))"#
    )

    private static func insertDateBoundary(in raw: String) -> String {
        // Check spacing after matching so the regex cannot shorten "12" to "1"
        // to satisfy a non-whitespace lookahead at the end of a month.
        guard let match = leadingDate.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let range = Range(match.range, in: raw),
              range.upperBound < raw.endIndex, !raw[range.upperBound].isWhitespace else { return raw }
        return String(raw[..<range.upperBound]) + " " + String(raw[range.upperBound...])
    }

    private static func captures(_ expression: NSRegularExpression, in text: String) -> [String]? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = expression.firstMatch(in: text, range: range), match.range == range else { return nil }
        return (1..<match.numberOfRanges).compactMap { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}
