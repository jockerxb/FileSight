import AppKit

/// Records only while this control has focus; never monitors system-wide input.
final class ShortcutRecorder: NSButton {
    var shortcut: LauncherShortcut? { didSet { if !recording { showCurrent() } } }
    var unavailable: LauncherShortcut? { didSet { if !recording { showCurrent() } } }
    var onCommit: ((LauncherShortcut) -> Bool)?
    var onRecording: ((Bool) -> Void)?
    private let row: ShortcutRecorderRow?
    private let forPreview: Bool
    private var recording = false
    private var monitor: Any?

    init(onboardingTheme: LauncherTheme? = nil, forPreview: Bool = false) {
        row = onboardingTheme.map(ShortcutRecorderRow.init(theme:))
        self.forPreview = forPreview
        super.init(frame: .zero)
        target = self
        action = #selector(beginRecording)
        setAccessibilityLabel(L10n.text(forPreview ? "快速预览快捷键" : "呼出快捷键"))
        if let row {
            title = ""
            isBordered = false
            addSubview(row)
            row.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: 60),
                row.leadingAnchor.constraint(equalTo: leadingAnchor),
                row.trailingAnchor.constraint(equalTo: trailingAnchor),
                row.topAnchor.constraint(equalTo: topAnchor),
                row.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        } else {
            bezelStyle = .rounded
            font = .systemFont(ofSize: 13, weight: .medium)
        }
        showCurrent()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return row != nil && hit != nil ? self : hit
    }

    private func showCurrent() {
        if let row {
            let warning = shortcut == nil ? unavailable.map { L10n.format("%@ 已被占用", $0.label) } : nil
            row.show(shortcut: shortcut, warning: warning)
            setAccessibilityValue(shortcut?.label ?? warning ?? L10n.text("未设置快捷键"))
            setAccessibilityHelp(L10n.text(shortcut == nil ? "设置快捷键" : "修改快捷键"))
        } else {
            title = shortcut?.label ?? L10n.text("设置快捷键")
        }
    }

    private func showRecording(_ message: String) {
        if let row {
            row.showRecording(message)
            setAccessibilityValue(L10n.text(message))
            setAccessibilityHelp(L10n.text("按 Esc 取消"))
        } else {
            title = L10n.text(message)
        }
    }

    @objc private func beginRecording() {
        if recording {
            if row != nil { cancelRecording() }
            return
        }
        guard let window, window.makeFirstResponder(self) else { return }
        recording = true
        showRecording(row == nil ? "按下快捷键" : "按下新的快捷键")
        onRecording?(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.recording else { return event }
            if event.type != .keyDown {
                if event.window !== self.window || !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    self.cancelRecording()
                }
                return event
            }
            guard event.window === self.window else { self.cancelRecording(); return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 53 && flags.intersection([.command, .option, .control, .shift]).isEmpty {
                self.cancelRecording()
                return nil
            }
            guard let next = LauncherShortcut.recorded(from: event, forPreview: self.forPreview) else {
                self.showRecording(self.forPreview ? "请试其他组合键" : "需 ⌘ / ⌥ / ⌃")
                return nil
            }
            if self.onCommit?(next) == true {
                self.shortcut = next
                self.cancelRecording()
            } else {
                self.showRecording("已占用，请重试")
            }
            return nil
        }
    }

    func cancelRecording(clearFocus: Bool = true) {
        guard recording else { return }
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        showCurrent()
        onRecording?(false)
        if clearFocus, window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    override func resignFirstResponder() -> Bool {
        cancelRecording(clearFocus: false)
        return super.resignFirstResponder()
    }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}

final class ShortcutRecorderRow: NSView {
    private let theme: LauncherTheme
    private let keys = NSStackView()
    private let action = NSTextField(labelWithString: "")

    init(theme: LauncherTheme) {
        self.theme = theme
        super.init(frame: .zero)
        setAccessibilityElement(false)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        keys.orientation = .horizontal
        keys.alignment = .centerY
        keys.spacing = 5
        action.font = .systemFont(ofSize: 13, weight: .medium)
        action.textColor = theme.brand
        action.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [keys, action] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            keys.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            keys.centerYAnchor.constraint(equalTo: centerYAnchor),
            keys.trailingAnchor.constraint(lessThanOrEqualTo: action.leadingAnchor, constant: -10),
            action.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            action.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(shortcut: LauncherShortcut?, warning: String?) {
        let fallback = NSTextField(labelWithString: warning ?? L10n.text("未设置快捷键"))
        if warning != nil { fallback.textColor = .systemOrange }
        let labels = shortcut?.keycaps.map(keycap) ?? [fallback]
        update(labels, actionTitle: shortcut == nil ? "设置" : "修改", recording: false)
    }

    func showRecording(_ message: String) {
        update([NSTextField(labelWithString: L10n.text(message))], actionTitle: "取消", recording: true)
    }

    private func update(_ labels: [NSView], actionTitle: String, recording: Bool) {
        keys.arrangedSubviews.forEach { $0.removeFromSuperview() }
        labels.forEach(keys.addArrangedSubview)
        action.stringValue = L10n.text(actionTitle)
        layer?.borderColor = (recording ? theme.brand : theme.border).cgColor
        let background = theme == .dark ? NSColor.white.withAlphaComponent(0.045) : .white
        layer?.backgroundColor = (recording ? theme.brand.withAlphaComponent(0.12) : background).cgColor
    }

    private func keycap(_ text: String) -> NSView {
        Self.keycap(text, theme: theme)
    }

    static func keycap(_ text: String, theme: LauncherTheme) -> NSView {
        let cap = NSView()
        cap.wantsLayer = true
        cap.layer?.cornerRadius = 6
        cap.layer?.borderWidth = 1
        cap.layer?.borderColor = theme.border.cgColor
        cap.layer?.backgroundColor = (theme == .dark ? NSColor.white.withAlphaComponent(0.09) : theme.background).cgColor
        let key = NSTextField(labelWithString: text)
        key.font = .systemFont(ofSize: 18, weight: .medium)
        key.alignment = .center
        key.translatesAutoresizingMaskIntoConstraints = false
        cap.addSubview(key)
        NSLayoutConstraint.activate([
            cap.heightAnchor.constraint(equalToConstant: 34),
            cap.widthAnchor.constraint(greaterThanOrEqualToConstant: 34),
            key.leadingAnchor.constraint(equalTo: cap.leadingAnchor, constant: 6),
            key.trailingAnchor.constraint(equalTo: cap.trailingAnchor, constant: -6),
            key.centerYAnchor.constraint(equalTo: cap.centerYAnchor)
        ])
        return cap
    }
}
