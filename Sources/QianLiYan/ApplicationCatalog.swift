import AppKit
import SearchCore

typealias ApplicationEntry = ApplicationSearchEntry

enum ApplicationCatalog {
    static let writableRoots = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        URL(fileURLWithPath: "/Library/CoreServices/Applications", isDirectory: true),
        LocalFiles.userHome.appendingPathComponent("Applications", isDirectory: true)
    ]

    // Owned by the monitor's serial queue. Discard on file events, language
    // changes and periodic full reloads, including in-place package edits.
    struct Cache {
        fileprivate struct Entry {
            let modified: Date
            let identifier: NSObject
            let app: ApplicationEntry
        }
        fileprivate var entries: [String: Entry] = [:]
        fileprivate var languages: [String] = []
    }

    static func load() -> [ApplicationEntry] {
        var cache = Cache()
        return load(reusing: &cache)
    }

    static func load(reusing cache: inout Cache) -> [ApplicationEntry] {
        let fm = FileManager.default
        // App discovery is independent from the user's file-search scope and
        // uses only standard local application locations that macOS exposes to
        // sandboxed launchers without a document-directory grant.
        let roots = [writableRoots[0],
                     // Safari's /Applications entry can be a hidden symlink on macOS.
                     URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications", isDirectory: true),
                     URL(fileURLWithPath: "/System/Applications", isDirectory: true),
                     URL(fileURLWithPath: "/System/Library/CoreServices/Applications", isDirectory: true)]
            + writableRoots.dropFirst()
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileResourceIdentifierKey]
        var next = Cache()
        next.languages = Locale.preferredLanguages
        let reuse = cache.languages == next.languages
        let localizations = preferredLocalizationKeys()
        var entries: [ApplicationEntry] = []
        var seen = Set<String>()
        for root in roots where fm.fileExists(atPath: root.path) {
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in enumerator {
                guard url.pathExtension.lowercased() == "app" else { continue }
                enumerator.skipDescendants()
                let canonical = url.resolvingSymlinksInPath().standardizedFileURL.path
                guard seen.insert(canonical).inserted else { continue }
                let values = try? url.resourceValues(forKeys: keys)
                let modified = values?.contentModificationDate
                let identifier = values?.fileResourceIdentifier as? NSObject
                if reuse, let previous = cache.entries[canonical], let identifier,
                   previous.modified == modified, previous.identifier.isEqual(identifier),
                   previous.app.path.utf8.elementsEqual(url.path.utf8) {
                    next.entries[canonical] = previous
                    entries.append(previous.app)
                    continue
                }
                let packageName = url.deletingPathExtension().lastPathComponent
                let resourceName = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName.flatMap(Self.withoutAppSuffix)
                let bundle = Bundle(url: url)
                let localizedInfo = Self.localizedInfo(at: url, bundle: bundle, keys: localizations)
                    ?? bundle?.localizedInfoDictionary
                let name = (localizedInfo?["CFBundleDisplayName"] as? String)
                    ?? (localizedInfo?["CFBundleName"] as? String)
                    ?? resourceName
                    ?? packageName
                let aliases = [name,
                               localizedInfo?["CFBundleDisplayName"] as? String,
                               localizedInfo?["CFBundleName"] as? String,
                               bundle?.infoDictionary?["CFBundleDisplayName"] as? String,
                               bundle?.infoDictionary?["CFBundleName"] as? String,
                               resourceName, packageName].compactMap { $0 }
                var searchableAliases: [String] = []
                var seenAliases = Set<String>()
                var spellings = Set<String>()
                for alias in aliases where spellings.insert(alias).inserted {
                    let normalized = FileEntry.normalize(alias)
                    if !normalized.isEmpty, seenAliases.insert(normalized).inserted { searchableAliases.append(normalized) }
                    for phonetic in FileEntry.phoneticText(alias).split(whereSeparator: \.isWhitespace).map(String.init)
                        where seenAliases.insert(phonetic).inserted {
                        searchableAliases.append(phonetic)
                    }
                }
                let app = ApplicationEntry(name: name, path: url.path,
                                           searchableText: searchableAliases.joined(separator: " "),
                                           searchableAliases: searchableAliases)
                if let modified, let identifier {
                    next.entries[canonical] = .init(modified: modified, identifier: identifier, app: app)
                }
                entries.append(app)
            }
        }
        cache = next
        return entries.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
    }

    private static func withoutAppSuffix(_ name: String) -> String {
        name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// System apps on recent macOS releases store localized bundle names in an
    /// InfoPlist.loctable. URLResourceValues and Bundle can both return the
    /// English package name when the host app has a different localization set,
    /// so resolve the table against the user's preferred languages directly.
    private static func localizedInfo(at appURL: URL, bundle: Bundle?, keys: [String]) -> [String: Any]? {
        let tableURL = appURL.appendingPathComponent("Contents/Resources/InfoPlist.loctable")
        if let data = try? Data(contentsOf: tableURL),
           let table = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            for key in keys {
                if let info = table[key] as? [String: Any] { return info }
            }
        }

        // Many third-party apps (including WeChat) use the older
        // <language>.lproj/InfoPlist.strings layout instead of a loctable.
        let available = bundle?.localizations ?? []
        let preferred = Bundle.preferredLocalizations(from: available, forPreferences: Locale.preferredLanguages)
        let candidates = preferred + keys.flatMap { key in
            [key, key.replacingOccurrences(of: "_", with: "-")]
        }
        let resources = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        var seen = Set<String>()
        for localization in candidates where seen.insert(localization).inserted {
            let strings = resources.appendingPathComponent("\(localization).lproj/InfoPlist.strings")
            guard let data = try? Data(contentsOf: strings),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { continue }
            return info
        }
        return nil
    }

    private static func preferredLocalizationKeys() -> [String] {
        var keys: [String] = []
        for language in Locale.preferredLanguages {
            let normalized = language.replacingOccurrences(of: "-", with: "_")
            keys.append(normalized)
            let lower = normalized.lowercased()
            if lower.hasPrefix("zh") {
                if lower.contains("hant") || lower.contains("_tw") {
                    keys.append("zh_Hant")
                    keys.append("zh_TW")
                } else if lower.contains("_hk") || lower.contains("_mo") {
                    keys.append("zh_Hant")
                    keys.append("zh_HK")
                } else {
                    keys.append("zh_Hans")
                    keys.append("zh_CN")
                }
            }
            if let base = normalized.split(separator: "_").first {
                keys.append(String(base))
            }
        }
        var seen = Set<String>()
        return keys.filter { seen.insert($0).inserted }
    }

    static func search(_ entries: [ApplicationEntry], queries: [String], limit: Int = 5) -> [ApplicationEntry] {
        ApplicationSearch.search(entries, queries: queries, limit: limit)
    }
}

/// Watches application directories independently of the user's file index.
final class ApplicationCatalogMonitor {
    private let queue = DispatchQueue(label: "filesight.application-catalog", qos: .utility)
    private let onChange: ([ApplicationEntry]) -> Void
    private var watcher: FolderEvents?
    private var watchedPaths: [String] = []
    private var refreshScheduled = false
    private var cache = ApplicationCatalog.Cache()
    private var lastFullRefresh = -Double.infinity
    private var lastRefresh = -Double.infinity
    private var entries: [ApplicationEntry] = []

    init(onChange: @escaping ([ApplicationEntry]) -> Void) {
        self.onChange = onChange
    }

    // The visible launcher also checks occasionally in case macOS drops an
    // event, a watcher fails, or a previously missing app directory appears.
    func refreshIfStale() {
        queue.async { [weak self] in
            guard let self, ProcessInfo.processInfo.systemUptime - self.lastRefresh >= 10 else { return }
            self.reload()
        }
    }

    private func reload(force: Bool = false) {
        let paths = ApplicationCatalog.writableRoots.filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.path)
        if watcher == nil || paths != watchedPaths {
            let next = FolderEvents { [weak self] _, _, _ in
                self?.scheduleRefresh()
            }
            watcher = next.start(paths: paths) ? next : nil
            watchedPaths = paths
        }

        if force || watcher == nil || ProcessInfo.processInfo.systemUptime - lastFullRefresh >= 300 {
            cache = ApplicationCatalog.Cache()
            lastFullRefresh = ProcessInfo.processInfo.systemUptime
        }
        let found = ApplicationCatalog.load(reusing: &cache)
        lastRefresh = ProcessInfo.processInfo.systemUptime
        guard found != entries else { return }
        entries = found
        DispatchQueue.main.async { [weak self] in self?.onChange(found) }
    }

    private func scheduleRefresh() {
        queue.async { [weak self] in
            guard let self, !self.refreshScheduled else { return }
            self.refreshScheduled = true
            self.queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.refreshScheduled = false
                self.reload(force: true)
            }
        }
    }
}
