import AppKit
import SearchCore
import UniformTypeIdentifiers

/// Shared artwork for both result views. No per-file icon lookups during scrolling.
enum ResultIcon: Hashable {
    case folder, document, sheet, slides, pdf, image, video, audio, archive, code, text, generic

    enum Size: Int { case list = 30, grid = 76 }

    private static let kinds: [String: ResultIcon] = {
        var map: [String: ResultIcon] = [:]
        for kind in FileTypeScope.document.indexedKinds ?? [] { map[kind] = .text }
        for kind in FileTypeScope.code.indexedKinds ?? [] { map[kind] = .code }
        for kind in ["zip", "rar", "7z", "gz", "tar", "bz2", "xz"] { map[kind] = .archive }
        for category in FileCategory.allCases {
            let icon: ResultIcon = switch category {
            case .pdf: .pdf
            case .word: .document
            case .spreadsheet: .sheet
            case .presentation: .slides
            case .image: .image
            case .video: .video
            case .audio: .audio
            case .folder: .folder
            }
            for kind in category.indexedKinds { map[kind] = icon }
        }
        map["odt"] = .document
        map["ods"] = .sheet
        map["odp"] = .slides
        return map
    }()

    init(kind: String) {
        self = Self.kinds[kind.lowercased()] ?? .generic
    }

    // Quick Look also supports media extensions outside the search categories.
    static func gridIcon(for kind: String) -> ResultIcon {
        let icon = ResultIcon(kind: kind)
        guard icon == .generic, let type = UTType(filenameExtension: kind) else { return icon }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        return icon
    }

    var usesThumbnail: Bool { self == .image || self == .video }

    // Only two sizes per icon, independent of the number of search results.
    @MainActor private static var cache: [Size: [ResultIcon: NSImage]] = [:]

    @MainActor func artwork(size: Size) -> NSImage {
        if let cached = Self.cache[size]?[self] { return cached }
        let side = CGFloat(size.rawValue)
        let folder = self == .folder ? NSWorkspace.shared.icon(for: .folder) : nil
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { bounds in
            if let folder {
                folder.draw(in: bounds)
                return true
            }
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.scaleBy(x: side / 76, y: side / 76)
            drawPage(in: context)
            return true
        }
        Self.cache[size, default: [:]][self] = image
        return image
    }

    private var color: NSColor {
        switch self {
        case .document: NSColor(srgbRed: 0.26, green: 0.52, blue: 0.96, alpha: 1)
        case .sheet: NSColor(srgbRed: 0.09, green: 0.66, blue: 0.39, alpha: 1)
        case .slides: NSColor(srgbRed: 0.98, green: 0.71, blue: 0.02, alpha: 1)
        case .pdf: NSColor(srgbRed: 0.93, green: 0.27, blue: 0.26, alpha: 1)
        case .image: NSColor(srgbRed: 0.14, green: 0.55, blue: 0.90, alpha: 1)
        case .video: NSColor(srgbRed: 0.56, green: 0.39, blue: 0.86, alpha: 1)
        case .audio: NSColor(srgbRed: 0.87, green: 0.22, blue: 0.47, alpha: 1)
        case .code: NSColor(srgbRed: 0.11, green: 0.57, blue: 0.61, alpha: 1)
        case .archive, .text, .generic, .folder: NSColor(srgbRed: 0.45, green: 0.51, blue: 0.61, alpha: 1)
        }
    }

    private func drawPage(in context: CGContext) {
        let page = CGMutablePath()
        page.move(to: CGPoint(x: 47, y: 72))
        page.addLine(to: CGPoint(x: 65, y: 54))
        page.addArc(tangent1End: CGPoint(x: 65, y: 4), tangent2End: CGPoint(x: 11, y: 4), radius: 5)
        page.addArc(tangent1End: CGPoint(x: 11, y: 4), tangent2End: CGPoint(x: 11, y: 72), radius: 5)
        page.addArc(tangent1End: CGPoint(x: 11, y: 72), tangent2End: CGPoint(x: 47, y: 72), radius: 5)
        page.closeSubpath()
        context.addPath(page)
        context.clip()
        color.setFill()
        context.fill(page.boundingBox)
        NSColor.black.withAlphaComponent(0.22).setFill()
        context.fill(CGRect(x: 47, y: 54, width: 18, height: 18))

        NSColor.white.setFill()
        NSColor.white.setStroke()
        context.setLineWidth(4)
        switch self {
        case .document, .text:
            for (y, width) in [(40, 32), (30, 32), (20, 21)] {
                context.fill(CGRect(x: 22, y: y, width: width, height: 5))
            }
        case .sheet, .slides:
            context.stroke(CGRect(x: 23, y: 21, width: 30, height: 22))
            if self == .sheet {
                context.fill(CGRect(x: 35, y: 21, width: 3.5, height: 22))
                context.fill(CGRect(x: 23, y: 30, width: 30, height: 3.5))
            }
        case .pdf:
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 19, weight: .bold), .foregroundColor: NSColor.white
            ]
            let text = "PDF" as NSString
            let size = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: 38 - size.width / 2, y: 32 - size.height / 2), withAttributes: attrs)
        case .image:
            context.fillEllipse(in: CGRect(x: 23, y: 39, width: 9, height: 9))
            context.addLines(between: [.init(x: 21, y: 19), .init(x: 21, y: 26), .init(x: 30, y: 36),
                                       .init(x: 36, y: 30), .init(x: 45, y: 41), .init(x: 55, y: 30), .init(x: 55, y: 19)])
            context.fillPath()
        case .video:
            context.addLines(between: [.init(x: 30, y: 18), .init(x: 53, y: 32), .init(x: 30, y: 46)])
            context.fillPath()
        case .archive:
            for i in 0..<8 { context.fill(CGRect(x: 33 + i % 2 * 5, y: 67 - i * 5, width: 5, height: 5)) }
            context.stroke(CGRect(x: 32, y: 17, width: 12, height: 14))
        case .audio, .code:
            let name = self == .audio ? "waveform" : "chevron.left.forwardslash.chevron.right"
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [.white])) else { return }
            let height = 36 * symbol.size.height / symbol.size.width
            symbol.draw(in: CGRect(x: 20, y: 32 - height / 2, width: 36, height: height))
        case .generic, .folder: break
        }
    }
}
