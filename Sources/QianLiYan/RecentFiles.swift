import AppKit
import SearchCore

/// Keep only successful file actions and app launches in this application's preferences.
final class RecentFiles {
    struct Entry: Codable, Equatable {
        let path: String
        let used: Date
        // Missing in v2.5.0 records, which always represent files.
        var application: Bool? = nil
    }
    static let limit = 20
    private static let entriesKey = "filesight.recent-files.v1"
    private static let pausedKey = "filesight.recent-files.paused"
    private let defaults: UserDefaults
    private(set) var entries: [Entry]
    // Invalidate late open/drag completions when the user changes privacy choices.
    private(set) var generation = 0
    var enabled: Bool {
        didSet {
            generation &+= 1
            defaults.set(!enabled, forKey: Self.pausedKey)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = !defaults.bool(forKey: Self.pausedKey)
        let restored = defaults.data(forKey: Self.entriesKey).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) }
        entries = Array((restored ?? []).prefix(Self.limit))
    }

    func record(_ paths: [String], generation request: Int, application: Bool = false, at date: Date = Date()) {
        guard enabled, request == generation, !paths.isEmpty else { return }
        var seen = Set<String>()
        var next: [Entry] = []
        for path in paths where seen.insert(path).inserted {
            next.append(Entry(path: path, used: date, application: application ? true : nil))
            if next.count == Self.limit { break }
        }
        next.append(contentsOf: entries.filter { !seen.contains($0.path) }.prefix(Self.limit - next.count))
        save(next)
    }

    func remove(_ paths: Set<String>) {
        generation &+= 1
        save(entries.filter { !paths.contains($0.path) })
    }

    func clear() {
        generation &+= 1
        save([])
    }

    func retainAuthorized(roots: [String], excluded: [String]) {
        generation &+= 1
        let excluded = Set(excluded)
        save(entries.filter { item in
            if item.application == true { return true }
            let parent = (item.path as NSString).deletingLastPathComponent
            return roots.contains { item.path.hasPrefix($0 == "/" ? "/" : $0 + "/") }
                && !parent.split(separator: "/").contains { excluded.contains($0.lowercased()) }
        })
    }

    private func save(_ items: [Entry]) {
        entries = items
        if items.isEmpty { defaults.removeObject(forKey: Self.entriesKey) }
        else if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: Self.entriesKey) }
    }

    func reconcileApplications(_ catalog: [ApplicationEntry]) {
        guard !catalog.isEmpty, entries.contains(where: { $0.application == true }) else { return }
        let paths = Set(catalog.map(\.path))
        let kept = entries.filter { $0.application != true || paths.contains($0.path) }
        if kept.count != entries.count { save(kept) }
    }

    // Revalidate the live item each time the user asks to see the list. Never
    // restore a permission from history or follow a link substituted at the path.
    static func available(_ items: [Entry], roots: [String], excluded: [String],
                          applications: [ApplicationEntry] = []) -> [LauncherResult] {
        items.compactMap { item in
            if item.application == true {
                return applications.first { $0.path == item.path }.map(LauncherResult.application)
            }
            guard case .found(let entry) = PathLookup.resolve(item.path, roots: roots, excluded: excluded),
                  entry.kind != "文件夹" else { return nil }
            return .file(entry)
        }
    }
}

final class RecentBar: NSStackView {
    let recording = NSSwitch()
    let clear = NSButton()
    init(height: CGFloat) {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 8
        edgeInsets = NSEdgeInsets(top: 0, left: 23, bottom: 0, right: 22)
        heightAnchor.constraint(equalToConstant: height).isActive = true
        let title = NSTextField(labelWithString: L10n.text("最近使用"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        clear.title = L10n.text("清空记录")
        clear.isBordered = false
        clear.font = .systemFont(ofSize: 12)
        clear.contentTintColor = .secondaryLabelColor
        let label = NSTextField(labelWithString: L10n.text("记录最近使用"))
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        recording.setAccessibilityLabel(label.stringValue)
        recording.controlSize = .small
        for view in [title, NSView(), clear, label, recording] { addArrangedSubview(view) }
        setCustomSpacing(22, after: clear)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
