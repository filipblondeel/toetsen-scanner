import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class AppState: ObservableObject {
    @Published var tests: [TestItem] = []
    @Published var selection: UUID?
    /// The page shown in the editor.
    @Published var selectedPageID: UUID?
    /// Pages selected in the page strip (⌘-click / ⇧-click), for moving or removing several at once.
    @Published var selectedPageIDs: Set<UUID> = []
    @Published var settings: CleanSettings {
        didSet { saveSettings() }
    }
    @Published var tool: EditTool = .select {
        didSet {
            if tool != .crop { pendingCrop = nil }
            if tool != .select { selectedAnnotationID = nil; selectedArea = nil }
        }
    }
    /// An erase/keep area or a detected picture selected with the Select tool (resizable).
    @Published var selectedArea: AreaSelection?
    /// The export result shown in the preview window.
    @Published var preview: PreviewDocument?
    /// Area chosen with the crop tool, waiting for "Snijd bij".
    @Published var pendingCrop: NormRect?
    @Published var selectedAnnotationID: UUID?
    @Published var showAdjust = false
    // Style for new markup (and the selected markup).
    @Published var markupGray: Double = 0
    @Published var markupLineWidth: Double = 2
    @Published var markupFontSize: Double = 14
    // Undo/redo for page edits (also used by text fields, through the window).
    let undoManager = UndoManager()
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    private var undoObservers: [NSObjectProtocol] = []
    @Published var showOriginal = false
    @Published var showPictureOutlines = true
    @Published var busy: String?
    @Published var message: String?
    @Published var showScanner = false
    /// Receives iPhone/iPad scans (Continuity Camera).
    let continuityReceiver = ContinuityCameraReceiver()
    @Published var customSubjects: [String] = UserDefaults.standard.stringArray(forKey: "customSubjects") ?? [] {
        didSet { UserDefaults.standard.set(customSubjects, forKey: "customSubjects") }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: "cleanSettings"),
           let s = try? JSONDecoder().decode(CleanSettings.self, from: data) {
            settings = s
        } else {
            settings = CleanSettings()
        }
        continuityReceiver.onReceive = { [weak self] urls in self?.importScanBatch(urls) }
        continuityReceiver.onFailure = { [weak self] text in self?.message = text }
        undoManager.levelsOfUndo = 200
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange,
                     .NSUndoManagerDidRedoChange, .NSUndoManagerCheckpoint] {
            undoObservers.append(NotificationCenter.default.addObserver(forName: name, object: undoManager, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.canUndo != self.undoManager.canUndo { self.canUndo = self.undoManager.canUndo }
                    if self.canRedo != self.undoManager.canRedo { self.canRedo = self.undoManager.canRedo }
                }
            })
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: "cleanSettings")
        }
    }

    // MARK: - Derived

    var subjectChoices: [String] {
        var all = SubjectDetector.allSubjects + customSubjects + tests.map(\.subject)
        all.append(SubjectDetector.unsorted)
        var seen = Set<String>()
        return all.filter { seen.insert($0).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var groupedTests: [(subject: String, tests: [TestItem])] {
        var order: [String] = []
        var map: [String: [TestItem]] = [:]
        for t in tests {
            if map[t.subject] == nil { order.append(t.subject) }
            map[t.subject, default: []].append(t)
        }
        return order.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { ($0, map[$0]!) }
    }

    var selectedIndex: Int? {
        guard let id = selection else { return nil }
        return tests.firstIndex { $0.id == id }
    }

    func processKey(for page: PageItem) -> Int {
        var h = Hasher()
        h.combine(settings)
        h.combine(page.edits.cleaningKey)
        return h.finalize()
    }

    /// The page shown in the editor.
    var currentPage: PageItem? {
        guard let i = selectedIndex else { return nil }
        return tests[i].pages.first { $0.id == selectedPageID } ?? tests[i].pages.first
    }

    func test(containing page: PageItem) -> TestItem? {
        tests.first { $0.pages.contains { $0 === page } }
    }

    // MARK: - Page edits (all undoable)

    /// Applies a change to a page's edits and registers it for undo.
    func edit(_ page: PageItem, _ actionName: String, _ change: (inout PageEdits) -> Void) {
        let before = page.edits
        var after = before
        change(&after)
        guard after != before else { return }
        objectWillChange.send()      // thumbnails in the sidebar and page strip
        page.edits = after
        registerUndo(page, restoring: before, actionName)
    }

    /// For sliders: the page was already changed live; record one undo step from `before`.
    func commitLiveEdit(_ page: PageItem, from before: PageEdits, _ actionName: String) {
        guard page.edits != before else { return }
        registerUndo(page, restoring: before, actionName)
    }

    private func registerUndo(_ page: PageItem, restoring previous: PageEdits, _ actionName: String) {
        undoManager.registerUndo(withTarget: self) { state in
            MainActor.assumeIsolated {
                let current = page.edits
                state.objectWillChange.send()
                page.edits = previous
                state.reveal(page)
                state.registerUndo(page, restoring: current, actionName)
            }
        }
        undoManager.setActionName(actionName)
    }

    /// Shows the page that an undo/redo changed.
    private func reveal(_ page: PageItem) {
        guard let t = test(containing: page) else { return }
        if selection != t.id { selection = t.id }
        selectedPageID = page.id
    }

    func undo() { if undoManager.canUndo { undoManager.undo() } }
    func redo() { if undoManager.canRedo { undoManager.redo() } }

    func rotate(_ page: PageItem, clockwise: Bool) {
        edit(page, clockwise ? "Roteer naar rechts" : "Roteer naar links") { $0.rotate(clockwise: clockwise) }
        redetectSubjectIfUnsorted(page)
    }

    func rotate(pageID: UUID, clockwise: Bool) {
        if let page = tests.lazy.flatMap(\.pages).first(where: { $0.id == pageID }) { rotate(page, clockwise: clockwise) }
    }

    func rotateAllPages(testID: UUID, clockwise: Bool, halfTurn: Bool = false) {
        guard let t = tests.first(where: { $0.id == testID }) else { return }
        let name = halfTurn ? "Draai ondersteboven" : (clockwise ? "Roteer alles naar rechts" : "Roteer alles naar links")
        undoManager.beginUndoGrouping()
        for page in t.pages {
            edit(page, name) {
                $0.rotate(clockwise: clockwise)
                if halfTurn { $0.rotate(clockwise: clockwise) }
            }
        }
        undoManager.endUndoGrouping()
        undoManager.setActionName(name)
        if let first = t.pages.first { redetectSubjectIfUnsorted(first) }
    }

    func flip(_ page: PageItem, horizontal: Bool) {
        edit(page, horizontal ? "Spiegel horizontaal" : "Spiegel verticaal") { $0.flip(horizontal: horizontal) }
    }

    func applyPendingCrop() {
        guard let page = currentPage, let rect = pendingCrop else { return }
        edit(page, "Snijd bij") { $0.applyCrop(rect) }
        pendingCrop = nil
        tool = .select
    }

    func revert(_ page: PageItem) {
        edit(page, "Zet terug naar origineel") { $0 = PageEdits() }
    }

    func autoStraighten(_ page: PageItem) {
        var level = page.edits
        level.straighten = 0
        level.crop = nil
        let original = page.original
        busy = "Scheefstand van de pagina meten…"
        Task {
            let angle = await Task.detached(priority: .userInitiated) { () -> Double? in
                guard let img = EditRenderer.render(original, level) else { return nil }
                return Deskew.detect(img)
            }.value
            busy = nil
            guard let angle else { message = "Er zijn geen tekstregels gevonden om de pagina mee recht te zetten."; return }
            edit(page, "Zet automatisch recht") { $0.straighten = angle }
        }
    }

    // MARK: Markup

    func addAnnotation(_ a: Annotation, to page: PageItem) {
        edit(page, "Voeg \(a.kind.dutchName) toe") { $0.annotations.append(a) }
        selectedAnnotationID = a.kind == .sketch ? nil : a.id
    }

    func updateAnnotation(_ a: Annotation, on page: PageItem, _ actionName: String) {
        edit(page, actionName) { e in
            if let i = e.annotations.firstIndex(where: { $0.id == a.id }) { e.annotations[i] = a }
        }
    }

    func deleteSelectedAnnotation() {
        guard let page = currentPage, let id = selectedAnnotationID else { return }
        edit(page, "Verwijder markering") { $0.annotations.removeAll { $0.id == id } }
        selectedAnnotationID = nil
    }

    /// Applies the style controls to the selected markup.
    func applyStyleToSelection() {
        guard let page = currentPage, let id = selectedAnnotationID,
              var a = page.annotations.first(where: { $0.id == id }) else { return }
        a.gray = markupGray
        a.lineWidth = markupLineWidth
        a.fontSize = markupFontSize
        updateAnnotation(a, on: page, "Wijzig stijl")
    }

    // MARK: Regions

    func addRegion(_ r: EditRegion, to page: PageItem) {
        edit(page, r.kind == .erase ? "Wisgebied" : "Bewaar afbeelding") { $0.regions.append(r) }
    }

    func removeRegion(_ id: UUID, from page: PageItem) {
        edit(page, "Verwijder gebied") { $0.regions.removeAll { $0.id == id } }
    }

    func clearRegions(_ page: PageItem) {
        edit(page, "Wis gebieden") { $0.regions.removeAll() }
    }

    // MARK: Resizing areas and detected pictures

    func updateRegionRect(_ id: UUID, to rect: NormRect, on page: PageItem, _ actionName: String) {
        edit(page, actionName) { e in
            if let i = e.regions.firstIndex(where: { $0.id == id }) { e.regions[i].rect = rect.clampedToPage }
        }
    }

    /// The user resized/moved a detected picture (or removed it, with `newRect` nil).
    /// All detected pictures of the page become fixed "keep" areas, so detection can't override the change.
    func adjustDetectedPicture(_ index: Int, to newRect: NormRect?, on page: PageItem) {
        let detected = page.pictures
        guard detected.indices.contains(index) else { return }
        var adjustedID: UUID?
        edit(page, newRect == nil ? "Verwijder afbeeldingsgebied" : "Pas afbeeldingsgebied aan") { e in
            e.autoPictures = false
            for (i, r) in detected.enumerated() {
                if i == index {
                    guard let nr = newRect else { continue }
                    let region = EditRegion(kind: .keep, rect: nr.clampedToPage, fromDetection: true)
                    adjustedID = region.id
                    e.regions.append(region)
                } else {
                    e.regions.append(EditRegion(kind: .keep, rect: r, fromDetection: true))
                }
            }
        }
        selectedArea = adjustedID.map { .region($0) }
    }

    func restoreAutomaticPictures(_ page: PageItem) {
        edit(page, "Zet afbeeldingsherkenning terug") { e in
            e.regions.removeAll { $0.fromDetection }
            e.autoPictures = true
        }
        selectedArea = nil
    }

    func deleteSelectedArea() {
        guard let page = currentPage, let sel = selectedArea else { return }
        switch sel {
        case .region(let id): removeRegion(id, from: page)
        case .picture(let i): adjustDetectedPicture(i, to: nil, on: page)
        }
        selectedArea = nil
    }

    // MARK: Preview

    /// Builds the export PDF of the current test's subject (exactly as Export would) and shows it.
    func previewCurrentBundle() {
        guard let i = selectedIndex else { message = "Selecteer een toets om te bekijken."; return }
        let subject = tests[i].subject
        let sameSubject = tests.filter { $0.subject == subject }
        // Where the page on screen is in the bundle, to open the preview there.
        var startPage = 0
        for t in sameSubject {
            if t.id == tests[i].id {
                startPage += t.pages.firstIndex { $0.id == selectedPageID } ?? 0
                break
            }
            startPage += t.pages.count
        }
        let snapshot = sameSubject.map { exportSnapshot($0) }
        let settings = self.settings
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TestCleaner-Preview", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        busy = "Voorvertoning van \(subject) voorbereiden…"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Exporter.writeBundles(snapshot, settings: settings, to: folder) { done, total in
                    Task { @MainActor in self.busy = "Voorvertoning voorbereiden: pagina \(done) van \(total)…" }
                } }
            }.value
            busy = nil
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                preview = PreviewDocument(url: url, subject: subject,
                                          pageCount: snapshot.reduce(0) { $0 + $1.pages.count }, startPage: startPage)
            case .failure(let error):
                message = "Voorvertoning mislukt: \(error.localizedDescription)"
            }
        }
    }

    func closePreview() {
        if let url = preview?.url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        preview = nil
    }

    private func exportSnapshot(_ t: TestItem) -> ExportTest {
        ExportTest(name: t.name, subject: t.subject, pages: t.pages.map { p in
            ExportPage(original: p.original, basePointSize: p.basePointSize, edits: p.edits,
                       cached: p.imageIsCurrent && p.processedKey == processKey(for: p) ? p.processed : nil)
        })
    }

    // MARK: Page order

    // MARK: Multi-page selection (page strip)

    /// Click: one page. ⌘-click: add/remove. ⇧-click: range from the current page.
    func clickPage(_ pageID: UUID, command: Bool, shift: Bool) {
        guard let t = tests.first(where: { $0.pages.contains { $0.id == pageID } }) else { return }
        let order = t.pages.map(\.id)
        if shift, let anchor = selectedPageID, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: pageID) {
            selectedPageIDs = Set(order[min(a, b)...max(a, b)])
            selectedPageID = pageID
        } else if command {
            if selectedPageIDs.contains(pageID), selectedPageIDs.count > 1 {
                selectedPageIDs.remove(pageID)
                if selectedPageID == pageID { selectedPageID = order.first { selectedPageIDs.contains($0) } }
            } else {
                selectedPageIDs.insert(pageID)
                selectedPageID = pageID
            }
        } else {
            selectedPageIDs = [pageID]
            selectedPageID = pageID
        }
        pendingCrop = nil
        selectedAnnotationID = nil
        selectedArea = nil
    }

    func selectAllPages(in testID: UUID) {
        guard let t = tests.first(where: { $0.id == testID }) else { return }
        selectedPageIDs = Set(t.pages.map(\.id))
    }

    /// The pages an action on `pageID` applies to: the whole selection if the page is part of it,
    /// otherwise just that page. In page order.
    func pagesForAction(_ pageID: UUID) -> [UUID] {
        guard let t = tests.first(where: { $0.pages.contains { $0.id == pageID } }) else { return [pageID] }
        let selected = t.pages.map(\.id).filter { selectedPageIDs.contains($0) }
        return selected.count > 1 && selected.contains(pageID) ? selected : [pageID]
    }

    // MARK: Page order and moving pages (all undoable)

    /// Moves pages to the position of `target` within the same test (drag and drop in the page strip).
    func movePages(_ pageIDs: [UUID], before targetID: UUID) {
        guard !pageIDs.contains(targetID),
              let ti = tests.firstIndex(where: { t in t.pages.contains { $0.id == targetID } }) else { return }
        let moving = tests[ti].pages.filter { pageIDs.contains($0.id) }
        guard !moving.isEmpty else { return }
        let oldIndexOfTarget = tests[ti].pages.firstIndex { $0.id == targetID }!
        let movingDown = tests[ti].pages.firstIndex { $0.id == moving[0].id }! < oldIndexOfTarget
        var pages = tests[ti].pages.filter { !pageIDs.contains($0.id) }
        let t = pages.firstIndex { $0.id == targetID }!
        pages.insert(contentsOf: moving, at: movingDown ? t + 1 : t)
        setPages(pages, testID: tests[ti].id, actionName: moving.count == 1 ? "Verplaats pagina" : "Verplaats pagina's")
    }

    func movePage(_ pageID: UUID, before targetID: UUID) { movePages([pageID], before: targetID) }

    /// Moves pages to the end of another test, keeping their order. A test that becomes empty is removed.
    func movePages(_ pageIDs: [UUID], toTest targetID: UUID) {
        guard tests.contains(where: { $0.id == targetID }) else { return }
        var newTests = tests
        var moved: [PageItem] = []
        var firstSource: (test: UUID, index: Int)?
        for i in newTests.indices where newTests[i].id != targetID {
            let keep = newTests[i].pages.filter { !pageIDs.contains($0.id) }
            if keep.count != newTests[i].pages.count {
                if firstSource == nil {
                    firstSource = (newTests[i].id, newTests[i].pages.firstIndex { pageIDs.contains($0.id) } ?? 0)
                }
                moved += newTests[i].pages.filter { pageIDs.contains($0.id) }
                newTests[i].pages = keep
            }
        }
        guard !moved.isEmpty, let source = firstSource else { return }
        // Keep the pages in the order they were selected in (page order within each source test).
        moved.sort { a, b in (pageIDs.firstIndex(of: a.id) ?? 0) < (pageIDs.firstIndex(of: b.id) ?? 0) }
        newTests[newTests.firstIndex { $0.id == targetID }!].pages.append(contentsOf: moved)
        newTests.removeAll { $0.pages.isEmpty }
        // Keep showing the source test (handy for moving more pages out of it); if it is gone, follow the pages.
        let showTest: UUID, showPage: UUID
        if let src = newTests.first(where: { $0.id == source.test }) {
            showTest = src.id
            showPage = src.pages[min(source.index, src.pages.count - 1)].id
        } else {
            showTest = targetID
            showPage = moved[0].id
        }
        replaceTests(newTests, showTest: showTest, showPage: showPage, select: [showPage],
                     actionName: moved.count == 1 ? "Verplaats pagina" : "Verplaats \(moved.count) pagina's")
    }

    func movePage(_ pageID: UUID, toTest targetID: UUID) { movePages([pageID], toTest: targetID) }

    /// Moves pages into a new test of their own, right after the test they came from.
    func movePagesToNewTest(_ pageIDs: [UUID]) {
        guard let from = tests.firstIndex(where: { t in t.pages.contains { pageIDs.contains($0.id) } }) else { return }
        var newTests = tests
        let source = newTests[from]
        let moving = source.pages.filter { pageIDs.contains($0.id) }
        guard moving.count < source.pages.count else { return }   // they already are a test of their own
        newTests[from].pages.removeAll { pageIDs.contains($0.id) }
        let suffix = moving.count == 1 ? " (losse pagina)" : " (\(moving.count) pagina's)"
        let new = TestItem(name: source.name + suffix, subject: source.subject, pages: moving)
        newTests.insert(new, at: from + 1)
        replaceTests(newTests, showTest: new.id, showPage: moving[0].id, select: Set(moving.map(\.id)),
                     actionName: "Verplaats naar nieuwe toets")
    }

    func movePageToNewTest(_ pageID: UUID) { movePagesToNewTest([pageID]) }

    /// Removes pages (undoable). A test that becomes empty is removed.
    func deletePages(_ pageIDs: [UUID]) {
        guard let from = tests.firstIndex(where: { t in t.pages.contains { pageIDs.contains($0.id) } }) else { return }
        let firstIndex = tests[from].pages.firstIndex { pageIDs.contains($0.id) } ?? 0
        let sourceID = tests[from].id
        var newTests = tests
        for i in newTests.indices { newTests[i].pages.removeAll { pageIDs.contains($0.id) } }
        newTests.removeAll { $0.pages.isEmpty }
        let src = newTests.first { $0.id == sourceID }
        let showTest = src?.id ?? (newTests.indices.contains(from) ? newTests[from].id : newTests.last?.id)
        let showPage = src.map { $0.pages[min(firstIndex, $0.pages.count - 1)].id }
        replaceTests(newTests, showTest: showTest, showPage: showPage, select: showPage.map { [$0] } ?? [],
                     actionName: pageIDs.count == 1 ? "Verwijder pagina" : "Verwijder pagina's")
    }

    /// Replaces the whole test list as one undo step (moving or removing pages).
    private func replaceTests(_ newTests: [TestItem], showTest: UUID?, showPage: UUID?, select: Set<UUID>, actionName: String) {
        let oldTests = tests, oldTest = selection, oldPage = selectedPageID, oldSelected = selectedPageIDs
        tests = newTests
        selection = showTest
        selectedPageID = showPage ?? newTests.first { $0.id == showTest }?.pages.first?.id
        selectedPageIDs = select.isEmpty ? Set([selectedPageID].compactMap { $0 }) : select
        pendingCrop = nil
        selectedAnnotationID = nil
        selectedArea = nil
        undoManager.registerUndo(withTarget: self) { state in
            MainActor.assumeIsolated {
                state.replaceTests(oldTests, showTest: oldTest, showPage: oldPage, select: oldSelected, actionName: actionName)
            }
        }
        undoManager.setActionName(actionName)
    }

    private func setPages(_ pages: [PageItem], testID: UUID, actionName: String) {
        guard let ti = tests.firstIndex(where: { $0.id == testID }) else { return }
        let previous = tests[ti].pages
        tests[ti].pages = pages
        undoManager.registerUndo(withTarget: self) { state in
            MainActor.assumeIsolated { state.setPages(previous, testID: testID, actionName: actionName) }
        }
        undoManager.setActionName(actionName)
    }

    /// A page scanned upside down can't be read; once it is turned the right way, try again.
    private func redetectSubjectIfUnsorted(_ page: PageItem) {
        guard let test = test(containing: page), test.subject == SubjectDetector.unsorted,
              let first = test.pages.first else { return }
        let testID = test.id, original = first.original, edits = first.edits
        Task {
            let found = await Task.detached(priority: .userInitiated) { () -> String? in
                guard let img = EditRenderer.render(original, edits) else { return nil }
                return SubjectDetector.detect(image: img)
            }.value
            if let found, let i = tests.firstIndex(where: { $0.id == testID }), tests[i].subject == SubjectDetector.unsorted {
                tests[i].subject = found
            }
        }
    }

    // MARK: - Import

    func presentImporter() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Kies gescande toetsen (PDF of afbeeldingen)"
        panel.prompt = "Voeg toe"
        if panel.runModal() == .OK { importFiles(panel.urls) }
    }

    func importFiles(_ urls: [URL]) {
        let files = urls.filter { url in
            let ext = url.pathExtension.lowercased()
            return ext == "pdf" || UTType(filenameExtension: ext)?.conforms(to: .image) == true
        }
        guard !files.isEmpty else { return }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Importer.importFiles(files) { done, total in
                    Task { @MainActor in self.busy = "Bestand \(done) van \(total) lezen en vakken herkennen…" }
                }
            }.value
            for batch in result.batches { addGroups(batch.groups, baseName: batch.name) }
            busy = nil
            if !result.failed.isEmpty { message = "Kon niet gelezen worden: " + result.failed.joined(separator: ", ") }
        }
    }

    /// Imports everything from one scanning session (scanner or iPhone) as a single batch,
    /// split into tests wherever the detected subject changes.
    func importScanBatch(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "nl_BE")
        formatter.dateFormat = "d MMM HH:mm"
        let base = "Toets \(formatter.string(from: Date()))"
        Task {
            busy = "Vakken herkennen in \(urls.count) gescand\(urls.count == 1 ? " bestand" : "e bestanden")…"
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Importer.importAndGroup(urls: urls, nameHint: nil) }
            }.value
            busy = nil
            switch result {
            case .success(let groups): addGroups(groups, baseName: base)
            case .failure(let error): message = "De scan kon niet gelezen worden: \(error.localizedDescription)"
            }
        }
    }

    private func addGroups(_ groups: [ImportGroup], baseName: String) {
        for (gi, g) in groups.enumerated() {
            let name = groups.count > 1 ? "\(baseName) – deel \(gi + 1)" : baseName
            let pages = g.pages.map { PageItem(image: $0.image, pointSize: $0.pointSize) }
            let item = TestItem(name: name, subject: g.subject ?? SubjectDetector.unsorted, pages: pages)
            tests.append(item)
            if selection == nil { select(item.id) }
        }
    }

    // MARK: - Editing

    func select(_ testID: UUID?) {
        selection = testID
        selectedPageID = tests.first { $0.id == testID }?.pages.first?.id
        selectedPageIDs = Set([selectedPageID].compactMap { $0 })
        pendingCrop = nil
        selectedAnnotationID = nil
        selectedArea = nil
    }

    func deleteTest(_ id: UUID) {
        tests.removeAll { $0.id == id }
        if selection == id { select(tests.first?.id) }
    }

    func deletePage(_ pageID: UUID, in testID: UUID) { deletePages([pageID]) }

    /// Moves this page and all following pages into a new test (for scans that got merged).
    func splitTest(_ testID: UUID, atPage pageID: UUID) {
        guard let ti = tests.firstIndex(where: { $0.id == testID }),
              let pi = tests[ti].pages.firstIndex(where: { $0.id == pageID }), pi > 0 else { return }
        let moved = Array(tests[ti].pages[pi...])
        tests[ti].pages.removeSubrange(pi...)
        let new = TestItem(name: tests[ti].name + " (gesplitst)", subject: tests[ti].subject, pages: moved)
        tests.insert(new, at: ti + 1)
        select(new.id)
    }

    func addCustomSubject(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !subjectChoices.contains(trimmed) { customSubjects.append(trimmed) }
        return trimmed
    }

    // MARK: - Export

    func exportBundles() {
        guard !tests.isEmpty else {
            message = "Voeg eerst gescande toetsen toe."
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Exporteer hier"
        panel.message = "Kies een map. Per vak wordt één PDF gemaakt (bestaande bundels met dezelfde naam worden vervangen)."
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        let snapshot = tests.map { exportSnapshot($0) }
        let settings = self.settings
        busy = "Exporteren…"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try Exporter.writeBundles(snapshot, settings: settings, to: folder) { done, total in
                        Task { @MainActor in self.busy = "Pagina \(done) van \(total) exporteren…" }
                    }
                }
            }.value
            busy = nil
            switch result {
            case .success(let urls):
                message = "\(urls.count) vakbundel\(urls.count == 1 ? "" : "s") geëxporteerd."
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            case .failure(let error):
                message = "Exporteren mislukt: \(error.localizedDescription)"
            }
        }
    }
}
