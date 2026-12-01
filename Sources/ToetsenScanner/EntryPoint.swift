import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import ImageCaptureCore

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--test-open-files"), i + 1 < args.count {
            OpenFilesTest.run(URL(fileURLWithPath: args[i + 1]))
        } else if let i = args.firstIndex(of: "--test-multi-pages"), i + 1 < args.count {
            MultiPagesTest.run(URL(fileURLWithPath: args[i + 1]))
        } else if let i = args.firstIndex(of: "--test-move-pages"), i + 1 < args.count {
            MovePagesTest.run(URL(fileURLWithPath: args[i + 1]))
        } else if let i = args.firstIndex(of: "--snapshot"), i + 2 < args.count {
            SnapshotTest.run(scan: URL(fileURLWithPath: args[i + 1]), out: URL(fileURLWithPath: args[i + 2]))
        } else if let i = args.firstIndex(of: "--test-preview-areas"), i + 1 < args.count {
            PreviewAreasTest.run(URL(fileURLWithPath: args[i + 1]))
        } else if let i = args.firstIndex(of: "--test-remove"), i + 1 < args.count {
            RemoveTest.run(URL(fileURLWithPath: args[i + 1]))
        } else if args.contains("--test-scanner") {
            ScannerProbe.run()
        } else if let i = args.firstIndex(of: "--test-rotation"), i + 1 < args.count {
            RotationTest.run(URL(fileURLWithPath: args[i + 1]))
        } else if args.contains("--test-requestor") {
            RequestorTest.run()
        } else if args.contains("--cli") {
            CLI.run(Array(args.dropFirst()))
        } else {
            let app = NSApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.regular)
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}

/// Headless mode, useful for batch jobs and testing:
///   TestCleaner --cli --out <folder> [--pencil] [--debug] file1.pdf file2.jpg …
enum CLI {
    static func run(_ args: [String]) {
        var out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        var files: [URL] = []
        var settings = CleanSettings()
        var debug = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--cli": break
            case "--out": i += 1; out = URL(fileURLWithPath: args[i])
            case "--pencil": settings.removePencil = true
            case "--debug": debug = true
            case "--test-device-import":
                i += 1
                DeviceImportTest.run(URL(fileURLWithPath: args[i]))
            default: files.append(URL(fileURLWithPath: args[i]))
            }
            i += 1
        }
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var tests: [ExportTest] = []
        for f in files {
            do {
                let groups = try Importer.importAndGroup(url: f)
                for (gi, g) in groups.enumerated() {
                    let subject = g.subject ?? SubjectDetector.unsorted
                    print("\(f.lastPathComponent) part \(gi + 1): \(g.pages.count) page(s) → \(subject)")
                    tests.append(ExportTest(name: f.lastPathComponent, subject: subject, pages: g.pages.map {
                        ExportPage(original: $0.image, basePointSize: $0.pointSize, edits: PageEdits(), cached: nil)
                    }))
                }
            } catch {
                print("Failed: \(f.path): \(error.localizedDescription)")
            }
        }
        if debug {
            // Also write each cleaned page as PNG and print detected pictures.
            var n = 0
            for t in tests {
                for p in t.pages {
                    n += 1
                    let start = Date()
                    guard let o = Cleaner.process(image: p.original, settings: settings, regions: []),
                          let img = o.cgImage else { continue }
                    print(String(format: "page %d: %dx%d, %.2fs, pictures: %@", n, o.width, o.height,
                                 Date().timeIntervalSince(start), o.pictures.map {
                                     String(format: "(%.2f,%.2f %.2fx%.2f)", $0.x, $0.y, $0.w, $0.h) }.joined(separator: " ")))
                    let url = out.appendingPathComponent("page\(n).png")
                    if let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
                        CGImageDestinationAddImage(d, img, nil)
                        CGImageDestinationFinalize(d)
                    }
                }
            }
        }
        do {
            let urls = try Exporter.writeBundles(tests, settings: settings, to: out)
            for u in urls { print("Wrote \(u.path)") }
        } catch {
            print("Export failed: \(error.localizedDescription)")
            exit(1)
        }
        exit(0)
    }
}

/// Simulates Continuity Camera delivering a scan, through the same pasteboard code path:
/// first as a file promise (how an iPhone document scan arrives), then as plain PDF data.
enum DeviceImportTest {
    final class PromiseDelegate: NSObject, NSFilePromiseProviderDelegate {
        let source: URL
        init(source: URL) { self.source = source }
        func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType fileType: String) -> String { "Scanned Document.pdf" }
        func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
            do { try FileManager.default.copyItem(at: source, to: url); completionHandler(nil) } catch { completionHandler(error) }
        }
    }

    /// Reads a scan that another process put on the named pasteboard (closest to the real iPhone case).
    static func runExternal(_ name: String) {
        let receiver = ContinuityCameraReceiver()
        var done = false
        receiver.onReceive = { urls in
            let groups = (try? Importer.importAndGroup(urls: urls, nameHint: nil)) ?? []
            print("received \(urls.map(\.lastPathComponent)) → \(groups.map { "\($0.subject ?? "nil"): \($0.pages.count)p" })")
            done = true
        }
        receiver.onFailure = { print("FAILED: \($0)"); done = true }
        let pb = NSPasteboard(name: NSPasteboard.Name(name))
        print("external pasteboard types: \(pb.types?.map(\.rawValue) ?? [])")
        print("readSelection → \(receiver.readSelection(from: pb))")
        let deadline = Date().addingTimeInterval(20)
        while !done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        exit(done ? 0 : 1)
    }

    static func run(_ file: URL) {
        if file.path.hasPrefix("/pb:") { runExternal(String(file.path.dropFirst(4))) }
        let receiver = ContinuityCameraReceiver()
        var finished = 0
        receiver.onReceive = { urls in
            let groups = (try? Importer.importAndGroup(urls: urls, nameHint: nil)) ?? []
            print("received \(urls.map(\.lastPathComponent)) → \(groups.map { "\($0.subject ?? "nil"): \($0.pages.count)p" })")
            finished += 1
        }
        receiver.onFailure = { print("FAILED: \($0)"); finished += 1 }

        // 1. File promise
        let delegate = PromiseDelegate(source: file)
        let promise = NSFilePromiseProvider(fileType: UTType.pdf.identifier, delegate: delegate)
        let pb1 = NSPasteboard(name: NSPasteboard.Name("TestCleaner-test-\(UUID().uuidString)"))
        pb1.clearContents()
        pb1.writeObjects([promise])
        print("promise pasteboard types: \(pb1.types?.map(\.rawValue) ?? [])")
        print("validRequestor(pdf) accepted: \(receiver.validRequestor(forSendType: nil, returnType: .pdf) != nil)")
        print("readSelection (promise) → \(receiver.readSelection(from: pb1))")

        // 2. Plain data
        let pb2 = NSPasteboard(name: NSPasteboard.Name("TestCleaner-test-\(UUID().uuidString)"))
        pb2.clearContents()
        pb2.setData(try? Data(contentsOf: file), forType: .pdf)
        print("readSelection (data) → \(receiver.readSelection(from: pb2))")

        let deadline = Date().addingTimeInterval(20)
        while finished < 2 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        withExtendedLifetime((delegate, promise, receiver)) {}
        pb1.releaseGlobally(); pb2.releaseGlobally()
        exit(finished == 2 ? 0 : 1)
    }
}


/// Checks that macOS would find a Continuity Camera requestor from any focused view in the window.
@MainActor
enum RequestorTest {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.mainMenu = nil
        let window = delegate.makeWindow()
        delegate.installMenuForTesting(window: window)
        window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))   // let SwiftUI lay out

        func leaves(_ v: NSView) -> [NSView] { v.subviews.isEmpty ? [v] : v.subviews.flatMap(leaves) }
        let allViews = leaves(window.contentView!)
        let receiver = delegate.state.continuityReceiver
        var ok = 0
        for v in allViews where v.validRequestor(forSendType: nil, returnType: .pdf) as AnyObject? === receiver { ok += 1 }
        var kinds: [String: Int] = [:]
        for v in allViews {
            let r = v.validRequestor(forSendType: nil, returnType: .pdf) as AnyObject?
            kinds["\(type(of: v)) → \(r.map { "\(type(of: $0))" } ?? "nil")", default: 0] += 1
        }
        for (k, n) in kinds.sorted(by: { $0.value > $1.value }) { print("  \(n)× \(k)") }
        if let sample = allViews.first(where: { $0.validRequestor(forSendType: nil, returnType: .pdf) as AnyObject? !== receiver }) {
            var chain: [String] = []
            var r: NSResponder? = sample
            while let c = r, chain.count < 30 { chain.append("\(type(of: c))"); r = c.nextResponder }
            print("responder chain of a failing view: \(chain.joined(separator: " → "))")
            var sv: NSView? = sample
            var supers: [String] = []
            while let c = sv { supers.append("\(type(of: c))"); sv = c.superview }
            print("superviews: \(supers.joined(separator: " → "))")
        }
        print("views in window: \(allViews.count), answering with the receiver: \(ok)")

        // What matters for the menu: focus a view inside a column (the sidebar list), then do what
        // happens when the File menu opens, and check that the focused responder now leads to the receiver.
        var menuOK = true
        let outline = allViews.filter { "\(type(of: $0))".contains("OutlineListView") }
        for candidate in outline + allViews.map({ $0 as NSView }) + [window.contentView!] {
            var v: NSView? = candidate
            while let c = v, !c.acceptsFirstResponder { v = c.superview }
            guard let focusable = v, window.makeFirstResponder(focusable) else { continue }
            let before = window.firstResponder!.validRequestor(forSendType: nil, returnType: .pdf) as AnyObject? === receiver
            delegate.menuNeedsUpdate(NSApp.mainMenu?.item(withTitle: "Archief")?.submenu ?? NSMenu(title: "Archief"))
            let after = window.firstResponder!.validRequestor(forSendType: nil, returnType: .pdf) as AnyObject? === receiver
            if !after { menuOK = false }
            print("focused \(type(of: focusable)): before menu \(before), after menu opens \(after)")
            break
        }
        print("window itself: \(window.validRequestor(forSendType: nil, returnType: .pdf) as AnyObject? === receiver)")
        print("hosting view: \(window.contentView!.validRequestor(forSendType: nil, returnType: .tiff) as AnyObject? === receiver)")
        print("first responder (\(type(of: window.firstResponder!))): \(window.firstResponder!.validRequestor(forSendType: nil, returnType: .pdf) as AnyObject? === receiver)")
        print("text send type rejected: \(window.validRequestor(forSendType: .string, returnType: nil) as AnyObject? !== receiver)")
        exit(menuOK ? 0 : 1)
    }
}


/// Checks the editing pipeline: rotate, flip, crop, straighten, adjustments, markup and export.
@MainActor
enum RotationTest {
    static func pixels(_ img: CGImage) -> [UInt8] { Raster(cgImage: img)!.rgba }

    /// Mean brightness of an area (normalised rect) of an image.
    static func mean(_ img: CGImage, _ r: NormRect) -> Double {
        let ras = Raster(cgImage: img)!
        let b = r.pixelBounds(width: ras.width, height: ras.height)
        var sum = 0, n = 0
        for y in b.y0..<b.y1 { for x in b.x0..<b.x1 { let i = (y * ras.width + x) * 4; sum += Int(ras.rgba[i]) + Int(ras.rgba[i + 1]) + Int(ras.rgba[i + 2]); n += 3 } }
        return Double(sum) / Double(max(n, 1))
    }

    static func run(_ file: URL) {
        var failures = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "PASS  " : "FAIL  ") + what); if !ok { failures += 1 } }

        let first = try! Importer.load(url: file)[0]
        let original = first.image
        let (w, h) = (original.width, original.height)
        // Areas over distinct content on page 1: the colour picture and the title.
        let pictureArea = NormRect(x: 0.62, y: 0.43, w: 0.12, h: 0.08)
        let titleArea = NormRect(x: 0.09, y: 0.05, w: 0.30, h: 0.04)
        var base = PageEdits()
        base.regions = [EditRegion(kind: .keep, rect: pictureArea), EditRegion(kind: .erase, rect: titleArea)]
        let before = [mean(original, pictureArea), mean(original, titleArea)]

        /// Do the areas still cover the same content after the edits?
        func contentFollows(_ e: PageEdits, _ what: String, tolerance: Double = 4) {
            guard let img = EditRenderer.render(original, e) else { check(false, "\(what): render failed"); return }
            for (k, name) in ["picture area", "title area"].enumerated() where k < e.regions.count {
                let m = mean(img, e.regions[k].rect)
                check(abs(m - before[k]) < tolerance, "\(what): \(name) still on the same content (\(Int(before[k])) → \(Int(m)))")
            }
        }

        // Rotation
        var e = base
        e.rotate(clockwise: true)
        let r1 = EditRenderer.render(original, e)!
        check(r1.width == h && r1.height == w, "rotate right: image is \(r1.width)×\(r1.height) (was \(w)×\(h))")
        check(abs(e.pointSize(base: first.pointSize).width - first.pointSize.height) < 0.01, "rotate right: page size swapped")
        contentFollows(e, "rotate right")
        let right = mean(r1, NormRect(x: 0.9, y: 0.05, w: 0.08, h: 0.4)), left = mean(r1, NormRect(x: 0.02, y: 0.05, w: 0.08, h: 0.4))
        check(right < left, "rotate right: top of the page is now on the right")
        for _ in 0..<3 { e.rotate(clockwise: true) }
        check(e.isIdentityImage && EditRenderer.render(original, e).map(pixels) == pixels(original), "four right turns: identical to the original")
        check(e.regions.map(\.rect) == base.regions.map(\.rect) || zip(e.regions, base.regions).allSatisfy { abs($0.rect.x - $1.rect.x) < 1e-9 && abs($0.rect.y - $1.rect.y) < 1e-9 }, "four right turns: areas back where they started")

        // Flips, and rotation after a flip (turn direction must stay as seen on screen)
        e = base
        e.flip(horizontal: true)
        contentFollows(e, "flip horizontal")
        e.rotate(clockwise: true)
        contentFollows(e, "flip, then rotate right")
        e.flip(horizontal: false)
        contentFollows(e, "flip, rotate, flip vertical")
        let r2 = EditRenderer.render(original, e)!
        // flipV ∘ rotateRight ∘ flipH = (flipV ∘ flipH) ∘ rotateLeft = half turn ∘ rotateLeft = rotateRight:
        // the top of the page ends up on the right, and nothing is mirrored.
        check(mean(r2, NormRect(x: 0.9, y: 0.05, w: 0.08, h: 0.4)) < mean(r2, NormRect(x: 0.02, y: 0.05, w: 0.08, h: 0.4)), "flip H + rotate right + flip V = rotate right")
        var plain = PageEdits(); plain.rotate(clockwise: true)
        check(EditRenderer.render(original, plain).map(pixels) == pixels(r2), "…and is pixel-identical to a plain rotate right")

        // Crop (twice, to check that crops combine)
        e = base
        e.applyCrop(NormRect(x: 0.05, y: 0.02, w: 0.8, h: 0.6))
        e.applyCrop(NormRect(x: 0.0, y: 0.0, w: 0.9, h: 0.9))
        let r3 = EditRenderer.render(original, e)!
        check(abs(Double(r3.width) - Double(w) * 0.72) < 3 && abs(Double(r3.height) - Double(h) * 0.54) < 3, "crop twice: image is \(r3.width)×\(r3.height) (expected ≈\(Int(Double(w) * 0.72))×\(Int(Double(h) * 0.54)))")
        check(abs(e.pointSize(base: first.pointSize).width - first.pointSize.width * 0.72) < 0.5, "crop twice: PDF page size follows")
        contentFollows(e, "crop twice")
        e.rotate(clockwise: false)
        contentFollows(e, "crop, then rotate left")

        // Straighten and auto straighten
        var tilted = PageEdits()
        tilted.straighten = 3
        let t = EditRenderer.render(original, tilted)!
        let level = Deskew.detect(original) ?? 99
        let found = Deskew.detect(t) ?? 99
        print("      tilt measured: upright page \(level)°, page turned 3° clockwise → correction \(found)°")
        check(abs(level) < 0.3, "auto straighten: an upright page needs no correction")
        check(abs(found + 3) < 0.4, "auto straighten: a page turned 3° clockwise gets ≈ -3°")
        var fixed = tilted
        fixed.straighten += found
        check(abs(Deskew.detect(EditRenderer.render(original, fixed)!) ?? 99) < 0.3, "auto straighten: after correcting, the page is level")

        // Adjustments change pixels but not the size
        var adj = PageEdits()
        adj.exposure = 0.5; adj.contrast = 1.3; adj.sharpness = 0.5
        let r4 = EditRenderer.render(original, adj)!
        check(r4.width == w && r4.height == h && mean(r4, titleArea) != before[1], "adjustments: same size, different pixels")

        // Markup in the exported PDF
        var marked = PageEdits()
        marked.annotations = [
            Annotation(kind: .text, points: [NPoint(x: 0.1, y: 0.9)], text: "Practice copy"),
            Annotation(kind: .arrow, points: [NPoint(x: 0.5, y: 0.5), NPoint(x: 0.7, y: 0.6)]),
            Annotation(kind: .sketch, points: [NPoint(x: 0.2, y: 0.2), NPoint(x: 0.25, y: 0.22), NPoint(x: 0.3, y: 0.2)]),
        ]
        marked.rotate(clockwise: true)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("TestCleaner-edit-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let urls = (try? Exporter.writeBundles([ExportTest(name: "t", subject: "Markup Test", pages: [
            ExportPage(original: original, basePointSize: first.pointSize, edits: marked, cached: nil)])],
            settings: CleanSettings(), to: out)) ?? []
        if let pdfURL = urls.first, let doc = CGPDFDocument(pdfURL as CFURL), let pg = doc.page(at: 1) {
            let box = pg.getBoxRect(.mediaBox)
            check(box.width > box.height, "export: rotated page is landscape (\(Int(box.width))×\(Int(box.height)) pt)")
            let text = PDFTextProbe.text(of: pdfURL)
            check(text.contains("Practice copy"), "export: markup text is real (searchable) text in the PDF")
        } else {
            check(false, "export: PDF written")
        }
        try? FileManager.default.removeItem(at: out)
        exit(failures == 0 ? 0 : 1)
    }
}

import PDFKit
enum PDFTextProbe {
    static func text(of url: URL) -> String { PDFDocument(url: url)?.string ?? "" }
}

/// Connects to the first scanner and applies the scan settings, without scanning.
@MainActor
enum ScannerProbe {
    static func run() {
        _ = NSApplication.shared
        let c = ScannerController()
        var statuses: [String] = []
        var lastStatus = ""
        func pump(_ seconds: Double, until done: () -> Bool = { false }) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end && !done() {
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                if c.status != lastStatus { lastStatus = c.status; statuses.append(c.status) }
            }
        }
        pump(40) { c.ready || c.failed }
        print("scanners: \(c.scanners.map { ScannerController.key($0) })")
        print("sources: \(c.availableSources.map(\.rawValue)), ready: \(c.ready), failed: \(c.failed)")
        guard c.ready, let dev = c.scanners.first else { print("not ready"); exit(1) }
        // Replay what the log showed: the network scanner reported gone and found again, over and over.
        let logBefore = (try? String(contentsOf: DeviceImport.logURL, encoding: .utf8)) ?? ""
        let dummy = ICDeviceBrowser()
        var notReady = 0
        for _ in 0..<10 {
            c.deviceBrowser(dummy, didRemove: dev, moreGoing: false)
            pump(0.3)
            c.deviceBrowser(dummy, didAdd: dev, moreComing: false)
            for _ in 0..<5 { pump(0.2); if !c.ready { notReady += 1 } }
        }
        pump(6)   // past the 4-second "did it stay away?" check
        let logAfter = (try? String(contentsOf: DeviceImport.logURL, encoding: .utf8)) ?? ""
        let newLines = logAfter.dropFirst(logBefore.count).split(separator: "\n")
        let reconnects = newLines.filter { $0.contains("open session:") }.count
        print("replayed 10 gone/found cycles: reconnects \(reconnects), moments not ready \(notReady), ready now \(c.ready)")
        print("status changes: \(statuses.count)")
        for st in statuses { print("  · \(st)") }
        let ok = reconnects == 0 && notReady == 0 && c.ready
        c.shutdown()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        exit(ok ? 0 : 1)
    }
}


/// Removes tests and pages while the real window is showing them (the case that used to crash).
@MainActor
enum RemoveTest {
    static func run(_ file: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        let window = delegate.makeWindow()
        delegate.installMenuForTesting(window: window)
        window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        window.orderFront(nil)
        let state = delegate.state
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.8)) }
        func load() {
            let groups = (try? Importer.importAndGroup(url: file)) ?? []
            for g in groups {
                state.tests.append(TestItem(name: "Test", subject: g.subject ?? SubjectDetector.unsorted,
                                            pages: g.pages.map { PageItem(image: $0.image, pointSize: $0.pointSize) }))
            }
        }

        load(); load()   // 4 tests: Maths (2 p), Chemistry (1 p), Maths (2 p), Chemistry (1 p)
        print("loaded \(state.tests.count) tests")

        // 1. Remove the selected test that is LAST in the list, via "Remove Test".
        state.select(state.tests.last!.id); settle()
        state.deleteTest(state.tests.last!.id); settle()
        print("removed last test (selected) → \(state.tests.count) left, selection valid: \(state.selectedIndex != nil)")

        // 2. Remove the last page of a 1-page test (removes the test too).
        let one = state.tests.first { $0.pages.count == 1 }!
        state.select(one.id); settle()
        state.deletePage(one.pages[0].id, in: one.id); settle()
        print("removed only page of a test → \(state.tests.count) left")

        // 3. Remove pages of a 2-page test one by one, last page first.
        let two = state.tests.first { $0.pages.count == 2 }!
        state.select(two.id); state.selectedPageID = two.pages[1].id; settle()
        state.deletePage(two.pages[1].id, in: two.id); settle()
        state.deletePage(two.pages[0].id, in: two.id); settle()
        print("removed both pages of a 2-page test → \(state.tests.count) left")

        // 4. Remove everything, while selected, with an edit on screen and undo afterwards.
        if let p = state.currentPage { state.rotate(p, clockwise: true); settle() }
        while let t = state.tests.first { state.select(t.id); settle(); state.deleteTest(t.id); settle() }
        state.undo(); settle()
        print("removed all tests, then pressed Undo → \(state.tests.count) left, no crash")
        print("PASS")
        exit(0)
    }
}


/// Adjusting detected pictures, and the export preview.
@MainActor
enum PreviewAreasTest {
    static func run(_ file: URL) {
        var failures = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "PASS  " : "FAIL  ") + what); if !ok { failures += 1 } }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        let window = delegate.makeWindow()
        delegate.installMenuForTesting(window: window)
        window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        window.orderFront(nil)
        let state = delegate.state
        func wait(_ seconds: Double = 0.5, until done: () -> Bool = { false }) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end && !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }

        for g in (try? Importer.importAndGroup(url: file)) ?? [] {
            state.tests.append(TestItem(name: "Test", subject: g.subject ?? SubjectDetector.unsorted,
                                        pages: g.pages.map { PageItem(image: $0.image, pointSize: $0.pointSize) }))
        }
        let maths = state.tests[0], page = maths.pages[0]
        state.select(maths.id)
        wait(8) { page.processed != nil && !page.pictures.isEmpty }   // the editor cleans the page
        check(page.pictures.count == 1, "detected \(page.pictures.count) picture on page 1: \(page.pictures.map { String(format: "%.2f,%.2f %.2f×%.2f", $0.x, $0.y, $0.w, $0.h) })")
        guard let detected = page.pictures.first else { exit(1) }

        // The blue square inside the drawing: protected while the picture area covers it.
        let blueSquare = NormRect(x: 0.765, y: 0.455, w: 0.06, h: 0.025)
        let leftPart = NormRect(x: 0.62, y: 0.45, w: 0.08, h: 0.06)   // yellow circle
        func mean(_ img: CGImage, _ r: NormRect) -> Double { RotationTest.mean(img, r) }
        let protectedBlue = mean(page.processed!, blueSquare)
        let protectedLeft = mean(page.processed!, leftPart)

        // Shrink the detected picture to its left half, as if dragging the right handle.
        let shrunk = NormRect(x: detected.x, y: detected.y, w: detected.w * 0.5, h: detected.h)
        state.adjustDetectedPicture(0, to: shrunk, on: page)
        check(!page.edits.autoPictures, "adjusting turns automatic detection off for this page")
        check(page.regions.count == 1 && page.regions[0].kind == .keep && page.regions[0].fromDetection, "the picture became a fixed keep area")
        check(state.selectedArea == .region(page.regions[0].id), "the adjusted area stays selected")
        wait(8) { page.processedKey == state.processKey(for: page) && page.processed != nil }
        let afterBlue = mean(page.processed!, blueSquare), afterLeft = mean(page.processed!, leftPart)
        print("      blue square: \(Int(protectedBlue)) while protected → \(Int(afterBlue)) after shrinking; yellow circle \(Int(protectedLeft)) → \(Int(afterLeft))")
        check(afterBlue > 250 && afterBlue - protectedBlue > 25, "outside the smaller area the blue square is now cleaned away as ink")
        // Still a picture (dark, not whitened); tones shift slightly because contrast is stretched per area.
        check(afterLeft < 160 && abs(afterLeft - protectedLeft) < 15, "inside the smaller area the picture is still kept")

        // Resize the area again (handles on a fixed area), then undo back to automatic detection.
        state.updateRegionRect(page.regions[0].id, to: NormRect(x: shrunk.x, y: shrunk.y, w: 2, h: shrunk.h), on: page, "Resize Area")
        check(page.regions[0].rect.x + page.regions[0].rect.w <= 1.0001, "resizing past the page edge is clamped to the page")
        state.undo(); state.undo()
        check(page.edits.autoPictures && page.regions.isEmpty, "two undos: back to automatic picture detection")
        state.adjustDetectedPicture(0, to: shrunk, on: page)
        state.restoreAutomaticPictures(page)
        check(page.edits.autoPictures && page.regions.isEmpty, "Restore Automatic Picture Detection removes the fixed areas")
        wait(8) { !page.pictures.isEmpty && page.processedKey == state.processKey(for: page) }   // detected again
        state.adjustDetectedPicture(0, to: nil, on: page)
        check(!page.edits.autoPictures && page.regions.isEmpty, "\"Don't Keep\" on a detected picture stops protecting it")
        wait(8) { page.processedKey == state.processKey(for: page) && page.processed != nil }
        check(mean(page.processed!, blueSquare) > 250, "…and its coloured parts are then cleaned like ink")
        state.restoreAutomaticPictures(page)

        // Preview from page 2 of the maths test.
        state.selectedPageID = maths.pages[1].id
        state.previewCurrentBundle()
        wait(30) { state.preview != nil }
        guard let doc = state.preview else { check(false, "preview created"); exit(1) }
        check(doc.subject == "Wiskunde" && doc.pageCount == 2, "preview of \(doc.subject): \(doc.pageCount) pages")
        check(doc.startPage == 1, "preview opens at the page on screen (page \(doc.startPage + 1))")
        let pdf = CGPDFDocument(doc.url as CFURL)
        check(pdf?.numberOfPages == 2, "preview PDF has 2 pages")
        // Same as a real export.
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("tc-export-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let exported = try? Exporter.writeBundles(state.tests.filter { $0.subject == "Wiskunde" }.map { t in
            ExportTest(name: t.name, subject: t.subject, pages: t.pages.map {
                ExportPage(original: $0.original, basePointSize: $0.basePointSize, edits: $0.edits, cached: nil) }) },
            settings: state.settings, to: out)
        func pageImages(_ url: URL) -> [Data] {
            guard let d = CGPDFDocument(url as CFURL) else { return [] }
            return (1...d.numberOfPages).compactMap { i -> Data? in
                guard let pg = d.page(at: i) else { return nil }
                let box = pg.getBoxRect(.mediaBox)
                let ctx = CGContext(data: nil, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
                ctx.drawPDFPage(pg)
                return ctx.data.map { Data(bytes: $0, count: ctx.bytesPerRow * ctx.height) }
            }
        }
        if let e = exported?.first {
            let a = pageImages(doc.url), b = pageImages(e)
            check(a.count == 2 && a == b, "preview pages look identical to the exported PDF")
        } else { check(false, "export for comparison") }
        try? FileManager.default.removeItem(at: out)
        wait(1.5)   // the preview window is showing
        let folder = doc.url.deletingLastPathComponent()
        state.closePreview()
        wait(0.5)
        check(state.preview == nil && !FileManager.default.fileExists(atPath: folder.path), "closing the preview removes its temporary file")
        exit(failures == 0 ? 0 : 1)
    }
}


/// Renders the main window offscreen to a PNG and prints the menu bar, to check the interface texts.
@MainActor
enum SnapshotTest {
    static func run(scan: URL, out: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        let window = delegate.makeWindow()
        delegate.installMenuForTesting(window: window)
        window.setContentSize(NSSize(width: 1400, height: 900))
        window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        window.orderFront(nil)
        let state = delegate.state
        for g in (try? Importer.importAndGroup(url: scan)) ?? [] {
            state.tests.append(TestItem(name: "Toets", subject: g.subject ?? SubjectDetector.unsorted,
                                        pages: g.pages.map { PageItem(image: $0.image, pointSize: $0.pointSize) }))
        }
        state.select(state.tests.first?.id)
        let page = state.currentPage!
        let end = Date().addingTimeInterval(10)
        while Date() < end && page.processed == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        state.rotate(page, clockwise: true); state.rotate(page, clockwise: false)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))

        print("app language: \(Bundle.main.preferredLocalizations.first ?? "?")")
        print("undo menu title: \(state.undoManager.undoMenuItemTitle)")
        for item in NSApp.mainMenu?.items ?? [] {
            let titles = item.submenu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
            print("menu \(item.title): \(titles.joined(separator: " | "))")
        }
        let view = window.contentView!
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: out)
            print("wrote \(out.lastPathComponent)")
        }
        exit(0)
    }
}


/// Moving pages between tests, with the window showing them, plus undo/redo and export.
@MainActor
enum MovePagesTest {
    static func run(_ file: URL) {
        var failures = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "PASS  " : "FAIL  ") + what); if !ok { failures += 1 } }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        let window = delegate.makeWindow()
        delegate.installMenuForTesting(window: window)
        window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        window.orderFront(nil)
        let state = delegate.state
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.6)) }
        for g in (try? Importer.importAndGroup(url: file)) ?? [] {
            state.tests.append(TestItem(name: g.subject ?? "?", subject: g.subject ?? SubjectDetector.unsorted,
                                        pages: g.pages.map { PageItem(image: $0.image, pointSize: $0.pointSize) }))
        }
        func counts() -> String { state.tests.map { "\($0.name):\($0.pages.count)" }.joined(separator: " ") }
        let wiskunde = state.tests[0], chemie = state.tests[1]
        let page2 = wiskunde.pages[1]
        state.select(wiskunde.id); state.selectedPageID = page2.id; settle()
        print("      start: \(counts())")

        // 1. Page 2 of Wiskunde → Chemie
        state.movePage(page2.id, toTest: chemie.id); settle()
        check(counts() == "Wiskunde:1 Chemie:2", "move page 2 of Wiskunde to Chemie → \(counts())")
        check(state.tests[1].pages.last === page2, "the page is added at the end of Chemie")
        check(state.selection == wiskunde.id && state.selectedPageID == wiskunde.pages[0].id, "the window keeps showing Wiskunde (its remaining page)")
        check(state.undoManager.undoMenuItemTitle.contains("Verplaats pagina"), "undo is offered: \(state.undoManager.undoMenuItemTitle)")

        // 2. Undo / redo
        state.undo(); settle()
        check(counts() == "Wiskunde:2 Chemie:1" && state.tests[0].pages[1] === page2, "undo puts the page back in place")
        state.redo(); settle()
        check(counts() == "Wiskunde:1 Chemie:2", "redo moves it again")

        // 3. Moving the only page of a test removes that test
        let lastPage = state.tests[0].pages[0]
        state.movePage(lastPage.id, toTest: chemie.id); settle()
        check(counts() == "Chemie:3", "moving Wiskunde's last page removes the empty test → \(counts())")
        check(state.selection == chemie.id && state.selectedPageID == lastPage.id, "…and the window follows the page to Chemie")
        state.undo(); settle()
        check(counts() == "Wiskunde:1 Chemie:2" && state.tests[0].id == wiskunde.id, "undo brings the Wiskunde test back (same test)")

        // 4. Move to a new test
        state.movePageToNewTest(page2.id); settle()
        check(counts() == "Wiskunde:1 Chemie:1 Chemie (losse pagina):1", "move to new test → \(counts())")
        check(state.tests[2].subject == "Chemie" && state.selection == state.tests[2].id, "new test keeps the subject and is shown")
        state.undo(); settle()
        check(counts() == "Wiskunde:1 Chemie:2", "undo removes the new test again")

        // 5. Moving to the test it is already in does nothing
        let before = counts()
        state.movePage(page2.id, toTest: chemie.id); settle()
        check(counts() == before, "moving a page to its own test changes nothing")

        // 6. Export follows the moves
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("tc-move-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let urls = (try? Exporter.writeBundles(state.tests.map { t in
            ExportTest(name: t.name, subject: t.subject, pages: t.pages.map {
                ExportPage(original: $0.original, basePointSize: $0.basePointSize, edits: $0.edits, cached: nil) }) },
            settings: state.settings, to: out)) ?? []
        let pageCounts = urls.map { "\($0.deletingPathExtension().lastPathComponent):\(CGPDFDocument($0 as CFURL)?.numberOfPages ?? 0)" }.sorted()
        check(pageCounts == ["Chemie:2", "Wiskunde:1"], "exported bundles: \(pageCounts.joined(separator: ", "))")
        try? FileManager.default.removeItem(at: out)
        exit(failures == 0 ? 0 : 1)
    }
}


/// Selecting several pages (⌘/⇧-click) and moving, reordering or removing them at once.
@MainActor
enum MultiPagesTest {
    static func run(_ file: URL) {
        var failures = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "PASS  " : "FAIL  ") + what); if !ok { failures += 1 } }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        let window = delegate.makeWindow()
        delegate.installMenuForTesting(window: window)
        window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        window.orderFront(nil)
        let state = delegate.state
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.5)) }
        let raw = (try? Importer.load(url: file)) ?? []
        func pages(_ n: Int) -> [PageItem] { (0..<n).map { PageItem(image: raw[$0 % raw.count].image, pointSize: raw[$0 % raw.count].pointSize) } }
        let big = TestItem(name: "Groot", subject: "Wiskunde", pages: pages(5))
        let small = TestItem(name: "Klein", subject: "Chemie", pages: pages(1))
        state.tests = [big, small]
        let p = big.pages.map(\.id)   // p0…p4
        func names(_ ids: [UUID]) -> String { ids.map { id in p.firstIndex(of: id).map { "p\($0)" } ?? "x" }.joined(separator: ",") }
        func order(_ name: String) -> String { names(state.tests.first { $0.name == name }?.pages.map(\.id) ?? []) }
        func sel() -> String { names(p.filter { state.selectedPageIDs.contains($0) }) }
        state.select(big.id); settle()

        // Selection
        state.clickPage(p[0], command: false, shift: false)
        state.clickPage(p[2], command: true, shift: false)
        state.clickPage(p[4], command: true, shift: false)
        check(sel() == "p0,p2,p4" && state.selectedPageID == p[4], "⌘-click adds pages: \(sel())")
        state.clickPage(p[2], command: true, shift: false)
        check(sel() == "p0,p4", "⌘-click a selected page removes it: \(sel())")
        state.clickPage(p[1], command: false, shift: false)
        state.clickPage(p[3], command: false, shift: true)
        check(sel() == "p1,p2,p3" && state.selectedPageID == p[3], "⇧-click selects the range: \(sel())")
        check(names(state.pagesForAction(p[2])) == "p1,p2,p3", "right-click on a selected page acts on the whole selection")
        check(names(state.pagesForAction(p[0])) == "p0", "right-click on an unselected page acts on just that page")
        check(names(PageDrag.ids(["\(p[1].uuidString),\(p[3].uuidString)", p[4].uuidString])) == "p1,p3,p4", "drag data with several pages is read correctly")
        settle()

        // Move several to another test
        state.movePages(state.pagesForAction(p[2]), toTest: small.id); settle()
        check(order("Groot") == "p0,p4" && order("Klein") == "x,p1,p2,p3", "move 3 pages to Klein: Groot \(order("Groot")), Klein \(order("Klein"))")
        check(state.undoManager.undoMenuItemTitle.contains("Verplaats 3 pagina's"), "one undo step: \(state.undoManager.undoMenuItemTitle)")
        state.undo(); settle()
        check(order("Groot") == "p0,p1,p2,p3,p4" && order("Klein") == "x", "undo puts all 3 back in place")
        check(sel() == "p1,p2,p3", "…and restores the selection")
        state.redo(); state.undo(); settle()

        // Move all pages → the empty test disappears
        state.selectAllPages(in: big.id)
        state.movePages(state.pagesForAction(p[0]), toTest: small.id); settle()
        check(state.tests.count == 1 && order("Klein") == "x,p0,p1,p2,p3,p4", "moving all pages removes the empty test")
        check(state.selection == small.id, "…and the window follows the pages")
        state.undo(); settle()

        // New test from several pages
        state.clickPage(p[1], command: false, shift: false); state.clickPage(p[2], command: false, shift: true)
        state.movePagesToNewTest(state.pagesForAction(p[1])); settle()
        let newName = "Groot (2 pagina's)"
        check(state.tests.map(\.name) == ["Groot", newName, "Klein"] && order(newName) == "p1,p2", "2 pages into a new test, placed right after: \(state.tests.map(\.name))")
        state.undo(); settle()

        // Reorder a block within the strip
        state.movePages([p[0], p[1]], before: p[4]); settle()
        // Like single pages: dropped to the right, the pages take the target's place (so dropping on the
        // last page moves them to the end); dropped to the left, they go before it. Strip order is kept.
        check(order("Groot") == "p2,p3,p4,p0,p1", "drag p0+p1 onto p4 → \(order("Groot"))")
        state.movePages([p[1], p[4]], before: p[2]); settle()
        check(order("Groot") == "p4,p1,p2,p3,p0", "drag p4+p1 onto p2 (leftwards) → \(order("Groot"))")
        state.undo(); state.undo(); settle()
        check(order("Groot") == "p0,p1,p2,p3,p4", "two undos restore the order")

        // Remove several (undoable)
        state.deletePages([p[1], p[3]]); settle()
        check(order("Groot") == "p0,p2,p4", "remove 2 pages → \(order("Groot"))")
        state.undo(); settle()
        check(order("Groot") == "p0,p1,p2,p3,p4", "undo brings removed pages back")
        exit(failures == 0 ? 0 : 1)
    }
}


/// Opening several files at once, including one file per page (the "only page 1 gets a subject" case).
enum OpenFilesTest {
    static func run(_ batchPDF: URL) {
        var failures = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "PASS  " : "FAIL  ") + what); if !ok { failures += 1 } }
        let pages = (try? Importer.load(url: batchPDF)) ?? []   // 1: Wiskunde, 2: Wiskunde (no header), 3: Chemie
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tc-open-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func jpeg(_ img: CGImage, _ name: String) -> URL {
            let url = dir.appendingPathComponent(name)
            let d = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            CGImageDestinationFinalize(d)
            return url
        }
        func onePagePDF(_ img: CGImage, _ name: String) -> URL {
            let url = dir.appendingPathComponent(name)
            var box = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
            let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
            ctx.beginPDFPage(nil); ctx.draw(img, in: box); ctx.endPDFPage(); ctx.closePDF()
            return url
        }
        func describe(_ r: (batches: [Importer.FileBatch], failed: [String])) -> String {
            r.batches.map { b in "\(b.name): " + b.groups.map { "\($0.subject ?? "Niet gesorteerd") \($0.pages.count)p" }.joined(separator: " + ") }
                .joined(separator: " | ")
        }

        // A) One JPEG per page, opened in shuffled order.
        let j = [jpeg(pages[0].image, "Toets 1.jpg"), jpeg(pages[1].image, "Toets 2.jpg"), jpeg(pages[2].image, "Toets 3.jpg")]
        let a = Importer.importFiles([j[2], j[0], j[1]])
        print("      A: \(describe(a))")
        check(describe(a) == "Toets 1: Wiskunde 2p + Chemie 1p", "one JPEG per page: page 2 (no header) joins Wiskunde, page 3 starts Chemie")

        // B) One PDF per page.
        let pp = [onePagePDF(pages[0].image, "Blad 1.pdf"), onePagePDF(pages[1].image, "Blad 2.pdf"), onePagePDF(pages[2].image, "Blad 3.pdf")]
        let b = Importer.importFiles(pp)
        print("      B: \(describe(b))")
        check(describe(b) == "Blad 1: Wiskunde 2p + Chemie 1p", "one PDF per page: same result")

        // C) A multi-page PDF next to one-page files: the multi-page PDF stays on its own.
        let multi = dir.appendingPathComponent("A stapel.pdf")
        try? FileManager.default.copyItem(at: batchPDF, to: multi)
        let c = Importer.importFiles([pp[1], multi, pp[0]])
        print("      C: \(describe(c))")
        check(describe(c) == "A stapel: Wiskunde 2p + Chemie 1p | Blad 1: Wiskunde 2p", "multi-page PDF on its own, one-page files batched")

        // D) Natural name order: "Toets 2" before "Toets 10".
        let ten = jpeg(pages[1].image, "Toets 10.jpg")
        let d = Importer.importFiles([ten, j[1], j[0]])
        print("      D: \(describe(d))")
        check(describe(d) == "Toets 1: Wiskunde 3p", "pages taken in name order (Toets 1, 2, 10): all Wiskunde")
        exit(failures == 0 ? 0 : 1)
    }
}
