import SwiftUI
import CoreGraphics

/// Options that control how answers are removed.
struct CleanSettings: Codable, Hashable {
    var removeBlue = true
    var removeRed = true
    var removeGreen = true
    var removeOtherColors = true
    var removePencil = false
    var protectPictures = true
    /// 0 = only remove strongly coloured ink, 1 = also remove faint/pale ink.
    var sensitivity: Double = 0.5
}

enum RegionKind: String, Codable, Hashable {
    /// Paint the area white (for answers the automatic pass missed, e.g. black pen).
    case erase
    /// Treat the area as a picture: keep it untouched, in clear grayscale.
    case keep
}

/// Rectangle in normalised page coordinates (0...1, origin top-left).
struct NormRect: Codable, Hashable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    /// Pixel bounds, end-exclusive and clamped to the image.
    func pixelBounds(width: Int, height: Int) -> (x0: Int, y0: Int, x1: Int, y1: Int) {
        let x0 = max(0, min(width, Int((x * Double(width)).rounded(.down))))
        let y0 = max(0, min(height, Int((y * Double(height)).rounded(.down))))
        let x1 = max(x0, min(width, Int(((x + w) * Double(width)).rounded(.up))))
        let y1 = max(y0, min(height, Int(((y + h) * Double(height)).rounded(.up))))
        return (x0, y0, x1, y1)
    }

    /// Kept inside the page, at least a few pixels big.
    var clampedToPage: NormRect {
        let x0 = max(0, min(x, 1)), y0 = max(0, min(y, 1))
        let x1 = max(x0 + 0.005, min(1, x + w)), y1 = max(y0 + 0.005, min(1, y + h))
        return NormRect(x: x0, y: y0, w: min(1, x1) - x0, h: min(1, y1) - y0)
    }

    func viewRect(in frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + x * frame.width,
               y: frame.minY + y * frame.height,
               width: w * frame.width,
               height: h * frame.height)
    }
}

struct EditRegion: Identifiable, Codable, Hashable {
    var id = UUID()
    var kind: RegionKind
    var rect: NormRect
    /// A detected picture that the user adjusted (turned into a fixed "keep" area).
    var fromDetection = false
}

/// One scanned page: the original scan plus non-destructive edits.
@MainActor
final class PageItem: ObservableObject, Identifiable {
    let id = UUID()
    let original: CGImage
    /// Physical size of the original page in PDF points (1/72 inch).
    let basePointSize: CGSize

    @Published var edits = PageEdits() {
        didSet { if edits.imageKey != oldValue.imageKey { scheduleRender() } }
    }
    /// The edited page (rotation, crop, adjustments…), before answer cleaning.
    @Published private(set) var image: CGImage
    @Published private(set) var thumbnail: CGImage?
    /// Bumped whenever `image` changes, so the cleaned result is recomputed.
    @Published private(set) var imageRevision = 0
    /// The edits that `image` currently reflects (rendering runs in the background).
    private(set) var renderedImageKey = PageEdits()

    @Published var processed: CGImage?
    @Published var pictures: [NormRect] = []
    var processedKey: Int?

    private var renderTask: Task<Void, Never>?

    var pointSize: CGSize { edits.pointSize(base: basePointSize) }
    var regions: [EditRegion] { edits.regions }
    var annotations: [Annotation] { edits.annotations }
    var imageIsCurrent: Bool { renderedImageKey == edits.imageKey }

    init(image: CGImage, pointSize: CGSize) {
        self.original = image
        self.basePointSize = pointSize
        self.image = image
        self.thumbnail = ImageUtil.scaled(image, maxSide: 240)
    }

    private func scheduleRender() {
        renderTask?.cancel()
        let original = self.original, edits = self.edits
        renderTask = Task { [weak self] in
            let img = await Task.detached(priority: .userInitiated) { EditRenderer.render(original, edits) }.value
            guard !Task.isCancelled, let self, let img else { return }
            self.image = img
            self.thumbnail = ImageUtil.scaled(img, maxSide: 240)
            self.renderedImageKey = edits.imageKey
            self.processed = nil
            self.pictures = []
            self.processedKey = nil
            self.imageRevision += 1
        }
    }
}

/// One test (a group of consecutive pages belonging to the same subject).
struct TestItem: Identifiable {
    let id = UUID()
    var name: String
    var subject: String
    var pages: [PageItem]
}

enum AreaSelection: Equatable {
    case region(UUID)
    /// Index into the page's automatically detected pictures.
    case picture(Int)
}

struct PreviewDocument: Identifiable {
    let id = UUID()
    let url: URL
    let subject: String
    let pageCount: Int
    let startPage: Int
}

enum EditTool: String, CaseIterable, Identifiable {
    case select, erase, keep, crop, text, rectangle, oval, line, arrow, sketch
    var id: String { rawValue }

    static let cleaningTools: [EditTool] = [.erase, .keep, .crop]
    static let markupTools: [EditTool] = [.text, .rectangle, .oval, .line, .arrow, .sketch]
    var isMarkup: Bool { Self.markupTools.contains(self) }

    var label: String {
        switch self {
        case .select: return "Selecteer"
        case .erase: return "Wisgebied"
        case .keep: return "Bewaar als afbeelding"
        case .crop: return "Snijd bij"
        case .text: return "Tekst"
        case .rectangle: return "Rechthoek"
        case .oval: return "Ovaal"
        case .line: return "Lijn"
        case .arrow: return "Pijl"
        case .sketch: return "Schets"
        }
    }
    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .erase: return "eraser"
        case .keep: return "photo"
        case .crop: return "crop"
        case .text: return "textformat"
        case .rectangle: return "rectangle"
        case .oval: return "circle"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .sketch: return "scribble"
        }
    }
    var help: String {
        switch self {
        case .select: return "Selecteer, verplaats of verwijder markeringen"
        case .erase: return "Sleep over een antwoord dat de automatische opschoning miste"
        case .keep: return "Sleep over een tekening die niet opgeschoond mag worden"
        case .crop: return "Sleep over het deel dat je wilt bewaren en klik dan op Snijd bij"
        case .text: return "Klik om tekst toe te voegen"
        case .sketch: return "Teken uit de vrije hand"
        default: return "Sleep om een \(label.lowercased()) te tekenen"
        }
    }
    var annotationKind: Annotation.Kind? {
        switch self {
        case .text: return .text
        case .rectangle: return .rectangle
        case .oval: return .oval
        case .line: return .line
        case .arrow: return .arrow
        case .sketch: return .sketch
        default: return nil
        }
    }
}

enum ImageUtil {
    static func scaled(_ image: CGImage, maxSide: Int) -> CGImage? {
        let s = Double(maxSide) / Double(max(image.width, image.height))
        let w = max(1, Int(Double(image.width) * min(1, s)))
        let h = max(1, Int(Double(image.height) * min(1, s)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    static func gray(_ pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                       bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func crop(_ image: CGImage, topFraction: Double) -> CGImage? {
        let h = Int(Double(image.height) * topFraction)
        return image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: max(1, h)))
    }
}
