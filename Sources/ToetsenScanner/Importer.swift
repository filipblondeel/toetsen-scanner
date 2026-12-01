import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import Vision

struct ImportedPage {
    let image: CGImage
    let pointSize: CGSize
}

struct ImportGroup {
    var subject: String?
    var pages: [ImportedPage]
}

enum ImportError: LocalizedError {
    case unreadable(String)
    var errorDescription: String? {
        switch self { case .unreadable(let name): return "\(name) kon niet gelezen worden" }
    }
}

enum Importer {
    static let dpi: CGFloat = 200
    static let maxPixelSide = 3400
    static let a4 = CGSize(width: 595.28, height: 841.89)

    /// Loads a file and splits it into tests by detected subject.
    /// A scanner batch with several tests in one PDF becomes several groups.
    static func importAndGroup(url: URL) throws -> [ImportGroup] {
        try importAndGroup(urls: [url], nameHint: url.deletingPathExtension().lastPathComponent)
    }

    /// Treats several files (e.g. one per page from a scanner's document feeder) as one batch.
    static func importAndGroup(urls: [URL], nameHint: String?) throws -> [ImportGroup] {
        group(try urls.flatMap { try load(url: $0) }, nameHint: nameHint)
    }

    struct FileBatch {
        var name: String
        var groups: [ImportGroup]
    }

    /// Opening several files at once. Files are taken in name order (Toets 1, Toets 2, … Toets 10).
    /// Consecutive one-page files (photos, or a scanner that makes one file per page) form one batch,
    /// so pages without the subject in their header join the test before them. A multi-page PDF is
    /// handled on its own. Returns the batches and the names of files that could not be read.
    static func importFiles(_ urls: [URL], progress: ((Int, Int) -> Void)? = nil) -> (batches: [FileBatch], failed: [String]) {
        let files = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var failed: [String] = []
        var loaded: [(url: URL, pages: [ImportedPage])] = []
        for (i, url) in files.enumerated() {
            progress?(i + 1, files.count)
            if let pages = try? load(url: url), !pages.isEmpty { loaded.append((url, pages)) } else { failed.append(url.lastPathComponent) }
        }
        // Runs: a multi-page file alone; consecutive one-page files together.
        var runs: [[(url: URL, pages: [ImportedPage])]] = []
        for f in loaded {
            if f.pages.count == 1, let last = runs.last, last.allSatisfy({ $0.pages.count == 1 }) {
                runs[runs.count - 1].append(f)
            } else {
                runs.append([f])
            }
        }
        var batches: [FileBatch] = []
        for run in runs {
            let name = run[0].url.deletingPathExtension().lastPathComponent
            batches.append(FileBatch(name: name, groups: group(run.flatMap(\.pages), nameHint: name)))
        }
        return (batches, failed)
    }

    /// Splits pages into tests wherever the detected subject changes; pages without a detected
    /// subject belong to the test before them.
    static func group(_ pages: [ImportedPage], nameHint: String?) -> [ImportGroup] {
        let fileSubject = nameHint.flatMap { SubjectDetector.detect(inText: $0) }
        var groups: [ImportGroup] = []
        for page in pages {
            let detected = SubjectDetector.detect(image: page.image)
            if var last = groups.last {
                if let d = detected, last.subject != nil, d != last.subject {
                    groups.append(ImportGroup(subject: d, pages: [page]))
                } else {
                    if last.subject == nil { last.subject = detected }
                    last.pages.append(page)
                    groups[groups.count - 1] = last
                }
            } else {
                groups.append(ImportGroup(subject: detected, pages: [page]))
            }
        }
        for i in groups.indices where groups[i].subject == nil { groups[i].subject = fileSubject }
        return groups
    }

    static func load(url: URL) throws -> [ImportedPage] {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        if url.pathExtension.lowercased() == "pdf" {
            return try loadPDF(url)
        }
        return try loadImages(url)
    }

    private static func loadPDF(_ url: URL) throws -> [ImportedPage] {
        guard let doc = CGPDFDocument(url as CFURL), doc.numberOfPages > 0 else {
            throw ImportError.unreadable(url.lastPathComponent)
        }
        var result: [ImportedPage] = []
        for i in 1...doc.numberOfPages {
            guard let page = doc.page(at: i) else { continue }
            let box = page.getBoxRect(.cropBox)
            let rotated = page.rotationAngle % 180 != 0
            let size = rotated ? CGSize(width: box.height, height: box.width) : box.size
            var scale = dpi / 72
            let longest = max(size.width, size.height) * scale
            if longest > CGFloat(maxPixelSide) { scale *= CGFloat(maxPixelSide) / longest }
            let pw = Int(size.width * scale), ph = Int(size.height * scale)
            guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
            ctx.interpolationQuality = .high
            ctx.scaleBy(x: scale, y: scale)
            ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                     rotate: 0, preserveAspectRatio: true))
            ctx.drawPDFPage(page)
            if let img = ctx.makeImage() {
                result.append(ImportedPage(image: img, pointSize: size))
            }
        }
        return result
    }

    private static func loadImages(_ url: URL) throws -> [ImportedPage] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 else {
            throw ImportError.unreadable(url.lastPathComponent)
        }
        var result: [ImportedPage] = []
        for i in 0..<CGImageSourceGetCount(src) {   // multi-page TIFF scans
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,   // honour camera orientation
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSide,
            ]
            guard var img = CGImageSourceCreateThumbnailAtIndex(src, i, opts as CFDictionary) else { continue }
            let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any] ?? [:]
            let dpiValue = (props[kCGImagePropertyDPIWidth] as? Double) ?? 0
            let origWidth = (props[kCGImagePropertyPixelWidth] as? Double) ?? Double(img.width)

            var size: CGSize
            if let cropped = cropDocument(img) {
                // Photo of a page: straighten it and assume A4 proportions.
                img = cropped
                size = fitA4(img)
            } else if dpiValue >= 100 {
                let points = origWidth * 72 / dpiValue
                size = CGSize(width: points, height: points * Double(img.height) / Double(img.width))
                if size.width > 1000 || size.width < 200 { size = fitA4(img) }
            } else {
                size = fitA4(img)
            }
            result.append(ImportedPage(image: img, pointSize: size))
        }
        return result
    }

    private static func fitA4(_ img: CGImage) -> CGSize {
        let landscape = img.width > img.height
        let width = landscape ? a4.height : a4.width
        return CGSize(width: width, height: width * Double(img.height) / Double(img.width))
    }

    /// For phone photos: finds the sheet of paper and corrects the perspective.
    /// Returns nil when the image already is just the page (e.g. a flatbed scan).
    private static func cropDocument(_ image: CGImage) -> CGImage? {
        let request = VNDetectDocumentSegmentationRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
        guard let obs = request.results?.first, obs.confidence > 0.6 else { return nil }
        let pts = [obs.topLeft, obs.topRight, obs.bottomRight, obs.bottomLeft]
        // Shoelace area of the quad.
        var area = 0.0
        for k in 0..<4 {
            let a = pts[k], b = pts[(k + 1) % 4]
            area += Double(a.x * b.y - b.x * a.y)
        }
        area = abs(area) / 2
        guard area > 0.2, area < 0.9 else { return nil }

        let W = CGFloat(image.width), H = CGFloat(image.height)
        func v(_ p: CGPoint) -> CIVector { CIVector(x: p.x * W, y: p.y * H) }
        let ci = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIPerspectiveCorrection") else { return nil }
        filter.setValue(ci, forKey: kCIInputImageKey)
        filter.setValue(v(obs.topLeft), forKey: "inputTopLeft")
        filter.setValue(v(obs.topRight), forKey: "inputTopRight")
        filter.setValue(v(obs.bottomRight), forKey: "inputBottomRight")
        filter.setValue(v(obs.bottomLeft), forKey: "inputBottomLeft")
        guard let out = filter.outputImage else { return nil }
        let context = CIContext()
        return context.createCGImage(out, from: out.extent, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}
