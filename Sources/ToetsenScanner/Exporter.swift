import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct ExportPage {
    let original: CGImage
    let basePointSize: CGSize
    let edits: PageEdits
    /// Cleaned image from the editor, when it matches the current settings and edits.
    let cached: CGImage?
}

struct ExportTest {
    let name: String
    let subject: String
    let pages: [ExportPage]
}

enum Exporter {
    /// Writes one grayscale PDF per subject into `folder`. Returns the written files.
    static func writeBundles(_ tests: [ExportTest], settings: CleanSettings, to folder: URL,
                             progress: ((Int, Int) -> Void)? = nil) throws -> [URL] {
        var order: [String] = []
        var bySubject: [String: [ExportTest]] = [:]
        for t in tests where !t.pages.isEmpty {
            if bySubject[t.subject] == nil { order.append(t.subject) }
            bySubject[t.subject, default: []].append(t)
        }
        let total = tests.reduce(0) { $0 + $1.pages.count }
        var done = 0
        var written: [URL] = []
        for subject in order.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let url = folder.appendingPathComponent(safeFileName(subject)).appendingPathExtension("pdf")
            let info: [CFString: Any] = [kCGPDFContextTitle: subject, kCGPDFContextCreator: "Toetsen scanner"]
            var docBox = CGRect(origin: .zero, size: bySubject[subject]?.first?.pages.first.map { $0.edits.pointSize(base: $0.basePointSize) } ?? Importer.a4)
            guard let ctx = CGContext(url as CFURL, mediaBox: &docBox, info as CFDictionary) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            for test in bySubject[subject] ?? [] {
                for page in test.pages {
                    let gray: CGImage?
                    if let c = page.cached {
                        gray = c
                    } else if let edited = EditRenderer.render(page.original, page.edits) {
                        gray = Cleaner.process(image: edited, settings: settings.effective(for: page.edits), regions: page.edits.regions)?.cgImage
                    } else {
                        gray = nil
                    }
                    var box = CGRect(origin: .zero, size: page.edits.pointSize(base: page.basePointSize))
                    let boxData = withUnsafeBytes(of: &box) { Data($0) } as CFData
                    ctx.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
                    if let g = gray {
                        ctx.interpolationQuality = .high
                        ctx.draw(jpeg(g) ?? g, in: box)
                    }
                    if !page.edits.annotations.isEmpty {
                        // Markup as vector graphics on top (sharp text and lines), in grey tones.
                        ctx.saveGState()
                        ctx.translateBy(x: 0, y: box.height)
                        ctx.scaleBy(x: 1, y: -1)
                        AnnotationDrawer.draw(page.edits.annotations, in: ctx, size: box.size, scale: 1)
                        ctx.restoreGState()
                    }
                    ctx.endPDFPage()
                    done += 1
                    progress?(done, total)
                }
            }
            ctx.closePDF()
            written.append(url)
        }
        return written
    }

    /// Re-encodes as grayscale JPEG so Quartz embeds it compactly (DCT) in the PDF.
    static func jpeg(_ image: CGImage) -> CGImage? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(dest),
              let src = CGImageSourceCreateWithData(data, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static func safeFileName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = s.unicodeScalars.map { bad.contains($0) ? "-" : String($0) }.joined()
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Naamloos" : trimmed
    }
}
