import AppKit

final class OnboardingWindow: NSWindowController, NSWindowDelegate {
    private enum Step: Int, CaseIterable { case folders, shortcut, index }

    private let theme: LauncherTheme
    private let downloadsPath: String
    private let recorder: ShortcutRecorder
    private let content = NSView()
    private let progress = NSProgressIndicator()
    private let progressTitle = NSTextField(labelWithString: "")
    private let progressDetail = NSTextField(labelWithString: "")
    private var folders: [String] = []
    private var step = Step.folders
    private var primary: NSButton?
    var onPickFolders: ((String, @escaping ([String]) -> Void) -> Void)?
    var onShortcut: ((LauncherShortcut) -> Bool)?
    var onRecording: ((Bool) -> Void)?
    var onStartIndex: (() -> Void)?
    var onFinish: (() -> Void)?

    init(theme: LauncherTheme, downloadsPath: String) {
        self.theme = theme
        self.downloadsPath = downloadsPath
        recorder = ShortcutRecorder(onboardingTheme: theme)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 548, height: 282),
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
        recorder.onRecording = { [weak self] recording in self?.onRecording?(recording) }
        render()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        if let sheet = window?.attachedSheet { sheet.makeKeyAndOrderFront(nil) }
        else { window?.makeKeyAndOrderFront(nil) }
    }

    func updateFolders(_ paths: [String]) {
        folders = paths
        if step == .folders { render() }
    }

    func updateShortcut(_ shortcut: LauncherShortcut?) {
        recorder.shortcut = shortcut
    }

    func updateIndex(completed: Int, building: Bool, hasIssues: Bool) {
        guard step == .index else { return }
        let title = building ? "正在建立索引…" : hasIssues ? "索引有访问提示" : "索引已就绪"
        progressTitle.stringValue = L10n.text(title)
        progressDetail.stringValue = hasIssues && !building
            ? L10n.text("可以进入搜索，查看当前可用的结果。")
            : L10n.format("已扫描 %@ 个目录", L10n.number(completed))
        if progress.isHidden == building {
            progress.isHidden = !building
            if building { progress.startAnimation(nil) }
            else { progress.stopAnimation(nil) }
        }
        primary?.title = L10n.text(building ? "先开始搜索" : "开始搜索")
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if step == .index && !progress.isHidden { progress.startAnimation(nil) }
    }

    func windowWillClose(_ notification: Notification) {
        recorder.cancelRecording()
        progress.stopAnimation(nil)
    }

    private func render() {
        content.subviews.forEach { $0.removeFromSuperview() }
        let header: NSStackView
        let body: NSView
        switch step {
        case .folders:
            header = heading("选择搜索目录", detail: "文件名和基本信息只在本机索引。", icon: "folder")
            body = folderOptions()
        case .shortcut:
            header = heading("设置快捷键", detail: "用快捷键从任何 App 呼出千里眼。", icon: "keyboard")
            body = recorder
        case .index:
            header = heading("本地索引", detail: "索引可以在后台继续。", icon: "internaldrive")
            progress.style = .bar
            progress.isIndeterminate = true
            progress.isHidden = true
            progressTitle.font = .systemFont(ofSize: 15, weight: .semibold)
            progressDetail.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            progressDetail.textColor = .secondaryLabelColor
            body = stack([progressTitle, progress, progressDetail], vertical: true, spacing: 7, alignment: .leading)
        }
        let stepProgress = makeStepProgress()
        content.addSubview(stepProgress)
        stepProgress.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(header)
        header.translatesAutoresizingMaskIntoConstraints = false
        let primaryTitle = step == .index ? "先开始搜索" : step == .shortcut && !folders.isEmpty ? "建立索引" :
            step == .shortcut ? "开始搜索" : "继续"
        let next = button(primaryTitle, action: #selector(advance), primary: true)
        primary = next
        content.addSubview(next)
        next.translatesAutoresizingMaskIntoConstraints = false
        var constraints = [
            stepProgress.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            stepProgress.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            stepProgress.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            header.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -28),
            header.topAnchor.constraint(equalTo: stepProgress.bottomAnchor, constant: 13),
            next.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            next.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -26),
            next.heightAnchor.constraint(equalToConstant: 32)
        ]
        if step == .shortcut || (step == .folders && folders.isEmpty) {
            let back = button(step == .folders ? "稍后授权" : "返回", action: #selector(goBackOrSkip))
            content.addSubview(back)
            back.translatesAutoresizingMaskIntoConstraints = false
            constraints += [
                back.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
                back.centerYAnchor.constraint(equalTo: next.centerYAnchor),
                back.heightAnchor.constraint(equalTo: next.heightAnchor)
            ]
        }
        content.addSubview(body)
        body.translatesAutoresizingMaskIntoConstraints = false
        constraints += [
            body.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 22),
            body.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            body.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            body.bottomAnchor.constraint(lessThanOrEqualTo: next.topAnchor, constant: -10)
        ]
        if step == .index { constraints.append(progress.widthAnchor.constraint(equalTo: body.widthAnchor)) }
        NSLayoutConstraint.activate(constraints)
        window?.defaultButtonCell = next.cell as? NSButtonCell
    }

    private func makeStepProgress() -> NSStackView {
        let current = step.rawValue + 1
        let total = step == .shortcut && folders.isEmpty ? current : Step.allCases.count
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
        let path = folders.first ?? downloadsPath
        let name = L10n.folderName(path)
        let detail = folders.count > 1 ? L10n.format("已授权 %@ 个目录", L10n.number(folders.count))
            : (path as NSString).abbreviatingWithTildeInPath
        let card = NSButton(title: "", target: self, action: #selector(pickFolders))
        card.isBordered = false
        card.wantsLayer = true
        card.layer?.backgroundColor = (theme == .dark ? NSColor.white.withAlphaComponent(0.045) : .white).cgColor
        card.layer?.cornerRadius = 9
        card.layer?.borderWidth = 1
        card.layer?.borderColor = theme.border.cgColor
        card.setAccessibilityLabel(L10n.format("选择搜索目录，当前显示 %@", name))
        card.setAccessibilityValue(folders.isEmpty ? detail : L10n.text("已授权") + " " + detail)
        let image = symbol(folders.isEmpty ? "folder.badge.plus" : "folder", size: 16)
        let title = label(name, size: 14, weight: .semibold, localized: false)
        let subtitle = label(detail, size: 12, secondary: true, localized: false)
        title.lineBreakMode = .byTruncatingMiddle
        subtitle.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let labels = stack([title, subtitle], vertical: true, spacing: 2, alignment: .leading)
        let status = label(folders.isEmpty ? "授权…" : "已授权", size: 12, weight: .medium, secondary: !folders.isEmpty)
        status.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = stack([image, labels, NSView(), status, symbol("chevron.right", size: 9)],
                        vertical: false, spacing: 9, alignment: .centerY)
        let decoration = ClickThroughView()
        decoration.setAccessibilityElement(false)
        decoration.addSubview(row)
        card.addSubview(decoration)
        for view in [row, decoration] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            card.heightAnchor.constraint(equalToConstant: 56),
            decoration.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            decoration.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            decoration.topAnchor.constraint(equalTo: card.topAnchor),
            decoration.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: decoration.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: decoration.trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: decoration.centerYAnchor)
        ])
        let browse = button("选择其他目录…", action: #selector(pickFolders))
        let options = stack([card, browse], vertical: true, spacing: 6, alignment: .leading)
        card.widthAnchor.constraint(equalTo: options.widthAnchor).isActive = true
        return options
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
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 124).isActive = true
        }
        return button
    }

    @objc private func pickFolders() { requestFolders(advanceOnSuccess: false) }

    private func requestFolders(advanceOnSuccess: Bool) {
        guard window?.attachedSheet == nil else { return }
        onPickFolders?(folders.first ?? downloadsPath) { [weak self] paths in
            guard let self, self.step == .folders, !paths.isEmpty else { return }
            self.folders = paths
            if advanceOnSuccess { self.step = .shortcut }
            self.render()
        }
    }

    @objc private func advance() {
        switch step {
        case .folders:
            guard !folders.isEmpty else { requestFolders(advanceOnSuccess: true); return }
            step = .shortcut
            render()
        case .shortcut:
            recorder.cancelRecording()
            guard !folders.isEmpty else { onFinish?(); return }
            step = .index
            render()
            onStartIndex?()
        case .index:
            onFinish?()
        }
    }

    @objc private func goBackOrSkip() {
        recorder.cancelRecording()
        step = step == .folders ? .shortcut : .folders
        render()
    }
}

private final class ClickThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
