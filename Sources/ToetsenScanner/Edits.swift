import Foundation
import CoreGraphics
import CoreImage
import CoreText

// MARK: - Model

/// Point in normalised page coordinates (0...1, origin top-left).
struct NPoint: Codable, Hashable {
    var x: Double
    var y: Double
}

/// Markup drawn on top of the cleaned page (never removed by the answer cleaning).
struct Annotation: Identifiable, Codable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        case text, rectangle, oval, line, arrow, sketch

        var dutchName: String {
            switch self {
            case .text: return "tekst"
            case .rectangle: return "rechthoek"
            case .oval: return "ovaal"
            case .line: return "lijn"
            case .arrow: return "pijl"
            case .sketch: return "schets"
            }
        }
    }
    var id = UUID()
    var kind: Kind
    /// text: [top-left]; shapes/lines: [start, end]; sketch: the stroke.
    var points: [NPoint]
    var text = ""
    /// In PDF points (1/72 inch), so markup keeps its size whatever the scan resolution.
    var lineWidth: Double = 2
    var fontSize: Double = 14
    /// 0 = black … 1 = white (the output is grayscale).
    var gray: Double = 0

    func moved(dx: Double, dy: Double) -> Annotation {
        var a = self
        a.points = points.map { NPoint(x: $0.x + dx, y: $0.y + dy) }
        return a
    }
}

/// Every edit of a page. The original scan is never changed, so undo and revert are exact.
/// Pipeline: quarter turns → flips → straighten → crop → exposure/contrast/sharpness.
/// Regions and annotations are stored in the coordinates of the final (edited) page.
struct PageEdits: Codable, Hashable {
    var quarterTurns = 0          // clockwise, 0...3
    var flipH = false
    var flipV = false
    var straighten: Double = 0    // degrees, positive = clockwise
    var crop: NormRect?           // in straightened-page coordinates
    var exposure: Double = 0      // EV
    var contrast: Double = 1
    var sharpness: Double = 0     // 0...1
    var regions: [EditRegion] = []
    var annotations: [Annotation] = []
    /// Off once the user adjusts a detected picture: its areas are then fixed "keep" regions.
    var autoPictures = true

    /// The part that changes pixels of the page image.
    var imageKey: PageEdits { var e = self; e.regions = []; e.annotations = []; e.autoPictures = true; return e }
    /// The part that changes the cleaned result (markup is drawn on top separately).
    var cleaningKey: PageEdits { var e = self; e.annotations = []; return e }
    var isIdentityImage: Bool { imageKey == PageEdits() }

    func pointSize(base: CGSize) -> CGSize {
        var s = quarterTurns % 2 == 1 ? CGSize(width: base.height, height: base.width) : base
        if let c = crop { s = CGSize(width: s.width * c.w, height: s.height * c.h) }
        return s
    }

    // MARK: Geometry edits (keep regions, markup and crop on the same content)

    enum Transform {
        case clockwise, counterClockwise, flipHorizontal, flipVertical
        case crop(NormRect)
    }

    static func map(_ p: NPoint, _ t: Transform) -> NPoint {
        switch t {
        case .clockwise: return NPoint(x: 1 - p.y, y: p.x)
        case .counterClockwise: return NPoint(x: p.y, y: 1 - p.x)
        case .flipHorizontal: return NPoint(x: 1 - p.x, y: p.y)
        case .flipVertical: return NPoint(x: p.x, y: 1 - p.y)
        case .crop(let c): return NPoint(x: (p.x - c.x) / c.w, y: (p.y - c.y) / c.h)
        }
    }

    static func map(_ r: NormRect, _ t: Transform) -> NormRect {
        let a = map(NPoint(x: r.x, y: r.y), t), b = map(NPoint(x: r.x + r.w, y: r.y + r.h), t)
        return NormRect(x: min(a.x, b.x), y: min(a.y, b.y), w: abs(a.x - b.x), h: abs(a.y - b.y))
    }

    private mutating func remapContent(_ t: Transform) {
        regions = regions.compactMap { r in
            var r = r
            let m = Self.map(r.rect, t)
            // Clip to the page; drop areas that fell outside (after a crop).
            let x0 = max(0, m.x), y0 = max(0, m.y), x1 = min(1, m.x + m.w), y1 = min(1, m.y + m.h)
            guard x1 - x0 > 0.002, y1 - y0 > 0.002 else { return nil }
            r.rect = NormRect(x: x0, y: y0, w: x1 - x0, h: y1 - y0)
            return r
        }
        annotations = annotations.map { a in
            var a = a
            a.points = a.points.map { Self.map($0, t) }
            return a
        }
    }

    mutating func rotate(clockwise: Bool) {
        // Flips are applied after the rotation; with one flip active the turn direction mirrors.
        let effectiveClockwise = (flipH != flipV) ? !clockwise : clockwise
        quarterTurns = (quarterTurns + (effectiveClockwise ? 1 : 3)) % 4
        let t: Transform = clockwise ? .clockwise : .counterClockwise
        if let c = crop { crop = Self.map(c, t) }
        remapContent(t)
    }

    mutating func flip(horizontal: Bool) {
        if horizontal { flipH.toggle() } else { flipV.toggle() }
        straighten = -straighten
        let t: Transform = horizontal ? .flipHorizontal : .flipVertical
        if let c = crop { crop = Self.map(c, t) }
        remapContent(t)
    }

    /// `rect` is in the current (already cropped) page coordinates.
    mutating func applyCrop(_ rect: NormRect) {
        let c = NormRect(x: max(0, rect.x), y: max(0, rect.y),
                         w: min(1 - max(0, rect.x), rect.w), h: min(1 - max(0, rect.y), rect.h))
        guard c.w > 0.01, c.h > 0.01 else { return }
        if let p = crop {
            crop = NormRect(x: p.x + c.x * p.w, y: p.y + c.y * p.h, w: c.w * p.w, h: c.h * p.h)
        } else {
            crop = c
        }
        remapContent(.crop(c))
    }
}

extension CleanSettings {
    /// Settings for one page: no automatic picture detection once its pictures were adjusted by hand.
    func effective(for edits: PageEdits) -> CleanSettings {
        var s = self
        if !edits.autoPictures { s.protectPictures = false }
        return s
    }
}

// MARK: - Rendering the edited page

enum EditRenderer {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func render(_ original: CGImage, _ e: PageEdits) -> CGImage? {
        if e.isIdentityImage { return original }
        var ci = CIImage(cgImage: original)
        func toOrigin() { ci = ci.transformed(by: CGAffineTransform(translationX: -ci.extent.minX, y: -ci.extent.minY)) }

        if e.quarterTurns % 4 != 0 {
            ci = ci.transformed(by: CGAffineTransform(rotationAngle: -CGFloat(e.quarterTurns % 4) * .pi / 2))
            toOrigin()
        }
        if e.flipH { ci = ci.transformed(by: CGAffineTransform(scaleX: -1, y: 1)); toOrigin() }
        if e.flipV { ci = ci.transformed(by: CGAffineTransform(scaleX: 1, y: -1)); toOrigin() }
        let pageExtent = CGRect(origin: .zero, size: CGSize(width: ci.extent.width.rounded(), height: ci.extent.height.rounded()))

        if abs(e.straighten) > 0.001, let f = CIFilter(name: "CIStraightenFilter") {
            // Rotates and enlarges just enough that no empty corners appear (like Preview).
            f.setValue(ci.clampedToExtent().cropped(to: pageExtent), forKey: kCIInputImageKey)
            f.setValue(-e.straighten * .pi / 180, forKey: kCIInputAngleKey)
            if let out = f.outputImage { ci = out.cropped(to: pageExtent) }
        }
        if let c = e.crop {
            let ext = pageExtent
            let r = CGRect(x: ext.minX + c.x * ext.width, y: ext.minY + (1 - c.y - c.h) * ext.height,
                           width: c.w * ext.width, height: c.h * ext.height).integral.intersection(ext)
            ci = ci.cropped(to: r)
            toOrigin()
        }
        if abs(e.exposure) > 0.001, let f = CIFilter(name: "CIExposureAdjust") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(e.exposure, forKey: kCIInputEVKey)
            ci = f.outputImage ?? ci
        }
        if abs(e.contrast - 1) > 0.001, let f = CIFilter(name: "CIColorControls") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(e.contrast, forKey: kCIInputContrastKey)
            f.setValue(1.0, forKey: kCIInputSaturationKey)
            f.setValue(0.0, forKey: kCIInputBrightnessKey)
            ci = f.outputImage ?? ci
        }
        if e.sharpness > 0.001, let f = CIFilter(name: "CISharpenLuminance") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(e.sharpness * 1.5, forKey: kCIInputSharpnessKey)
            ci = f.outputImage ?? ci
        }
        let rect = CGRect(origin: .zero, size: CGSize(width: ci.extent.width.rounded(), height: ci.extent.height.rounded()))
        return context.createCGImage(ci, from: rect, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}

// MARK: - Auto straighten

enum Deskew {
    /// Returns the clockwise rotation (degrees) that makes the text lines horizontal.
    /// Classic projection-profile method: text rows give the sharpest row histogram when level.
    static func detect(_ image: CGImage) -> Double? {
        let targetW = 900
        let scale = min(1, Double(targetW) / Double(image.width))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        var gray = [UInt8](repeating: 255, count: w * h)
        let ok = gray.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        // Dark pixels, relative to the paper level.
        var hist = [Int](repeating: 0, count: 256)
        for v in gray { hist[Int(v)] += 1 }
        var paper = 255, best = -1
        for v in 100...255 where hist[v] > best { best = hist[v]; paper = v }
        let threshold = paper * 6 / 10
        var xs: [Double] = [], ys: [Double] = []
        for y in 0..<h { for x in 0..<w where Int(gray[y * w + x]) < threshold { xs.append(Double(x)); ys.append(Double(y)) } }
        guard xs.count > 200 else { return nil }

        func score(_ deg: Double) -> Double {
            let a = deg * .pi / 180, s = sin(a), c = cos(a)
            let rows = h + w
            var bins = [Int](repeating: 0, count: rows * 2)
            for i in 0..<xs.count {
                // y-down coordinates: rotating the content clockwise by `a`.
                let yr = xs[i] * s + ys[i] * c
                let b = Int(yr) + rows
                if b >= 0 && b < bins.count { bins[b] += 1 }
            }
            var sum = 0.0
            for v in bins where v > 0 { sum += Double(v * v) }
            return sum
        }
        var bestAngle = 0.0, bestScore = -1.0
        for step in stride(from: -15.0, through: 15.0, by: 0.5) {
            let sc = score(step)
            if sc > bestScore { bestScore = sc; bestAngle = step }
        }
        let coarse = bestAngle
        for step in stride(from: coarse - 0.5, through: coarse + 0.5, by: 0.05) {
            let sc = score(step)
            if sc > bestScore { bestScore = sc; bestAngle = step }
        }
        return (bestAngle * 100).rounded() / 100
    }
}

// MARK: - Drawing markup (shared by the editor and the PDF export)

enum AnnotationDrawer {
    /// Draws into a context whose coordinates are y-down with the page at (0, 0, size).
    /// `scale` = context units per PDF point.
    static func draw(_ annotations: [Annotation], in cg: CGContext, size: CGSize, scale: CGFloat) {
        for a in annotations { draw(a, in: cg, size: size, scale: scale) }
    }

    static func point(_ p: NPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: p.x * size.width, y: p.y * size.height)
    }

    static func draw(_ a: Annotation, in cg: CGContext, size: CGSize, scale: CGFloat) {
        guard let first = a.points.first else { return }
        let color = CGColor(gray: a.gray, alpha: 1)
        let lw = max(0.5, a.lineWidth * scale)
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setStrokeColor(color)
        cg.setFillColor(color)
        cg.setLineWidth(lw)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        let p0 = point(first, size)
        let p1 = a.points.count > 1 ? point(a.points[1], size) : p0
        let box = CGRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y), width: abs(p1.x - p0.x), height: abs(p1.y - p0.y))

        switch a.kind {
        case .rectangle:
            cg.stroke(box)
        case .oval:
            cg.strokeEllipse(in: box)
        case .line, .arrow:
            cg.move(to: p0)
            cg.addLine(to: p1)
            cg.strokePath()
            if a.kind == .arrow {
                let angle = atan2(p1.y - p0.y, p1.x - p0.x)
                let len = max(9 * scale, lw * 4)
                let spread: CGFloat = .pi / 7
                cg.move(to: p1)
                cg.addLine(to: CGPoint(x: p1.x - len * cos(angle - spread), y: p1.y - len * sin(angle - spread)))
                cg.addLine(to: CGPoint(x: p1.x - len * cos(angle + spread), y: p1.y - len * sin(angle + spread)))
                cg.closePath()
                cg.fillPath()
            }
        case .sketch:
            cg.move(to: p0)
            for p in a.points.dropFirst() { cg.addLine(to: point(p, size)) }
            cg.strokePath()
        case .text:
            let font = CTFontCreateWithName("Helvetica" as CFString, max(1, a.fontSize * scale), nil)
            let ascent = CTFontGetAscent(font), lineHeight = ascent + CTFontGetDescent(font) + CTFontGetLeading(font)
            for (i, lineText) in a.text.components(separatedBy: "\n").enumerated() {
                let attr = NSAttributedString(string: lineText, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                ])
                let line = CTLineCreateWithAttributedString(attr)
                cg.saveGState()
                cg.textMatrix = .identity
                cg.translateBy(x: p0.x, y: p0.y + ascent + CGFloat(i) * lineHeight)
                cg.scaleBy(x: 1, y: -1)   // Core Text draws y-up
                cg.textPosition = .zero
                CTLineDraw(line, cg)
                cg.restoreGState()
            }
        }
    }

    /// Bounding box in the same y-down units as `draw`.
    static func bounds(_ a: Annotation, size: CGSize, scale: CGFloat) -> CGRect {
        guard let first = a.points.first else { return .zero }
        let p0 = point(first, size)
        switch a.kind {
        case .text:
            let font = CTFontCreateWithName("Helvetica" as CFString, max(1, a.fontSize * scale), nil)
            let lineHeight = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
            let lines = a.text.components(separatedBy: "\n")
            var width: CGFloat = 0
            for l in lines {
                let attr = NSAttributedString(string: l, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
                width = max(width, CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attr), nil, nil, nil)))
            }
            return CGRect(x: p0.x, y: p0.y, width: max(width, 8), height: lineHeight * CGFloat(max(1, lines.count)))
        default:
            let pts = a.points.map { point($0, size) }
            let xs = pts.map(\.x), ys = pts.map(\.y)
            let r = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            return r.insetBy(dx: -max(3, a.lineWidth * scale), dy: -max(3, a.lineWidth * scale))
        }
    }

    /// Topmost annotation under a point (y-down units), for selecting.
    static func hit(_ annotations: [Annotation], at p: CGPoint, size: CGSize, scale: CGFloat) -> Annotation? {
        annotations.last { bounds($0, size: size, scale: scale).insetBy(dx: -4, dy: -4).contains(p) }
    }
}
