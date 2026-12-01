import Foundation
import CoreGraphics

/// RGBA8 copy of a page image (row 0 = top).
struct Raster {
    let width: Int
    let height: Int
    var rgba: [UInt8]

    init?(cgImage: CGImage) {
        width = cgImage.width
        height = cgImage.height
        rgba = [UInt8](repeating: 255, count: width * height * 4)
        let w = width, h = height
        let ok = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        if !ok { return nil }
    }
}

/// Binary morphology on 0/1 masks using integral images (O(1) per pixel for any radius).
enum Morph {
    static func integral(_ m: [UInt8], _ w: Int, _ h: Int) -> [UInt32] {
        var ii = [UInt32](repeating: 0, count: (w + 1) * (h + 1))
        ii.withUnsafeMutableBufferPointer { I in
            m.withUnsafeBufferPointer { M in
                for y in 0..<h {
                    var row: UInt32 = 0
                    let base = (y + 1) * (w + 1), prev = y * (w + 1), src = y * w
                    for x in 0..<w {
                        row &+= UInt32(M[src + x])
                        I[base + x + 1] = I[prev + x + 1] &+ row
                    }
                }
            }
        }
        return ii
    }

    private static func box(_ m: [UInt8], _ w: Int, _ h: Int, _ r: Int, erode: Bool) -> [UInt8] {
        if r <= 0 { return m }
        let ii = integral(m, w, h)
        var out = [UInt8](repeating: 0, count: w * h)
        let W = w + 1
        ii.withUnsafeBufferPointer { I in
            out.withUnsafeMutableBufferPointer { O in
                for y in 0..<h {
                    let y0 = max(0, y - r), y1 = min(h - 1, y + r)
                    for x in 0..<w {
                        let x0 = max(0, x - r), x1 = min(w - 1, x + r)
                        let s = I[(y1 + 1) * W + x1 + 1] &- I[y0 * W + x1 + 1] &- I[(y1 + 1) * W + x0] &+ I[y0 * W + x0]
                        if erode {
                            O[y * w + x] = s == UInt32((x1 - x0 + 1) * (y1 - y0 + 1)) ? 1 : 0
                        } else {
                            O[y * w + x] = s > 0 ? 1 : 0
                        }
                    }
                }
            }
        }
        return out
    }

    static func dilate(_ m: [UInt8], _ w: Int, _ h: Int, _ r: Int) -> [UInt8] { box(m, w, h, r, erode: false) }
    static func erode(_ m: [UInt8], _ w: Int, _ h: Int, _ r: Int) -> [UInt8] { box(m, w, h, r, erode: true) }
}

enum Cleaner {
    struct Output {
        let width: Int
        let height: Int
        let gray: [UInt8]
        /// Automatically detected picture areas (normalised).
        let pictures: [NormRect]
        var cgImage: CGImage? { ImageUtil.gray(gray, width: width, height: height) }
    }

    // Hue buckets
    private static let red: UInt8 = 0, green: UInt8 = 1, blue: UInt8 = 2, other: UInt8 = 3, none: UInt8 = 255

    @inline(__always)
    private static func hueBucket(_ r: Int, _ g: Int, _ b: Int, _ mx: Int, _ c: Int) -> UInt8 {
        var h: Double
        if mx == r {
            h = Double(g - b) / Double(c)
            if h < 0 { h += 6 }
        } else if mx == g {
            h = Double(b - r) / Double(c) + 2
        } else {
            h = Double(r - g) / Double(c) + 4
        }
        h *= 60
        if h < 22 || h >= 335 { return red }
        if h >= 70 && h < 170 { return green }
        if h >= 170 && h < 268 { return blue }
        return other
    }

    static func process(image: CGImage, settings: CleanSettings, regions: [EditRegion]) -> Output? {
        guard let raster = Raster(cgImage: image) else { return nil }
        let w = raster.width, h = raster.height, n = w * h
        // Scale factor relative to an A4 page scanned at 200 dpi.
        let scale = max(0.3, Double(min(w, h)) / 1654.0)

        // 1. Luminance, chroma and hue per pixel.
        var lum = [UInt8](repeating: 0, count: n)
        var chroma = [UInt8](repeating: 0, count: n)
        var hue = [UInt8](repeating: none, count: n)
        var hist = [Int](repeating: 0, count: 256)
        raster.rgba.withUnsafeBufferPointer { P in
            lum.withUnsafeMutableBufferPointer { L in
                chroma.withUnsafeMutableBufferPointer { C in
                    hue.withUnsafeMutableBufferPointer { H in
                        for i in 0..<n {
                            let r = Int(P[i &* 4]), g = Int(P[i &* 4 &+ 1]), b = Int(P[i &* 4 &+ 2])
                            let mx = max(r, max(g, b)), mn = min(r, min(g, b))
                            let l = (299 &* r &+ 587 &* g &+ 114 &* b) / 1000
                            L[i] = UInt8(l)
                            C[i] = UInt8(mx &- mn)
                            if mx &- mn >= 12 { H[i] = hueBucket(r, g, b, mx, mx &- mn) }
                            hist[l] &+= 1
                        }
                    }
                }
            }
        }

        // 2. Paper white and ink black levels (normalises grey/yellowish scans).
        var paper = 255, bestCount = -1
        for v in 100...255 {
            var s = 0
            for k in max(0, v - 2)...min(255, v + 2) { s += hist[k] }
            if s > bestCount { bestCount = s; paper = v }
        }
        paper = max(paper, 140)
        var black = 0, acc = 0
        let blackTarget = n / 300
        for v in 0...255 { acc += hist[v]; if acc >= blackTarget { black = v; break } }
        black = min(black, 90)
        if paper - black < 60 { black = paper - 60 }
        var normLUT = [UInt8](repeating: 0, count: 256)
        for v in 0..<256 {
            let x = Double(v - black) * 255 / Double(paper - black)
            normLUT[v] = UInt8(max(0, min(255, x.rounded())))
        }
        var norm = [UInt8](repeating: 0, count: n)
        for i in 0..<n { norm[i] = normLUT[Int(lum[i])] }

        // 3. Picture detection: areas that stay "inked" after eroding away thin strokes
        //    (text and handwriting are thin, pictures are filled areas).
        let erodeR = max(3, Int((6 * scale).rounded()))
        var pictureRects: [(Int, Int, Int, Int)] = []
        if settings.protectPictures {
            var inked = [UInt8](repeating: 0, count: n)
            for i in 0..<n where norm[i] < 238 || chroma[i] > 40 { inked[i] = 1 }
            let eroded = Morph.erode(inked, w, h, erodeR)
            pictureRects = findPictureRects(eroded, w, h, erodeR: erodeR, scale: scale)
        }
        let autoPictures = pictureRects.map {
            NormRect(x: Double($0.0) / Double(w), y: Double($0.1) / Double(h),
                     w: Double($0.2 - $0.0) / Double(w), h: Double($0.3 - $0.1) / Double(h))
        }
        for region in regions where region.kind == .keep {
            let b = region.rect.pixelBounds(width: w, height: h)
            if b.x1 > b.x0 && b.y1 > b.y0 { pictureRects.append((b.x0, b.y0, b.x1, b.y1)) }
        }
        var pic = [UInt8](repeating: 0, count: n)
        for r in pictureRects {
            for y in r.1..<r.3 { for x in r.0..<r.2 { pic[y * w + x] = 1 } }
        }

        // 4. Coloured ink (pen answers, teacher corrections) outside pictures.
        let s = max(0, min(1, settings.sensitivity))
        let strongC = UInt8(85 - 50 * s)          // 85 ... 35
        let weakC = UInt8(max(10, Int(strongC) * 2 / 5))
        var enabled = [Bool](repeating: false, count: 4)
        enabled[Int(red)] = settings.removeRed
        enabled[Int(green)] = settings.removeGreen
        enabled[Int(blue)] = settings.removeBlue
        enabled[Int(other)] = settings.removeOtherColors

        var remove = [UInt8](repeating: 0, count: n)
        var strong = [UInt8](repeating: 0, count: n)
        var anyStrong = false
        for i in 0..<n where pic[i] == 0 && chroma[i] >= strongC && hue[i] != none && enabled[Int(hue[i])] {
            strong[i] = 1
            anyStrong = true
        }
        if anyStrong {
            // Also take the pale anti-aliased fringe around the ink strokes.
            let near = Morph.dilate(strong, w, h, max(1, Int((2.5 * scale).rounded())))
            for i in 0..<n where pic[i] == 0 && (strong[i] == 1 || (near[i] == 1 && (chroma[i] >= weakC || norm[i] > 140))) {
                remove[i] = 1
            }
        }

        // 5. Pencil: mid-grey strokes that are not part of solid black print.
        if settings.removePencil {
            var dark = [UInt8](repeating: 0, count: n)
            for i in 0..<n where norm[i] < 70 { dark[i] = 1 }
            let nearDark = Morph.dilate(dark, w, h, max(1, Int((2 * scale).rounded())))
            let low = UInt8(130 - 60 * s)  // 130 ... 70
            for i in 0..<n where pic[i] == 0 && nearDark[i] == 0 && norm[i] >= low && norm[i] < 225 && chroma[i] < strongC {
                remove[i] = 1
            }
        }

        // 6. Compose the grayscale output.
        var textLUT = [UInt8](repeating: 255, count: 256)
        for v in 0..<215 { textLUT[v] = UInt8((pow(Double(v) / 215, 1.2) * 255).rounded()) }
        var out = [UInt8](repeating: 255, count: n)
        for i in 0..<n where remove[i] == 0 { out[i] = textLUT[Int(norm[i])] }

        // Pictures: keep full tonal range, stretched per picture so they stay clearly visible.
        for r in pictureRects {
            var ph = [Int](repeating: 0, count: 256)
            var count = 0
            for y in r.1..<r.3 { for x in r.0..<r.2 { ph[Int(lum[y * w + x])] += 1; count += 1 } }
            guard count > 0 else { continue }
            var lo = 0, hi = 255, a = 0
            for v in 0...255 { a += ph[v]; if a >= count / 100 { lo = v; break } }
            a = 0
            for v in stride(from: 255, through: 0, by: -1) { a += ph[v]; if a >= count / 100 { hi = v; break } }
            hi = max(hi, min(255, paper))   // white in the picture should stay white
            if hi - lo < 40 { lo = max(0, hi - 40) }
            var lut = [UInt8](repeating: 0, count: 256)
            for v in 0..<256 {
                let t = max(0, min(1, Double(v - lo) / Double(hi - lo)))
                lut[v] = UInt8((pow(t, 1.1) * 255).rounded())
            }
            for y in r.1..<r.3 { for x in r.0..<r.2 { out[y * w + x] = lut[Int(lum[y * w + x])] } }
        }

        // Manual erase areas always win.
        for region in regions where region.kind == .erase {
            let b = region.rect.pixelBounds(width: w, height: h)
            for y in b.y0..<b.y1 { for x in b.x0..<b.x1 { out[y * w + x] = 255 } }
        }

        return Output(width: w, height: h, gray: out, pictures: autoPictures)
    }

    /// Groups surviving (eroded) pixels into picture rectangles.
    private static func findPictureRects(_ eroded: [UInt8], _ w: Int, _ h: Int, erodeR: Int, scale: Double) -> [(Int, Int, Int, Int)] {
        let f = 4
        let gw = (w + f - 1) / f, gh = (h + f - 1) / f
        var grid = [UInt8](repeating: 0, count: gw * gh)
        for y in 0..<h {
            let row = y * w, grow = (y / f) * gw
            for x in 0..<w where eroded[row + x] != 0 { grid[grow + x / f] = 1 }
        }
        let joinR = Int((Double(erodeR) + 30 * scale) / Double(f)) + 1
        let joined = Morph.dilate(grid, gw, gh, joinR)

        var visited = [Bool](repeating: false, count: gw * gh)
        var rects: [(Int, Int, Int, Int)] = []
        let pad = erodeR + Int(8 * scale)
        let minSide = Int(40 * scale)
        let minArea = Int(100 * scale) * Int(100 * scale)
        var stack: [Int] = []

        for start in 0..<(gw * gh) where joined[start] == 1 && !visited[start] {
            visited[start] = true
            stack.append(start)
            var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, cells = 0
            while let c = stack.popLast() {
                let cx = c % gw, cy = c / gw
                if grid[c] == 1 {
                    cells += 1
                    minX = min(minX, cx); maxX = max(maxX, cx)
                    minY = min(minY, cy); maxY = max(maxY, cy)
                }
                if cx > 0, joined[c - 1] == 1, !visited[c - 1] { visited[c - 1] = true; stack.append(c - 1) }
                if cx < gw - 1, joined[c + 1] == 1, !visited[c + 1] { visited[c + 1] = true; stack.append(c + 1) }
                if cy > 0, joined[c - gw] == 1, !visited[c - gw] { visited[c - gw] = true; stack.append(c - gw) }
                if cy < gh - 1, joined[c + gw] == 1, !visited[c + gw] { visited[c + gw] = true; stack.append(c + gw) }
            }
            guard cells > 0 else { continue }
            let bw = (maxX - minX + 1) * f, bh = (maxY - minY + 1) * f
            let density = Double(cells) / Double((maxX - minX + 1) * (maxY - minY + 1))
            guard bw >= minSide, bh >= minSide, bw * bh >= minArea, density >= 0.2,
                  Double(bw * bh) <= 0.75 * Double(w * h) else { continue }
            rects.append((max(0, minX * f - pad), max(0, minY * f - pad),
                          min(w, (maxX + 1) * f + pad), min(h, (maxY + 1) * f + pad)))
        }

        // Merge overlapping rectangles.
        var merged = true
        while merged {
            merged = false
            outer: for i in 0..<rects.count {
                for j in (i + 1)..<rects.count {
                    let a = rects[i], b = rects[j]
                    if a.0 < b.2 && b.0 < a.2 && a.1 < b.3 && b.1 < a.3 {
                        rects[i] = (min(a.0, b.0), min(a.1, b.1), max(a.2, b.2), max(a.3, b.3))
                        rects.remove(at: j)
                        merged = true
                        break outer
                    }
                }
            }
        }
        return rects
    }
}
