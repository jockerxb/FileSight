import AppKit
import Carbon
import ServiceManagement
import UpdateKit
import SearchCore

enum LoginLaunch {
    static var isLoginEvent: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }
}

private final class SettingsPanelWindow: NSWindow {
    override func keyDown(with event: NSEvent) {
        if event.keyCode == kVK_Escape, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           attachedSheet == nil {
            performClose(nil)
            return
        }
        super.keyDown(with: event)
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

// Folder names and exclusions should use the available width, never resize the window.
private final class FolderText: NSTextField {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height)
    }
}

private final class SettingsSidebarCell: NSButtonCell {
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: cellFrame.insetBy(dx: 10, dy: 0), in: controlView)
    }
}

private final class AppearanceOption: NSButton {
    private let theme: LauncherTheme
    private var selected = false
    private var palette = LauncherTheme.light
    override var isFlipped: Bool { true }

    init(theme: LauncherTheme) {
        self.theme = theme
        super.init(frame: .zero)
        tag = theme.rawValue
        title = theme.title
        isBordered = false
        setAccessibilityRole(.radioButton)
        heightAnchor.constraint(equalToConstant: 82).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(selected: Bool, palette: LauncherTheme) {
        self.selected = selected
        self.palette = palette
        setAccessibilityValue(NSNumber(value: selected))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 10, yRadius: 10)
        if selected || isHighlighted {
            palette.brand.withAlphaComponent(isHighlighted ? 0.16 : 0.10).setFill()
            card.fill()
        }
        (selected ? palette.brand : palette.border).setStroke()
        card.lineWidth = selected ? 1.5 : 1
        card.stroke()

        let frame = NSRect(x: 11, y: 8, width: bounds.width - 22, height: 46)
        let panel = NSBezierPath(roundedRect: frame, xRadius: 7, yRadius: 7)
        theme.background.setFill()
        panel.fill()
        theme.border.setStroke()
        panel.stroke()
        func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: NSColor) {
            let rect = NSRect(x: x, y: y, width: width, height: height)
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: height/2, yRadius: height/2).fill()
        }
        func symbol(_ name: String, _ rect: NSRect, _ color: NSColor) {
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [color]))?
                .draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        symbol("eye", NSRect(x: 21, y: 15, width: 14, height: 10), theme.brand)
        bar(40, 18, frame.width * 0.3, 3, theme.brand)
        bar(frame.maxX - 29, 18, 19, 3, theme.brand.withAlphaComponent(0.35))
        bar(21, 29, frame.width - 20, 8, theme.brand.withAlphaComponent(0.25))
        bar(21, 42, frame.width * 0.58, 3, theme.border)
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: selected ? palette.brand : NSColor.labelColor
        ])
        text.draw(at: NSPoint(x: round(bounds.midX - text.size().width/2), y: round(67 - text.size().height/2)))
        if selected {
            palette.brand.setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.maxX - 24, y: 60, width: 14, height: 14)).fill()
            symbol("checkmark", NSRect(x: bounds.maxX - 22, y: 62, width: 10, height: 10), palette.background)
        }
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
    private let folderRowHeight: CGFloat = 45
    private let folderFooter = NSStackView()
    private let folderCount = FolderText(labelWithString: "")
    private let refreshIndex = NSButton()
    private var folderStatus: FileIndex.FolderStatus?
    private var warningButtons: [NSButton] = []
    var showingFolders: Bool { currentPage == .folders && window?.isVisible == true }
    private let excludedSummary = FolderText(labelWithString: "")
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
    private let currentVersion: String
    private let releaseClient = ReleaseClient()
    private let updateButton = NSButton()
    private let updateStatus = NSTextField(labelWithString: "")
    private let updateMark = NSImageView()
    private var download: Release?
    var onTheme: ((LauncherTheme) -> Void)?
    var onShortcut: ((LauncherShortcut) -> Bool)?
    var onPreviewShortcut: ((LauncherShortcut) -> Bool)?
    var onFileResultAction: ((FileResultAction) -> Void)?
    var onRecording: ((Bool) -> Void)?
    var onAddFolders: (() -> Void)?
    var onRemoveFolder: ((String) -> Void)?
    var onShowFolders: (() -> Void)?
    var onRefreshIndex: (() -> Void)?
    var onClearDirectoryAuthorization: (() -> Void)?
    var onEditExcludedFolders: (() -> Void)?

    init(currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") {
        self.currentVersion = currentVersion
        let window = SettingsPanelWindow(contentRect: NSRect(x: 0, y: 0, width: 628, height: 430),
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
        themes.spacing = 10
        themes.distribution = .fillEqually
        themes.setAccessibilityRole(.radioGroup)
        themes.setAccessibilityLabel(L10n.text("外观"))
        let appearance = NSStackView(views: [NSTextField(labelWithString: L10n.text("外观")), themes])
        appearance.orientation = .vertical
        appearance.alignment = .leading
        appearance.spacing = 6
        themes.widthAnchor.constraint(equalTo: appearance.widthAnchor).isActive = true
        languagePicker.addItems(withTitles: AppLanguage.allCases.map(\.title))
        languagePicker.setAccessibilityLabel(L10n.text("语言"))
        languagePicker.target = self; languagePicker.action = #selector(selectLanguage)
        let languageLabel = Self.label("语言", hint: languageHint)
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
        loginSettings.title = L10n.text("打开登录项")
        loginSettings.target = self; loginSettings.action = #selector(openLoginSettings)
        loginSettings.bezelStyle = .inline
        loginSettings.isHidden = true
        let loginLabel = Self.label("登录时启动", hint: loginHint)

        let exclusionsButton = NSButton(title: L10n.text("编辑…"), target: self, action: #selector(editExcludedFolders))
        exclusionsButton.setAccessibilityLabel(L10n.text("编辑排除目录…"))
        let addFolders = NSButton(title: L10n.text("添加目录…"), target: self, action: #selector(addFolderAuthorization))
        clearDirectoryAuthorization.title = L10n.text("撤销全部授权")
        clearDirectoryAuthorization.target = self
        clearDirectoryAuthorization.action = #selector(clearAuthorization)
        clearDirectoryAuthorization.isBordered = false
        clearDirectoryAuthorization.font = .systemFont(ofSize: 12, weight: .medium)
        clearDirectoryAuthorization.contentTintColor = .secondaryLabelColor
        let gitHub = projectLink("GitHub 主页", action: #selector(openGitHub))

        updateButton.target = self
        updateButton.action = #selector(checkForUpdates)
        updateButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        updateStatus.font = .systemFont(ofSize: 11)
        updateStatus.textColor = .secondaryLabelColor
        updateStatus.lineBreakMode = .byTruncatingTail
        updateMark.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        let status = NSStackView(views: [updateMark, updateStatus])
        status.spacing = 4
        status.alignment = .centerY
        let updateLabel = NSStackView(views: [NSTextField(labelWithString: L10n.text("检查更新")), status])
        updateLabel.orientation = .vertical
        updateLabel.alignment = .leading
        updateLabel.spacing = 3
        resetUpdate()

        let controls: [NSControl] = [languagePicker, fileActionPicker, shortcutValue, previewShortcutValue,
                                     exclusionsButton, addFolders, refreshIndex, updateButton]
        let controlWidth: CGFloat = L10n.language == .english ? 155 : 122
        for control in controls {
            control.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true
        }
        configureFolderList()
        let folderHeader = Self.setting("folder", NSTextField(labelWithString: L10n.text("已授权目录")), addFolders)
        pages = [
            Self.page(.general, rows: [
                appearance,
                Self.group([
                    Self.setting("globe", languageLabel, languagePicker),
                    Self.setting("keyboard", NSTextField(labelWithString: L10n.text("呼出快捷键")), shortcutValue),
                    Self.setting("eye", NSTextField(labelWithString: L10n.text("快速预览快捷键")), previewShortcutValue),
                    Self.setting("doc", NSTextField(labelWithString: L10n.text("回车或双击文件时")), fileActionPicker),
                    Self.setting("power", loginLabel, Self.row([loginSettings, loginSwitch]))
                ], height: 46)
            ]),
            Self.page(.folders, rows: [
                Self.group([folderHeader, folderScroll], height: 46, footer: folderFooter),
                Self.group([Self.setting("folder.badge.minus", Self.label("排除目录", hint: excludedSummary), exclusionsButton)], height: 56)
            ]),
            Self.page(.advanced, rows: [
                Self.group([
                    Self.setting("arrow.triangle.2.circlepath", updateLabel, updateButton)
                ], height: 56),
                Self.row([gitHub, NSView()])
            ])
        ]
        let sidebar = makeSidebar()
        let guide = projectLink("使用指南", action: #selector(openUserGuide))
        let pageHost = NSView()
        let separator = NSBox()
        separator.boxType = .separator
        let content = window.contentView!
        for view in [sidebar, guide, separator, pageHost] {
            content.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            sidebar.topAnchor.constraint(equalTo: content.topAnchor, constant: 17),
            sidebar.widthAnchor.constraint(equalToConstant: 121),
            guide.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
            guide.trailingAnchor.constraint(lessThanOrEqualTo: sidebar.trailingAnchor),
            guide.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -13),
            guide.heightAnchor.constraint(equalToConstant: 32),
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
        window.contentMinSize = NSSize(width: 628, height: 430)
        window.center()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func projectLink(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: L10n.text(title), target: self, action: action)
        button.isBordered = false
        button.contentTintColor = .linkColor
        button.image = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        button.imagePosition = .imageTrailing
        button.imageHugsTitle = true
        return button
    }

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
        if page == .folders { onShowFolders?() }
        for (index, view) in pages.enumerated() { view.isHidden = index != page.rawValue }
        updateSelectionStyles()
    }

    @objc private func changePage(_ sender: NSButton) {
        if let page = Page(rawValue: sender.tag) { selectPage(page) }
    }

    private func configureFolderList() {
        folderCount.font = .systemFont(ofSize: 11)
        folderCount.textColor = .secondaryLabelColor
        folderCount.lineBreakMode = .byTruncatingTail
        refreshIndex.title = L10n.text("刷新索引")
        refreshIndex.bezelStyle = .rounded
        refreshIndex.target = self
        refreshIndex.action = #selector(requestRefresh)
        refreshIndex.setContentCompressionResistancePriority(.required, for: .horizontal)
        let summary = Self.row([folderCount, clearDirectoryAuthorization, refreshIndex])
        folderCount.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let divider = NSBox()
        divider.boxType = .separator
        folderFooter.orientation = .vertical
        folderFooter.alignment = .trailing
        folderFooter.spacing = 0
        folderFooter.addArrangedSubview(divider)
        folderFooter.addArrangedSubview(summary)
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalTo: folderFooter.widthAnchor),
            summary.widthAnchor.constraint(equalTo: folderFooter.widthAnchor, constant: -31),
            summary.heightAnchor.constraint(equalToConstant: 39)
        ])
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
            folderRows.leadingAnchor.constraint(equalTo: folderDocument.leadingAnchor),
            folderRows.trailingAnchor.constraint(equalTo: folderDocument.trailingAnchor, constant: -2),
            folderRows.topAnchor.constraint(equalTo: folderDocument.topAnchor)
        ])
        folderHeight = folderScroll.heightAnchor.constraint(equalToConstant: folderRowHeight)
        folderHeight?.isActive = true
        renderAuthorizedFolders()
    }

    func updateAuthorizedFolders(_ paths: [String]) {
        guard paths != authorizedPaths else { return }
        authorizedPaths = paths
        folderStatus = nil
        renderAuthorizedFolders()
    }

    func updateExcludedFolders(_ names: [String]) {
        excludedSummary.stringValue = names.isEmpty ? L10n.text("未排除任何目录")
            : names.joined(separator: L10n.language == .chinese ? "、" : ", ")
        excludedSummary.toolTip = excludedSummary.stringValue
    }

    private func renderAuthorizedFolders() {
        for row in folderRows.arrangedSubviews {
            folderRows.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        warningButtons.removeAll()
        let names = L10n.folderLabels(for: authorizedPaths)
        let rows = authorizedPaths.enumerated().map { index, path -> NSView in
            let name = names[path] ?? L10n.folderName(path)
            let label = FolderText(labelWithString: name)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            let location = FolderText(labelWithString: L10n.displayPath(path))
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
            label.widthAnchor.constraint(equalTo: labels.widthAnchor).isActive = true
            location.widthAnchor.constraint(equalTo: labels.widthAnchor).isActive = true
            let symbol: String
            switch location.stringValue {
            case "~/Downloads": symbol = "arrow.down.to.line"
            case "~/Documents": symbol = "doc.text"
            case "~/Desktop": symbol = "desktopcomputer"
            case "~/Pictures": symbol = "photo"
            default: symbol = "folder"
            }
            let warning = NSButton(title: L10n.text("部分未收录"), target: self, action: #selector(showFolderWarning(_:)))
            warning.isBordered = false
            warning.font = .systemFont(ofSize: 11, weight: .medium)
            warning.contentTintColor = .systemOrange
            warning.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            warning.imagePosition = .imageLeading
            warning.tag = index
            warning.isHidden = true
            warning.setAccessibilityLabel(L10n.format("查看「%@」未收录的原因", name))
            warningButtons.append(warning)
            let row = Self.setting(symbol, labels, Self.row([warning, button]), tint: Self.accent)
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
        folderFooter.isHidden = authorizedPaths.isEmpty
        clearDirectoryAuthorization.isHidden = authorizedPaths.count < 2
        renderFolderStatus()
    }

    func updateFolderStatus(_ status: FileIndex.FolderStatus?) {
        guard folderStatus != status else { return }
        folderStatus = status
        renderFolderStatus()
    }

    private func renderFolderStatus() {
        let busy = folderStatus?.scanning ?? true
        refreshIndex.isEnabled = !authorizedPaths.isEmpty && !busy
        let message: String
        if let status = folderStatus {
            if status.failed {
                message = L10n.text("索引更新失败，请重试")
            } else if status.watchFailed && !busy {
                message = L10n.text("自动更新已暂停，请手动刷新")
            } else {
                message = L10n.format(busy ? "收录中 · %@ 项" : "已收录 %@ 项", L10n.number(status.items))
            }
        } else {
            message = L10n.text("正在同步")
        }
        folderCount.stringValue = message
        folderCount.toolTip = message
        for button in warningButtons {
            let issues = folderStatus?.warnings(in: authorizedPaths[button.tag]) ?? []
            button.isHidden = issues.isEmpty
            button.toolTip = issues.first.map(L10n.diagnostic)
        }
    }

    @objc private func requestRefresh() {
        guard refreshIndex.isEnabled else { return }
        onRefreshIndex?()
    }

    @objc private func showFolderWarning(_ sender: NSButton) {
        guard let window, authorizedPaths.indices.contains(sender.tag),
              let issues = folderStatus?.warnings(in: authorizedPaths[sender.tag]), !issues.isEmpty else { return }
        let dialog = NSAlert()
        dialog.messageText = L10n.format("「%@」有部分内容未收录", L10n.folderName(authorizedPaths[sender.tag]))
        dialog.informativeText = L10n.text("请检查目录权限或下载云端文件，然后刷新索引。")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 110))
        let details = NSTextView(frame: scroll.bounds)
        details.isEditable = false
        details.font = .systemFont(ofSize: 12)
        details.string = issues.map(L10n.diagnostic).joined(separator: "\n")
        details.isVerticallyResizable = true
        details.autoresizingMask = [.width]
        scroll.hasVerticalScroller = true
        scroll.documentView = details
        dialog.accessoryView = scroll
        dialog.addButton(withTitle: L10n.text("完成"))
        dialog.beginSheetModal(for: window)
    }

    @objc private func addFolderAuthorization() { onAddFolders?() }

    @objc private func removeFolder(_ sender: NSButton) {
        guard let window, authorizedPaths.indices.contains(sender.tag) else { return }
        let path = authorizedPaths[sender.tag]
        let dialog = NSAlert()
        let name = L10n.folderLabels(for: authorizedPaths)[path] ?? L10n.folderName(path)
        dialog.messageText = L10n.format("撤销「%@」的授权？", name)
        dialog.informativeText = L10n.text("撤销授权后，千里眼会停止索引该目录。")
        dialog.addButton(withTitle: L10n.text("保留"))
        dialog.addButton(withTitle: L10n.text("撤销授权"))
        dialog.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.onRemoveFolder?(path) }
        }
    }

    @objc private func editExcludedFolders() { onEditExcludedFolders?() }

    private static let accent = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? LauncherTheme.dark.brand : LauncherTheme.light.brand
    }

    private static func label(_ title: String, hint: NSTextField) -> NSStackView {
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [NSTextField(labelWithString: L10n.text(title)), hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        if hint is FolderText {
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private static func setting(_ symbol: String, _ label: NSView, _ control: NSView,
                                tint: NSColor = .secondaryLabelColor) -> NSView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        icon.contentTintColor = tint
        let line = NSView()
        for item in [icon, label, control] {
            line.addSubview(item)
            item.translatesAutoresizingMaskIntoConstraints = false
            item.centerYAnchor.constraint(equalTo: line.centerYAnchor).isActive = true
        }
        control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        if let stack = control as? NSStackView { stack.setHuggingPriority(.defaultHigh, for: .horizontal) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: line.leadingAnchor),
            icon.widthAnchor.constraint(equalToConstant: 21),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: control.leadingAnchor, constant: -10),
            control.trailingAnchor.constraint(equalTo: line.trailingAnchor)
        ])
        return line
    }

    private static func group(_ rows: [NSView], height: CGFloat, footer: NSView? = nil) -> NSView {
        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.cornerRadius = 11
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark ? .white.withAlphaComponent(0.055) : .black.withAlphaComponent(0.035)
        }
        box.contentViewMargins = .zero
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            if !(row is NSScrollView) { row.heightAnchor.constraint(equalToConstant: height).isActive = true }
        }
        if let footer {
            stack.addArrangedSubview(footer)
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        let content = box.contentView!
        content.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 13),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -13)
        ])
        return box
    }

    private static func row(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.alignment = .centerY; row.spacing = 8
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        return row
    }

    func update(theme: LauncherTheme, shortcut: LauncherShortcut?, previewShortcut: LauncherShortcut,
                fileAction: FileResultAction, authorizedFolders: [String], excludedFolders: [String]) {
        refreshLanguage()
        selectedTheme = theme
        updateSelectionStyles()
        shortcutValue.shortcut = shortcut
        previewShortcutValue.shortcut = previewShortcut
        fileActionPicker.selectItem(at: fileAction.rawValue)
        updateAuthorizedFolders(authorizedFolders)
        updateExcludedFolders(excludedFolders)
        refreshLoginItem()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if currentPage == .folders { onShowFolders?() }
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
        releaseClient.cancel()
        resetUpdate()
        shortcutValue.cancelRecording()
        previewShortcutValue.cancelRecording()
    }
    @objc private func clearAuthorization() { onClearDirectoryAuthorization?() }
    @objc private func openGitHub() {
        openProjectPage("https://github.com/jockerxb/FileSight")
    }

    @objc private func openUserGuide() {
        let language = L10n.language == .english ? "en" : "zh-CN"
        // A preview build can include its own guide before the changes reach GitHub.
        if let guide = Bundle.main.url(forResource: "USER_GUIDE.\(language)", withExtension: "html"),
           NSWorkspace.shared.open(guide) { return }
        openProjectPage("https://github.com/jockerxb/FileSight/blob/main/docs/USER_GUIDE.\(language).md")
    }

    private func resetUpdate() {
        let version = currentVersion.isEmpty ? L10n.text("开发版") : currentVersion
        displayUpdate(L10n.format("当前版本 %@", version))
        if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
            updateStatus.toolTip = "\(version) (\(build))"
        }
    }

    private func displayUpdate(_ message: String, action: String = "检查更新",
                               mark: String? = nil, color: NSColor = .secondaryLabelColor,
                               release: Release? = nil) {
        download = release
        updateButton.title = L10n.text(action)
        updateButton.isEnabled = true
        updateStatus.stringValue = message
        updateStatus.toolTip = message
        updateMark.image = mark.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        updateMark.contentTintColor = color
        updateMark.isHidden = mark == nil
        updateButton.setAccessibilityHelp(message)
    }

    @objc private func checkForUpdates() {
        if let download {
            openProjectPage(download.downloadURL.absoluteString)
            return
        }
        displayUpdate(L10n.text("正在检查更新…"))
        updateButton.isEnabled = false
        releaseClient.check { [weak self] latest in self?.showRelease(latest) }
    }

    private func showRelease(_ latest: Release?) {
        guard let latest, let installed = Release(tag: "v" + currentVersion) else {
            displayUpdate(L10n.text("检查失败，请稍后重试"), action: "重试",
                          mark: "exclamationmark.circle.fill", color: .systemOrange)
            return
        }
        if latest.isNewer(than: installed) {
            displayUpdate(L10n.format("发现新版本 %@", latest.version), action: "立即下载",
                          mark: "arrow.down.circle.fill", color: .systemBlue, release: latest)
        } else {
            displayUpdate(L10n.format("已是最新版本 %@", currentVersion),
                          mark: "checkmark.circle.fill", color: .systemGreen)
        }
    }

    private func openProjectPage(_ address: String) {
        guard let url = URL(string: address), !NSWorkspace.shared.open(url), let window else { return }
        let alert = NSAlert()
        alert.messageText = L10n.text("无法打开浏览器")
        alert.informativeText = address
        alert.beginSheetModal(for: window)
    }
}
