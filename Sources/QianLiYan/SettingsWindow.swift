import AppKit
import Carbon
import ServiceManagement

enum LoginLaunch {
    static var isLoginEvent: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }
}

private final class SettingsContentView: NSView {
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
        super.mouseDown(with: event)
    }
}

private final class FolderListDocument: NSView {
    override var isFlipped: Bool { true }
}

final class SettingsWindow: NSWindowController, NSWindowDelegate {
    private let appearancePicker = NSPopUpButton()
    private let languagePicker = NSPopUpButton()
    private let languageHint = NSTextField(labelWithString: L10n.text("重新打开千里眼后生效"))
    private let shortcutValue = ShortcutRecorder()
    private let loginSwitch = NSSwitch()
    private let loginHint = NSTextField(labelWithString: L10n.text("登录后显示在菜单栏"))
    private let loginSettings = NSButton()
    private let clearDirectoryAuthorization = NSButton()
    private let folderScroll = NSScrollView()
    private let folderRows = NSStackView()
    private let folderDocument = FolderListDocument()
    private var folderHeight: NSLayoutConstraint?
    private var authorizedPaths: [String] = []
    private let loginService = SMAppService.mainApp
    var onTheme: ((LauncherTheme) -> Void)?
    var onShortcut: ((LauncherShortcut) -> Bool)?
    var onRecording: ((Bool) -> Void)?
    var onAddFolders: (() -> Void)?
    var onRemoveFolder: ((String) -> Void)?
    var onDiagnostics: (() -> Void)?
    var onClearDirectoryAuthorization: (() -> Void)?
    var onEditExcludedFolders: (() -> Void)?

    init(productTitle: String) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 466, height: 276),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = L10n.text("千里眼设置")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = SettingsContentView(frame: window.contentView!.frame)

        appearancePicker.addItems(withTitles: LauncherTheme.allCases.map(\.title))
        appearancePicker.setAccessibilityLabel(L10n.text("外观"))
        appearancePicker.target = self; appearancePicker.action = #selector(selectTheme)
        languagePicker.addItems(withTitles: AppLanguage.allCases.map(\.title))
        languagePicker.setAccessibilityLabel(L10n.text("语言"))
        languagePicker.target = self; languagePicker.action = #selector(selectLanguage)
        languageHint.font = .systemFont(ofSize: 11)
        languageHint.textColor = .secondaryLabelColor
        let languageLabel = NSStackView(views: [NSTextField(labelWithString: L10n.text("语言")), languageHint])
        languageLabel.orientation = .vertical; languageLabel.alignment = .leading; languageLabel.spacing = 3
        languageLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        refreshLanguage()
        shortcutValue.onCommit = { [weak self] in self?.onShortcut?($0) ?? false }
        shortcutValue.onRecording = { [weak self] in self?.onRecording?($0) }

        loginSwitch.setAccessibilityLabel(L10n.text("登录时启动"))
        loginSwitch.target = self; loginSwitch.action = #selector(changeLoginItem)
        loginHint.font = .systemFont(ofSize: 11)
        loginHint.textColor = .secondaryLabelColor
        loginSettings.title = L10n.text("打开登录项…")
        loginSettings.target = self; loginSettings.action = #selector(openLoginSettings)
        loginSettings.bezelStyle = .inline
        loginSettings.isHidden = true
        let loginLabel = NSStackView(views: [NSTextField(labelWithString: L10n.text("登录时启动")), loginHint])
        loginLabel.orientation = .vertical; loginLabel.alignment = .leading; loginLabel.spacing = 3

        let diagnosticButton = NSButton(title: L10n.text("搜索诊断…"), target: self, action: #selector(showDiagnostics))
        let exclusionsButton = NSButton(title: L10n.text("排除目录…"), target: self, action: #selector(editExcludedFolders))
        let addFolders = NSButton(title: L10n.text("添加授权…"), target: self, action: #selector(addFolderAuthorization))
        clearDirectoryAuthorization.title = L10n.text("取消全部授权…")
        clearDirectoryAuthorization.target = self
        clearDirectoryAuthorization.action = #selector(clearAuthorization)
        let gitHub = NSButton(title: L10n.text("查看 GitHub ↗"), target: self, action: #selector(openGitHub))
        let version = NSTextField(labelWithString: productTitle)
        version.textColor = .secondaryLabelColor
        let divider = NSBox(); divider.boxType = .separator

        configureFolderList()
        let folderHeader = Self.row([NSTextField(labelWithString: L10n.text("已授权目录")), NSView(), addFolders])
        let folderFooter = Self.row([NSView(), clearDirectoryAuthorization])
        let authorization = NSStackView(views: [folderHeader, folderScroll, folderFooter])
        authorization.orientation = .vertical
        authorization.alignment = .leading
        authorization.spacing = 4
        for view in [folderHeader, folderScroll, folderFooter] {
            view.widthAnchor.constraint(equalTo: authorization.widthAnchor).isActive = true
        }

        let rows = [
            Self.row([languageLabel, NSView(), languagePicker]),
            Self.row([NSTextField(labelWithString: L10n.text("外观")), NSView(), appearancePicker]),
            Self.row([NSTextField(labelWithString: L10n.text("呼出快捷键")), NSView(), shortcutValue]),
            Self.row([loginLabel, NSView(), loginSettings, loginSwitch]),
            divider,
            authorization,
            Self.row([NSTextField(labelWithString: L10n.text("搜索工具")), NSView(), exclusionsButton, diagnosticButton]),
            Self.row([version, NSView(), gitHub])
        ]
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        guard let content = window.contentView else { return }
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -18)
        ])
        for row in rows { row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        // Size the window to its rows so the footer never leaves a fixed empty area.
        content.layoutSubtreeIfNeeded()
        window.setContentSize(NSSize(width: 466, height: stack.fittingSize.height + 40))
        window.contentMinSize = window.contentView!.frame.size
        window.center()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func configureFolderList() {
        folderScroll.drawsBackground = false
        folderScroll.hasVerticalScroller = true
        folderScroll.autohidesScrollers = true
        folderScroll.documentView = folderDocument
        folderDocument.autoresizingMask = [.width]
        folderRows.orientation = .vertical
        folderRows.alignment = .leading
        folderRows.spacing = 0
        folderRows.translatesAutoresizingMaskIntoConstraints = false
        folderDocument.addSubview(folderRows)
        NSLayoutConstraint.activate([
            folderRows.leadingAnchor.constraint(equalTo: folderDocument.leadingAnchor, constant: 6),
            folderRows.trailingAnchor.constraint(equalTo: folderDocument.trailingAnchor, constant: -10),
            folderRows.topAnchor.constraint(equalTo: folderDocument.topAnchor)
        ])
        folderHeight = folderScroll.heightAnchor.constraint(equalToConstant: 30)
        folderHeight?.isActive = true
        renderAuthorizedFolders()
    }

    func updateAuthorizedFolders(_ paths: [String]) {
        guard paths != authorizedPaths else { return }
        authorizedPaths = paths
        let oldHeight = folderHeight?.constant ?? 30
        renderAuthorizedFolders()
        guard let window, let folderHeight else { return }
        let oldFrame = window.frame
        let change = folderHeight.constant - oldHeight
        let nextHeight = oldFrame.height + change
        window.contentMinSize.height += change
        window.setFrame(NSRect(x: oldFrame.minX, y: oldFrame.maxY - nextHeight,
                              width: oldFrame.width, height: nextHeight), display: true)
    }

    private func renderAuthorizedFolders() {
        for row in folderRows.arrangedSubviews {
            folderRows.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        let rows = authorizedPaths.enumerated().map { index, path -> NSStackView in
            let name = L10n.folderName(path)
            let label = NSTextField(labelWithString: name)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            let location = NSTextField(labelWithString: (path as NSString).abbreviatingWithTildeInPath)
            location.font = .systemFont(ofSize: 11)
            location.textColor = .secondaryLabelColor
            location.lineBreakMode = .byTruncatingMiddle
            location.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let button = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil) ?? NSImage(),
                                  target: self, action: #selector(removeFolder(_:)))
            button.isBordered = false
            button.contentTintColor = .secondaryLabelColor
            button.tag = index
            button.toolTip = L10n.format("取消「%@」的授权", name)
            button.setAccessibilityLabel(button.toolTip)
            let row = Self.row([label, location, NSView(), button])
            row.toolTip = path
            return row
        }
        let empty = NSTextField(labelWithString: L10n.text("尚未授权目录"))
        empty.textColor = .secondaryLabelColor
        for row in rows.isEmpty ? [Self.row([empty, NSView()])] : rows {
            folderRows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: folderRows.widthAnchor).isActive = true
            row.heightAnchor.constraint(equalToConstant: 30).isActive = true
        }
        let count = max(1, rows.count)
        folderHeight?.constant = CGFloat(min(count, 3) * 30)
        folderDocument.frame.size = NSSize(width: folderScroll.contentSize.width, height: CGFloat(count * 30))
        folderScroll.contentView.scroll(to: .zero)
        clearDirectoryAuthorization.isEnabled = !authorizedPaths.isEmpty
    }

    @objc private func addFolderAuthorization() { onAddFolders?() }

    @objc private func removeFolder(_ sender: NSButton) {
        guard authorizedPaths.indices.contains(sender.tag) else { return }
        onRemoveFolder?(authorizedPaths[sender.tag])
    }

    @objc private func editExcludedFolders() { onEditExcludedFolders?() }

    private static func row(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.alignment = .centerY; row.spacing = 8
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        return row
    }

    func update(theme: LauncherTheme, shortcut: LauncherShortcut?, authorizedFolders: [String]) {
        refreshLanguage()
        appearancePicker.selectItem(at: theme.rawValue)
        shortcutValue.shortcut = shortcut
        updateAuthorizedFolders(authorizedFolders)
        refreshLoginItem()
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshLoginItem() }

    private func refreshLoginItem() {
        let state = loginService.status
        loginSwitch.state = state == .enabled || state == .requiresApproval ? .on : .off
        loginSettings.isHidden = state != .requiresApproval
        loginHint.stringValue = state == .requiresApproval ? L10n.text("需在系统设置中允许") : L10n.text("登录后显示在菜单栏")
    }

    @objc private func changeLoginItem() {
        let enable = loginSwitch.state == .on
        let state = loginService.status
        defer { refreshLoginItem() }
        if enable ? (state == .enabled || state == .requiresApproval) : (state == .notRegistered || state == .notFound) { return }
        do {
            if enable { try loginService.register() } else { try loginService.unregister() }
        } catch {
            let actual = loginService.status
            if enable && actual == .requiresApproval { return }
            guard let window else { return }
            let dialog = NSAlert()
            dialog.messageText = enable ? L10n.text("无法开启登录启动") : L10n.text("无法关闭登录启动")
            dialog.informativeText = error.localizedDescription
            dialog.beginSheetModal(for: window)
        }
    }

    @objc private func openLoginSettings() { SMAppService.openSystemSettingsLoginItems() }
    @objc private func selectLanguage() {
        guard AppLanguage.allCases.indices.contains(languagePicker.indexOfSelectedItem) else { return }
        let selected = AppLanguage.allCases[languagePicker.indexOfSelectedItem]
        UserDefaults.standard.set(selected.rawValue, forKey: AppLanguage.preferenceKey)
        selected.applyToNativeControls()
        refreshLanguage()
    }

    private func refreshLanguage() {
        let selected = AppLanguage.saved
        languagePicker.selectItem(withTitle: selected.title)
        languageHint.isHidden = selected == L10n.language
    }
    @objc private func selectTheme() {
        if let theme = LauncherTheme(rawValue: appearancePicker.indexOfSelectedItem) { onTheme?(theme) }
    }
    func windowDidResignKey(_ notification: Notification) { shortcutValue.cancelRecording() }
    func windowWillClose(_ notification: Notification) { shortcutValue.cancelRecording() }
    @objc private func showDiagnostics() { onDiagnostics?() }
    @objc private func clearAuthorization() { onClearDirectoryAuthorization?() }
    @objc private func openGitHub() {
        // Hand only the fixed project URL to the user's browser.
        guard let url = URL(string: "https://github.com/jockerxb/FileSight") else { return }
        NSWorkspace.shared.open(url)
    }
}
