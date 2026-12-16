import AppKit
import SearchCore

final class SearchFiltersView: NSView {
    private final class PaddedButton: NSButton {
        override var intrinsicContentSize: NSSize {
            NSSize(width: super.intrinsicContentSize.width + (L10n.language == .english ? 14 : 20), height: SearchFiltersView.controlHeight)
        }
    }

    private static let controlHeight: CGFloat = 26
    private static let rowSpacing: CGFloat = 8
    private static let fieldsHeight: CGFloat = 46
    private static let errorHeight: CGFloat = 16
    private static let panelInset: CGFloat = 6
    private static let contentInset: CGFloat = 12

    private let card = NSView()
    private var controlSurfaces: [NSView] = []
    private var theme: LauncherTheme = .dark
    private let basis = LauncherDropdown(label: L10n.text("日期依据"), titles: ["修改时间", "创建时间"].map(L10n.text))
    private let period = LauncherDropdown(label: L10n.text("日期范围"), titles: SearchFiltersView.periods.map(L10n.text))
    private let start = NSDatePicker()
    private let end = NSDatePicker()
    private let dateRange = NSStackView()
    private let minimum = NSTextField()
    private let maximum = NSTextField()
    private let extensions = NSTextField()
    private let error = NSTextField(labelWithString: "")
    private let apply = PaddedButton(title: L10n.text("应用筛选"), target: nil, action: nil)
    private var typeButtons: [(FileTypeScope, NSButton)] = []
    private static let periods = ["不限", "最近 7 天", "最近 30 天", "自定义"]
    var onApply: ((FileSearchFilters) -> Void)?
    var onLayoutChange: (() -> Void)?

    var height: CGFloat {
        let base = Self.fieldsHeight + Self.controlHeight + Self.rowSpacing
            + (Self.panelInset + Self.contentInset) * 2
        return base + (dateRange.isHidden ? 0 : Self.controlHeight + Self.rowSpacing)
            + (error.isHidden ? 0 : Self.errorHeight + Self.rowSpacing)
    }

    init() {
        super.init(frame: .zero)
        period.onSelection = { [weak self] in self?.periodChanged() }

        let basisSurface = surface(for: basis, padding: 0)
        let periodSurface = surface(for: period, padding: 0)
        basisSurface.widthAnchor.constraint(equalToConstant: 107).isActive = true
        periodSurface.widthAnchor.constraint(equalToConstant: 121).isActive = true
        let date = horizontal([basisSurface, periodSurface])
        let minSize = inputSurface(minimum, label: "最小 MB", placeholder: "最小")
        let maxSize = inputSurface(maximum, label: "最大 MB", placeholder: "最大")
        minSize.widthAnchor.constraint(equalToConstant: 76).isActive = true
        maxSize.widthAnchor.constraint(equalToConstant: 76).isActive = true
        let size = horizontal([minSize, caption("–"), maxSize])
        let extensionGroup = fieldGroup(L10n.text("扩展名"), control: inputSurface(extensions, label: "例如 pdf, xlsx"))
        let fields = horizontal([
            fieldGroup(L10n.text("日期"), control: date),
            fieldGroup(L10n.text("文件大小") + " (MB)", control: size),
            extensionGroup
        ], spacing: 16)
        extensionGroup.trailingAnchor.constraint(equalTo: fields.trailingAnchor).isActive = true

        dateRange.orientation = .horizontal
        dateRange.alignment = .centerY
        dateRange.spacing = 8
        dateRange.addArrangedSubview(start)
        dateRange.addArrangedSubview(caption("–"))
        dateRange.addArrangedSubview(end)
        for (picker, label) in [(start, "开始日期"), (end, "结束日期")] {
            picker.datePickerStyle = .textFieldAndStepper
            picker.datePickerElements = .yearMonthDay
            picker.locale = L10n.locale
            picker.dateValue = Date()
            picker.setAccessibilityLabel(L10n.text(label))
        }
        dateRange.heightAnchor.constraint(equalToConstant: Self.controlHeight).isActive = true
        dateRange.isHidden = true

        let typeLabel = caption(L10n.text("文件类型"))
        let types = horizontal([typeLabel])
        types.setCustomSpacing(12, after: typeLabel)
        for type in FileTypeScope.allCases where type != .all {
            let button = PaddedButton(title: L10n.text(type.title), target: self, action: #selector(typeChanged(_:)))
            button.setButtonType(.toggle)
            button.setAccessibilityRole(.checkBox)
            style(button)
            typeButtons.append((type, button))
            types.addArrangedSubview(button)
        }

        error.textColor = .systemRed
        error.font = .systemFont(ofSize: 11)
        error.heightAnchor.constraint(equalToConstant: Self.errorHeight).isActive = true
        error.isHidden = true
        let clear = NSButton(title: L10n.text("清除筛选"), target: self, action: #selector(clearFilters))
        clear.isBordered = false
        clear.font = .systemFont(ofSize: 12, weight: .medium)
        clear.contentTintColor = .secondaryLabelColor
        clear.setContentHuggingPriority(.required, for: .horizontal)
        apply.target = self
        apply.action = #selector(applyFilters)
        style(apply)
        types.addArrangedSubview(NSView())
        types.addArrangedSubview(clear)
        types.setCustomSpacing(10, after: clear)
        types.addArrangedSubview(apply)
        types.heightAnchor.constraint(equalToConstant: Self.controlHeight).isActive = true
        apply.setContentCompressionResistancePriority(.required, for: .horizontal)

        let content = NSStackView(views: [fields, dateRange, types, error])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = Self.rowSpacing
        for view in [fields, types] {
            view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }

        card.wantsLayer = true
        card.layer?.cornerRadius = 11
        card.layer?.borderWidth = 1
        addSubview(card)
        card.addSubview(content)
        pin(card, in: self, horizontal: 20, vertical: Self.panelInset)
        pin(content, in: card, horizontal: 14, vertical: Self.contentInset)
        updateTheme(theme)
    }

    private func pin(_ child: NSView, in parent: NSView, horizontal: CGFloat, vertical: CGFloat) {
        child.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: horizontal),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -horizontal),
            child.topAnchor.constraint(equalTo: parent.topAnchor, constant: vertical),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -vertical)
        ])
    }

    private func horizontal(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = spacing
        return row
    }

    private func caption(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }

    private func fieldGroup(_ title: String, control: NSView) -> NSStackView {
        let group = NSStackView(views: [caption(title), control])
        group.orientation = .vertical
        group.alignment = .leading
        group.spacing = 4
        group.heightAnchor.constraint(equalToConstant: Self.fieldsHeight).isActive = true
        control.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        return group
    }

    private func inputSurface(_ field: NSTextField, label: String, placeholder: String? = nil) -> NSView {
        field.placeholderString = L10n.text(placeholder ?? label)
        field.setAccessibilityLabel(L10n.text(label))
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.font = .systemFont(ofSize: 12)
        return surface(for: field, padding: 8)
    }

    private func surface(for control: NSView, padding: CGFloat) -> NSView {
        let surface = NSView()
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 6
        surface.layer?.borderWidth = 1
        surface.heightAnchor.constraint(equalToConstant: Self.controlHeight).isActive = true
        surface.addSubview(control)
        control.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: padding),
            control.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -padding),
            control.centerYAnchor.constraint(equalTo: surface.centerYAnchor)
        ])
        if control is NSButton {
            control.heightAnchor.constraint(equalTo: surface.heightAnchor).isActive = true
        }
        controlSurfaces.append(surface)
        return surface
    }

    private func style(_ button: NSButton) {
        button.isBordered = false
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
    }

    func updateTheme(_ theme: LauncherTheme) {
        self.theme = theme
        let dark = theme == .dark
        let ink: NSColor = dark ? .white : .black
        let line = ink.withAlphaComponent(dark ? 0.12 : 0.10)
        card.layer?.backgroundColor = theme.background.blended(withFraction: dark ? 0.045 : 0.055, of: theme.brand)?.cgColor
        card.layer?.borderColor = line.cgColor
        let surface = (dark ? NSColor.white.withAlphaComponent(0.05) : .white.withAlphaComponent(0.75)).cgColor
        for view in controlSurfaces {
            view.layer?.borderColor = line.cgColor
            view.layer?.backgroundColor = surface
        }
        apply.layer?.backgroundColor = theme.brand.cgColor
        apply.contentTintColor = dark ? theme.background : .white
        for (_, button) in typeButtons { typeChanged(button) }
    }

    @objc private func typeChanged(_ button: NSButton) {
        let selected = button.state == .on
        button.setAccessibilityValue(selected ? 1 : 0)
        button.contentTintColor = selected ? theme.brand : .labelColor
        button.layer?.backgroundColor = selected
            ? theme.brand.withAlphaComponent(theme == .dark ? 0.19 : 0.12).cgColor
            : NSColor.clear.cgColor
        button.layer?.borderWidth = 1
        button.layer?.borderColor = selected ? theme.brand.withAlphaComponent(0.5).cgColor : theme.border.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func load(_ filters: FileSearchFilters, category: FileTypeScope) {
        let date = filters.date
        basis.selectItem(at: date?.basis == .created ? 1 : 0)
        let selected = date.map { Self.periods.firstIndex(of: $0.phrase) ?? 3 } ?? 0
        period.selectItem(at: selected)
        start.dateValue = date?.start ?? Date()
        end.dateValue = date.map { $0.end.addingTimeInterval(-1) } ?? Date()
        minimum.stringValue = filters.minimumBytes.map { String(Double($0) / 1_000_000) } ?? ""
        maximum.stringValue = filters.maximumBytes.map { String(Double($0) / 1_000_000) } ?? ""
        extensions.stringValue = filters.extensions.sorted().joined(separator: ", ")
        let selectedTypes = category == .all ? filters.types : [category]
        for (type, button) in typeButtons {
            button.state = selectedTypes.contains(type) ? .on : .off
            typeChanged(button)
        }
        error.isHidden = true
        periodChanged()
    }

    private func periodChanged() {
        dateRange.isHidden = period.indexOfSelectedItem != 3
        onLayoutChange?()
    }

    @objc private func clearFilters() { onApply?(.init()) }

    @objc private func applyFilters() {
        var filters = FileSearchFilters()
        do {
            filters.minimumBytes = try bytes(from: minimum.stringValue)
            filters.maximumBytes = try bytes(from: maximum.stringValue)
        } catch {
            showError("请输入有效的文件大小")
            return
        }
        if let minimum = filters.minimumBytes, let maximum = filters.maximumBytes, minimum > maximum {
            showError("最小大小不能超过最大大小")
            return
        }
        let index = period.indexOfSelectedItem
        if index > 0 {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: Date())
            let first = index == 3 ? calendar.startOfDay(for: start.dateValue)
                : calendar.date(byAdding: .day, value: index == 1 ? -6 : -29, to: today) ?? today
            let last = index == 3 ? calendar.startOfDay(for: end.dateValue) : today
            guard first <= last, let afterLast = calendar.date(byAdding: .day, value: 1, to: last) else {
                showError("开始日期不能晚于结束日期")
                return
            }
            filters.date = FileDateFilter(basis: basis.indexOfSelectedItem == 1 ? .created : .modified,
                                          start: first, end: afterLast, phrase: Self.periods[index],
                                          recentDays: index == 3 ? nil : index == 1 ? 7 : 30)
        }
        filters.extensions = FileSearchFilters.parseExtensions(extensions.stringValue)
        filters.types = Set(typeButtons.compactMap { $0.1.state == .on ? $0.0 : nil })
        onApply?(filters)
    }

    private func bytes(from raw: String) throws -> Int64? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return nil }
        guard let megabytes = Double(value), megabytes.isFinite, megabytes >= 0,
              let bytes = Int64(exactly: (megabytes * 1_000_000).rounded()) else { throw CocoaError(.formatting) }
        return bytes
    }

    private func showError(_ message: String) {
        error.stringValue = L10n.text(message)
        error.isHidden = false
        onLayoutChange?()
    }
}

final class DirectorySuggestionsView: NSStackView {
    private var paths: [String] = []
    private var buttons: [NSButton] = []
    private var selected = 0
    var onChoose: ((String) -> Void)?
    var height: CGFloat { CGFloat(paths.count) * 27 + 8 }
    var hasItems: Bool { !paths.isEmpty }

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        edgeInsets = NSEdgeInsets(top: 4, left: 22, bottom: 4, right: 22)
        setAccessibilityLabel(L10n.text("目录候选"))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ paths: [String]) {
        guard self.paths != paths else { return }
        self.paths = paths; selected = 0
        for view in arrangedSubviews { removeArrangedSubview(view); view.removeFromSuperview() }
        buttons = paths.enumerated().map { index, path in
            let button = NSButton(title: (path as NSString).abbreviatingWithTildeInPath,
                                  target: self, action: #selector(choose(_:)))
            button.tag = index
            button.alignment = .left
            button.font = .systemFont(ofSize: 12)
            button.heightAnchor.constraint(equalToConstant: 27).isActive = true
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addArrangedSubview(button)
            button.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -44).isActive = true
            return button
        }
        updateSelection()
    }

    func move(_ amount: Int) {
        guard hasItems else { return }
        selected = (selected + amount + paths.count) % paths.count
        updateSelection()
    }

    func chooseSelected() { if hasItems { onChoose?(paths[selected]) } }

    private func updateSelection() {
        for (index, button) in buttons.enumerated() {
            button.bezelStyle = index == selected ? .recessed : .inline
        }
    }

    @objc private func choose(_ button: NSButton) {
        guard buttons.indices.contains(button.tag), buttons[button.tag] === button else { return }
        onChoose?(paths[button.tag])
    }
}
