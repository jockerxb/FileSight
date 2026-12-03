import AppKit
import QuickLookThumbnailing

final class PreviewGrid: NSCollectionView {
    static let columns = 4
    static let cardHeight: CGFloat = 126
    static let spacing: CGFloat = 8
    private static let sideInset: CGFloat = 5
    private var viewportSize: NSSize?
    var onOpen: (() -> Void)?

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

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty {
            switch event.charactersIgnoringModifiers {
            case "\r", "\u{3}": onOpen?(); return
            default: break
            }
        }
        super.keyDown(with: event)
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
        selectionIndexPaths = [item]
        return menu
    }
}

final class PreviewCard: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("PreviewCard")
    private let thumbnail = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    private var thumbnailRequest: QLThumbnailGenerator.Request?

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 9
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        caption.font = .systemFont(ofSize: 12, weight: .medium)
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
    }

    deinit { cancelThumbnail() }

    private func cancelThumbnail() {
        if let thumbnailRequest { QLThumbnailGenerator.shared.cancel(thumbnailRequest) }
        thumbnailRequest = nil
    }

    func show(name: String, path: String, icon: NSImage?, mediaURL: URL?) {
        cancelThumbnail()
        caption.stringValue = name
        view.toolTip = path
        thumbnail.image = icon
        guard let mediaURL else { return }
        let request = QLThumbnailGenerator.Request(fileAt: mediaURL, size: NSSize(width: 158, height: 90),
                                                   scale: view.window?.backingScaleFactor ?? 2,
                                                   representationTypes: .thumbnail)
        thumbnailRequest = request
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            DispatchQueue.main.async {
                guard let self, self.thumbnailRequest === request else { return }
                self.thumbnailRequest = nil
                if let representation { self.thumbnail.image = representation.nsImage }
            }
        }
    }
}
