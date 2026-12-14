import AppKit
import SearchCore
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSWindowDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate {
    let database: IndexDatabase?
    let databaseError: String?
    let index: FileIndex
    private var launcherWidth: CGFloat = 780
    let panel = SearchPanel(contentRect: NSRect(x: 0, y: 0, width: 780, height: 210), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let field = NSTextField()
    let scope = LauncherDropdown(label: L10n.text("搜索范围"), titles: [L10n.format("目录：%@", L10n.text("下载"))])
    let sort = LauncherDropdown(label: L10n.text("排序方式"), titles: AppDelegate.orderTitles)
    let logo = NSImageView(image: Branding.mark())
    let direction = NSButton()
    private let indexProgress = NSProgressIndicator()
    private let indexProgressLabel = NSTextField(labelWithString: "")
    private let indexProgressRow = NSStackView()
    private let authorize = NSButton()
    private let authorizationRow = NSView()
    private let authorizationRowHeight: CGFloat = 68
    private let fileControls = NSStackView()
    let typeChip = FilterChip(label: L10n.text("文件类型筛选"))
    let dateChip = FilterChip(label: L10n.text("日期筛选"))
    let folderChip = FilterChip(label: L10n.text("目录筛选"))
    private let typePicker = FileTypePicker()
    private let filterButton = NSButton()
    private let advancedChip = FilterChip(label: L10n.text("精细筛选"))
    private let filtersView = SearchFiltersView()
    private let suggestionsView = DirectorySuggestionsView()
    private var filtersHeight: NSLayoutConstraint?
    private var suggestionsHeight: NSLayoutConstraint?
    private var searchFilters = FileSearchFilters()
    private var rootScopePath: String?
    private var selectedFolderPath: String?
    private let suggestionQueue = DispatchQueue(label: "filesight.directory-suggestions", qos: .userInitiated)
    private var pendingSuggestions: DispatchWorkItem?
    private var suggestionRequest = 0
    private var firstPagePending = false
    private var awaitingReplacement = false
    private let filterChips = NSStackView()
    private let filterChipsHeight: CGFloat = 28
    private let filterToolbarHeight: CGFloat = 48
    private var fileTypeScope: FileTypeScope = .all
    private var previewPanel: FilePreviewPanel?
    private var pendingPreviewPath: String?
    private var restoreResultFocus = false
    private static let excludedFoldersKey = "excludedSearchFolderNames"
    private var excludedFolders = ParsedSearchQuery.cleanFolderNames(
        UserDefaults.standard.stringArray(forKey: AppDelegate.excludedFoldersKey) ?? []
    )
    let summary = NSTextField(labelWithString: "")
    private let showAllMatches = NSButton()
    private let previewHint = NSTextField(labelWithString: "")
    private var previewMenuItem: NSMenuItem?
    let countRow = NSStackView()
    let table = NSTableView()
    private let previewGrid = PreviewGrid()
    private let resultMode = ResultModeControl()
    private let savedSearchButton = NSButton()
    private lazy var savedSearches = SavedSearchStore.load()
    private var namingSavedSearch = false
    private var showsPreviewGrid = false
    let results = NSScrollView()
    let more = NSButton(title: L10n.text("继续显示"), target: nil, action: nil)
    let body = NSView()
    let hotkey = LauncherHotKey()
    var statusItem: NSStatusItem!
    var activeShortcut: LauncherShortcut?
    private var fileResultAction = FileResultAction(rawValue: UserDefaults.standard.integer(forKey: FileResultAction.preferenceKey)) ?? .reveal
    private var previewShortcut: LauncherShortcut = {
        let saved = UserDefaults.standard.data(forKey: LauncherShortcut.previewPreferenceKey)
            .flatMap { try? JSONDecoder().decode(LauncherShortcut.self, from: $0) }
        return saved.flatMap { $0.isValidForPreview ? $0 : nil } ?? .defaultPreview
    }()
    var editingShortcut = false
    var settings: SettingsWindow?
    private static let onboardingKey = "filesight.onboarding-completed"
    private var needsOnboarding = false
    private var onboarding: OnboardingWindow?
    private var onboardingStartedIndex = false
    let downloads = LocalFiles.userHome.appendingPathComponent("Downloads", isDirectory: true)
    var roots: [ScanRoot] = []
    var activeDirectoryAccess: [URL] = []
    var rows: [LauncherResult] = []
    var applications: [ApplicationEntry] = []
    lazy var applicationCatalog = ApplicationCatalogMonitor { [weak self] in self?.applyApplicationCatalog($0) }
    var visibleApplications: [ApplicationEntry] = []
    var totalMatches = 0
    var order = SearchOrder.relevance
    var ascending = true
    var limit = 100
    var timer: Timer?
    var pending: DispatchWorkItem?
    var token = SearchCancellation()
    private let indexQueue = DispatchQueue(label: "filesight.index-changes", qos: .userInitiated)
    private var scanGeneration = 0
    private var preparingIndex = false
    var searchBusy = false
    var pollInFlight = false
    private var appliedRevision: SearchRevision?
    var lastAutomatic = Date.distantPast
    var lastPanelPresentationMilliseconds: Double = 0
    var lastDatabaseSearchMilliseconds: Double = 0
    var lastDatabaseCountMilliseconds: Double = 0
    var panelTransition = 0
    var panelRequestedVisible = false
    var hotkeyEventCount = 0
    var hotkeyShowCount = 0
    var hotkeyHideCount = 0
    let searchQueue = DispatchQueue(label: "qianliyan.quick-search", qos: .userInitiated)
    let formatter: DateFormatter = {
        let f = DateFormatter(); f.locale = L10n.locale; f.dateFormat = "yyyy/MM/dd HH:mm"; return f
    }()
    static let visibleOrders: [SearchOrder] = [.relevance, .modified, .created, .kind, .size]
    static let orderTitles = [L10n.text("名称优先"), L10n.text("修改时间"), L10n.text("创建时间"), L10n.text("文件类型"), L10n.text("文件大小")]
    var theme = LauncherTheme(rawValue: UserDefaults.standard.integer(forKey: LauncherTheme.preferenceKey)) ?? .dark

    override init() {
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
                .appendingPathComponent("FileSight", isDirectory: true)
            let loaded = try IndexDatabase.openRecovering(url: base.appendingPathComponent("metadata.sqlite3"))
            database = loaded; databaseError = nil; index = FileIndex(database: loaded)
        } catch {
            database = nil; databaseError = error.localizedDescription; index = FileIndex()
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        restoreDirectoryAuthorization()
        buildApplicationMenu()
        buildPanel()
        buildStatusItem()
        hotkey.action = { [weak self] eventTime in
            guard let self, !self.editingShortcut else { return }
            self.togglePanelFromHotKey(eventTime: eventTime)
        }
        let preferred = LauncherShortcut.preferredLauncher
        if hotkey.register(preferred) { activeShortcut = preferred }
        applicationCatalog.refreshIfStale()
        let defaults = UserDefaults.standard
        let alreadyConfigured = !roots.isEmpty || [LauncherTheme.preferenceKey, LauncherShortcut.preferenceKey,
            AppLanguage.preferenceKey, Self.excludedFoldersKey].contains { defaults.object(forKey: $0) != nil }
        needsOnboarding = defaults.object(forKey: Self.onboardingKey) == nil
            ? !alreadyConfigured : !defaults.bool(forKey: Self.onboardingKey)
        defaults.set(!needsOnboarding, forKey: Self.onboardingKey)
        if !LoginLaunch.isLoginEvent { showPanel() }
        if !needsOnboarding { startIndex(forceRebuild: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.65, repeats: true) { [weak self] _ in self?.pollIndex() }
    }

    private func showOnboarding() {
        if onboarding == nil {
            let window = OnboardingWindow(theme: theme, home: LocalFiles.userHome, roots: roots, shortcut: activeShortcut)
            window.onShortcut = { [weak self] in self?.saveShortcut($0) ?? false }
            window.onRecording = { [weak self] in self?.setShortcutRecording($0) }
            window.onApply = { [weak self] selected, retry in
                guard let self else { return false }
                let changed = selected.map(\.path) != self.roots.map(\.path)
                guard changed || retry || !self.onboardingStartedIndex else { return true }
                do {
                    if changed || retry {
                        try self.replaceDirectoryRoots(selected)
                        DirectoryAuthorizationStore.save(selected)
                    }
                    self.rootScopePath = nil
                    self.onboardingStartedIndex = true
                    self.startIndex(forceRebuild: retry)
                    return true
                } catch { return false }
            }
            window.onFinish = { [weak self] in
                guard let self else { return }
                UserDefaults.standard.set(true, forKey: Self.onboardingKey)
                self.needsOnboarding = false
                self.onboarding?.close()
                self.onboarding = nil
                self.showPanel()
                if !self.onboardingStartedIndex { self.startIndex(forceRebuild: false) }
            }
            onboarding = window
        }
        onboarding?.present()
        updateOnboardingProgress()
    }

    private func updateOnboardingProgress() {
        guard onboardingStartedIndex, let onboarding, onboarding.window?.isVisible == true else { return }
        onboarding.updateIndex(preparingIndex ? .init() : index.initialBuildStatus())
    }

    func restoreDirectoryAuthorization() {
        let restored = DirectoryAuthorizationStore.restore()
        do {
            try replaceDirectoryRoots(restored)
        } catch {
            DirectoryAuthorizationStore.clear()
            indexQueue.async { [database] in try? database?.clearAll() }
            roots = []
        }
        let downloadsPath = FileIndex.canonicalRoot(downloads).path
        rootScopePath = roots.first(where: { $0.path == downloadsPath })?.path
    }

    func replaceDirectoryRoots(_ nextRoots: [ScanRoot]) throws {
        var nextAccess: [URL] = []
        do {
            for root in nextRoots { nextAccess.append(try root.startAccessing()) }
        } catch {
            nextAccess.forEach { $0.stopAccessingSecurityScopedResource() }
            throw error
        }
        previewPanel?.close()
        PreviewCard.clearThumbnails()
        indexQueue.async { [index] in index.stop() }
        activeDirectoryAccess.forEach { $0.stopAccessingSecurityScopedResource() }
        activeDirectoryAccess = nextAccess
        roots = nextRoots
    }

    func applicationWillTerminate(_ notification: Notification) {
        token.cancel()
        indexQueue.sync { index.stop() }
        activeDirectoryAccess.forEach { $0.stopAccessingSecurityScopedResource() }
        activeDirectoryAccess = []
    }

    func applicationDidResignActive(_ notification: Notification) {
        // AppKit hides a panel asynchronously. Keep visibility under one state
        // machine so the next hotkey cannot observe a stale visible state.
        if panelRequestedVisible && !namingSavedSearch { dismissPanel() }
    }

    func applyApplicationCatalog(_ found: [ApplicationEntry]) {
        let previous = applications
        applications = found
        let query = searchInput
        guard !query.isEmpty, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        let parsed = parseSearch()
        let queries = parsed.applicationQueries
        let exact = ApplicationCatalog.search(found, queries: queries)
        let previousExact = ApplicationCatalog.search(previous, queries: queries)
        guard exact != previousExact || (exact.isEmpty &&
            ApplicationSearch.spellingFallback(found, queries: queries) != ApplicationSearch.spellingFallback(previous, queries: queries)) else { return }
        requestSearch(resetLimit: false)
    }

    func buildApplicationMenu() {
        let main = NSMenu()
        let root = NSMenuItem(); root.submenu = NSMenu(title: L10n.text("千里眼")); main.addItem(root)
        root.submenu?.addItem(withTitle: L10n.settingsTitle, action: #selector(showSettings), keyEquivalent: "").target = self
        root.submenu?.addItem(withTitle: L10n.text("退出千里眼"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        let editItem = NSMenuItem(); let edit = NSMenu(title: L10n.text("编辑")); editItem.submenu = edit; main.addItem(editItem)
        for (title, action, key) in [(L10n.text("剪切"), #selector(NSText.cut(_:)), "x"), (L10n.text("复制"), #selector(NSText.copy(_:)), "c"), (L10n.text("粘贴"), #selector(NSText.paste(_:)), "v"), (L10n.text("全选"), #selector(NSText.selectAll(_:)), "a")] { edit.addItem(withTitle: title, action: action, keyEquivalent: key) }
        let searchItem = NSMenuItem(); let menu = NSMenu(title: L10n.text("搜索")); searchItem.submenu = menu; main.addItem(searchItem)
        menu.addItem(withTitle: L10n.text("呼出搜索"), action: #selector(showPanel), keyEquivalent: "f").target = self
        menu.addItem(withTitle: L10n.text("刷新索引"), action: #selector(rescan), keyEquivalent: "r").target = self
        let copy = menu.addItem(withTitle: L10n.text("复制完整路径"), action: #selector(copyPath), keyEquivalent: "c"); copy.keyEquivalentModifierMask = [.command, .shift]; copy.target = self
        let previewItem = menu.addItem(withTitle: L10n.text("快速查看"), action: #selector(previewSelected),
                                       keyEquivalent: previewShortcut.matches(LauncherShortcut.defaultPreview) ? "y" : "")
        previewItem.target = self
        previewMenuItem = previewItem
        NSApp.mainMenu = main
    }

    func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = Branding.mark()
            button.image?.isTemplate = true
            button.setAccessibilityLabel(L10n.text("千里眼菜单栏"))
        }
        let menu = NSMenu()
        menu.addItem(withTitle: L10n.text("呼出搜索"), action: #selector(showPanel), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.settingsTitle, action: #selector(showSettings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.text("退出千里眼"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "").target = NSApp
        menu.delegate = self
        statusItem.menu = menu
    }

    func configure(_ button: NSButton, title: String, action: Selector) {
        button.title = title; button.target = self; button.action = action
        button.bezelStyle = .inline
        button.font = .systemFont(ofSize: 11, weight: .medium)
    }

    func buildPanel() {
        panel.title = L10n.text("千里眼 · 快速搜索")
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.cancelSearch() }
        panel.onKeyDown = { [weak self] event in self?.handleSearchKey(event) ?? false }
        panel.onFocusChange = { [weak self] in self?.updatePreviewHint() }
        panel.isFloatingPanel = true; panel.level = .floating
        // Automatic hiding would create a second, asynchronous source of truth.
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        let effect = NSView()
        effect.wantsLayer = true; effect.layer?.cornerRadius = 19; effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        panel.contentView = effect
        panel.trackPointer(in: effect)
        let top = NSView()
        logo.imageScaling = .scaleProportionallyUpOrDown
        field.isBezeled = false; field.drawsBackground = false; field.focusRingType = .none
        field.font = .systemFont(ofSize: 27, weight: .regular); field.textColor = .labelColor
        field.placeholderAttributedString = NSAttributedString(string: L10n.text("搜索 App 或本地文件…"), attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 27, weight: .regular)])
        field.delegate = self; field.setAccessibilityLabel(L10n.text("搜索 App 或文件名"))
        resultMode.onSelection = { [weak self] in self?.resultModeChanged() }
        savedSearchButton.image = NSImage(systemSymbolName: "bookmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        savedSearchButton.title = ""
        savedSearchButton.isBordered = false
        savedSearchButton.imagePosition = .imageOnly
        savedSearchButton.target = self
        savedSearchButton.action = #selector(showSavedSearches)
        savedSearchButton.toolTip = L10n.text("已保存的搜索")
        savedSearchButton.setAccessibilityLabel(L10n.text("已保存的搜索"))
        for view in [logo, field, savedSearchButton, resultMode] { top.addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            logo.leadingAnchor.constraint(equalTo: top.leadingAnchor, constant: 24), logo.centerYAnchor.constraint(equalTo: top.centerYAnchor), logo.widthAnchor.constraint(equalToConstant: 34), logo.heightAnchor.constraint(equalTo: logo.widthAnchor),
            field.leadingAnchor.constraint(equalTo: logo.trailingAnchor, constant: 13), field.centerYAnchor.constraint(equalTo: top.centerYAnchor, constant: 3), field.trailingAnchor.constraint(equalTo: savedSearchButton.leadingAnchor, constant: -10), field.heightAnchor.constraint(equalToConstant: 40),
            savedSearchButton.trailingAnchor.constraint(equalTo: resultMode.leadingAnchor, constant: -8),
            savedSearchButton.centerYAnchor.constraint(equalTo: top.centerYAnchor),
            savedSearchButton.widthAnchor.constraint(equalToConstant: 28),
            savedSearchButton.heightAnchor.constraint(equalToConstant: 26),
            resultMode.trailingAnchor.constraint(equalTo: top.trailingAnchor, constant: -24),
            resultMode.centerYAnchor.constraint(equalTo: top.centerYAnchor)
        ])
        top.heightAnchor.constraint(equalToConstant: 72).isActive = true
        scope.onSelection = { [weak self] in self?.scopeChanged() }
        refreshScopeMenu()
        scope.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        scope.cell?.lineBreakMode = .byTruncatingMiddle
        sort.onSelection = { [weak self] in self?.sortChanged() }
        configure(direction, title: "", action: #selector(toggleDirection))
        updateDirection()
        configure(authorize, title: L10n.text("授权目录…"), action: #selector(chooseFolders))
        authorize.font = .systemFont(ofSize: 14, weight: .semibold)
        authorize.isBordered = false
        authorize.wantsLayer = true
        authorize.layer?.cornerRadius = 9
        authorize.image = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        authorize.imagePosition = .imageLeading
        authorize.imageHugsTitle = true
        authorizationRow.addSubview(authorize)
        authorize.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            authorizationRow.heightAnchor.constraint(equalToConstant: authorizationRowHeight),
            authorize.centerXAnchor.constraint(equalTo: authorizationRow.centerXAnchor),
            authorize.centerYAnchor.constraint(equalTo: authorizationRow.centerYAnchor),
            authorize.widthAnchor.constraint(equalToConstant: 168),
            authorize.heightAnchor.constraint(equalToConstant: 36)
        ])
        authorizationRow.isHidden = !roots.isEmpty
        configure(filterButton, title: L10n.text("筛选"), action: #selector(toggleAdvancedFilters))
        filterButton.isBordered = false
        filterButton.font = sort.font
        filterButton.contentTintColor = .secondaryLabelColor
        filterButton.setAccessibilityLabel(L10n.text("精细筛选"))
        filtersView.onApply = { [weak self] in self?.applyAdvancedFilters($0) }
        filtersView.onLayoutChange = { [weak self] in self?.resizeRefinements() }
        filtersView.isHidden = true
        filtersHeight = filtersView.heightAnchor.constraint(equalToConstant: filtersView.height)
        filtersHeight?.isActive = true
        suggestionsView.onChoose = { [weak self] path in self?.chooseDirectoryCandidate(path) }
        suggestionsView.isHidden = true
        suggestionsHeight = suggestionsView.heightAnchor.constraint(equalToConstant: suggestionsView.height)
        suggestionsHeight?.isActive = true
        typeChip.onRemove = { [weak self] in self?.removeTypeFilter() }
        dateChip.onRemove = { [weak self] in self?.removeDateFilter() }
        folderChip.onRemove = { [weak self] in
            guard let self else { return }
            self.selectedFolderPath = nil
            self.field.stringValue = ParsedSearchQuery.parse(self.field.stringValue).withoutFolder
            self.requestSearch(resetLimit: true)
        }
        advancedChip.onRemove = { [weak self] in self?.applyAdvancedFilters(.init()) }
        typePicker.onSelection = { [weak self] type in self?.fileTypeChanged(to: type) }
        let controls = NSStackView(views: [scope, typePicker, NSView(), filterButton, sort, direction])
        controls.spacing = 8
        controls.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 0, right: 20)
        controls.alignment = .centerY
        controls.heightAnchor.constraint(equalToConstant: filterToolbarHeight).isActive = true
        // Measure with all categories present, so Other appearing does not
        // resize the window or compress the directory dropdown mid-search.
        let scopeWidth = min(max(scope.intrinsicContentSize.width, L10n.language == .english ? 126 : 80), 144)
        scope.widthAnchor.constraint(equalToConstant: scopeWidth).isActive = true
        // Budget two points per segment for the direction arrow in compact sorting.
        let countAllowance = typePicker.maximumWidth - typePicker.fittingSize.width
        launcherWidth = max(launcherWidth, ceil(controls.fittingSize.width + countAllowance + 16))
        typePicker.showOther(false)
        filterChips.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 0, right: 20)
        filterChips.spacing = 8
        filterChips.alignment = .centerY
        filterChips.detachesHiddenViews = true
        for view in [typeChip, dateChip, folderChip, advancedChip, NSView()] { filterChips.addArrangedSubview(view) }
        filterChips.heightAnchor.constraint(equalToConstant: filterChipsHeight).isActive = true
        filterChips.isHidden = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result")); table.addTableColumn(column)
        table.style = .plain
        table.headerView = nil; table.rowHeight = 66; table.intercellSpacing = .zero
        table.backgroundColor = .clear; table.selectionHighlightStyle = .regular; table.focusRingType = .none
        table.dataSource = self; table.delegate = self; table.target = self; table.doubleAction = #selector(tableDoubleClick)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let actions = NSMenu()
        actions.addItem(withTitle: L10n.text("直接打开"), action: #selector(openContextResult(_:)), keyEquivalent: "").target = self
        actions.addItem(withTitle: L10n.text("在访达中显示"), action: #selector(revealContextResult(_:)), keyEquivalent: "").target = self
        actions.addItem(withTitle: L10n.text("快速查看"), action: #selector(previewContextResult(_:)), keyEquivalent: "").target = self
        actions.addItem(withTitle: L10n.text("在此文件夹中搜索"), action: #selector(searchInFolder(_:)), keyEquivalent: "").target = self
        actions.addItem(withTitle: L10n.text("复制完整路径"), action: #selector(copyContextPath(_:)), keyEquivalent: "").target = self
        actions.delegate = self; table.menu = actions; previewGrid.menu = actions
        previewGrid.configureLayout()
        previewGrid.autoresizingMask = [.width]
        previewGrid.backgroundColors = [.clear]
        previewGrid.isSelectable = true
        previewGrid.dataSource = self
        previewGrid.delegate = self
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        previewGrid.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([], forLocal: true)
        previewGrid.setDraggingSourceOperationMask([], forLocal: true)
        previewGrid.setAccessibilityLabel(L10n.text("搜索结果预览"))
        previewGrid.register(PreviewCard.self, forItemWithIdentifier: PreviewCard.identifier)
        previewGrid.onOpen = { [weak self] in self?.performSelected() }
        results.documentView = table; results.drawsBackground = false; results.hasVerticalScroller = true; results.autohidesScrollers = true
        results.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(resultViewportChanged(_:)),
                                               name: NSView.frameDidChangeNotification, object: results.contentView)
        results.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(results)
        NSLayoutConstraint.activate([
            results.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 10), results.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -10), results.topAnchor.constraint(equalTo: body.topAnchor, constant: 5), results.bottomAnchor.constraint(equalTo: body.bottomAnchor)
        ])
        configure(more, title: L10n.text("再显示 100 项"), action: #selector(showMore))
        more.isHidden = true
        configure(showAllMatches, title: "", action: #selector(showAllCategories))
        showAllMatches.isBordered = false
        showAllMatches.isHidden = true
        summary.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); summary.textColor = .secondaryLabelColor
        previewHint.font = .systemFont(ofSize: 11)
        previewHint.textColor = .secondaryLabelColor
        previewHint.isHidden = true
        indexProgress.style = .bar
        indexProgress.isIndeterminate = true
        indexProgress.controlSize = .small
        indexProgress.widthAnchor.constraint(equalToConstant: 74).isActive = true
        indexProgressLabel.font = summary.font
        indexProgressLabel.textColor = .secondaryLabelColor
        indexProgressLabel.lineBreakMode = .byTruncatingTail
        indexProgressRow.addArrangedSubview(indexProgress)
        indexProgressRow.addArrangedSubview(indexProgressLabel)
        indexProgressRow.spacing = 8
        indexProgressRow.alignment = .centerY
        indexProgressRow.isHidden = true
        countRow.spacing = 12
        countRow.alignment = .centerY
        for view in [summary, showAllMatches, previewHint, NSView(), indexProgressRow, more] { countRow.addArrangedSubview(view) }
        countRow.edgeInsets = NSEdgeInsets(top: 0, left: 23, bottom: 0, right: 22)
        countRow.heightAnchor.constraint(equalToConstant: 29).isActive = true
        fileControls.orientation = .vertical
        fileControls.alignment = .leading
        fileControls.spacing = 0
        fileControls.isHidden = roots.isEmpty
        for view in [controls, filtersView, filterChips] {
            fileControls.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: fileControls.widthAnchor).isActive = true
        }
        let stack = NSStackView(views: [top, suggestionsView, divider(), fileControls, authorizationRow, body, countRow])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 0
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false; effect.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor), stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor), stack.topAnchor.constraint(equalTo: effect.topAnchor), stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor)])
        for view in stack.views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        body.setContentHuggingPriority(.defaultLow, for: .vertical)
        results.isHidden = true
        countRow.isHidden = true
        applyTheme()
    }

    func applyTheme() {
        panel.appearance = theme.appearance
        panel.contentView?.layer?.backgroundColor = theme.background.cgColor
        panel.contentView?.layer?.borderColor = theme.border.cgColor
        logo.contentTintColor = theme.brand
        showAllMatches.contentTintColor = theme.brand
        authorize.layer?.backgroundColor = theme.brand.cgColor
        authorize.contentTintColor = theme == .dark ? theme.background : .white
        typePicker.updateTheme(theme)
        resultMode.updateTheme(theme)
        savedSearchButton.contentTintColor = .secondaryLabelColor
        filtersView.updateTheme(theme)
        table.needsDisplay = true
    }

    func divider() -> NSView { let v = NSBox(); v.boxType = .separator; v.heightAnchor.constraint(equalToConstant: 1).isActive = true; return v }

    @objc func showPanel() { presentPanel(eventTime: nil) }
    func presentPanel(eventTime: TimeInterval?) {
        if needsOnboarding { showOnboarding(); return }
        let started = ProcessInfo.processInfo.systemUptime
        panelRequestedVisible = true
        panelTransition &+= 1
        let transition = panelTransition
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let area = screen.visibleFrame
        let height = desiredPanelHeight
        let frame = NSRect(x: area.midX - launcherWidth / 2, y: area.maxY - height - max(65, area.height * 0.14),
                           width: launcherWidth, height: min(height, area.height - 100))
        // Do not synchronously redraw the retained result table on the hotkey
        // event. Put the panel on screen first and let AppKit composite it on
        // the next frame while activation completes.
        // Activate first: a non-activating panel made key before activation can
        // immediately resign again while AppKit completes the app transition.
        NSApp.activate(ignoringOtherApps: true)
        panel.stopResizing()
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(field)
        let finished = ProcessInfo.processInfo.systemUptime
        let origin = eventTime.flatMap { $0 <= finished && finished - $0 < 10 ? $0 : nil } ?? started
        lastPanelPresentationMilliseconds = (finished - origin) * 1000
        panel.contentView?.needsLayout = true
        panel.contentView?.needsDisplay = true
        panel.viewsNeedDisplay = true
        // Commit dirty layers on the next run-loop turn, after the hotkey
        // event has returned. A newer show/hide transition invalidates this
        // work so an old frame cannot overwrite the current window state.
        DispatchQueue.main.async { [weak self] in
            guard let self, transition == self.panelTransition, self.panelRequestedVisible, self.panel.isVisible else { return }
            self.panel.contentView?.layoutSubtreeIfNeeded()
            self.panel.displayIfNeeded()
            self.panel.makeFirstResponder(self.field)
        }
        // The hotkey path must only paint and focus the already-built panel.
        // Index snapshots are prepared off the main thread after the first frame.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            guard let self, transition == self.panelTransition, self.panelRequestedVisible, self.panel.isVisible else { return }
            self.pollIndex()
        }
    }
    func dismissPanel() {
        panelRequestedVisible = false
        panelTransition &+= 1
        panel.stopResizing()
        previewPanel?.close()
        panel.orderOut(nil)
        typePicker.resetLayout()
        updateDirection()
    }
    private func cancelSearch() {
        if let previewPanel { previewPanel.close() }
        else { dismissPanel() }
    }
    func togglePanelFromHotKey(eventTime: TimeInterval) {
        guard !namingSavedSearch else { return }
        if needsOnboarding { showOnboarding(); return }
        hotkeyEventCount += 1
        if panelRequestedVisible {
            hotkeyHideCount += 1
            dismissPanel()
        } else {
            hotkeyShowCount += 1
            presentPanel(eventTime: eventTime)
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === panel else { return true }
        dismissPanel()
        return false
    }
    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === previewPanel else { return }
        previewPanel = nil
        pendingPreviewPath = nil
        let focusResults = restoreResultFocus
        restoreResultFocus = false
        // Closing an obsolete preview must not take focus back from the search editor.
        if panel.isKeyWindow { return }
        let transition = panelTransition
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panelRequestedVisible, self.panelTransition == transition,
                  self.previewPanel == nil, NSApp.isActive else { return }
            self.panel.makeKey()
            if focusResults && !self.rows.isEmpty {
                self.panel.makeFirstResponder(self.showsPreviewGrid ? self.previewGrid : self.table)
            } else {
                self.panel.makeFirstResponder(self.field)
            }
        }
    }
    func windowDidMove(_ notification: Notification) {
        if notification.object as? NSWindow === panel, let previewPanel {
            layoutPreview(previewPanel)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard notification.object as? NSWindow === panel, panelRequestedVisible, previewPanel == nil, !namingSavedSearch else { return }
        // A non-activating panel can lose key status without the application
        // resigning active. Close synchronously; never infer state from the
        // asynchronously updated NSWindow.isVisible property.
        dismissPanel()
    }
    func controlTextDidChange(_ obj: Notification) {
        panel.resetPreviewPointerIntent()
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
        if directoryFragment != nil { selectedFolderPath = nil }
        requestSearch(resetLimit: true)
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if !suggestionsView.isHidden {
            switch commandSelector {
            case #selector(NSResponder.cancelOperation(_:)): hideDirectorySuggestions(); return true
            case #selector(NSResponder.moveDown(_:)): suggestionsView.move(1); return true
            case #selector(NSResponder.moveUp(_:)): suggestionsView.move(-1); return true
            case #selector(NSResponder.insertNewline(_:)): suggestionsView.chooseSelected(); return true
            default: break
            }
        }
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)): cancelSearch(); return true
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)): focusResults(); return true
        case #selector(NSResponder.insertNewline(_:)): performSelected(); return true
        default: return false
        }
    }
    private func focusResults() {
        guard !rows.isEmpty, !awaitingReplacement else { return }
        panel.resetPreviewPointerIntent()
        // The search already highlighted a result. Let the next arrow move it.
        panel.makeFirstResponder(showsPreviewGrid ? previewGrid : table)
        let row = showsPreviewGrid ? previewGrid.selectionIndexPaths.first?.item ?? 0 : table.selectedRow
        selectPreviewRow(rows.indices.contains(row) ? row : 0)
    }
    private var searchInput: String {
        field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasSearchRequest: Bool { !searchInput.isEmpty || !searchFilters.isEmpty || selectedFolderPath != nil }

    private func parseSearch(now: Date = Date()) -> ParsedSearchQuery {
        return .parse(searchInput, now: now, excludedFolders: excludedFolders, typeScope: fileTypeScope,
                      filters: searchFilters, exactDirectories: [selectedFolderPath].compactMap { $0 })
    }

    @objc private func showSavedSearches() {
        let menu = makeSavedSearchMenu()
        let bounds = savedSearchButton.bounds
        let x = bounds.maxX - menu.size.width
        let y = savedSearchButton.isFlipped ? bounds.maxY + 4 : bounds.minY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: y), in: savedSearchButton)
    }

    private var currentSearchCriteria: SavedSearch.Criteria {
        SavedSearch.Criteria(query: searchInput, rootPath: rootScopePath, folderPath: selectedFolderPath,
                             type: fileTypeScope, filters: searchFilters, order: order, ascending: ascending)
    }

    private func savedSearch(matching criteria: SavedSearch.Criteria) -> SavedSearch? {
        savedSearches.first { $0.criteria.matches(criteria) }
    }

    private func makeSavedSearchMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.text("已保存的搜索"))
        menu.autoenablesItems = false
        let heading = NSMenuItem(title: L10n.text("已保存的搜索"), action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        let remove = NSMenu(title: L10n.text("删除已保存的搜索"))
        let labels = L10n.folderLabels(for: roots.map(\.path) + savedSearches.compactMap { $0.criteria.scopePath })
        for saved in savedSearches {
            let item = menu.addItem(withTitle: saved.name, action: #selector(restoreSavedSearch(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = saved
            let detail = saved.criteria.menuSummary(named: saved.name, labels: labels)
            if !detail.isEmpty {
                if #available(macOS 14.4, *) { item.subtitle = detail }
                item.toolTip = detail
            }
            let delete = remove.addItem(withTitle: saved.name, action: #selector(deleteSavedSearch(_:)), keyEquivalent: "")
            delete.target = self
            delete.representedObject = saved.id
        }
        menu.addItem(.separator())
        if hasSearchRequest, let duplicate = savedSearch(matching: currentSearchCriteria) {
            let saved = menu.addItem(withTitle: L10n.format("已保存为「%@」", duplicate.name), action: nil, keyEquivalent: "")
            saved.isEnabled = false
        } else {
            let save = menu.addItem(withTitle: L10n.text("保存当前搜索…"), action: #selector(saveCurrentSearch), keyEquivalent: "")
            save.target = self
            save.isEnabled = hasSearchRequest
        }
        if !savedSearches.isEmpty {
            let manage = NSMenuItem(title: remove.title, action: nil, keyEquivalent: "")
            manage.submenu = remove
            menu.addItem(manage)
        }
        menu.update()
        return menu
    }

    @objc private func saveCurrentSearch() {
        guard hasSearchRequest else { return }
        let criteria = currentSearchCriteria
        if let duplicate = savedSearch(matching: criteria) {
            updateSearchDisplay(message: L10n.format("已保存为「%@」", duplicate.name))
            return
        }
        let dialog = NSAlert()
        dialog.messageText = L10n.text("保存搜索")
        dialog.addButton(withTitle: L10n.text("保存"))
        dialog.addButton(withTitle: L10n.text("取消"))
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 288, height: 24))
        input.setAccessibilityLabel(L10n.text("搜索名称"))
        input.placeholderString = L10n.text("搜索名称")
        input.stringValue = String(searchInput.prefix(48))
        dialog.accessoryView = input
        dialog.window.initialFirstResponder = input
        let sorting = order == .relevance ? L10n.text("名称匹配度")
            : Self.orderTitles[sort.indexOfSelectedItem] + " · " + direction.title
        let scopeTitle = L10n.text(roots.isEmpty ? "仅搜索 App" : "全部目录")
        let details = criteria.confirmationSummary(defaultScope: scopeTitle, sorting: sorting,
                                                  labels: L10n.folderLabels(for: roots.map(\.path)))
        dialog.informativeText = details
        namingSavedSearch = true
        defer {
            if panelRequestedVisible { panel.makeKey(); panel.makeFirstResponder(field) }
            namingSavedSearch = false
        }
        while dialog.runModal() == .alertFirstButtonReturn {
            let name = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty || name.count > 48 {
                dialog.informativeText = L10n.text("请输入 1 至 48 个字符的名称。")
            } else if savedSearches.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                dialog.informativeText = L10n.text("已有同名搜索，请换个名称。")
            } else {
                let search = SavedSearch(id: UUID(), name: name, criteria: criteria)
                if updateSavedSearches([search] + savedSearches) {
                    updateSearchDisplay(message: L10n.format("已保存「%@」", name))
                }
                return
            }
        }
    }

    @objc private func restoreSavedSearch(_ sender: NSMenuItem) {
        guard let saved = sender.representedObject as? SavedSearch else { return }
        restore(saved)
    }

    private func restore(_ saved: SavedSearch) {
        let criteria = saved.criteria
        guard criteria.isAuthorized(in: roots) else {
            updateSearchDisplay(message: L10n.text("请先授权此搜索使用的目录"))
            return
        }
        field.stringValue = criteria.query
        rootScopePath = criteria.rootPath
        selectedFolderPath = criteria.folderPath
        fileTypeScope = criteria.type
        searchFilters = criteria.filters
        searchFilters.date = searchFilters.date?.resolved()
        order = Self.visibleOrders.contains(criteria.order) ? criteria.order : .relevance
        ascending = criteria.ascending
        filtersView.isHidden = true
        refreshScopeMenu()
        sort.selectItem(at: Self.visibleOrders.firstIndex(of: order) ?? 0)
        updateDirection()
        if fileTypeScope == .all { typePicker.select(searchFilters.types) }
        else { typePicker.select(fileTypeScope) }
        updateTypeLabels(nil)
        updateIndexProgress()
        requestSearch(resetLimit: true, keepVisibleResults: false)
        panel.makeFirstResponder(field)
    }

    @objc private func deleteSavedSearch(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        _ = updateSavedSearches(savedSearches.filter { $0.id != id })
    }

    private func updateSavedSearches(_ next: [SavedSearch]) -> Bool {
        do {
            try SavedSearchStore.save(next)
            savedSearches = next
            return true
        } catch {
            updateSearchDisplay(message: L10n.text("无法更新已保存的搜索"))
            return false
        }
    }

    func requestSearch(resetLimit: Bool, keepVisibleResults: Bool = true) {
        pendingPreviewPath = nil
        if resetLimit {
            limit = 100
            panel.resetPreviewPointerIntent()
            previewPanel?.close()
        }
        token.cancel()
        token = SearchCancellation()
        pending?.cancel()
        pending = nil
        searchBusy = false
        appliedRevision = nil
        updateDirectorySuggestions()
        // Keep the last frame until a valid page for this request arrives.
        // Actions on those rows are disabled by awaitingReplacement.
        awaitingReplacement = keepVisibleResults && !roots.isEmpty && hasSearchRequest && !rows.isEmpty
        if !hasSearchRequest {
            updateTypeLabels(nil)
            visibleApplications = []
            replaceResults([], total: 0, preserveSelection: false)
            updateFilterChips(.parse(""))
            updateSearchDisplay(message: "")
            return
        }
        let now = Date()
        let parsed = parseSearch(now: now)
        updateFilterChips(parsed)
        visibleApplications = ApplicationCatalog.search(applications, queries: parsed.applicationQueries)
        let appFallback = roots.isEmpty && visibleApplications.isEmpty
            ? ApplicationSearch.spellingFallback(applications, queries: parsed.applicationQueries) : []
        if !appFallback.isEmpty { visibleApplications = appFallback }
        if !awaitingReplacement {
            replaceResults(visibleApplications.map(LauncherResult.application), total: 0, preserveSelection: false)
        }
        if roots.isEmpty {
            if parsed.folder != nil {
                updateSearchDisplay(message: L10n.text("文件目录未授权"))
                return
            }
            let message = visibleApplications.isEmpty ? L10n.text("没有匹配项")
                : L10n.appCount(visibleApplications.count) + (appFallback.isEmpty ? "" : L10n.text(" · 拼写近似"))
            updateSearchDisplay(message: message)
            return
        }
        let initial = visibleApplications.isEmpty ? L10n.text("正在查找文件…") : L10n.appCount(visibleApplications.count) + L10n.text(" · 正在查找文件…")
        updateSearchDisplay(message: initial, loading: true)
        guard !preparingIndex else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.performSearch(parsed, now: now)
        }
        pending = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.045, execute: work)
    }
    var desiredPanelHeight: CGFloat {
        // Search bar, controls, and their separator.
        let filtersHeight = (filterChips.isHidden ? 0 : filterChipsHeight) + (filtersView.isHidden ? 0 : filtersView.height)
        let controlsHeight = fileControls.isHidden ? 0 : filterToolbarHeight + filtersHeight
        let chrome: CGFloat = 72 + 1 + controlsHeight + (authorizationRow.isHidden ? 0 : authorizationRowHeight)
            + (suggestionsView.isHidden ? 0 : suggestionsView.height)
        let list: CGFloat
        if rows.isEmpty {
            list = 0
        } else if showsPreviewGrid {
            let lines = min(3, (rows.count + PreviewGrid.columns - 1) / PreviewGrid.columns)
            list = 15 + CGFloat(lines) * PreviewGrid.cardHeight + CGFloat(lines - 1) * PreviewGrid.spacing
        } else {
            list = 5 + CGFloat(min(rows.count, 7)) * table.rowHeight
        }
        return chrome + list + (countRow.isHidden ? 0 : 29)
    }
    func resizePanel() {
        guard panel.isVisible else { return }
        let target = desiredPanelHeight
        let area = panel.screen?.visibleFrame ?? NSScreen.main!.visibleFrame
        panel.resizeKeepingTop(to: min(target, area.height - 100))
    }
    private func performSearch(_ parsed: ParsedSearchQuery, now: Date, view providedView: IndexView? = nil) {
        guard !searchBusy, !preparingIndex, !roots.isEmpty, hasSearchRequest else { return }
        let request = SearchRequest(query: parsed, root: rootScopePath, order: order, ascending: ascending,
                                    limit: limit, catalog: applications, apps: visibleApplications, cancellation: token)
        let day = Calendar.current.startOfDay(for: now)
        searchBusy = true
        searchQueue.async { [weak self, index, database] in
            guard !request.cancellation.cancelled else { return }
            let view = providedView ?? index.view()
            let revision = SearchRevision(index: view.revision, day: day)
            let scanning = index.completedFoldersWhileIndexing(in: request.root) != nil
            request.run(database: database, view: view) { [weak self] update, apps, approximate in
                DispatchQueue.main.async {
                    guard let self, !request.cancellation.cancelled else { return }
                    self.applySearchUpdate(update, apps: apps, approximate: approximate, scanning: scanning, revision: revision)
                }
            }
        }
    }

    private func applySearchUpdate(_ update: SearchRequest.Update, apps: [ApplicationEntry], approximate: Bool,
                                   scanning: Bool, revision: SearchRevision) {
        let appText = apps.isEmpty ? "" : L10n.appCount(apps.count)
        let prefix = apps.isEmpty ? "" : appText + " · "
        let empty = apps.isEmpty ? (scanning ? "" : emptyFileSearchMessage) : appText
        let suffix = approximate ? L10n.text(" · 拼写近似") : ""
        let allMatches: Int
        switch update {
        case .unavailable:
            searchBusy = false
            updateTypeLabels(nil)
            discardResultsAwaitingReplacement()
            updateSearchDisplay(message: L10n.text("本地索引暂时不可用"))
            return
        case .page(let page):
            lastDatabaseSearchMilliseconds = page.milliseconds
            replaceResults(apps.map(LauncherResult.application) + page.rows.map(LauncherResult.file),
                           total: page.rows.count + (page.hasMore ? 1 : 0))
            let text = page.rows.isEmpty ? empty : prefix + L10n.format("已显示 %@ · 正在统计…", L10n.fileCount(page.rows.count))
            updateSearchDisplay(message: text + suffix)
            return
        case .count(let total, let types, let milliseconds):
            lastDatabaseCountMilliseconds = milliseconds
            totalMatches = total
            updateTypeLabels(types)
            allMatches = types.count(for: .all)
        case .memory(let output, let final):
            if awaitingReplacement && !final && output.rows.isEmpty && apps.isEmpty { return }
            replaceResults(apps.map(LauncherResult.application) + output.rows.map(LauncherResult.file), total: output.total)
            if !final {
                let text = output.rows.isEmpty ? L10n.text("继续查找文件…") : L10n.format("已找到 %@ · 继续查找…", L10n.fileCount(output.rows.count))
                updateSearchDisplay(message: prefix + text, loading: true)
                return
            }
            updateTypeLabels(output.typeCounts)
            allMatches = output.typeCounts?.count(for: .all) ?? 0
            if !output.isComplete {
                searchBusy = false
                appliedRevision = revision
                let text = output.rows.isEmpty ? L10n.text("结果范围较大，请继续输入") : L10n.format("已显示 %@ · 请继续输入", L10n.fileCount(output.rows.count))
                updateSearchDisplay(message: prefix + text + suffix, loading: true)
                return
            }
        }
        searchBusy = false
        appliedRevision = revision
        updateSearchDisplay(message: (totalMatches > 0 ? prefix + L10n.fileCount(totalMatches) : empty) + suffix,
                            otherMatches: totalMatches == 0 && !scanning ? allMatches : 0)
        if let path = pendingPreviewPath, previewPanel?.fileURL.path == path {
            pendingPreviewPath = nil
            navigatePreview(1, loadMore: false)
        }
    }

    private var emptyFileSearchMessage: String {
        guard fileTypeScope != .all else { return L10n.text("没有匹配项") }
        return L10n.format("「%@」中没有匹配项", L10n.text(fileTypeScope.title))
    }

    @objc private func showAllCategories() {
        typePicker.select(.all)
        fileTypeChanged(to: .all)
    }

    func updateSearchDisplay(message: String, loading: Bool = false, otherMatches: Int = 0) {
        showAllMatches.isHidden = true
        if otherMatches > 0, fileTypeScope != .all || !searchFilters.types.isEmpty {
            var remaining = searchFilters
            remaining.types = []
            if !searchInput.isEmpty || selectedFolderPath != nil || !remaining.isEmpty {
                showAllMatches.title = L10n.format("查看全部 %@ 项", L10n.number(otherMatches))
                showAllMatches.isHidden = false
            }
        }
        summary.stringValue = message
        // Keep the body in the stack so it can absorb the intermediate
        // heights even when there are no results to draw.
        results.isHidden = rows.isEmpty
        updateSearchFooter()
        let shownFiles = rows.reduce(into: 0) { if case .file = $1 { $0 += 1 } }
        more.isHidden = shownFiles >= totalMatches || loading
        resizePanel()
        updatePreviewViewport()
    }

    private func updateSearchFooter() {
        let mediaTypes: Set<FileTypeScope> = [.image, .video]
        let mediaScope = mediaTypes.contains(fileTypeScope) ||
            (fileTypeScope == .all && !searchFilters.types.isEmpty && searchFilters.types.isSubset(of: mediaTypes))
        let showHint = !awaitingReplacement && (showsPreviewGrid || mediaScope) && rows.contains { result in
            if case .file(let entry) = result { return entry.kind != "文件夹" }
            return false
        }
        previewHint.isHidden = !showHint
        updatePreviewHint()
        summary.isHidden = summary.stringValue.isEmpty
        countRow.isHidden = summary.isHidden && showAllMatches.isHidden && !showHint && indexProgressRow.isHidden
    }

    private var resultsHaveFocus: Bool {
        panel.firstResponder === table || panel.firstResponder === previewGrid
    }

    private func updatePreviewHint() {
        guard !previewHint.isHidden else { return }
        if resultsHaveFocus {
            previewHint.stringValue = previewShortcut.matches(.defaultPreview)
                ? L10n.text("按下空格键预览文件")
                : L10n.format("按下 %@ 预览文件", previewShortcut.label)
        } else {
            previewHint.stringValue = previewShortcut.matches(.defaultPreview)
                ? L10n.text("将鼠标移到文件上，按空格预览")
                : L10n.format("将鼠标移到文件上，按 %@ 预览", previewShortcut.label)
        }
    }

    @objc private func resultViewportChanged(_ notification: Notification) {
        updatePreviewViewport()
    }

    private func updatePreviewViewport() {
        previewGrid.updateViewport(showsPreviewGrid && !results.isHidden ? results.contentView.bounds.size : .zero)
    }

    func updateFilterChips(_ parsed: ParsedSearchQuery) {
        let categories = FileCategory.allCases.filter(parsed.categories.contains).map { L10n.text($0.title) }
        typeChip.show(categories.isEmpty ? nil : categories.joined(separator: L10n.language == .english ? ", " : "、"))
        dateChip.show(parsed.date.map(L10n.dateFilterTitle))
        folderChip.show(selectedFolderPath.map(L10n.folderName) ?? parsed.folder.map { L10n.format("目录含 %@", $0) })
        folderChip.toolTip = selectedFolderPath
        let advancedLabels = L10n.advancedFilterLabels(searchFilters)
        let advanced = !advancedLabels.isEmpty
        let label = advancedLabels.joined(separator: " · ")
        advancedChip.show(advanced ? label : nil)
        advancedChip.toolTip = advanced ? label : nil
        filterChips.isHidden = parsed.categories.isEmpty && parsed.date == nil && parsed.folder == nil && selectedFolderPath == nil && !advanced
    }

    private func updateTypeLabels(_ counts: FileTypeCounts?) {
        let otherCount = counts?.count(for: .other) ?? 0
        typePicker.showOther(otherCount > 0 || fileTypeScope == .other || searchFilters.types.contains(.other))
        let wasLarge = typePicker.usesLargeCounts
        typePicker.setCounts(counts, reset: !hasSearchRequest || !panelRequestedVisible)
        if wasLarge != typePicker.usesLargeCounts { updateDirection() }
    }

    private func fileTypeChanged(to scope: FileTypeScope) {
        fileTypeScope = scope
        searchFilters.types = []
        if !filtersView.isHidden { filtersView.load(searchFilters, category: scope) }
        requestSearch(resetLimit: true)
        panel.makeFirstResponder(field)
    }

    @objc private func toggleAdvancedFilters() {
        if filtersView.isHidden {
            hideDirectorySuggestions()
            filtersView.load(searchFilters, category: fileTypeScope)
        }
        filtersView.isHidden.toggle()
        resizeRefinements()
    }

    private func applyAdvancedFilters(_ next: FileSearchFilters) {
        searchFilters = next
        fileTypeScope = .all
        typePicker.select(next.types)
        filtersView.isHidden = true
        requestSearch(resetLimit: true)
        panel.makeFirstResponder(field)
    }

    private func resizeRefinements() {
        filtersHeight?.constant = filtersView.height
        suggestionsHeight?.constant = suggestionsView.height
        resizePanel()
    }

    private var directoryFragment: String? {
        let query = field.stringValue
        guard let separator = query.firstIndex(where: { $0 == "@" || $0 == "＠" }) else { return nil }
        let tail = query[query.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        return tail.hasPrefix("\"") || tail.contains("/") ? nil : tail
    }

    private func hideDirectorySuggestions() {
        pendingSuggestions?.cancel()
        suggestionRequest &+= 1
        suggestionsView.isHidden = true
        suggestionsView.show([])
        resizeRefinements()
    }

    private func updateDirectorySuggestions() {
        guard !preparingIndex, let fragment = directoryFragment, filtersView.isHidden, !roots.isEmpty else {
            if !suggestionsView.isHidden || pendingSuggestions != nil { hideDirectorySuggestions() }
            return
        }
        pendingSuggestions?.cancel()
        suggestionRequest &+= 1
        let request = suggestionRequest
        let rootPath = rootScopePath
        let allowed = roots.map(\.path)
        let excluded = excludedFolders
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let normalized = FileEntry.normalize(fragment)
            let rootMatches = allowed.filter { path in
                (rootPath == nil || rootPath == path) &&
                    (normalized.isEmpty || FileEntry.normalize((path as NSString).lastPathComponent).contains(normalized))
            }
            let indexed: [String]
            let view = self.index.view()
            if let database = self.database, view.databaseReady {
                indexed = (try? database.directoryCandidates(matching: fragment, within: rootPath, excluding: excluded, limit: 5)) ?? []
            } else {
                let folders = view.pages.lazy.flatMap(\.entries).filter { entry in
                    entry.kind == "文件夹" && (normalized.isEmpty || entry.searchableName.contains(normalized)) &&
                        (rootPath.map { entry.path.hasPrefix($0 + "/") } ?? true) &&
                        !entry.path.split(separator: "/").contains { excluded.contains($0.lowercased()) }
                }
                indexed = folders.prefix(5).map(\.path)
            }
            let candidates = (rootMatches + indexed).reduce(into: [String]()) { list, path in
                if !list.contains(path) && allowed.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                    list.append(path)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, request == self.suggestionRequest else { return }
                self.pendingSuggestions = nil
                self.suggestionsView.show(Array(candidates.prefix(5)))
                self.suggestionsView.isHidden = candidates.isEmpty
                self.resizeRefinements()
            }
        }
        pendingSuggestions = work
        suggestionQueue.asyncAfter(deadline: .now() + 0.065, execute: work)
    }

    private func chooseDirectoryCandidate(_ path: String) {
        selectedFolderPath = path
        if let separator = field.stringValue.firstIndex(where: { $0 == "@" || $0 == "＠" }) {
            field.stringValue = String(field.stringValue[..<separator]).trimmingCharacters(in: .whitespaces)
        }
        requestSearch(resetLimit: true)
        panel.makeFirstResponder(field)
    }

    func removeTypeFilter() {
        let parsed = ParsedSearchQuery.parse(field.stringValue)
        field.stringValue = parsed.withoutCategories
        requestSearch(resetLimit: true)
    }

    func removeDateFilter() {
        let parsed = ParsedSearchQuery.parse(field.stringValue)
        field.stringValue = parsed.withoutDate
        requestSearch(resetLimit: true)
    }
    func pollIndex() {
        updateOnboardingProgress()
        guard panel.isVisible else { return }
        applicationCatalog.refreshIfStale()
        updateIndexProgress()
        guard !preparingIndex, !roots.isEmpty, hasSearchRequest, !pollInFlight, pending == nil, !searchBusy else { return }
        pollInFlight = true
        let cancellation = token
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let view = self.index.view()
            DispatchQueue.main.async {
                self.pollInFlight = false
                let now = Date()
                guard !cancellation.cancelled, self.pending == nil, !self.preparingIndex else { return }
                guard self.panel.isVisible, !self.roots.isEmpty, !self.searchBusy,
                      self.hasSearchRequest,
                      (self.field.currentEditor() as? NSTextView)?.hasMarkedText() != true,
                      self.appliedRevision != SearchRevision(index: view.revision, day: Calendar.current.startOfDay(for: now)),
                      self.firstPagePending || !view.rebuilding || Date().timeIntervalSince(self.lastAutomatic) >= 1.2 else { return }
                self.firstPagePending = false
                self.lastAutomatic = Date()
                self.performSearch(self.parseSearch(now: now), now: now, view: view)
            }
        }
    }
    private func updateIndexProgress() {
        let wasHidden = indexProgressRow.isHidden
        if !preparingIndex, let completed = index.completedFoldersWhileIndexing(in: rootScopePath) {
            let message = completed == 0 ? L10n.text("正在建立索引…") :
                L10n.format("正在索引 · 已扫描 %@ 个目录", L10n.number(completed))
            indexProgressLabel.stringValue = message
            indexProgress.setAccessibilityLabel(message)
            indexProgressRow.isHidden = false
            if wasHidden { indexProgress.startAnimation(nil) }
        } else if !wasHidden {
            indexProgress.stopAnimation(nil)
            indexProgressRow.isHidden = true
        }
        fileControls.isHidden = roots.isEmpty
        if wasHidden != indexProgressRow.isHidden {
            updateSearchFooter()
            resizePanel()
        }
    }

    @objc func sortChanged() {
        order = Self.visibleOrders.indices.contains(sort.indexOfSelectedItem) ? Self.visibleOrders[sort.indexOfSelectedItem] : .relevance
        ascending = order == .relevance || order == .kind || order == .name
        updateDirection(); requestSearch(resetLimit: true)
    }
    @objc func toggleDirection() { guard order != .relevance else { return }; ascending.toggle(); updateDirection(); requestSearch(resetLimit: true) }
    @objc private func chooseDirection(_ item: NSMenuItem) {
        if ascending != (item.tag == 0) { toggleDirection() }
    }
    func updateDirection() {
        let titles: [String]
        switch order {
        case .relevance: titles = []
        case .modified, .created: titles = [L10n.text("↑ 最早在前"), L10n.text("↓ 最新在前")]
        case .size: titles = [L10n.text("↑ 最小在前"), L10n.text("↓ 最大在前")]
        case .kind, .name: titles = ["↑ A–Z", "↓ Z–A"]
        }
        let compact = typePicker.usesLargeCounts && !titles.isEmpty
        direction.isHidden = titles.isEmpty || compact
        direction.title = titles.isEmpty ? "" : titles[ascending ? 0 : 1]
        let name = Self.orderTitles[sort.indexOfSelectedItem]
        sort.title = compact ? name + (ascending ? " ↑" : " ↓") : name
        sort.setAccessibilityValue(compact ? name + " · " + direction.title : name)
        sort.setSupplementaryItems(compact ? titles.enumerated().map { index, title in
            let item = NSMenuItem(title: title, action: #selector(chooseDirection(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = ascending == (index == 0) ? .on : .off
            return item
        } : [])
        sort.toolTip = order == .kind ? L10n.text("按扩展名分组，同类型内最近修改的文件在前") : order == .relevance ? L10n.text("完整名称优先，其次开头匹配，再按最近修改排列") : nil
    }
    @objc func showMore() { limit += 100; requestSearch(resetLimit: false) }
    private var scopePaths: [String?] {
        let paths = roots.map { Optional($0.path) }
        return roots.count == 1 ? paths : [nil] + paths
    }

    @objc func scopeChanged() {
        let selection = scope.indexOfSelectedItem
        let paths = scopePaths
        if selection == paths.count { chooseFolders(); return }
        guard paths.indices.contains(selection) else { return }
        rootScopePath = paths[selection]
        selectedFolderPath = nil
        refreshScopeMenu()
        updateTypeLabels(nil)
        updateIndexProgress()
        requestSearch(resetLimit: true, keepVisibleResults: false)
        panel.makeFirstResponder(field)
    }

    private func refreshScopeMenu() {
        let paths = scopePaths
        if roots.count == 1 { rootScopePath = roots.first?.path }
        let selected = paths.firstIndex(of: rootScopePath) ?? 0
        let labels = L10n.folderLabels(for: roots.map(\.path))
        let titles = paths.map { path in
            let name = path.flatMap { labels[$0] } ?? L10n.text("下载")
            return path == nil && !roots.isEmpty ? L10n.text("全部目录") : L10n.format("目录：%@", name)
        }
        scope.replaceItems(titles + [L10n.text("添加目录…")], selected: selected, toolTips: paths)
        scope.toolTip = rootScopePath ?? (roots.isEmpty ? L10n.text("尚未授权目录") : roots.map(\.path).joined(separator: "\n"))
    }

    private func revokeFolders(_ paths: Set<String>) {
        let remaining = roots.filter { !paths.contains($0.path) }
        guard remaining.count < roots.count else { return }
        do {
            try replaceDirectoryRoots(remaining)
            if remaining.isEmpty {
                DirectoryAuthorizationStore.clear()
            } else {
                DirectoryAuthorizationStore.save(remaining)
            }
            if let rootScopePath, paths.contains(rootScopePath) { self.rootScopePath = nil }
            if let selectedFolderPath, !remaining.contains(where: { selectedFolderPath == $0.path || selectedFolderPath.hasPrefix($0.path + "/") }) {
                self.selectedFolderPath = nil
            }
            startIndex(forceRebuild: false)
        } catch {
            alert(L10n.text("无法撤销授权"), L10n.diagnostic(error.localizedDescription))
        }
    }

    @objc func chooseFolders() { pickFolders() }

    private func pickFolders(in window: NSWindow? = nil) {
        let dialog = DirectoryAuthorizationStore.picker(at: downloads)
        if let window {
            dialog.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK else { return }
                if self?.addFolderAuthorization(dialog.urls, selectForSearch: false) == nil {
                    self?.showFolderAuthorizationError(in: window)
                }
            }
        } else {
            if dialog.runModal() == .OK, addFolderAuthorization(dialog.urls, selectForSearch: true) == nil {
                showFolderAuthorizationError()
            }
            refreshScopeMenu()
            presentPanel(eventTime: nil)
        }
    }

    private func addFolderAuthorization(_ urls: [URL], selectForSearch: Bool) -> [String]? {
        do {
            let selected = try urls.map(ScanRoot.authorized)
            var existing = Set(roots.map(\.path))
            let additional = selected.filter { existing.insert($0.path).inserted }
            if !additional.isEmpty {
                try replaceDirectoryRoots(roots + additional)
                DirectoryAuthorizationStore.save(roots)
            }
            if selectForSearch {
                rootScopePath = selected.count == 1 ? selected[0].path : nil
                selectedFolderPath = nil
            }
            if !additional.isEmpty { startIndex(forceRebuild: false) }
            else if selectForSearch {
                refreshScopeMenu()
                updateIndexProgress()
                requestSearch(resetLimit: true, keepVisibleResults: false)
            }
            return selected.map(\.path)
        } catch { return nil }
    }

    private func showFolderAuthorizationError(in window: NSWindow? = nil) {
        let dialog = NSAlert()
        dialog.messageText = L10n.text("无法授权目录")
        dialog.informativeText = L10n.text("请选择可读取的本地文件夹；未更改原有搜索范围。")
        dialog.addButton(withTitle: L10n.text("确定"))
        if let window {
            DispatchQueue.main.async { dialog.beginSheetModal(for: window, completionHandler: nil) }
        } else { dialog.runModal() }
    }

    func startIndex(forceRebuild: Bool) {
        scanGeneration += 1
        let generation = scanGeneration
        preparingIndex = true
        firstPagePending = false
        updateTypeLabels(nil)
        authorizationRow.isHidden = !roots.isEmpty
        settings?.updateAuthorizedFolders(roots.map(\.path))
        if roots.isEmpty {
            fileTypeScope = .all
            searchFilters = .init()
            selectedFolderPath = nil
            filtersView.isHidden = true
            typePicker.select(.all)
        }
        refreshScopeMenu()
        updateIndexProgress()
        // Invalidate old results and suggestions before allowing any reads of
        // the new scope. Removing a large SQLite subtree may take seconds.
        requestSearch(resetLimit: true, keepVisibleResults: false)
        indexQueue.async { [weak self, index, roots] in
            index.start(authorizedRoots: roots, forceRebuild: forceRebuild, onFirstFiles: { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.scanGeneration == generation else { return }
                    self.firstPagePending = true
                    self.pollIndex()
                }
            })
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scanGeneration == generation else { return }
                self.preparingIndex = false
                self.updateOnboardingProgress()
                self.updateIndexProgress()
                if !self.roots.isEmpty {
                    self.requestSearch(resetLimit: false, keepVisibleResults: false)
                }
            }
        }
    }
    @objc func rescan() {
        guard !needsOnboarding else { showOnboarding(); return }
        startIndex(forceRebuild: true)
    }
    var selectedResult: LauncherResult? {
        let row = showsPreviewGrid ? previewGrid.selectionIndexPaths.first?.item ?? -1 : table.selectedRow
        return rows.indices.contains(row) ? rows[row] : nil
    }

    @objc private func resultModeChanged() {
        let showGrid = resultMode.selectedSegment == 1
        guard showGrid != showsPreviewGrid else { return }
        let selected = selectedResult?.path
        showsPreviewGrid = showGrid
        results.documentView = showGrid ? previewGrid : table
        updateSearchFooter()
        resizePanel()
        updatePreviewViewport()
        reloadResults(preserving: selected, revealSelection: true)
        panel.makeFirstResponder(showGrid && !rows.isEmpty ? previewGrid : field)
    }

    private func reloadResults(preserving path: String? = nil, revealSelection: Bool = false) {
        let preservedRow = path.flatMap { wanted in rows.firstIndex { $0.path == wanted } }
        let row = preservedRow ?? 0
        if showsPreviewGrid {
            previewGrid.reloadData()
            if preservedRow == nil {
                let viewport = results.contentView
                viewport.scroll(to: .zero)
                results.reflectScrolledClipView(viewport)
            }
            let item = IndexPath(item: row, section: 0)
            previewGrid.selectionIndexPaths = rows.isEmpty ? [] : [item]
            if revealSelection && !rows.isEmpty {
                previewGrid.scrollToItems(at: [item], scrollPosition: .nearestVerticalEdge)
            }
        } else {
            table.reloadData()
            table.selectRowIndexes(rows.isEmpty ? [] : IndexSet(integer: row), byExtendingSelection: false)
            if revealSelection && !rows.isEmpty { table.scrollRowToVisible(row) }
        }
    }

    private func replaceResults(_ newRows: [LauncherResult], total: Int, preserveSelection: Bool = true) {
        let selected = preserveSelection ? selectedResult?.path : nil
        awaitingReplacement = false
        rows = newRows
        totalMatches = total
        reloadResults(preserving: selected)
        // Background index updates and pagination may replace the current page.
        if let previewPanel, !rows.contains(where: { $0.path == previewPanel.fileURL.path }) {
            previewPanel.close()
        }
    }

    private func discardResultsAwaitingReplacement() {
        if awaitingReplacement {
            replaceResults(visibleApplications.map(LauncherResult.application), total: 0, preserveSelection: false)
        }
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        rows.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let card = collectionView.makeItem(withIdentifier: PreviewCard.identifier, for: indexPath) as! PreviewCard
        switch rows[indexPath.item] {
        case .application(let entry):
            card.show(name: entry.name, path: entry.path,
                      icon: NSWorkspace.shared.icon(forFile: entry.path))
        case .file(let entry):
            let type = UTType(filenameExtension: entry.kind)
            let media = type.map { $0.conforms(to: .image) || $0.conforms(to: .movie) || $0.conforms(to: .video) } ?? false
            let icon = ResultIcon.image(for: entry.kind)?
                .withSymbolConfiguration(.init(pointSize: 30, weight: .regular))
            card.show(name: entry.name, path: entry.path, icon: icon,
                      mediaRoots: media ? roots.map(\.path) : [])
        }
        return card
    }

    private func fileDragWriter(at row: Int) -> NSPasteboardWriting? {
        guard !awaitingReplacement, rows.indices.contains(row),
              case .file(let file) = rows[row], file.kind != "文件夹",
              let url = authorizedLocalURL(for: file.path) else { return nil }
        return url as NSURL
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        fileDragWriter(at: row)
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard indexPath.section == 0 else { return nil }
        return fileDragWriter(at: indexPath.item)
    }

    @objc private func tableDoubleClick() {
        guard table.clickedRow >= 0 else { return }
        performSelected()
    }

    private func performSelected(alternate: Bool = false) {
        guard !awaitingReplacement, let selectedResult else { return }
        if case .file = selectedResult, fileResultAction.resolving(alternate: alternate) == .reveal {
            revealInFinder(path: selectedResult.path)
        } else {
            openResult(selectedResult)
        }
    }

    @objc private func openContextResult(_ sender: NSMenuItem) {
        guard !awaitingReplacement, let result = sender.representedObject as? LauncherResult else { return }
        openResult(result)
    }

    private func openResult(_ result: LauncherResult) {
        switch result {
        case .application(let entry):
            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: entry.path), configuration: configuration)
            dismissPanel()
        case .file(let entry):
            guard let url = authorizedLocalURL(for: entry.path, directory: entry.kind == "文件夹") else {
                updateSearchDisplay(message: L10n.text("无法打开此本地文件"))
                return
            }
            let transition = panelTransition
            NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
                DispatchQueue.main.async {
                    guard let self, self.panelTransition == transition else { return }
                    if error == nil { self.dismissPanel() }
                    else { self.updateSearchDisplay(message: L10n.text("无法打开此本地文件")) }
                }
            }
        }
    }
    @objc func revealContextResult(_ item: NSMenuItem) {
        guard !awaitingReplacement, let path = item.representedObject as? String else { return }
        revealInFinder(path: path)
    }
    private func revealInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        dismissPanel()
    }
    @objc private func previewSelected() {
        guard !awaitingReplacement, panel.isVisible, case .file(let entry) = selectedResult else { return }
        previewFile(path: entry.path)
    }

    private func handleSearchKey(_ event: NSEvent) -> Bool {
        guard (panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        if previewShortcut.matches(event) { return handlePreviewShortcut(isRepeat: event.isARepeat) }
        if resultsHaveFocus,
           event.specialKey == .upArrow || event.specialKey == .downArrow ||
           event.specialKey == .leftArrow || event.specialKey == .rightArrow {
            panel.resetPreviewPointerIntent()
        }
        guard let modifiers = event.resultReturnModifiers, suggestionsView.isHidden,
              let responder = panel.firstResponder,
              responder === table || responder === previewGrid || responder === field.currentEditor() else { return false }
        if !event.isARepeat { performSelected(alternate: modifiers == .shift) }
        return true
    }

    private func handlePreviewShortcut(isRepeat: Bool) -> Bool {
        if let previewPanel {
            if !isRepeat { previewPanel.close() }
            return true
        }
        guard !awaitingReplacement else { return false }
        if let editor = panel.firstResponder as? NSTextView, editor !== field.currentEditor() { return false }
        let usingResultKeyboard = resultsHaveFocus
        if previewShortcut.matches(LauncherShortcut.defaultPreview) && !usingResultKeyboard && !panel.pointerMovedSinceTyping {
            return false
        }
        let hover = panel.pointerMovedSinceTyping || !usingResultKeyboard ? hoveredResult() : nil
        let result = hover ?? (usingResultKeyboard ? selectedResult : nil)
        guard case .file(let entry) = result, entry.kind != "文件夹" else { return false }
        if !isRepeat { previewFile(path: entry.path) }
        return true
    }

    private func hoveredResult() -> LauncherResult? {
        guard !results.isHidden else { return nil }
        let pointer = panel.previewPointer
        let clip = results.contentView
        guard clip.bounds.contains(clip.convert(pointer, from: nil)) else { return nil }
        let row = showsPreviewGrid
            ? previewGrid.indexPathForItem(at: previewGrid.convert(pointer, from: nil))?.item ?? -1
            : table.row(at: table.convert(pointer, from: nil))
        return rows.indices.contains(row) ? rows[row] : nil
    }

    @objc private func previewContextResult(_ item: NSMenuItem) {
        guard !awaitingReplacement, let path = item.representedObject as? String else { return }
        previewFile(path: path)
    }
    private func authorizedLocalURL(for path: String, directory: Bool = false) -> URL? {
        LocalFiles.authorizedFile(at: path, roots: roots.map(\.path), directory: directory)?.url
    }

    private func selectPreviewRow(_ row: Int) {
        if showsPreviewGrid {
            let item = IndexPath(item: row, section: 0)
            previewGrid.selectionIndexPaths = [item]
            previewGrid.scrollToItems(at: [item], scrollPosition: .nearestVerticalEdge)
        } else {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    private func navigatePreview(_ direction: Int, loadMore: Bool = true) {
        guard !awaitingReplacement, let window = previewPanel,
              let current = rows.firstIndex(where: { $0.path == window.fileURL.path }) else { return }
        pendingPreviewPath = nil
        var row = current + direction
        while rows.indices.contains(row) {
            if case .file(let file) = rows[row], file.kind != "文件夹",
               let url = authorizedLocalURL(for: file.path) {
                panel.resetPreviewPointerIntent()
                restoreResultFocus = true
                selectPreviewRow(row)
                window.showFile(url)
                return
            }
            row += direction
        }
        // Grow the page once per keystroke, never scan an unbounded set of folders.
        if direction > 0, loadMore, !more.isHidden, !searchBusy, pending == nil {
            showMore()
            pendingPreviewPath = window.fileURL.path
        }
    }

    private func previewFile(path: String) {
        guard let url = authorizedLocalURL(for: path) else {
            summary.stringValue = L10n.text("这个文件无法在本机预览")
            return
        }
        pendingPreviewPath = nil
        restoreResultFocus = resultsHaveFocus
        if let row = rows.firstIndex(where: { $0.path == path }) { selectPreviewRow(row) }
        if let previewPanel {
            previewPanel.showFile(url)
            previewPanel.makeKeyAndOrderFront(nil)
            return
        }
        guard let window = FilePreviewPanel(url: url, shortcut: previewShortcut,
                                            revealTarget: self, revealAction: #selector(revealPreviewedFile(_:))) else { return }
        window.delegate = self
        window.onNavigate = { [weak self] in self?.navigatePreview($0) }
        window.level = panel.level
        window.collectionBehavior = panel.collectionBehavior
        previewPanel = window
        layoutPreview(window)
        window.makeKeyAndOrderFront(nil)
    }

    private func layoutPreview(_ window: FilePreviewPanel) {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let rightOfSearch = max(area.minX, panel.frame.maxX + 12)
        // Keep a readable preview on narrow screens while leaving the search window in place.
        let width = min(680, area.width, max(320, area.maxX - rightOfSearch))
        let height = min(540, area.height)
        let x = min(rightOfSearch, area.maxX - width)
        let top = min(area.maxY, max(panel.frame.maxY, area.minY + height))
        let previewFrame = NSRect(x: x, y: top - height, width: width, height: height)
        if window.frame != previewFrame { window.setFrame(previewFrame, display: window.isVisible) }
    }

    @objc private func revealPreviewedFile(_ sender: NSButton) {
        guard let window = sender.window as? FilePreviewPanel else { return }
        revealInFinder(path: window.fileURL.path)
    }
    @objc func copyPath() {
        guard !awaitingReplacement, let selectedResult else { return }
        copyResultPath(selectedResult.path)
    }

    @objc private func copyContextPath(_ item: NSMenuItem) {
        guard let path = item.representedObject as? String else { return }
        copyResultPath(path)
    }

    private func copyResultPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        summary.stringValue = L10n.text("已复制路径")
    }

    @objc private func searchInFolder(_ item: NSMenuItem) {
        guard !awaitingReplacement, let path = item.representedObject as? String else { return }
        guard authorizedLocalURL(for: path, directory: true) != nil else {
            updateSearchDisplay(message: L10n.text("此文件夹已移动或无法访问"))
            return
        }
        // Start a new query inside the folder. A folder-only filter would hide its files.
        field.stringValue = ""
        fileTypeScope = .all
        searchFilters = .init()
        filtersView.isHidden = true
        typePicker.select(.all)
        updateTypeLabels(nil)
        chooseDirectoryCandidate(path)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === statusItem?.menu {
            updateStatusMenuShortcut(menu)
            return
        }
        if !showsPreviewGrid, table.clickedRow >= 0 {
            table.selectRowIndexes(IndexSet(integer: table.clickedRow), byExtendingSelection: false)
        }
        let result = awaitingReplacement ? nil : selectedResult
        if let open = menu.item(at: 0) {
            open.representedObject = result
            open.isHidden = result == nil
            if case .application = result { open.title = L10n.text("打开应用") }
            else { open.title = L10n.text("直接打开") }
        }
        // Keep the clicked path even if a background search refreshes the table.
        let reveal = menu.item(withTitle: L10n.text("在访达中显示"))
        reveal?.representedObject = result?.path
        reveal?.isHidden = result == nil
        let copy = menu.item(withTitle: L10n.text("复制完整路径"))
        copy?.representedObject = result?.path
        copy?.isHidden = result == nil
        let preview = menu.item(withTitle: L10n.text("快速查看"))
        let folder = menu.item(withTitle: L10n.text("在此文件夹中搜索"))
        preview?.representedObject = nil
        folder?.representedObject = nil
        if case .file(let entry) = result {
            let action = entry.kind == "文件夹" ? folder : preview
            action?.representedObject = entry.path
        }
        preview?.isHidden = preview?.representedObject == nil
        folder?.isHidden = folder?.representedObject == nil
    }

    private func updateStatusMenuShortcut(_ menu: NSMenu) {
        guard let search = menu.item(at: 0) else { return }
        let title = L10n.text("呼出搜索")
        guard let shortcut = activeShortcut else {
            search.attributedTitle = nil
            search.title = title
            return
        }
        // AppKit normalizes arrow key equivalents to triangles. Display the recorded
        // label as text, and let the registered global shortcut handle the key event.
        let font = NSFont.menuFont(ofSize: 0)
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        let widestTitle = menu.items.dropFirst().map { width($0.title) }.max() ?? 0
        let rightEdge = ceil(max(width(title) + width(shortcut.label), widestTitle) + 30)
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: rightEdge, options: [:])]
        search.attributedTitle = NSAttributedString(
            string: title + "\t" + shortcut.label, attributes: [.font: font, .paragraphStyle: paragraph]
        )
    }
    @objc func showSettings() {
        guard !needsOnboarding else { showOnboarding(); return }
        if settings == nil {
            let controller = SettingsWindow()
            controller.onTheme = { [weak self] selected in
                guard let self else { return }
                self.theme = selected
                UserDefaults.standard.set(selected.rawValue, forKey: LauncherTheme.preferenceKey)
                self.applyTheme()
            }
            controller.onShortcut = { [weak self] in self?.saveShortcut($0) ?? false }
            controller.onPreviewShortcut = { [weak self] in self?.savePreviewShortcut($0) ?? false }
            controller.onFileResultAction = { [weak self] action in
                self?.fileResultAction = action
                UserDefaults.standard.set(action.rawValue, forKey: FileResultAction.preferenceKey)
            }
            controller.onRecording = { [weak self] in self?.setShortcutRecording($0) }
            controller.onAddFolders = { [weak self] in
                guard let self, let window = self.settings?.window else { return }
                self.pickFolders(in: window)
            }
            controller.onRemoveFolder = { [weak self] path in self?.revokeFolders([path]) }
            controller.onDiagnostics = { [weak self] in self?.showIssues() }
            controller.onClearDirectoryAuthorization = { [weak self] in self?.confirmClearDirectoryAuthorization() }
            controller.onEditExcludedFolders = { [weak self] in self?.editExcludedFolders() }
            settings = controller
        }
        dismissPanel()
        settings?.update(theme: theme, shortcut: activeShortcut, previewShortcut: previewShortcut,
                         fileAction: fileResultAction, authorizedFolders: roots.map(\.path), excludedFolders: excludedFolders)
        NSApp.activate(ignoringOtherApps: true)
        settings?.showWindow(nil)
        settings?.window?.makeKeyAndOrderFront(nil)
    }
    private func setShortcutRecording(_ recording: Bool) {
        editingShortcut = recording
        if recording { hotkey.suspend() }
        else if let shortcut = activeShortcut { hotkey.resume(shortcut) }
    }
    private func editExcludedFolders() {
        guard let window = settings?.window else { return }
        let dialog = NSAlert()
        dialog.messageText = L10n.text("排除目录")
        dialog.informativeText = L10n.text("输入要从文件搜索结果隐藏的目录名，用逗号分隔，例如 .venv, node_modules。留空可恢复全部结果。")
        dialog.addButton(withTitle: L10n.text("保存"))
        dialog.addButton(withTitle: L10n.text("取消"))
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        input.placeholderString = ".venv, node_modules"
        input.stringValue = excludedFolders.joined(separator: ", ")
        dialog.accessoryView = input
        dialog.window.initialFirstResponder = input
        dialog.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            let names = input.stringValue.components(separatedBy: CharacterSet(charactersIn: ",，"))
            self.excludedFolders = ParsedSearchQuery.cleanFolderNames(names)
            UserDefaults.standard.set(self.excludedFolders, forKey: Self.excludedFoldersKey)
            self.settings?.updateExcludedFolders(self.excludedFolders)
            self.updateTypeLabels(nil)
            self.requestSearch(resetLimit: true)
        }
    }
    func confirmClearDirectoryAuthorization() {
        guard let window = settings?.window, !roots.isEmpty else { return }
        let dialog = NSAlert()
        dialog.messageText = L10n.text("撤销全部目录授权？")
        dialog.informativeText = L10n.text("将停止文件搜索并清除已保存的目录凭证。App 搜索不受影响。")
        dialog.addButton(withTitle: L10n.text("保留"))
        dialog.addButton(withTitle: L10n.text("撤销全部授权"))
        dialog.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            self.revokeFolders(Set(self.roots.map(\.path)))
        }
    }
    func saveShortcut(_ next: LauncherShortcut) -> Bool {
        guard !next.matches(previewShortcut), hotkey.register(next) else { return false }
        activeShortcut = next
        if let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: LauncherShortcut.preferenceKey)
        }
        return true
    }

    private func savePreviewShortcut(_ next: LauncherShortcut) -> Bool {
        guard next.isValidForPreview, !next.matches(LauncherShortcut.preferredLauncher), activeShortcut?.matches(next) != true,
              let data = try? JSONEncoder().encode(next) else { return false }
        previewShortcut = next
        UserDefaults.standard.set(data, forKey: LauncherShortcut.previewPreferenceKey)
        previewMenuItem?.keyEquivalent = next.matches(LauncherShortcut.defaultPreview) ? "y" : ""
        updateSearchFooter()
        return true
    }
    func showIssues() {
        guard let window = settings?.window else { return }
        let dialog = NSAlert()
        dialog.messageText = L10n.text("搜索诊断")
        if preparingIndex {
            dialog.informativeText = L10n.text("正在同步")
            dialog.addButton(withTitle: L10n.text("完成"))
            dialog.beginSheetModal(for: window)
            return
        }
        let view = index.view()
        let panelLatency = lastPanelPresentationMilliseconds > 0
            ? L10n.format(" · 窗口准备 %@ ms", String(Int(lastPanelPresentationMilliseconds.rounded()))) : ""
        let hotkeyState = L10n.format(" · 快捷键 %@ 次（显示 %@ / 收起 %@）", L10n.number(hotkeyEventCount),
                                     L10n.number(hotkeyShowCount), L10n.number(hotkeyHideCount))
        let storageState = database.map { " · SQLite \(ByteCountFormatter.string(fromByteCount: $0.storageBytes, countStyle: .file))" }
            ?? L10n.text(" · 内存降级")
        let queryTiming = lastDatabaseSearchMilliseconds > 0
            ? L10n.format(" · 结果 %@ ms / 总数 %@ ms", String(Int(lastDatabaseSearchMilliseconds.rounded())),
                          String(Int(lastDatabaseCountMilliseconds.rounded()))) : ""
        if roots.isEmpty {
            dialog.informativeText = L10n.text("尚未授权目录。请在「文件夹」中添加目录。") + storageState + panelLatency + hotkeyState
        } else {
            let state = view.scanning ? (view.rebuilding ? L10n.text("正在建库") : L10n.text("正在同步")) : view.errorCount > 0 ? L10n.text("有访问提示") : L10n.text("索引已就绪")
            dialog.informativeText = L10n.format("%@ · 已收录 %@ 项", state, L10n.number(view.count)) + storageState + queryTiming + panelLatency + hotkeyState
        }
        dialog.addButton(withTitle: L10n.text("完成"))
        let canRefresh = !roots.isEmpty && !view.scanning
        if canRefresh { dialog.addButton(withTitle: L10n.text("刷新索引")) }
        if !roots.isEmpty {
            let details = NSTextView(frame: NSRect(x: 0, y: 0, width: 395, height: 125))
            details.isEditable = false; details.font = .systemFont(ofSize: 12)
            let issues = view.errorCount > 0 ? "\n\n" + L10n.format("访问提示（%@ 处）", L10n.number(view.errorCount)) + "\n" + view.errors.map(L10n.diagnostic).joined(separator: "\n") : ""
            let storageIssue = databaseError.map { "\n\n" + L10n.text("SQLite 已降级") + "\n" + L10n.diagnostic($0) } ?? ""
            details.string = L10n.text("搜索范围") + "\n" + roots.map(\.path).joined(separator: "\n") + issues + storageIssue
            details.isVerticallyResizable = true; details.autoresizingMask = [.width]
            let scroll = NSScrollView(frame: details.frame)
            scroll.documentView = details; scroll.hasVerticalScroller = true
            dialog.accessoryView = scroll
        }
        dialog.beginSheetModal(for: window) { [weak self] response in
            if canRefresh && response == .alertSecondButtonReturn { self?.rescan() }
        }
    }
    func alert(_ title: String, _ detail: String) { let a = NSAlert(); a.messageText = title; a.informativeText = detail; a.runModal() }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("result-cell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? ResultCell ?? ResultCell(frame: .zero)
        cell.identifier = identifier
        switch rows[row] {
        case .application(let entry):
            cell.showApplication(entry)
        case .file(let entry):
            let detail: String
            if order == .size {
                detail = entry.sizeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
                    ?? (entry.kind == "文件夹" ? "" : L10n.text("大小未知"))
            } else {
                let date = order == .created ? entry.created : entry.modified
                detail = date == .distantPast ? L10n.text("时间未知") : formatter.string(from: date)
            }
            cell.show(entry, date: detail)
        }
        return cell
    }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ResultRow() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showPanel(); return true }
}

AppLanguage.saved.applyToNativeControls()
let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
