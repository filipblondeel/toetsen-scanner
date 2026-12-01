// Draws the TestCleaner app icon (1024×1024 PNG). Run: swift Tools/make-icon.swift out.png
import Foundation
import CoreGraphics
import ImageIO

let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
// Work in y-down coordinates like a design tool.
ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)

// 1. macOS icon shape: rounded square inset on the 1024 grid, with a soft drop shadow.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: rgb(0x000000, 0.35))
ctx.addPath(tilePath); ctx.setFillColor(rgb(0x6A7BF0)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [rgb(0x63B3FF), rgb(0x6C7CF5), rgb(0x9B6BEA)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 160, y: 100), end: CGPoint(x: 880, y: 924), options: [])
// Soft light from the top.
let glow = CGGradient(colorsSpace: cs, colors: [rgb(0xFFFFFF, 0.35), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 360, y: 180), startRadius: 0, endCenter: CGPoint(x: 360, y: 180), endRadius: 560, options: [])
ctx.restoreGState()

// 2. The test sheet, slightly tilted, with a folded corner.
ctx.saveGState()
ctx.translateBy(x: 500, y: 520)
ctx.rotate(by: -5 * .pi / 180)
let paper = CGRect(x: -255, y: -320, width: 510, height: 640)
let fold: CGFloat = 78
let sheet = CGMutablePath()
sheet.move(to: CGPoint(x: paper.minX + 26, y: paper.minY))
sheet.addLine(to: CGPoint(x: paper.maxX - fold, y: paper.minY))
sheet.addLine(to: CGPoint(x: paper.maxX, y: paper.minY + fold))
sheet.addLine(to: CGPoint(x: paper.maxX, y: paper.maxY - 26))
sheet.addQuadCurve(to: CGPoint(x: paper.maxX - 26, y: paper.maxY), control: CGPoint(x: paper.maxX, y: paper.maxY))
sheet.addLine(to: CGPoint(x: paper.minX + 26, y: paper.maxY))
sheet.addQuadCurve(to: CGPoint(x: paper.minX, y: paper.maxY - 26), control: CGPoint(x: paper.minX, y: paper.maxY))
sheet.addLine(to: CGPoint(x: paper.minX, y: paper.minY + 26))
sheet.addQuadCurve(to: CGPoint(x: paper.minX + 26, y: paper.minY), control: CGPoint(x: paper.minX, y: paper.minY))
sheet.closeSubpath()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 18), blur: 34, color: rgb(0x1B1F5A, 0.38))
ctx.addPath(sheet); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath()
ctx.restoreGState()
// Folded corner.
let corner = CGMutablePath()
corner.move(to: CGPoint(x: paper.maxX - fold, y: paper.minY))
corner.addLine(to: CGPoint(x: paper.maxX - fold, y: paper.minY + fold - 14))
corner.addQuadCurve(to: CGPoint(x: paper.maxX - fold + 14, y: paper.minY + fold), control: CGPoint(x: paper.maxX - fold, y: paper.minY + fold))
corner.addLine(to: CGPoint(x: paper.maxX, y: paper.minY + fold))
corner.closeSubpath()
ctx.addPath(corner); ctx.setFillColor(rgb(0xDCE3F2)); ctx.fillPath()

let ink = rgb(0x323A4E)
func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: CGColor) {
    ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: h / 2, cornerHeight: h / 2, transform: nil))
    ctx.setFillColor(c); ctx.fillPath()
}
func dots(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat) {
    var cx = x
    while cx < x + w { ctx.fillEllipse(in: CGRect(x: cx, y: y - 4, width: 8, height: 8)); cx += 22 }
}
// Title.
bar(-205, -262, 250, 30, ink)
bar(-205, -214, 150, 16, rgb(0xA7AFC2))

// Grayscale picture (pictures stay, in clear grayscale).
let pic = CGRect(x: 88, y: -270, width: 128, height: 104)
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: pic, cornerWidth: 14, cornerHeight: 14, transform: nil)); ctx.clip()
ctx.setFillColor(rgb(0xE6E8EE)); ctx.fill(pic)
ctx.setFillColor(rgb(0x9AA1B2)); ctx.fillEllipse(in: CGRect(x: pic.minX + 70, y: pic.minY + 16, width: 34, height: 34))
let hill = CGMutablePath()
hill.move(to: CGPoint(x: pic.minX - 10, y: pic.maxY))
hill.addQuadCurve(to: CGPoint(x: pic.minX + 70, y: pic.maxY), control: CGPoint(x: pic.minX + 30, y: pic.minY + 30))
hill.addQuadCurve(to: CGPoint(x: pic.maxX + 10, y: pic.maxY), control: CGPoint(x: pic.minX + 110, y: pic.minY + 46))
hill.closeSubpath()
ctx.addPath(hill); ctx.setFillColor(rgb(0x5E6679)); ctx.fillPath()
ctx.restoreGState()

// Questions: number, printed line, dotted answer line.
let rows: [CGFloat] = [-120, 20, 160]
for (i, y) in rows.enumerated() {
    ctx.setFillColor(ink)
    ctx.fillEllipse(in: CGRect(x: -207, y: y - 13, width: 26, height: 26))
    bar(-166, y - 10, i == 1 ? 300 : 360, 20, ink)
    ctx.setFillColor(rgb(0xC3C9D6))
    dots(-170, y + 62, 380)
}

// Blue handwritten answers: first one still there, second being wiped away.
func scribble(from x0: CGFloat, to x1: CGFloat, y: CGFloat, alphaFrom: CGFloat = 1, alphaTo: CGFloat = 1) {
    let steps = Int((x1 - x0) / 6)
    for k in 0..<steps {
        let xa = x0 + CGFloat(k) * 6, xb = xa + 6
        let t = CGFloat(k) / CGFloat(max(1, steps - 1))
        let a = alphaFrom + (alphaTo - alphaFrom) * t
        func yy(_ x: CGFloat) -> CGFloat { y + sin(x / 13) * 12 + sin(x / 5.3) * 5 }
        ctx.move(to: CGPoint(x: xa, y: yy(xa))); ctx.addLine(to: CGPoint(x: xb, y: yy(xb)))
        ctx.setStrokeColor(rgb(0x2F62F5, a)); ctx.setLineWidth(9); ctx.setLineCap(.round); ctx.strokePath()
    }
}
scribble(from: -160, to: 150, y: rows[0] + 40)
scribble(from: -160, to: 40, y: rows[1] + 40, alphaFrom: 1, alphaTo: 0.05)
ctx.restoreGState()

// 3. Sparkles where the answer was erased.
func sparkle(_ c: CGPoint, _ r: CGFloat, _ color: CGColor) {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: c.x, y: c.y - r))
    p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: c)
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: c)
    p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: c)
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: c)
    ctx.addPath(p); ctx.setFillColor(color); ctx.fillPath()
}
sparkle(CGPoint(x: 600, y: 556), 34, rgb(0xFFD25E))
sparkle(CGPoint(x: 660, y: 500), 20, rgb(0xFFFFFF))
sparkle(CGPoint(x: 548, y: 498), 16, rgb(0x8FB4FF))

// 4. The eraser, wiping.
ctx.saveGState()
ctx.translateBy(x: 718, y: 690)
ctx.rotate(by: -38 * .pi / 180)
let body = CGRect(x: -150, y: -62, width: 300, height: 124)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 16), blur: 26, color: rgb(0x1B1F5A, 0.42))
ctx.addPath(CGPath(roundedRect: body, cornerWidth: 34, cornerHeight: 34, transform: nil)); ctx.setFillColor(rgb(0xFF7C98)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: body, cornerWidth: 34, cornerHeight: 34, transform: nil)); ctx.clip()
let shine = CGGradient(colorsSpace: cs, colors: [rgb(0xFFA6B8), rgb(0xFF6F8E)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(shine, start: CGPoint(x: 0, y: body.minY), end: CGPoint(x: 0, y: body.maxY), options: [])
// Sleeve.
let sleeve = CGRect(x: 10, y: body.minY, width: 150, height: body.height)
let sl = CGGradient(colorsSpace: cs, colors: [rgb(0x4C6FFF), rgb(0x2E4FD9)] as CFArray, locations: [0, 1])!
ctx.saveGState(); ctx.clip(to: sleeve)
ctx.drawLinearGradient(sl, start: CGPoint(x: 0, y: body.minY), end: CGPoint(x: 0, y: body.maxY), options: [])
ctx.restoreGState()
ctx.setFillColor(rgb(0xFFFFFF, 0.85)); ctx.fill(CGRect(x: 10, y: body.minY, width: 10, height: body.height))
ctx.setFillColor(rgb(0xFFFFFF, 0.25)); ctx.fill(CGRect(x: body.minX, y: body.minY + 14, width: body.width, height: 16))
ctx.restoreGState()
ctx.restoreGState()

let img = ctx.makeImage()!
let url = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png")
let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
CGImageDestinationFinalize(dest)
print("wrote \(url.path)")
