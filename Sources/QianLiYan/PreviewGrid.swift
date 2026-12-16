import AppKit
import QuickLookThumbnailing
import SearchCore

final class PreviewGrid: NSCollectionView {
    static let columns = 4
    static let cardHeight: CGFloat = 126
    static let spacing: CGFloat = 8
    private static let sideInset: CGFloat = 5
    private var viewportSize: NSSize?
    var onOpen: (() -> Void)?
    var onSelectionChanged: (() -> Void)?

    // AppKit skips delegate notifications for programmatic selection, including
    // right-click, preview navigation and restoring a previous search.
    override var selectionIndexPaths: Set<IndexPath> {
        didSet { if oldValue != selectionIndexPaths { onSelectionChanged?() } }
    }
    var onCopyFiles: (() -> Void)?

    @objc func copy(_ sender: Any?) { onCopyFiles?() }

    func configureLayout() {
        let layout = NSCollectionViewFlowLayout()
        layout.sectionInset = NSEdgeInsets(top: 5, left: Self.sideInset, bottom: 5, right: Self.sideInset)
        layout.minimumLineSpacing = Self.spacing
        layout.minimumInteritemSpacing = Self.spacing
        collectionViewLayout = layout
    }

    func updateViewport(_ size: NSSize) {
        guard size.width > 0, size.height > 0 else {
            viewportSize = nil
            return
        }
        guard viewportSize != size, let layout = collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        viewportSize = size
        let columns = CGFloat(Self.columns)
        let available = size.width - 2 * Self.sideInset - (columns - 1) * Self.spacing
        let itemSize = NSSize(width: max(1, floor(available / columns)), height: Self.cardHeight)
        if layout.itemSize != itemSize {
            layout.itemSize = itemSize
        }
        // A size change can expose items while the window is still expanding,
        // even when the column widths are unchanged.
        layout.invalidateLayout()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
        if event.clickCount == 2, indexPathForItem(at: convert(event.locationInWindow, from: nil)) != nil {
            onOpen?()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let item = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        if !selectionIndexPaths.contains(item) { selectionIndexPaths = [item] }
        return menu
    }
}

final class PreviewCard: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("PreviewCard")
    private let thumbnail = NSImageView()
    private let caption = ResultNameLabel(labelWithString: "")
    private static let checks = DispatchQueue(label: "filesight.thumbnail-checks", qos: .userInitiated)
    private static let active = NSHashTable<PreviewCard>.weakObjects()
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private var validation: DispatchWorkItem?
    private var generation = 0
    private var thumbnailRequest: QLThumbnailGenerator.Request?

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 9
        caption.font = .systemFont(ofSize: 12, weight: .medium)
        caption.alignment = .center
        caption.lineBreakMode = .byTruncatingMiddle
        for subview in [thumbnail, caption] {
            view.addSubview(subview)
            subview.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            thumbnail.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            thumbnail.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            thumbnail.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            thumbnail.bottomAnchor.constraint(equalTo: caption.topAnchor, constant: -6),
            caption.leadingAnchor.constraint(equalTo: thumbnail.leadingAnchor),
            caption.trailingAnchor.constraint(equalTo: thumbnail.trailingAnchor),
            caption.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8)
        ])
    }

    override var isSelected: Bool {
        didSet {
            guard isViewLoaded else { return }
            view.layer?.backgroundColor = isSelected
                ? NSColor.controlAccentColor.withAlphaComponent(0.23).cgColor : nil
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelThumbnail()
        Self.active.remove(self)
        thumbnail.image = nil
        caption.toolTip = nil
        view.toolTip = nil
    }

    deinit { cancelThumbnail() }

    // Keep displayed images intact while releasing offscreen thumbnails.
    static func releaseCachedThumbnails() {
        cache.removeAllObjects()
    }

    static func clearThumbnails() {
        for card in active.allObjects {
            card.cancelThumbnail()
            card.thumbnail.image = nil
        }
        active.removeAllObjects()
        releaseCachedThumbnails()
    }

    private func cancelThumbnail() {
        generation &+= 1
        validation?.cancel()
        validation = nil
        if let thumbnailRequest { QLThumbnailGenerator.shared.cancel(thumbnailRequest) }
        thumbnailRequest = nil
    }

    func show(_ result: LauncherResult, roots: [ScanRoot]) {
        cancelThumbnail()
        Self.active.remove(self)
        view.toolTip = result.path
        switch result {
        case .application(let app):
            caption.stringValue = app.name
            showPreview(NSWorkspace.shared.icon(forFile: app.path))
        case .file(let file):
            caption.stringValue = file.name
            let icon = ResultIcon.gridIcon(for: file.kind)
            thumbnail.imageScaling = .scaleProportionallyDown
            thumbnail.image = icon.artwork(size: .grid)
            if icon.usesThumbnail && !roots.isEmpty {
                requestThumbnail(path: file.path, mediaRoots: roots.map(\.path))
            }
        }
    }

    private func showPreview(_ image: NSImage) {
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.image = image
    }

    private func requestThumbnail(path: String, mediaRoots: [String]) {
        Self.active.add(self)
        let current = generation
        let scale = view.window?.backingScaleFactor ?? 2
        let work = DispatchWorkItem { [weak self] in
            // Validate the current file even on cache hits. A path can be
            // replaced, become cloud-only or lose its grant between searches.
            guard let file = LocalFiles.authorizedFile(at: path, roots: mediaRoots) else { return }
            let info = file.metadata
            let stamp = info.st_ctimespec
            let key = "\(scale):\(info.st_dev):\(info.st_ino):\(stamp.tv_sec):\(stamp.tv_nsec):\(info.st_size):\(path)"
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == current else { return }
                self.validation = nil
                self.loadThumbnail(url: file.url, scale: scale, key: key as NSString)
            }
        }
        validation = work
        Self.checks.async(execute: work)
    }

    private func loadThumbnail(url: URL, scale: CGFloat, key: NSString) {
        if let image = Self.cache.object(forKey: key) {
            showPreview(image)
            return
        }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: NSSize(width: 158, height: 90),
                                                   scale: scale, representationTypes: .thumbnail)
        thumbnailRequest = request
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            DispatchQueue.main.async {
                guard let self, self.thumbnailRequest === request else { return }
                self.thumbnailRequest = nil
                guard let representation else { return }
                let image = representation.nsImage
                let bitmap = representation.cgImage
                Self.cache.setObject(image, forKey: key, cost: bitmap.bytesPerRow * bitmap.height)
                self.showPreview(image)
            }
        }
    }
}
