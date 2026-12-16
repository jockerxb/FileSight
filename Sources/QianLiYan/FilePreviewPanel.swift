import AppKit
import Quartz
import Carbon

// Present the decoded bitmap directly, without a second NSImage drawing cache.
private final class PreviewBitmap: NSView {
    private let frameLayer = CALayer()
    var bitmap: CGImage? {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            frameLayer.contents = bitmap
            fit()
            CATransaction.commit()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
        frameLayer.contentsGravity = .resizeAspect
        layer?.addSublayer(frameLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fit()
        CATransaction.commit()
    }

    private func fit() {
        guard let bitmap else { return }
        let width = min(bounds.width, CGFloat(bitmap.width))
        let height = min(bounds.height, CGFloat(bitmap.height))
        frameLayer.frame = CGRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2,
                                  width: width, height: height)
    }
}

final class FilePreviewPanel: NSPanel {
    let images = PreviewImages()
    private let still = PreviewBitmap(frame: .zero)
    var displayedBitmap: CGImage? { still.bitmap }
    let previewView: QLPreviewView
    private(set) var fileURL: URL
    let shortcut: LauncherShortcut
    var onNavigate: ((Int) -> Void)?

    init?(url: URL, shortcut: LauncherShortcut, revealTarget: AnyObject, revealAction: Selector) {
        let frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        guard let view = QLPreviewView(frame: frame, style: .normal) else { return nil }
        previewView = view
        fileURL = url
        self.shortcut = shortcut
        super.init(contentRect: frame, styleMask: [.titled, .closable],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        view.shouldCloseWithWindow = true
        let reveal = NSButton(title: L10n.text("在访达中显示"), target: revealTarget, action: revealAction)
        let content = NSView()
        content.addSubview(view)
        still.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        still.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        still.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(still)
        content.addSubview(reveal)
        view.translatesAutoresizingMaskIntoConstraints = false
        reveal.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            still.topAnchor.constraint(equalTo: view.topAnchor),
            still.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            still.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            still.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            view.topAnchor.constraint(equalTo: content.topAnchor),
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: reveal.topAnchor, constant: -8),
            reveal.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            reveal.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10)
        ])
        contentView = content
        showFile(url)
    }

    func showFile(_ url: URL, image: CGImage? = nil) {
        fileURL = url
        title = url.lastPathComponent
        still.bitmap = image
        still.isHidden = image == nil
        previewView.isHidden = image != nil
        previewView.previewItem = image == nil ? url as NSURL : nil
    }

    func prepareImages(neighbors: [String], roots: [String]) {
        let url = fileURL
        let size = contentView?.bounds.size ?? frame.size
        images.prepare(current: url.path, neighbors: neighbors, roots: roots,
                       size: size, scale: backingScaleFactor, displayed: still.bitmap) { [weak self] bitmap in
            guard let self, self.fileURL == url else { return }
            if let bitmap { self.still.bitmap = bitmap }
            else { self.showFile(url) }
        }
    }

    override func close() {
        images.clear()
        still.bitmap = nil
        super.close()
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func sendEvent(_ event: NSEvent) {
        if shortcut.matches(event) {
            if !event.isARepeat { close() }
            return
        }
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty {
            switch Int(event.keyCode) {
            case kVK_LeftArrow, kVK_UpArrow: onNavigate?(-1); return
            case kVK_RightArrow, kVK_DownArrow: onNavigate?(1); return
            case kVK_Escape: close(); return
            default: break
            }
        }
        super.sendEvent(event)
    }
}
