import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// Receives pages from Continuity Camera (iPhone/iPad "Scan Documents" / "Take Photo").
///
/// macOS delivers these through the Services mechanism: it asks the responder chain for a
/// requestor that accepts images/PDFs, then calls `readSelection(from:)` with a pasteboard.
/// A document scan usually arrives as a *file promise* (the file is written to a folder we
/// choose), which SwiftUI's `importsItemProviders` cannot receive; this handles promises,
/// file URLs and raw data.
final class ContinuityCameraReceiver: NSResponder, NSServicesMenuRequestor {
    var onReceive: (([URL]) -> Void)?
    var onFailure: ((String) -> Void)?

    private static let returnTypes: Set<String> = {
        var s: Set<String> = [NSPasteboard.PasteboardType.pdf.rawValue, NSPasteboard.PasteboardType.tiff.rawValue,
                              NSPasteboard.PasteboardType.png.rawValue, UTType.jpeg.identifier, UTType.heic.identifier,
                              UTType.image.identifier, "com.apple.pasteboard.promised-file-content-type"]
        s.formUnion(NSImage.imageTypes)
        return s
    }()

    /// True for "give me an image or PDF" requests (Continuity Camera sends nothing, receives data).
    func accepts(sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Bool {
        guard sendType == nil || sendType?.rawValue.isEmpty == true, let r = returnType else { return false }
        if Self.returnTypes.contains(r.rawValue) { return true }
        if let t = UTType(r.rawValue), t.conforms(to: .image) || t.conforms(to: .pdf) { return true }
        return false
    }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if accepts(sendType: sendType, returnType: returnType) { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool { false }

    func readSelection(from pboard: NSPasteboard) -> Bool {
        let folder = DeviceImport.newScanFolder()
        var log = ["--- \(Date()) — readSelection, types: \(pboard.types?.map(\.rawValue) ?? [])"]

        // 1. Raw PDF/image data (one item per page).
        var saved: [URL] = []
        for (i, item) in (pboard.pasteboardItems ?? []).enumerated() {
            for type in DeviceImport.ordered(item.types.map(\.rawValue)) {
                guard let data = item.data(forType: NSPasteboard.PasteboardType(type)), !data.isEmpty else {
                    log.append("item \(i + 1) \(type): no data"); continue
                }
                guard let ext = DeviceImport.sniff(data) else {
                    log.append("item \(i + 1) \(type): \(data.count) bytes, not PDF/image"); continue
                }
                let dest = folder.appendingPathComponent("Toets \(i + 1).\(ext)")
                if (try? data.write(to: dest)) != nil {
                    log.append("item \(i + 1) \(type): \(data.count) bytes → .\(ext)")
                    saved.append(dest)
                    break
                }
            }
        }

        if !saved.isEmpty {
            DeviceImport.writeLog(log + ["result: \(saved.count) file(s) from data"])
            deliver(saved)
            return true
        }

        // 2. File URLs.
        if let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            var copied: [URL] = []
            for (i, url) in urls.enumerated() {
                let dest = folder.appendingPathComponent("Toets \(i + 1).\(url.pathExtension.isEmpty ? "pdf" : url.pathExtension)")
                if (try? FileManager.default.copyItem(at: url, to: dest)) != nil { copied.append(dest) }
            }
            log.append("file URLs: \(urls.map(\.path)) → copied \(copied.count)")
            DeviceImport.writeLog(log)
            if !copied.isEmpty { deliver(copied); return true }
        }

        // 3. File promises (how iPhone document scans arrive, via Sidecar).
        if let receivers = pboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver],
           !receivers.isEmpty {
            log.append("file promises: \(receivers.count), file types: \(receivers.map(\.fileTypes))")
            DeviceImport.writeLog(log)
            receive(receivers, into: folder)
            return true
        }

        // 4. Last resort: anything NSImage can read.
        if saved.isEmpty, let images = pboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage] {
            for (i, img) in images.enumerated() {
                let dest = folder.appendingPathComponent("Toets \(i + 1).tiff")
                if let tiff = img.tiffRepresentation, (try? tiff.write(to: dest)) != nil { saved.append(dest) }
            }
            log.append("NSImage fallback: \(images.count) image(s)")
        }

        DeviceImport.writeLog(log + ["result: \(saved.count) file(s)"])
        if saved.isEmpty {
            onFailure?("Er kon niets van het toestel geïmporteerd worden.\n\nDetails staan in \(DeviceImport.logURL.path)")
            return false
        }
        deliver(saved)
        return true
    }

    /// Receivers must stay alive until their files have arrived.
    private var pendingReceivers: [NSFilePromiseReceiver] = []
    private let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    private func receive(_ receivers: [NSFilePromiseReceiver], into folder: URL) {
        pendingReceivers.append(contentsOf: receivers)
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        var errors: [String] = []
        var finished = false
        for (ri, receiver) in receivers.enumerated() {
            // The reader is called once per promised file.
            let expected = max(1, receiver.fileTypes.count)
            for _ in 0..<expected { group.enter() }
            var remaining = expected
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: promiseQueue) { url, error in
                lock.lock()
                if let error {
                    errors.append(error.localizedDescription)
                    DeviceImport.writeLog(["promise \(ri + 1): error \(error.localizedDescription)"])
                } else {
                    urls.append(url)
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? -1
                    DeviceImport.writeLog(["promise \(ri + 1): received \(url.lastPathComponent) (\(size) bytes)"])
                }
                let shouldLeave = remaining > 0
                remaining -= 1
                lock.unlock()
                if shouldLeave { group.leave() }
            }
        }

        let complete: (_ timedOut: Bool) -> Void = { [weak self] timedOut in
            guard let self, !finished else { return }
            finished = true
            lock.lock()
            let got = urls, errs = errors
            lock.unlock()
            self.pendingReceivers.removeAll { r in receivers.contains { $0 === r } }
            DeviceImport.writeLog(["promises done (timed out: \(timedOut)): \(got.map(\.lastPathComponent)), errors: \(errs)"])
            if got.isEmpty {
                let reason = timedOut ? "het toestel leverde het bestand niet binnen 60 seconden" : errs.joined(separator: "; ")
                self.onFailure?("De scan kon niet van het toestel ontvangen worden: \(reason).\n\nDetails staan in \(DeviceImport.logURL.path)")
            } else {
                self.deliver(got.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
            }
        }
        group.notify(queue: .main) { complete(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { complete(true) }
    }

    private func deliver(_ urls: [URL]) {
        if Thread.isMainThread { onReceive?(urls) } else { DispatchQueue.main.async { self.onReceive?(urls) } }
    }

    /// SwiftUI's split-view columns are hosted in internal views that answer "no" to
    /// Continuity Camera instead of passing the question up to the window. If the focused
    /// view would not reach the receiver, focus the window itself so macOS enables
    /// "Importeer van iPhone of iPad".
    static func prepareResponderChain(in window: NSWindow?) {
        guard let window, let responder = window.firstResponder else { return }
        let target = responder.validRequestor(forSendType: nil, returnType: .pdf) as AnyObject?
        if !(target is ContinuityCameraReceiver) {
            window.makeFirstResponder(nil)
        }
    }
}

enum DeviceImport {
    static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Toetsen scanner", isDirectory: true)
            .appendingPathComponent("device-import.log")
    }

    static func newScanFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TestCleaner-Scans", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// PDFs first (a multi-page document scan), then images, then anything else.
    static func ordered(_ types: [String]) -> [String] {
        func rank(_ t: String) -> Int {
            if let u = UTType(t) {
                if u.conforms(to: .pdf) { return 0 }
                if u.conforms(to: .image) { return 1 }
            }
            if t.localizedCaseInsensitiveContains("pdf") { return 0 }
            if t.localizedCaseInsensitiveContains("tiff") || t.localizedCaseInsensitiveContains("png") { return 1 }
            return 2
        }
        return types.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// Recognises the file format from its first bytes.
    static func sniff(_ data: Data) -> String? {
        let b = [UInt8](data.prefix(16))
        guard b.count >= 4 else { return nil }
        if b.starts(with: Array("%PDF".utf8)) { return "pdf" }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if b.starts(with: [0x49, 0x49, 0x2A, 0x00]) || b.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return "tiff" }
        if b.count >= 12, Array(b[4..<8]) == Array("ftyp".utf8) { return "heic" }
        if let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0,
           let t = CGImageSourceGetType(src) as String?, let ext = UTType(t)?.preferredFilenameExtension {
            return ext
        }
        if let s = String(data: data.prefix(1024), encoding: .isoLatin1), s.contains("%PDF") { return "pdf" }
        return nil
    }

    static func writeLog(_ lines: [String]) {
        let url = logURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = lines.joined(separator: "\n") + "\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(text.utf8))
            try? h.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }
}
