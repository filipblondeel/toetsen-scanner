import SwiftUI
import AppKit
import ImageCaptureCore
import UniformTypeIdentifiers

/// Talks to scanners directly through ImageCaptureCore (USB, network, AirPrint/eSCL).
/// We set the save folder, colour mode and resolution ourselves instead of relying on the
/// system scanner panel, whose hidden folder setting caused "the selected folder is not writable".
@MainActor
final class ScannerController: NSObject, ObservableObject, ICDeviceBrowserDelegate, ICScannerDeviceDelegate {
    enum Source: String, CaseIterable, Identifiable {
        case flatbed = "Glasplaat"
        case feeder = "Documentinvoer"
        var id: String { rawValue }
        var unitType: ICScannerFunctionalUnitType { self == .flatbed ? .flatbed : .documentFeeder }
    }

    /// One entry per scanner (network scanners can be announced several times).
    @Published var scanners: [ICScannerDevice] = []
    /// Key (name) of the chosen scanner.
    @Published var selectedID: String?
    /// Connecting failed several times; the window offers "Probeer opnieuw".
    @Published var failed = false
    @Published var availableSources: [Source] = []
    @Published var source: Source = .flatbed { didSet { if oldValue != source { selectSource() } } }
    @Published var duplexAvailable = false
    @Published var duplex = false { didSet { applyFeederOptions() } }
    @Published var resolution = 300 { didSet { applyScanSettings() } }
    @Published var ready = false
    @Published var scanning = false
    @Published var status = "Scanners zoeken…"
    @Published var scanned: [URL] = []

    let folder: URL
    private let browser = ICDeviceBrowser()
    private var device: ICScannerDevice?
    private var closed = false
    /// The most recently announced object per scanner, used when (re)connecting.
    private var latest: [String: ICScannerDevice] = [:]
    private var attempts = 0
    private let maxAttempts = 3
    private var removalCheck: DispatchWorkItem?

    static func key(_ d: ICDevice) -> String { d.name ?? d.uuidString ?? "scanner" }

    override init() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
        folder = pictures.appendingPathComponent("Toetsen scanner scans", isDirectory: true)
            .appendingPathComponent(formatter.string(from: Date()), isDirectory: true)
        super.init()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        browser.delegate = self
        let mask = ICDeviceTypeMask.scanner.rawValue | ICDeviceLocationTypeMask.local.rawValue
            | ICDeviceLocationTypeMask.bonjour.rawValue
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: mask) ?? .scanner
        browser.start()
        log("browsing, folder: \(folder.path), writable: \(FileManager.default.isWritableFile(atPath: folder.path))")
    }

    // MARK: Public

    func select(id: String?) {
        guard id != selectedID || device == nil else { return }
        closeSession()
        selectedID = id
        attempts = 0
        connect()
    }

    /// Connect again after "Could not connect".
    func retry() {
        closeSession()
        attempts = 0
        connect()
    }

    private func connect() {
        guard !closed, let key = selectedID,
              let d = latest[key] ?? scanners.first(where: { Self.key($0) == key }) else { return }
        device = d
        d.delegate = self
        ready = false
        failed = false
        attempts += 1
        status = attempts > 1 ? "Verbinden met \(key) (poging \(attempts) van \(maxAttempts))…" : "Verbinden met \(key)…"
        log("open session: \(key), attempt \(attempts)")
        d.requestOpenSession()
    }

    func scan() {
        guard let d = device, ready, !scanning else { return }
        applyScanSettings()
        scanning = true
        status = source == .feeder ? "Alle pagina's in de documentinvoer scannen…" : "Scannen…"
        log("scan: \(source.rawValue), \(resolution) dpi, duplex \(duplex)")
        d.requestScan()
    }

    func cancelScan() {
        device?.cancelScan()
    }

    /// Must be called when the window closes: stops callbacks into this object.
    func shutdown() {
        guard !closed else { return }
        closed = true
        removalCheck?.cancel()
        closeSession()
        browser.stop()
        browser.delegate = nil
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        if contents.filter({ !$0.hasPrefix(".") }).isEmpty { try? FileManager.default.removeItem(at: folder) }
        log("shut down")
    }

    // MARK: Session & settings

    private func closeSession() {
        if let d = device {
            if d.hasOpenSession { d.requestCloseSession() }
            d.delegate = nil
        }
        device = nil
        ready = false
        scanning = false
    }

    private func selectSource() {
        guard let d = device, d.hasOpenSession else { return }
        ready = false
        log("select unit: \(source.rawValue)")
        d.requestSelect(source.unitType)
    }

    private func applyScanSettings() {
        guard let d = device, let fu = d.selectedFunctionalUnit as ICScannerFunctionalUnit? else { return }
        d.transferMode = .fileBased
        d.downloadsDirectory = folder
        d.documentName = "Toets"
        d.documentUTI = UTType.jpeg.identifier
        fu.measurementUnit = .inches
        // Closest supported resolution to the requested one.
        let supported = Array(fu.supportedResolutions)
        if let best = supported.min(by: { abs($0 - resolution) < abs($1 - resolution) }) { fu.resolution = best }
        // Colour is essential: answers are recognised by ink colour.
        if fu.supportedBitDepths.contains(Int(ICScannerBitDepth.depth8Bits.rawValue)) { fu.bitDepth = .depth8Bits }
        fu.pixelDataType = .RGB
        if fu.type == .flatbed {
            fu.scanArea = NSRect(origin: .zero, size: fu.physicalSize)   // whole glass
        }
        applyFeederOptions()
        log("settings: \(fu.resolution) dpi of \(supported.prefix(12)), bitDepth \(fu.bitDepth.rawValue), area \(fu.scanArea), folder \(d.downloadsDirectory.path)")
    }

    private func applyFeederOptions() {
        guard let feeder = device?.selectedFunctionalUnit as? ICScannerFunctionalUnitDocumentFeeder else { return }
        if feeder.supportedDocumentTypes.contains(Int(ICScannerDocumentType.typeA4.rawValue)) { feeder.documentType = .typeA4 }
        if feeder.supportsDuplexScanning { feeder.duplexScanningEnabled = duplex }
    }

    private func updateSources(_ d: ICScannerDevice) {
        let types = d.availableFunctionalUnitTypes.compactMap { ICScannerFunctionalUnitType(rawValue: $0.uintValue) }
        var list: [Source] = []
        if types.contains(.flatbed) { list.append(.flatbed) }
        if types.contains(.documentFeeder) { list.append(.feeder) }
        availableSources = list.isEmpty ? [.flatbed] : list
    }

    private func log(_ s: String) { DeviceImport.writeLog(["scanner: \(s)"]) }

    // MARK: ICDeviceBrowserDelegate

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        MainActor.assumeIsolated {
            guard !closed, let s = device as? ICScannerDevice else { return }
            let key = Self.key(s)
            latest[key] = s
            if let i = scanners.firstIndex(where: { Self.key($0) == key }) {
                // Announced again. Never replace the object we have a working connection with:
                // reconnecting on every announcement is what caused the endless loop.
                if scanners[i] !== self.device { scanners[i] = s }
                log("announced again: \(key) via \(s.transportType ?? "?")")
            } else {
                scanners.append(s)
                log("found: \(key) via \(s.transportType ?? "?")")
            }
            if selectedID == nil {
                if !moreComing { select(id: key) }
            } else if selectedID == key, self.device == nil, !failed {
                connect()   // it came back after going away
            }
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        MainActor.assumeIsolated {
            guard !closed else { return }
            let key = Self.key(device)
            log("gone: \(key)")
            if device === self.device {
                // Network scanners often disappear for a moment and come back. Only give up if it stays away.
                removalCheck?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.checkAfterRemoval(key: key, removed: device) }
                }
                removalCheck = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
            } else {
                scanners.removeAll { $0 === device }
                if latest[key] === device { latest[key] = nil }
            }
        }
    }

    private func checkAfterRemoval(key: String, removed: ICDevice) {
        guard !closed, self.device === removed else { return }
        if let d = self.device, d.hasOpenSession, ready {
            log("still connected to \(key) after it was reported gone; keeping the connection")
            return
        }
        if let newer = latest[key], newer !== removed {
            log("\(key) came back as a new device; reconnecting once")
            closeSession()
            attempts = 0
            connect()
        } else {
            closeSession()
            scanners.removeAll { $0 === removed }
            latest[key] = nil
            status = "\(key) is niet meer bereikbaar. Wachten tot de scanner terug is…"
        }
    }

    // MARK: ICDeviceDelegate

    nonisolated func didRemove(_ device: ICDevice) {}

    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        MainActor.assumeIsolated {
            guard !closed, let s = device as? ICScannerDevice, s === self.device else { return }
            if let error {
                log("open session error (attempt \(attempts)): \(error)")
                let key = Self.key(s)
                if attempts < maxAttempts {
                    status = "Nog geen verbinding met \(key), opnieuw proberen…"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, !self.closed, self.device === s, !self.ready else { return }
                            self.closeSession()
                            self.connect()
                        }
                    }
                } else {
                    closeSession()
                    failed = true
                    status = "Kon geen verbinding maken met \(key): \(error.localizedDescription). Controleer of de scanner aan staat en niet bezig is, en klik dan op Probeer opnieuw."
                }
                return
            }
            log("session open, units: \(s.availableFunctionalUnitTypes)")
            updateSources(s)
            if !availableSources.contains(source) { source = availableSources[0] }
        }
    }

    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        MainActor.assumeIsolated { log("session closed \(error.map { "\($0)" } ?? "")") }
    }

    nonisolated func device(_ device: ICDevice, didEncounterError error: Error?) {
        MainActor.assumeIsolated {
            guard !closed else { return }
            if let error { status = "Scannerfout: \(error.localizedDescription)"; log("error: \(error)") }
            scanning = false
        }
    }

    // MARK: ICScannerDeviceDelegate

    nonisolated func scannerDeviceDidBecomeAvailable(_ scanner: ICScannerDevice) {
        MainActor.assumeIsolated {
            guard !closed, scanner === device else { return }
            updateSources(scanner)
            if !availableSources.contains(source) { source = availableSources[0] }
            log("available, units \(scanner.availableFunctionalUnitTypes), selecting \(source.rawValue)")
            scanner.requestSelect(source.unitType)
        }
    }

    nonisolated func scannerDevice(_ scanner: ICScannerDevice, didSelect functionalUnit: ICScannerFunctionalUnit, error: Error?) {
        MainActor.assumeIsolated {
            guard !closed, scanner === device else { return }
            if let error {
                status = "Kon \(source.rawValue.lowercased()) niet kiezen: \(error.localizedDescription)"
                log("select unit error: \(error)")
                return
            }
            updateSources(scanner)
            duplexAvailable = (functionalUnit as? ICScannerFunctionalUnitDocumentFeeder)?.supportsDuplexScanning ?? false
            applyScanSettings()
            ready = true
            attempts = 0
            status = "Klaar. Leg de toets \(source == .feeder ? "in de documentinvoer" : "op de glasplaat") en klik op Scan."
        }
    }

    nonisolated func scannerDevice(_ scanner: ICScannerDevice, didScanTo url: URL) {
        MainActor.assumeIsolated {
            guard !closed else { return }
            scanned.append(url)
            log("scanned: \(url.lastPathComponent)")
            status = "\(scanned.count) pagina\(scanned.count == 1 ? "" : "'s") gescand…"
        }
    }

    nonisolated func scannerDevice(_ scanner: ICScannerDevice, didCompleteScanWithError error: Error?) {
        MainActor.assumeIsolated {
            guard !closed else { return }
            scanning = false
            if let error {
                status = "Scannen mislukt: \(error.localizedDescription)"
                log("scan complete with error: \(error)")
            } else {
                status = "\(scanned.count) pagina\(scanned.count == 1 ? "" : "'s") gescand. Scan verder of voeg ze toe."
                log("scan complete")
            }
        }
    }
}

struct ScannerSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var scanner = ScannerController()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Scan toetsen", systemImage: "scanner").font(.title2.weight(.semibold))

            Form {
                Picker("Scanner", selection: Binding(get: { scanner.selectedID }, set: { scanner.select(id: $0) })) {
                    if scanner.scanners.isEmpty { Text("Zoeken…").tag(String?.none) }
                    ForEach(scanner.scanners, id: \.self) { s in
                        Text(ScannerController.key(s)).tag(Optional(ScannerController.key(s)))
                    }
                }
                Picker("Bron", selection: $scanner.source) {
                    ForEach(scanner.availableSources) { Text($0.rawValue).tag($0) }
                }
                .disabled(scanner.availableSources.count < 2 || scanner.scanning)
                if scanner.source == .feeder && scanner.duplexAvailable {
                    Toggle("Beide zijden (duplex)", isOn: $scanner.duplex)
                }
                Picker("Resolutie", selection: $scanner.resolution) {
                    Text("200 dpi (kleiner)").tag(200)
                    Text("300 dpi (aanbevolen)").tag(300)
                    Text("400 dpi").tag(400)
                }
                LabeledContent("Kleur") { Text("Altijd in kleur, zodat antwoorden aan de inkt herkend worden.").foregroundStyle(.secondary) }
            }
            .formStyle(.grouped)
            .disabled(scanner.scanning)

            HStack(spacing: 10) {
                if scanner.scanning { ProgressView().controlSize(.small) }
                Text(scanner.status).foregroundStyle(.secondary).lineLimit(3)
                Spacer()
                if scanner.scanning {
                    Button("Stop") { scanner.cancelScan() }
                } else if scanner.failed {
                    Button { scanner.retry() } label: { Label("Probeer opnieuw", systemImage: "arrow.clockwise") }
                } else {
                    Button { scanner.scan() } label: { Label("Scan", systemImage: "scanner") }
                        .disabled(!scanner.ready)
                }
            }

            Divider()

            HStack {
                Text(scanner.scanned.isEmpty ? "Scans worden bewaard in Afbeeldingen ▸ Toetsen scanner scans."
                     : "\(scanner.scanned.count) pagina\(scanner.scanned.count == 1 ? "" : "'s") klaar.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Annuleer", role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                Button(scanner.scanned.isEmpty ? "Voeg scans toe" : "Voeg \(scanner.scanned.count) pagina\(scanner.scanned.count == 1 ? "" : "'s") toe") {
                    let urls = scanner.scanned
                    close()
                    state.importScanBatch(urls)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(scanner.scanned.isEmpty || scanner.scanning)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onDisappear { scanner.shutdown() }
    }

    private func close() {
        scanner.shutdown()
        dismiss()
    }
}
