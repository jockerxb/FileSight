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

private final class SettingsSidebarCell: NSButtonCell {
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: cellFrame.insetBy(dx: 10, dy: 0), in: controlView)
    }
}

private final class AppearanceOption: NSButton {
    init(theme: LauncherTheme) {
        super.init(frame: .zero)
        tag = theme.rawValue
        title = theme.title
        image = NSImage(size: NSSize(width: 122, height: 52), flipped: false) { bounds in
            let preview = bounds.insetBy(dx: 0, dy: 5)
            theme.background.setFill()
            NSBezierPath(roundedRect: preview, xRadius: 7, yRadius: 7).fill()
            theme.border.setStroke()
            NSBezierPath(roundedRect: preview.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7).stroke()
            theme.brand.setFill()
            NSBezierPath(ovalIn: NSRect(x: 10, y: preview.minY + 26, width: 5, height: 5)).fill()
            NSBezierPath(roundedRect: NSRect(x: 20, y: preview.minY + 27, width: 43, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
            theme.brand.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: NSRect(x: 10, y: preview.minY + 13, width: 102, height: 8), xRadius: 3, yRadius: 3).fill()
            theme.border.setFill()
            NSBezierPath(roundedRect: NSRect(x: 11, y: preview.minY + 7, width: 68, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
            return true
        }
        imagePosition = .imageAbove
        isBordered = false
        font = .systemFont(ofSize: 12, weight: .medium)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        setAccessibilityRole(.radioButton)
        widthAnchor.constraint(equalToConstant: 144).isActive = true
        heightAnchor.constraint(equalToConstant: 74).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(selected: Bool, palette: LauncherTheme) {
        layer?.borderColor = (selected ? palette.brand : palette.border).cgColor
        layer?.backgroundColor = selected ? palette.brand.withAlphaComponent(0.10).cgColor : nil
        setAccessibilityValue(NSNumber(value: selected))
    }
}

final class SettingsWindow: NSWindowController, NSWindowDelegate {
    private enum Page: Int, CaseIterable {
        case general, folders, advanced

        var title: String {
            switch self {
            case .general: L10n.text("通用")
            case .folders: L10n.text("文件夹")
            case .advanced: L10n.text("高级")
            }
        }

        var symbol: String {
            switch self {
            case .general: "slider.horizontal.3"
            case .folders: "folder"
            case .advanced: "wrench.and.screwdriver"
            }
        }
    }

    private var appearanceOptions: [AppearanceOption] = []
    private var selectedTheme = LauncherTheme.dark
    private var pageButtons: [NSButton] = []
    private var pages: [NSView] = []
    private var currentPage = Page.general
    private let folderRowHeight: CGFloat = 40
    private let languagePicker = NSPopUpButton()
    private let languageHint = NSTextField(labelWithString: L10n.text("重新打开千里眼后生效"))
    private let shortcutValue = ShortcutRecorder()
    private let previewShortcutValue = ShortcutRecorder(forPreview: true)
    private let fileActionPicker = NSPopUpButton()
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
    var onPreviewShortcut: ((LauncherShortcut) -> Bool)?
    var onFileResultAction: ((FileResultAction) -> Void)?
    var onRecording: ((Bool) -> Void)?
    var onAddFolders: (() -> Void)?
    var onRemoveFolder: ((String) -> Void)?
    var onDiagnostics: (() -> Void)?
    var onClearDirectoryAuthorization: (() -> Void)?
    var onEditExcludedFolders: (() -> Void)?

    init(productTitle: String) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 612, height: 390),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = L10n.text("千里眼设置")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = SettingsContentView(frame: window.contentView!.frame)

        appearanceOptions = [LauncherTheme.light, .dark].map { theme in
            let option = AppearanceOption(theme: theme)
            option.target = self
            option.action = #selector(selectTheme(_:))
            return option
        }
        let themes = NSStackView(views: appearanceOptions)
        themes.alignment = .centerY
        themes.spacing = 9
        themes.setAccessibilityRole(.radioGroup)
        themes.setAccessibilityLabel(L10n.text("外观"))
        let appearance = NSStackView(views: [NSTextField(labelWithString: L10n.text("外观")), themes])
        appearance.orientation = .vertical
        appearance.alignment = .leading
        appearance.spacing = 6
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
        previewShortcutValue.onCommit = { [weak self] in self?.onPreviewShortcut?($0) ?? false }
        previewShortcutValue.onRecording = { [weak self] in self?.onRecording?($0) }
        fileActionPicker.addItems(withTitles: FileResultAction.allCases.map(\.title))
        fileActionPicker.setAccessibilityLabel(L10n.text("回车或双击文件时"))
        fileActionPicker.target = self; fileActionPicker.action = #selector(changeFileAction)

        loginSwitch.controlSize = .small
        loginSwitch.setAccessibilityLabel(L10n.text("登录时启动"))
        loginSwitch.target = self; loginSwitch.action = #selector(changeLoginItem)
        loginHint.font = .systemFont(ofSize: 11)
        loginHint.textColor = .secondaryLabelColor
        loginSettings.title = L10n.text("打开登录项")
        loginSettings.target = self; loginSettings.action = #selector(openLoginSettings)
        loginSettings.bezelStyle = .inline
        loginSettings.isHidden = true
        let loginLabel = NSStackView(views: [NSTextField(labelWithString: L10n.text("登录时启动")), loginHint])
        loginLabel.orientation = .vertical; loginLabel.alignment = .leading; loginLabel.spacing = 3

        let diagnosticButton = NSButton(title: L10n.text("查看诊断"), target: self, action: #selector(showDiagnostics))
        let exclusionsButton = NSButton(title: L10n.text("编辑排除目录…"), target: self, action: #selector(editExcludedFolders))
        let addFolders = NSButton(title: L10n.text("添加目录…"), target: self, action: #selector(addFolderAuthorization))
        clearDirectoryAuthorization.title = L10n.text("撤销全部授权")
        clearDirectoryAuthorization.target = self
        clearDirectoryAuthorization.action = #selector(clearAuthorization)
        let gitHub = NSButton(title: L10n.text("查看 GitHub ↗"), target: self, action: #selector(openGitHub))
        let version = NSTextField(labelWithString: productTitle)
        version.textColor = .secondaryLabelColor
        configureFolderList()
        let folderHeader = Self.row([NSTextField(labelWithString: L10n.text("已授权目录")), NSView(), addFolders])
        pages = [
            Self.page(.general, rows: [
                appearance,
                Self.row([languageLabel, NSView(), languagePicker]),
                Self.row([NSTextField(labelWithString: L10n.text("呼出快捷键")), NSView(), shortcutValue]),
                Self.row([NSTextField(labelWithString: L10n.text("快速预览快捷键")), NSView(), previewShortcutValue]),
                Self.row([NSTextField(labelWithString: L10n.text("回车或双击文件时")), NSView(), fileActionPicker]),
                Self.row([loginLabel, NSView(), loginSettings, loginSwitch])
            ]),
            Self.page(.folders, rows: [folderHeader, folderScroll, Self.row([NSView(), clearDirectoryAuthorization])]),
            Self.page(.advanced, rows: [
                Self.row([NSTextField(labelWithString: L10n.text("排除目录")), NSView(), exclusionsButton]),
                Self.row([NSTextField(labelWithString: L10n.text("搜索诊断")), NSView(), diagnosticButton]),
                Self.row([version, NSView(), gitHub])
            ])
        ]
        let sidebar = makeSidebar()
        let pageHost = NSView()
        let separator = NSBox()
        separator.boxType = .separator
        let content = window.contentView!
        for view in [sidebar, separator, pageHost] {
            content.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            sidebar.topAnchor.constraint(equalTo: content.topAnchor, constant: 17),
            sidebar.widthAnchor.constraint(equalToConstant: 121),
            separator.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 12),
            separator.topAnchor.constraint(equalTo: content.topAnchor),
            separator.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            separator.widthAnchor.constraint(equalToConstant: 1),
            pageHost.leadingAnchor.constraint(equalTo: separator.trailingAnchor, constant: 20),
            pageHost.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            pageHost.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            pageHost.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -13)
        ])
        for page in pages {
            pageHost.addSubview(page)
            page.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                page.topAnchor.constraint(equalTo: pageHost.topAnchor),
                page.leadingAnchor.constraint(equalTo: pageHost.leadingAnchor),
                page.trailingAnchor.constraint(equalTo: pageHost.trailingAnchor),
                page.bottomAnchor.constraint(lessThanOrEqualTo: pageHost.bottomAnchor)
            ])
        }
        selectPage(.general)
        window.contentMinSize = NSSize(width: 612, height: 390)
        window.center()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func makeSidebar() -> NSStackView {
        pageButtons = Page.allCases.map { page in
            let button = NSButton()
            button.cell = SettingsSidebarCell(textCell: page.title)
            button.target = self
            button.action = #selector(changePage(_:))
            button.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.alignment = .left
            button.isBordered = false
            button.tag = page.rawValue
            button.wantsLayer = true
            button.layer?.cornerRadius = 7
            button.setAccessibilityRole(.radioButton)
            button.heightAnchor.constraint(equalToConstant: 32).isActive = true
            return button
        }
        let sidebar = NSStackView(views: pageButtons)
        sidebar.orientation = .vertical
        sidebar.alignment = .leading
        sidebar.spacing = 4
        sidebar.setAccessibilityRole(.radioGroup)
        sidebar.setAccessibilityLabel(L10n.text("设置分类"))
        for button in pageButtons { button.widthAnchor.constraint(equalTo: sidebar.widthAnchor).isActive = true }
        return sidebar
    }

    private static func page(_ page: Page, rows: [NSView]) -> NSStackView {
        let heading = NSTextField(labelWithString: page.title)
        heading.font = .systemFont(ofSize: 21, weight: .semibold)
        let column = NSStackView(views: [heading] + rows)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 9
        for row in rows { row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        return column
    }

    private var settingsPalette: LauncherTheme {
        window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }

    private func updateSelectionStyles() {
        let palette = settingsPalette
        for button in pageButtons {
            let selected = button.tag == currentPage.rawValue
            button.layer?.backgroundColor = selected ? palette.brand.withAlphaComponent(0.13).cgColor : nil
            button.contentTintColor = selected ? palette.brand : .secondaryLabelColor
            button.setAccessibilityValue(NSNumber(value: selected))
        }
        for option in appearanceOptions { option.update(selected: option.tag == selectedTheme.rawValue, palette: palette) }
    }

    private func selectPage(_ page: Page) {
        shortcutValue.cancelRecording()
        previewShortcutValue.cancelRecording()
        currentPage = page
        for (index, view) in pages.enumerated() { view.isHidden = index != page.rawValue }
        updateSelectionStyles()
    }

    @objc private func changePage(_ sender: NSButton) {
        if let page = Page(rawValue: sender.tag) { selectPage(page) }
    }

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
        folderHeight = folderScroll.heightAnchor.constraint(equalToConstant: folderRowHeight)
        folderHeight?.isActive = true
        renderAuthorizedFolders()
    }

    func updateAuthorizedFolders(_ paths: [String]) {
        guard paths != authorizedPaths else { return }
        authorizedPaths = paths
        renderAuthorizedFolders()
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
            let button = NSButton(title: L10n.text("撤销授权"), target: self, action: #selector(removeFolder(_:)))
            button.isBordered = false
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.contentTintColor = .secondaryLabelColor
            button.tag = index
            button.toolTip = L10n.format("撤销「%@」的授权", name)
            button.setAccessibilityLabel(button.toolTip)
            label.lineBreakMode = .byTruncatingMiddle
            let labels = NSStackView(views: [label, location])
            labels.orientation = .vertical
            labels.alignment = .leading
            labels.spacing = 1
            let row = Self.row([labels, NSView(), button])
            row.toolTip = path
            return row
        }
        let empty = NSTextField(labelWithString: L10n.text("尚未授权目录"))
        empty.textColor = .secondaryLabelColor
        for row in rows.isEmpty ? [Self.row([empty, NSView()])] : rows {
            folderRows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: folderRows.widthAnchor).isActive = true
            row.heightAnchor.constraint(equalToConstant: folderRowHeight).isActive = true
        }
        let count = max(1, rows.count)
        folderHeight?.constant = CGFloat(min(count, 4)) * folderRowHeight
        folderDocument.frame.size = NSSize(width: folderScroll.contentSize.width, height: CGFloat(count) * folderRowHeight)
        folderScroll.contentView.scroll(to: .zero)
        clearDirectoryAuthorization.isEnabled = !authorizedPaths.isEmpty
    }

    @objc private func addFolderAuthorization() { onAddFolders?() }

    @objc private func removeFolder(_ sender: NSButton) {
        guard let window, authorizedPaths.indices.contains(sender.tag) else { return }
        let path = authorizedPaths[sender.tag]
        let dialog = NSAlert()
        dialog.messageText = L10n.format("撤销「%@」的授权？", L10n.folderName(path))
        dialog.informativeText = L10n.text("撤销授权后，千里眼会停止索引该目录。")
        dialog.addButton(withTitle: L10n.text("保留"))
        dialog.addButton(withTitle: L10n.text("撤销授权"))
        dialog.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.onRemoveFolder?(path) }
        }
    }

    @objc private func editExcludedFolders() { onEditExcludedFolders?() }

    private static func row(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.alignment = .centerY; row.spacing = 8
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        return row
    }

    func update(theme: LauncherTheme, shortcut: LauncherShortcut?, previewShortcut: LauncherShortcut,
                fileAction: FileResultAction, authorizedFolders: [String]) {
        refreshLanguage()
        selectedTheme = theme
        updateSelectionStyles()
        shortcutValue.shortcut = shortcut
        previewShortcutValue.shortcut = previewShortcut
        fileActionPicker.selectItem(at: fileAction.rawValue)
        updateAuthorizedFolders(authorizedFolders)
        refreshLoginItem()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refreshLoginItem()
        updateSelectionStyles()
    }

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
    @objc private func selectTheme(_ sender: NSButton) {
        guard let theme = LauncherTheme(rawValue: sender.tag) else { return }
        selectedTheme = theme
        updateSelectionStyles()
        onTheme?(theme)
    }
    func windowDidResignKey(_ notification: Notification) {
        shortcutValue.cancelRecording()
        previewShortcutValue.cancelRecording()
    }
    @objc private func changeFileAction() {
        if let action = FileResultAction(rawValue: fileActionPicker.indexOfSelectedItem) { onFileResultAction?(action) }
    }

    func windowWillClose(_ notification: Notification) {
        shortcutValue.cancelRecording()
        previewShortcutValue.cancelRecording()
    }
    @objc private func showDiagnostics() { onDiagnostics?() }
    @objc private func clearAuthorization() { onClearDirectoryAuthorization?() }
    @objc private func openGitHub() {
        // Hand only the fixed project URL to the user's browser.
        guard let url = URL(string: "https://github.com/jockerxb/FileSight") else { return }
        NSWorkspace.shared.open(url)
    }
}
