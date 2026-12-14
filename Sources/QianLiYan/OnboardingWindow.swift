import AppKit
import SearchCore

final class OnboardingWindow: NSWindowController, NSWindowDelegate {
    private enum Step: Int, CaseIterable { case folders, shortcut, index }
    private let theme: LauncherTheme
    private let home: URL
    private let presets: [String]
    private let recorder: ShortcutRecorder
    private let content = NSView()
    private let progress = NSProgressIndicator()
    private let countLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private var state = FileIndex.InitialBuildStatus()
    private var step = Step.folders
    private var selected: [String]
    private var committed: [String]
    private var grants: [String: ScanRoot]
    private var alternatives = LauncherShortcut.alternatives
    private var suggestion: LauncherShortcut?
    private var recording = false
    private var skippedLocation: Bool {
        guard let issue = state.issue else { return false }
        return issue.hasSuffix("：云端目录尚未下载，内部未扫描。") ||
            issue.hasSuffix("：不跨越挂载点，请单独选择该磁盘。")
    }

    var onApply: (([ScanRoot], Bool) -> Bool)?
    var onShortcut: ((LauncherShortcut) -> Bool)?
    var onRecording: ((Bool) -> Void)?

    var onFinish: (() -> Void)?

    init(theme: LauncherTheme, home: URL, roots: [ScanRoot], shortcut: LauncherShortcut?) {
        self.theme = theme
        self.home = home
        presets = ["Downloads", "Desktop", "Documents"].map { home.appendingPathComponent($0).path }
        committed = roots.map(\.path)
        selected = roots.isEmpty ? [presets[0]] : committed
        grants = Dictionary(roots.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        recorder = ShortcutRecorder(onboardingTheme: theme)
        recorder.shortcut = shortcut
        if shortcut == nil { recorder.unavailable = .preferredLauncher }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 548, height: 304),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = L10n.text("千里眼")
        window.appearance = theme.appearance
        window.backgroundColor = theme.background
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentView = content
        window.center()
        recorder.onCommit = { [weak self] shortcut in self?.onShortcut?(shortcut) == true }
        recorder.onRecording = { [weak self] recording in
            guard let self else { return }
            self.recording = recording
            self.onRecording?(recording)
            if !recording {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.step == .shortcut, !self.recording else { return }
                    self.render()
                }
            }
        }
        render()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        (window?.attachedSheet ?? window)?.makeKeyAndOrderFront(nil)
    }

    func updateIndex(_ next: FileIndex.InitialBuildStatus) {
        let phaseChanged = next.building != state.building || next.issue != state.issue || next.issuePath != state.issuePath
        state = next
        if phaseChanged && (step == .index || (step == .shortcut && !recording)) { render() }
        else { refreshLabels() }
    }

    private func refreshLabels() {
        let count = L10n.number(state.items)
        if step == .shortcut {
            guard !committed.isEmpty, recorder.shortcut != nil else { return }
            detailLabel.stringValue = state.building
                ? L10n.format("正在后台索引 · 已找到 %@ 项", count)
                : state.issue != nil ? L10n.text("部分内容未能索引，可在下一步查看。")
                : L10n.format("索引已就绪 · %@ 项可搜索", count)
        } else if step == .index {
            countLabel.stringValue = count
            if state.building {
                detailLabel.stringValue = state.activeRoot.map { L10n.format("正在扫描「%@」", L10n.folderName($0)) }
                    ?? L10n.text("正在建立索引…")
            } else if let issue = state.issue {
                if skippedLocation {
                    detailLabel.stringValue = L10n.diagnostic(issue)
                } else {
                    detailLabel.stringValue = state.issuePath.map { L10n.format("请检查「%@」的访问权限", L10n.folderName($0)) }
                        ?? L10n.text("本地索引暂时不可用")
                }
                detailLabel.toolTip = L10n.diagnostic(issue)
            } else {
                detailLabel.stringValue = L10n.format("已完成 %@ 个目录的索引", L10n.number(committed.count))
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if step == .index && state.building { progress.startAnimation(nil) }
    }

    func windowWillClose(_ notification: Notification) {
        recorder.cancelRecording()
        progress.stopAnimation(nil)
    }

    private var missing: [String] { selected.filter { grants[$0] == nil } }

    private func render() {
        progress.stopAnimation(nil)
        content.subviews.forEach { $0.removeFromSuperview() }
        for view in [recorder, detailLabel, countLabel, progress] { view.removeFromSuperview() }
        detailLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.toolTip = nil
        let header: NSView
        let body: NSView
        let primaryTitle: String
        var secondary: NSView?
        switch step {
        case .folders:
            header = heading("选择搜索目录", detail: "可多选，仅在本机建立索引。", icon: "folder")
            body = folderOptions()
            primaryTitle = !missing.isEmpty || selected.isEmpty ? "授权并继续" : "继续"
            if committed.isEmpty { secondary = button("稍后授权", action: #selector(goBackOrSkip)) }
        case .shortcut:
            header = heading("设置快捷键", detail: "在任意 App 中按下快捷键，即可呼出千里眼。", icon: "keyboard")
            body = shortcutOptions()
            primaryTitle = committed.isEmpty ? "开始搜索" : "继续"
            secondary = button("返回", action: #selector(goBackOrSkip))
        case .index:
            if state.building {
                header = heading("正在建立索引", detail: "现在就能搜索，剩余文件会在后台继续索引。", icon: "internaldrive")
            } else if state.issue != nil {
                header = heading(state.issuePath == nil ? "索引未完成" : "部分目录无法读取",
                                 detail: "可以进入搜索，查看当前可用的结果。", icon: "exclamationmark.triangle")
            } else {
                header = heading("索引已就绪", detail: recorder.shortcut == nil ? "点击菜单栏图标即可呼出千里眼。" : "按快捷键即可随时呼出千里眼。", icon: "checkmark.circle")
                if let shortcut = recorder.shortcut {
                    secondary = stack(shortcut.keycaps.map { ShortcutRecorderRow.keycap($0, theme: theme) },
                                      vertical: false, spacing: 5, alignment: .centerY)
                }
            }
            body = indexDetails()
            primaryTitle = "开始搜索"
        }
        refreshLabels()
        let stepProgress = makeStepProgress()
        let next = button(primaryTitle, action: #selector(advance), primary: true)
        next.isEnabled = step != .folders || !selected.isEmpty
        next.alphaValue = next.isEnabled ? 1 : 0.55
        for view in [stepProgress, header, body, next] {
            content.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        var constraints = [
            stepProgress.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            stepProgress.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            stepProgress.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            header.leadingAnchor.constraint(equalTo: stepProgress.leadingAnchor),
            header.trailingAnchor.constraint(lessThanOrEqualTo: stepProgress.trailingAnchor),
            header.topAnchor.constraint(equalTo: stepProgress.bottomAnchor, constant: 14),
            body.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 20),
            body.leadingAnchor.constraint(equalTo: stepProgress.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: stepProgress.trailingAnchor),
            body.bottomAnchor.constraint(lessThanOrEqualTo: next.topAnchor, constant: -10),
            next.trailingAnchor.constraint(equalTo: stepProgress.trailingAnchor),
            next.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            next.heightAnchor.constraint(equalToConstant: 32)
        ]
        if let secondary {
            content.addSubview(secondary)
            secondary.translatesAutoresizingMaskIntoConstraints = false
            constraints += [
                secondary.leadingAnchor.constraint(equalTo: stepProgress.leadingAnchor),
                secondary.centerYAnchor.constraint(equalTo: next.centerYAnchor),
                secondary.trailingAnchor.constraint(lessThanOrEqualTo: next.leadingAnchor, constant: -10)
            ]
        }
        NSLayoutConstraint.activate(constraints)
        window?.defaultButtonCell = next.cell as? NSButtonCell
        if step == .index && state.building { progress.startAnimation(nil) }
    }

    private func shortcutOptions() -> NSView {
        let note: NSView
        if recorder.shortcut == nil {
            let help = label("也可从菜单栏打开千里眼。", size: 12, secondary: true)
            suggestion = alternatives.first {
                !$0.matches(LauncherShortcut.preferredLauncher) && LauncherHotKey.isAvailable($0)
            }
            if let suggestion {
                let use = button("", action: #selector(useAlternative))
                use.title = L10n.format("改用 %@", suggestion.label)
                use.contentTintColor = theme.brand
                note = stack([use, help], vertical: false, spacing: 10, alignment: .centerY)
            } else { note = help }
        } else if committed.isEmpty {
            note = label("暂时只搜索 App，可在设置中授权文件夹。", size: 12, secondary: true)
        } else {
            note = stack([symbol("internaldrive", size: 12), detailLabel], vertical: false, spacing: 6, alignment: .centerY)
        }
        let group = stack([recorder, note], vertical: true, spacing: 9, alignment: .leading)
        recorder.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        return group
    }

    @objc private func useAlternative() {
        guard let next = suggestion else { return }
        alternatives.removeAll { $0.matches(next) }
        recorder.cancelRecording()
        if onShortcut?(next) == true { recorder.shortcut = next }
        else { recorder.unavailable = next }
        render()
    }

    private func indexDetails() -> NSView {
        countLabel.font = .monospacedDigitSystemFont(ofSize: 34, weight: .semibold)
        let count = stack([countLabel, label("项可搜索", size: 13, secondary: true)], vertical: false, spacing: 8, alignment: .lastBaseline)
        var items: [NSView] = [count]
        if state.building {
            progress.style = .bar
            progress.isIndeterminate = true
            items += [progress, detailLabel]
        } else if state.issue != nil {
            detailLabel.textColor = .systemOrange
            let retry = button(state.issuePath == nil || skippedLocation ? "重试" : "重新授权…", action: #selector(retryIndex))
            retry.contentTintColor = theme.brand
            let row = stack([symbol("exclamationmark.triangle", size: 12), detailLabel, NSView(), retry],
                            vertical: false, spacing: 6, alignment: .centerY)
            items.append(row)
        } else {
            items.append(stack([symbol("checkmark.circle", size: 12), detailLabel], vertical: false, spacing: 6, alignment: .centerY))
        }
        let group = stack(items, vertical: true, spacing: 7, alignment: .leading)
        items[1].widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        if state.building { detailLabel.widthAnchor.constraint(lessThanOrEqualTo: group.widthAnchor).isActive = true }
        return group
    }

    private func makeStepProgress() -> NSStackView {
        let current = step.rawValue + 1
        let total = step == .shortcut && committed.isEmpty ? current : Step.allCases.count
        let remaining = total - current
        let message: String
        switch remaining {
        case 0: message = L10n.text("最后一步")
        case 1: message = L10n.text("还剩 1 步")
        default: message = L10n.format("还剩 %@ 步", L10n.number(remaining))
        }
        let caption = label(message, size: 12, weight: .semibold, localized: false)
        caption.textColor = theme.brand
        caption.setAccessibilityLabel(L10n.format("第 %@ 步，共 %@ 步", L10n.number(current), L10n.number(total)))
        caption.setContentCompressionResistancePriority(.required, for: .horizontal)
        let segments = (1...total).map { position in
            let segment = NSView()
            segment.setAccessibilityElement(false)
            segment.wantsLayer = true
            segment.layer?.cornerRadius = 2.5
            let color = position < current ? theme.brand.withAlphaComponent(0.62) :
                position == current ? theme.brand : theme.border
            segment.layer?.backgroundColor = color.cgColor
            segment.widthAnchor.constraint(equalToConstant: 48).isActive = true
            segment.heightAnchor.constraint(equalToConstant: 5).isActive = true
            return segment
        }
        let bars = stack(segments, vertical: false, spacing: 5, alignment: .centerY)
        return stack([bars, NSView(), caption], vertical: false, spacing: 0, alignment: .centerY)
    }

    private func folderOptions() -> NSView {
        let cards = presets.enumerated().map { index, path in
            let checked = selected.contains(path)
            let name = L10n.folderName(path)
            let card = button("", action: #selector(toggleFolder(_:)))
            card.tag = index
            card.wantsLayer = true
            card.layer?.cornerRadius = 10
            card.layer?.borderWidth = 1
            card.layer?.borderColor = (checked ? theme.brand : theme.border).cgColor
            let fill = theme == .dark ? NSColor.white.withAlphaComponent(0.045) : .white
            card.layer?.backgroundColor = (checked ? theme.brand.withAlphaComponent(0.12) : fill).cgColor
            card.setAccessibilityRole(.checkBox)
            card.setAccessibilityLabel(name)
            card.setAccessibilityValue(checked ? 1 : 0)
            let icon = symbol(["folder.badge.arrow.down", "desktopcomputer", "doc.text"][index], size: 17)
            if icon.image == nil { icon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil) }
            let check = symbol(checked ? "checkmark.square.fill" : "square", size: 15)
            if !checked { check.contentTintColor = .tertiaryLabelColor }
            let title = label(name, size: 13, weight: .medium, localized: false)
            let decoration = ClickThroughView()
            decoration.setAccessibilityElement(false)
            card.addSubview(decoration)
            decoration.translatesAutoresizingMaskIntoConstraints = false
            for view in [icon, check, title] {
                decoration.addSubview(view)
                view.translatesAutoresizingMaskIntoConstraints = false
            }
            NSLayoutConstraint.activate([
                card.heightAnchor.constraint(equalToConstant: 68),
                decoration.topAnchor.constraint(equalTo: card.topAnchor),
                decoration.bottomAnchor.constraint(equalTo: card.bottomAnchor),
                decoration.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                decoration.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                icon.leadingAnchor.constraint(equalTo: decoration.leadingAnchor, constant: 12),
                icon.centerYAnchor.constraint(equalTo: decoration.topAnchor, constant: 20),
                check.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
                check.trailingAnchor.constraint(equalTo: decoration.trailingAnchor, constant: -11),
                title.leadingAnchor.constraint(equalTo: icon.leadingAnchor),
                title.bottomAnchor.constraint(equalTo: decoration.bottomAnchor, constant: -9)
            ])
            return card
        }
        let tiles = stack(cards, vertical: false, spacing: 10, alignment: .centerY)
        tiles.distribution = .fillEqually
        let other = button("其他目录…", action: #selector(browse))
        let extra = selected.filter { !presets.contains($0) }
        if let first = extra.first {
            other.title = extra.count == 1 ? L10n.folderName(first) + "…" : L10n.format("其他目录（%@）…", L10n.number(extra.count))
            other.toolTip = extra.joined(separator: "\n")
            other.lineBreakMode = .byTruncatingMiddle
            other.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            other.widthAnchor.constraint(lessThanOrEqualToConstant: 290).isActive = true
        }
        other.contentTintColor = theme.brand
        other.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        other.imagePosition = .imageLeading
        let summary = button("", action: #selector(showSelection(_:)))
        summary.font = .systemFont(ofSize: 12)
        let count = L10n.number(selected.count)
        summary.title = selected.isEmpty ? L10n.text("请选择目录") :
            L10n.format(missing.isEmpty ? "已授权 %@ 个目录" : "已选 %@ 个目录", count)
        summary.isEnabled = !selected.isEmpty
        if !selected.isEmpty {
            summary.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .medium))
            summary.imagePosition = .imageTrailing
        }
        let row = stack([other, NSView(), summary], vertical: false, spacing: 8, alignment: .centerY)
        let group = stack([tiles, row], vertical: true, spacing: 6, alignment: .leading)
        for view in [tiles, row] { view.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true }
        return group
    }

    @objc private func showSelection(_ sender: NSButton) {
        let menu = NSMenu()
        for path in selected {
            let item = menu.addItem(withTitle: presets.contains(path) ? L10n.folderName(path) :
                                     (path as NSString).abbreviatingWithTildeInPath,
                                    action: #selector(removeSelection(_:)), keyEquivalent: "")
            item.target = self
            item.state = .on
            item.representedObject = path
        }
        menu.popUp(positioning: nil, at: NSPoint(x: sender.bounds.maxX - menu.size.width, y: sender.bounds.minY - 4), in: sender)
    }

    @objc private func removeSelection(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        selected.removeAll { $0 == path }
        render()
    }

    @objc private func toggleFolder(_ sender: NSButton) {
        let path = presets[sender.tag]
        if selected.contains(path) { selected.removeAll { $0 == path } }
        else { selected.append(path) }
        render()
    }

    @objc private func browse() {
        guard let window, window.attachedSheet == nil else { return }
        let picker = DirectoryAuthorizationStore.picker(at: home)
        picker.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK else { return }
            do {
                for root in try picker.urls.map(ScanRoot.authorized) {
                    if !self.selected.contains(root.path) { self.selected.append(root.path) }
                    self.grants[root.path] = root
                }
                self.render()
            } catch { self.showAccessError() }
        }
    }

    // macOS grants access to URLs actually confirmed in the system picker.
    // Keep the entire draft off disk until all outstanding selections succeed.
    private func authorize(_ paths: [String], draft: [String: ScanRoot], retry: Bool) {
        guard let window, window.attachedSheet == nil else { return }
        guard let path = paths.first else {
            var seen = Set<String>()
            let roots = selected.compactMap { draft[$0] }.filter { seen.insert($0.path).inserted }
            guard selected.allSatisfy({ draft[$0] != nil }), !roots.isEmpty, onApply?(roots, retry) == true else {
                showAccessError()
                return
            }
            if retry || committed != selected { state = .init() }
            committed = selected
            grants = draft.filter { selected.contains($0.key) }
            step = retry ? .index : .shortcut
            render()
            return
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let prompt = L10n.format("请授权只读访问「%@」", L10n.folderName(path))
        let picker = DirectoryAuthorizationStore.picker(at: url, message: prompt)
        picker.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let choice = picker.url else { return }
            do {
                let root = try ScanRoot.authorized(choice)
                guard root.path == FileIndex.canonicalRoot(url).path else {
                    self.showAccessError(prompt)
                    return
                }
                var next = draft
                next[path] = root
                DispatchQueue.main.async { self.authorize(Array(paths.dropFirst()), draft: next, retry: retry) }
            } catch { self.showAccessError() }
        }
    }

    private func showAccessError(_ message: String? = nil) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = L10n.text("无法授权目录")
        alert.informativeText = message ?? L10n.text("请选择可读取的本地文件夹；未更改原有搜索范围。")
        alert.addButton(withTitle: L10n.text("完成"))
        DispatchQueue.main.async { alert.beginSheetModal(for: window) }
    }

    @objc private func retryIndex() {
        let path = (skippedLocation ? nil : state.issuePath).flatMap { issue in
            committed.first { key in
                guard let path = grants[key]?.path else { return false }
                return issue == path || issue.hasPrefix(path + "/")
            }
        }
        authorize([path].compactMap { $0 }, draft: grants, retry: true)
    }

    @objc private func advance() {
        guard window?.attachedSheet == nil else { return }
        switch step {
        case .folders:
            guard !selected.isEmpty else { return }
            authorize(missing, draft: grants, retry: false)
        case .shortcut:
            recorder.cancelRecording()
            guard !committed.isEmpty else { onFinish?(); return }
            step = .index
            render()
        case .index:
            onFinish?()
        }
    }

    @objc private func goBackOrSkip() {
        recorder.cancelRecording()
        step = step == .folders ? .shortcut : .folders
        render()
    }

    private func heading(_ title: String, detail: String, icon: String) -> NSStackView {
        let badge = NSView()
        badge.wantsLayer = true
        badge.layer?.backgroundColor = theme.brand.withAlphaComponent(0.12).cgColor
        badge.layer?.cornerRadius = 11
        let image = symbol(icon, size: 18)
        badge.addSubview(image)
        image.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 42),
            badge.heightAnchor.constraint(equalToConstant: 42),
            image.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            image.centerYAnchor.constraint(equalTo: badge.centerYAnchor)
        ])
        let text = stack([label(title, size: 23, weight: .bold), label(detail, size: 13, secondary: true)],
                         vertical: true, spacing: 4, alignment: .leading)
        return stack([badge, text], vertical: false, spacing: 14, alignment: .centerY)
    }

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                       secondary: Bool = false, localized: Bool = true) -> NSTextField {
        let label = NSTextField(labelWithString: localized ? L10n.text(text) : text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = secondary ? .secondaryLabelColor : .labelColor
        return label
    }

    private func symbol(_ name: String, size: CGFloat) -> NSImageView {
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
        image.contentTintColor = theme.brand
        image.setContentCompressionResistancePriority(.required, for: .horizontal)
        return image
    }

    private func stack(_ views: [NSView], vertical: Bool, spacing: CGFloat, alignment: NSLayoutConstraint.Attribute) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = vertical ? .vertical : .horizontal
        stack.alignment = alignment
        stack.spacing = spacing
        return stack
    }

    private func button(_ title: String, action: Selector, primary: Bool = false) -> NSButton {
        let button = NSButton(title: L10n.text(title), target: self, action: action)
        button.isBordered = false
        button.font = .systemFont(ofSize: 13, weight: primary ? .semibold : .medium)
        button.contentTintColor = primary ? (theme == .dark ? theme.background : .white) : .secondaryLabelColor
        if primary {
            button.image = NSImage(systemSymbolName: "arrow.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
            button.imagePosition = .imageTrailing
            button.imageHugsTitle = true
            button.wantsLayer = true
            button.layer?.cornerRadius = 7
            button.layer?.backgroundColor = theme.brand.cgColor
            let width = max(124, ceil(button.intrinsicContentSize.width) + 24)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: width).isActive = true
        }
        return button
    }

}
private final class ClickThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
