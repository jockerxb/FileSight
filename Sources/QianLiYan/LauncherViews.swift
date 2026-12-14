import AppKit
import SearchCore

enum LauncherTheme: Int, CaseIterable {
    case dark, light
    static let preferenceKey = "panelAppearance"

    var title: String { self == .dark ? L10n.text("深色模式") : L10n.text("浅色模式") }
    var appearance: NSAppearance? { NSAppearance(named: self == .dark ? .darkAqua : .aqua) }
    var background: NSColor {
        self == .dark ? NSColor(calibratedRed: 0.095, green: 0.105, blue: 0.135, alpha: 1)
                      : NSColor(srgbRed: 0.978, green: 0.98, blue: 0.992, alpha: 1)
    }
    var border: NSColor { self == .dark ? .white.withAlphaComponent(0.16) : .black.withAlphaComponent(0.12) }
    var brand: NSColor {
        self == .dark ? NSColor(calibratedRed: 0.71, green: 0.66, blue: 1, alpha: 1)
                      : NSColor(srgbRed: 0.35, green: 0.26, blue: 0.73, alpha: 1)
    }
}

final class LauncherDropdown: NSButton {
    private let choices = NSMenu()
    private var choiceCount = 0
    private weak var selectedChoice: NSMenuItem?
    var indexOfSelectedItem: Int { selectedChoice?.tag ?? -1 }
    var onSelection: (() -> Void)?

    init(label: String, titles: [String]) {
        super.init(frame: .zero)
        isBordered = false
        font = .systemFont(ofSize: 12, weight: .medium)
        image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .semibold))
        imagePosition = .imageTrailing
        imageHugsTitle = true
        target = self; action = #selector(showChoices)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(label)
        replaceItems(titles)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func replaceItems(_ titles: [String], selected: Int = 0, toolTips: [String?] = []) {
        selectedChoice = nil
        choices.removeAllItems()
        choiceCount = titles.count
        for (index, title) in titles.enumerated() {
            let item = choices.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self; item.tag = index
            if toolTips.indices.contains(index) { item.toolTip = toolTips[index] }
        }
        if titles.isEmpty {
            title = ""
            setAccessibilityValue(title)
        } else {
            selectItem(at: titles.indices.contains(selected) ? selected : 0)
        }
    }

    func setSupplementaryItems(_ items: [NSMenuItem]) {
        while choices.numberOfItems > choiceCount { choices.removeItem(at: choiceCount) }
        guard !items.isEmpty else { return }
        choices.addItem(.separator())
        for item in items { choices.addItem(item) }
    }

    func selectItem(at index: Int) {
        guard (0..<choiceCount).contains(index), let item = choices.item(at: index) else { return }
        selectedChoice?.state = .off
        selectedChoice = item
        item.state = .on
        title = item.title
        setAccessibilityValue(title)
    }
    @objc private func showChoices() {
        choices.minimumWidth = max(120, bounds.width)
        let gap: CGFloat = 4
        let below = NSPoint(x: bounds.minX, y: isFlipped ? bounds.maxY + gap : bounds.minY - gap)
        guard let window, let screen = window.screen else {
            choices.popUp(positioning: nil, at: below, in: self)
            return
        }
        choices.update()
        let anchor = window.convertToScreen(convert(bounds, to: nil))
        let available = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let size = choices.size
        // Leave room for every choice, including menu padding. If the panel
        // was dragged low, prefer opening above to clipping the last choices.
        let height = max(size.height + 8, CGFloat(choices.numberOfItems) * 26 + 12)
        let belowY = anchor.minY - gap
        let aboveY = anchor.maxY + gap + height
        let y = belowY - height >= available.minY ? belowY : min(aboveY, available.maxY)
        let x = max(available.minX, min(anchor.minX, available.maxX - size.width))
        let point = window.convertPoint(fromScreen: NSPoint(x: x, y: y))
        choices.popUp(positioning: nil, at: convert(point, from: nil), in: self)
    }
    @objc private func choose(_ item: NSMenuItem) {
        selectItem(at: item.tag)
        onSelection?()
    }
}

final class ResultModeControl: NSStackView {
    private var buttons: [NSButton] = []
    private(set) var selectedSegment = 0
    private var theme: LauncherTheme = .dark
    var onSelection: (() -> Void)?

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 0
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(L10n.text("结果显示方式"))
        for (index, item) in [("list.bullet", "文件列表"), ("square.grid.2x2", "预览")].enumerated() {
            let label = L10n.text(item.1)
            let image = NSImage(systemSymbolName: item.0, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            let button = NSButton(image: image ?? NSImage(), target: self, action: #selector(selectMode(_:)))
            button.isBordered = false
            button.tag = index
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.setAccessibilityRole(.radioButton)
            button.wantsLayer = true
            button.widthAnchor.constraint(equalToConstant: 32).isActive = true
            button.heightAnchor.constraint(equalToConstant: 20).isActive = true
            addArrangedSubview(button)
            buttons.append(button)
        }
        updateTheme(theme)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateTheme(_ theme: LauncherTheme) {
        self.theme = theme
        let ink: NSColor = theme == .dark ? .white : .black
        layer?.backgroundColor = ink.withAlphaComponent(0.05).cgColor
        layer?.borderColor = theme.border.cgColor
        for button in buttons {
            let selected = button.tag == selectedSegment
            button.layer?.backgroundColor = ink.withAlphaComponent(selected ? 0.21 : 0).cgColor
            button.contentTintColor = selected ? .labelColor : .secondaryLabelColor
            button.setAccessibilityValue(selected ? 1 : 0)
        }
    }

    @objc private func selectMode(_ button: NSButton) {
        guard selectedSegment != button.tag else { return }
        selectedSegment = button.tag
        updateTheme(theme)
        onSelection?()
    }
}

final class FileTypePicker: NSStackView {
    private final class Segment: NSButton {
        private final class Underline: NSView {
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }

        private let underline = Underline()
        private var regularWidth: CGFloat = 0
        private(set) var largeWidth: CGFloat = 0
        private var largeNumberWidth: CGFloat = 0
        private var large = false
        private let countFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        private var name = ""
        private var number = ""

        func configure(_ scope: FileTypeScope) {
            name = L10n.text(scope.title)
            number = " " + L10n.number(999)
            renderTitle()
            regularWidth = ceil(super.intrinsicContentSize.width)
            number = " " + L10n.number(scope == .all ? 99_999 : 9_999)
            renderTitle()
            largeWidth = ceil(super.intrinsicContentSize.width)
            largeNumberWidth = (number as NSString).size(withAttributes: [.font: countFont]).width
            number = ""
            renderTitle()
        }

        func setCount(_ count: Int?, large: Bool) {
            let next = count.map { " " + L10n.number($0) } ?? ""
            guard number != next || self.large != large else { return }
            self.large = large
            number = next
            renderTitle()
        }

        private func renderTitle() {
            let label = NSMutableAttributedString(string: name, attributes: [.font: font ?? NSFont.systemFont(ofSize: 13)])
            var attributes: [NSAttributedString.Key: Any] = [.font: countFont]
            // An unusually large folder must not move the remaining hit targets.
            if large {
                let width = (number as NSString).size(withAttributes: attributes).width
                if width > largeNumberWidth { attributes[.expansion] = log(largeNumberWidth / width) }
            }
            label.append(NSAttributedString(string: number, attributes: attributes))
            label.addAttribute(.foregroundColor, value: contentTintColor ?? .secondaryLabelColor,
                               range: NSRange(location: 0, length: label.length))
            attributedTitle = label
            setAccessibilityLabel(label.string)
            invalidateIntrinsicContentSize()
        }

        override var intrinsicContentSize: NSSize {
            NSSize(width: large ? largeWidth : regularWidth, height: 28)
        }

        func update(selected: Bool, tint: NSColor) {
            if underline.superview == nil {
                underline.wantsLayer = true
                underline.layer?.cornerRadius = 1
                addSubview(underline)
                underline.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    underline.centerXAnchor.constraint(equalTo: centerXAnchor),
                    underline.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
                    underline.widthAnchor.constraint(equalToConstant: 16),
                    underline.heightAnchor.constraint(equalToConstant: 2)
                ])
            }
            underline.layer?.backgroundColor = tint.cgColor
            underline.isHidden = !selected
            contentTintColor = selected ? tint : .secondaryLabelColor
            renderTitle()
        }
    }

    private var segments: [Segment] = []
    private var counts: FileTypeCounts?
    private(set) var usesLargeCounts = false
    // Measured before the initial layout, with Other and the longest counts visible.
    var maximumWidth: CGFloat {
        segments.reduce(edgeInsets.left + edgeInsets.right) { $0 + $1.largeWidth }
            + spacing * CGFloat(segments.count - 1)
    }
    private var selection: Set<FileTypeScope> = [.all]
    private var theme: LauncherTheme = .light
    var onSelection: ((FileTypeScope) -> Void)?

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 2
        edgeInsets = NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.text("按文件类型筛选"))
        toolTip = L10n.text("仅统计文件和文件夹，不含应用及拼写近似结果")
        heightAnchor.constraint(equalToConstant: 32).isActive = true
        for type in FileTypeScope.allCases {
            let button = Segment(title: L10n.text(type.title), target: self, action: #selector(choose(_:)))
            button.tag = type.rawValue
            button.isBordered = false
            button.font = .monospacedDigitSystemFont(ofSize: L10n.language == .english ? 12 : 13, weight: .regular)
            button.configure(type)
            button.setAccessibilityRole(.radioButton)
            button.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
            addArrangedSubview(button)
            segments.append(button)
        }
        updateTheme(.light)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func select(_ type: FileTypeScope) {
        select([type])
    }

    func select(_ types: Set<FileTypeScope>) {
        selection = types.isEmpty ? [.all] : types
        updateSelection()
    }

    func setCounts(_ next: FileTypeCounts?, reset: Bool = false) {
        counts = next
        // A nil count can just mean the index is refreshing. Only end a layout
        // session on an explicit reset, never on a transient loading state.
        usesLargeCounts = (!reset && usesLargeCounts) || (next?.count(for: .all) ?? 0) >= 1_000
        for type in FileTypeScope.allCases {
            segments[type.rawValue].setCount(next?.count(for: type), large: usesLargeCounts)
        }
    }

    func resetLayout() {
        // Reopening preserves the query. Keep enough room for any retained results.
        setCounts(counts, reset: true)
    }

    func showOther(_ visible: Bool) { segments[FileTypeScope.other.rawValue].isHidden = !visible }

    func updateTheme(_ theme: LauncherTheme) {
        self.theme = theme
        updateSelection()
    }

    private func updateSelection() {
        for button in segments {
            let type = FileTypeScope(rawValue: button.tag)
            let selected = type.map(selection.contains) ?? false
            button.setAccessibilityRole(selection.count > 1 ? .checkBox : .radioButton)
            button.setAccessibilityValue(NSNumber(value: selected))
            button.update(selected: selected, tint: theme.brand)
        }
    }

    @objc private func choose(_ button: NSButton) {
        guard let type = FileTypeScope(rawValue: button.tag), selection != [type] else { return }
        select(type)
        onSelection?(type)
    }
}

final class FilterChip: NSButton {
    var onRemove: (() -> Void)?

    init(label: String) {
        super.init(frame: .zero)
        title = ""
        bezelStyle = .recessed
        isBordered = true
        font = .systemFont(ofSize: 10, weight: .medium)
        target = self; action = #selector(removeFilter)
        setAccessibilityLabel(label)
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ value: String?) {
        guard let value, !value.isEmpty else { isHidden = true; title = ""; return }
        title = value + "  ×"
        setAccessibilityValue(value)
        isHidden = false
    }

    @objc private func removeFilter() { onRemove?() }
}

extension NSEvent {
    var resultReturnModifiers: NSEvent.ModifierFlags? {
        guard type == .keyDown, charactersIgnoringModifiers == "\r" || charactersIgnoringModifiers == "\u{3}" else { return nil }
        let modifiers = modifierFlags.intersection([.command, .control, .option, .shift])
        return modifiers.isEmpty || modifiers == .shift ? modifiers : nil
    }
}

final class SearchPanel: NSPanel {
    var onCancel: (() -> Void)?
    var onKeyDown: ((NSEvent) -> Bool)?
    var onFocusChange: (() -> Void)?
    private var resizeTimer: Timer?
    private var resizeTarget: CGFloat?
    private var pointerOnScreen: NSPoint?
    private(set) var pointerMovedSinceTyping = false
    var previewPointer: NSPoint {
        convertPoint(fromScreen: pointerOnScreen ?? NSEvent.mouseLocation)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    @discardableResult
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let previous = firstResponder
        let accepted = super.makeFirstResponder(responder)
        if previous !== firstResponder { onFocusChange?() }
        return accepted
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() ?? orderOut(nil) }

    func trackPointer(in view: NSView) {
        acceptsMouseMovedEvents = true
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                            owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        pointerOnScreen = convertPoint(toScreen: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        pointerOnScreen = nil
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .rightMouseDragged:
            pointerOnScreen = convertPoint(toScreen: event.locationInWindow)
            pointerMovedSinceTyping = true
        default:
            break
        }
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }

    override func orderOut(_ sender: Any?) {
        pointerOnScreen = nil
        resetPreviewPointerIntent()
        super.orderOut(sender)
    }

    func resetPreviewPointerIntent() { pointerMovedSinceTyping = false }

    func resizeKeepingTop(to height: CGFloat) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduceMotion && resizeTarget == height { return }
        stopResizing()
        let startHeight = frame.height
        guard abs(startHeight - height) > 1 else { return }
        guard !reduceMotion else {
            setHeightKeepingTop(height)
            return
        }

        resizeTarget = height
        let duration = 0.19
        let start = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            guard self.isVisible else { self.stopResizing(); return }
            let progress = min(1, (ProcessInfo.processInfo.systemUptime - start) / duration)
            let remaining = 1 - progress
            self.setHeightKeepingTop(height + (startHeight - height) * remaining * remaining * remaining)
            if progress == 1 { self.stopResizing() }
        }
        resizeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stopResizing() {
        resizeTimer?.invalidate()
        resizeTimer = nil
        resizeTarget = nil
    }

    private func setHeightKeepingTop(_ height: CGFloat) {
        var nextFrame = frame
        nextFrame.origin.y = nextFrame.maxY - height
        nextFrame.size.height = height
        setFrame(nextFrame, display: true, animate: false)
    }
}

final class ResultRow: NSTableRowView {
    // Our selection fill stays the same when Quick Look becomes key.
    // Match the foreground to that fill instead of AppKit's focus state.
    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        guard isSelected else { return .normal }
        return effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .emphasized : .normal
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.23).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 2), xRadius: 9, yRadius: 9).fill()
    }
}

enum ResultIcon {
    // Reuse the search categories. Resolving file icons on disk would slow down scrolling.
    private static let symbols: [String: String] = {
        var names: [String: String] = [:]
        for kind in FileTypeScope.document.indexedKinds ?? [] { names[kind] = "doc.plaintext" }
        for kind in FileTypeScope.code.indexedKinds ?? [] { names[kind] = "chevron.left.forwardslash.chevron.right" }
        for kind in ["zip", "rar", "7z", "gz", "tar", "bz2", "xz"] { names[kind] = "doc.zipper" }
        for category in FileCategory.allCases {
            let symbol: String = switch category {
            case .pdf: "doc.richtext"
            case .word: "doc.text"
            case .spreadsheet: "tablecells"
            case .presentation: "rectangle.on.rectangle"
            case .image: "photo"
            case .video: "film"
            case .audio: "waveform"
            case .folder: "folder"
            }
            for kind in category.indexedKinds { names[kind] = symbol }
        }
        return names
    }()

    static func image(for kind: String, description: String? = nil) -> NSImage? {
        let name = symbols[kind.lowercased()] ?? "doc"
        return NSImage(systemSymbolName: name, accessibilityDescription: description)
            ?? NSImage(systemSymbolName: "doc", accessibilityDescription: description)
    }
}

final class ResultCell: NSTableCellView {
    let glyph = NSImageView()
    let filename = NSTextField(labelWithString: "")
    let location = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    let kind = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        glyph.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 24, weight: .regular)
        glyph.contentTintColor = NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark ? NSColor(calibratedRed: 0.67, green: 0.67, blue: 0.89, alpha: 1) : LauncherTheme.light.brand
        }
        filename.font = .systemFont(ofSize: 15, weight: .medium)
        filename.textColor = .labelColor
        location.font = .systemFont(ofSize: 11)
        location.textColor = .secondaryLabelColor
        location.lineBreakMode = .byTruncatingMiddle
        filename.lineBreakMode = .byTruncatingMiddle
        detail.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .right
        kind.font = .systemFont(ofSize: 10, weight: .medium)
        kind.textColor = .tertiaryLabelColor
        kind.alignment = .right
        for view in [glyph, filename, location, detail, kind] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            glyph.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), glyph.centerYAnchor.constraint(equalTo: centerYAnchor), glyph.widthAnchor.constraint(equalToConstant: 30), glyph.heightAnchor.constraint(equalToConstant: 32),
            filename.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: 13), filename.topAnchor.constraint(equalTo: topAnchor, constant: 12), filename.trailingAnchor.constraint(lessThanOrEqualTo: detail.leadingAnchor, constant: -12),
            location.leadingAnchor.constraint(equalTo: filename.leadingAnchor), location.topAnchor.constraint(equalTo: filename.bottomAnchor, constant: 5),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -17), detail.topAnchor.constraint(equalTo: filename.topAnchor), detail.widthAnchor.constraint(equalToConstant: 115),
            kind.trailingAnchor.constraint(equalTo: detail.trailingAnchor), kind.bottomAnchor.constraint(equalTo: location.bottomAnchor)
        ])
        // Leave the directory visible while the small type label occupies its
        // own trailing area, even with a long path.
        location.trailingAnchor.constraint(equalTo: kind.leadingAnchor, constant: -10).isActive = true
        kind.widthAnchor.constraint(equalToConstant: 50).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ entry: FileEntry, date: String) {
        filename.stringValue = entry.name
        let home = LocalFiles.userHome.path
        let parent = (entry.path as NSString).deletingLastPathComponent
        location.stringValue = parent == home ? "~" : parent.hasPrefix(home + "/") ? "~" + parent.dropFirst(home.count) : parent
        kind.stringValue = entry.kind == "文件夹" && L10n.language == .english ? "Folder" : entry.kind.uppercased()
        detail.stringValue = date
        glyph.image = ResultIcon.image(for: entry.kind, description: kind.stringValue)
        toolTip = entry.path
        filename.setAccessibilityLabel(entry.name)
        location.setAccessibilityLabel(entry.path)
    }

    func showApplication(_ entry: ApplicationEntry) {
        filename.stringValue = entry.name
        let home = LocalFiles.userHome.path
        let parent = (entry.path as NSString).deletingLastPathComponent
        location.stringValue = parent == home ? "~" : parent.hasPrefix(home + "/") ? "~" + parent.dropFirst(home.count) : parent
        kind.stringValue = "APP"
        detail.stringValue = L10n.text("应用")
        glyph.image = NSWorkspace.shared.icon(forFile: entry.path)
        glyph.imageScaling = .scaleProportionallyUpOrDown
        toolTip = entry.path
        filename.setAccessibilityLabel(entry.name)
        location.setAccessibilityLabel(entry.path)
    }
}
