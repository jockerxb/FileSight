import AppKit
import Quartz
import Carbon

final class FilePreviewPanel: NSPanel {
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
        content.addSubview(reveal)
        view.translatesAutoresizingMaskIntoConstraints = false
        reveal.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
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

    func showFile(_ url: URL) {
        fileURL = url
        title = url.lastPathComponent
        previewView.previewItem = url as NSURL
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
