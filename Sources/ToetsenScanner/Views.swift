import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @State private var showInspector = true
    @State private var dropTargeted = false

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 270)
        } detail: {
            if let id = state.selection, state.tests.contains(where: { $0.id == id }) {
                TestDetailView(testID: id)
            } else {
                EmptyStateView()
            }
        }
        .inspector(isPresented: $showInspector) {
            SettingsPanel()
                .inspectorColumnWidth(min: 250, ideal: 290, max: 360)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { state.showScanner = true } label: {
                    Label("Scan", systemImage: "scanner")
                }
                .help("Scan toetsen rechtstreeks met een aangesloten of netwerkscanner")
                Button { state.presentImporter() } label: {
                    Label("Voeg scans toe", systemImage: "doc.badge.plus")
                }
                .help("Voeg gescande toetsen toe (PDF, JPEG, PNG, HEIC, TIFF)")
                Button { state.previewCurrentBundle() } label: {
                    Label("Voorvertoning", systemImage: "doc.text.magnifyingglass")
                }
                .help("Bekijk het exportresultaat voor dit vak, zonder het te bewaren (⇧⌘P)")
                .disabled(state.selection == nil || state.busy != nil)
                Button { state.exportBundles() } label: {
                    Label("Exporteer bundels", systemImage: "square.and.arrow.up.on.square")
                }
                .help("Maak één PDF in grijstinten per vak")
                .disabled(state.tests.isEmpty || state.busy != nil)
                Button { showInspector.toggle() } label: {
                    Label("Instellingen", systemImage: "sidebar.right")
                }
            }
        }
        .sheet(isPresented: $state.showScanner) {
            ScannerSheet()
        }
        .sheet(item: Binding(get: { state.preview }, set: { if $0 == nil { state.closePreview() } })) { doc in
            PreviewSheet(document: doc)
        }
        .dropDestination(for: URL.self) { urls, _ in
            state.importFiles(urls)
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 4, dash: [10]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if let busy = state.busy {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(busy)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 16)
            }
        }
        .alert(state.message ?? "", isPresented: Binding(
            get: { state.message != nil }, set: { if !$0 { state.message = nil } })) {
            Button("OK") { state.message = nil }
        }
    }
}

struct EmptyStateView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.viewfinder")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(.secondary)
            Text("Sleep gescande toetsen hierheen")
                .font(.title2.weight(.semibold))
            Text("PDF's van een scanner (één of meer toetsen per bestand) of foto's van pagina's.\nAntwoorden in gekleurde inkt worden automatisch verwijderd; het vak wordt uit de paginakop gelezen.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460)
            HStack {
                Button { state.showScanner = true } label: { Label("Scan toetsen…", systemImage: "scanner") }
                    .buttonStyle(.borderedProminent)
                Button("Kies bestanden…") { state.presentImporter() }
            }
            .controlSize(.large)
            Text("Met een iPhone of iPad: Archief ▸ Importeer van iPhone of iPad ▸ Scan documenten")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        List(selection: Binding(get: { state.selection }, set: { state.select($0) })) {
            ForEach(state.groupedTests, id: \.subject) { group in
                Section {
                    ForEach(group.tests) { test in
                        SidebarRow(test: test)
                            .tag(test.id)
                            .contextMenu {
                                Menu("Verplaats naar vak") {
                                    ForEach(state.subjectChoices, id: \.self) { s in
                                        Button(s) {
                                            if let i = state.tests.firstIndex(where: { $0.id == test.id }) {
                                                state.tests[i].subject = s
                                            }
                                        }
                                    }
                                }
                                Divider()
                                Button("Verwijder toets", role: .destructive) { state.deleteTest(test.id) }
                            }
                    }
                } header: {
                    HStack {
                        Text(group.subject)
                        Spacer()
                        Text("\(group.tests.reduce(0) { $0 + $1.pages.count }) p.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            if !state.tests.isEmpty {
                Text("\(state.groupedTests.count) vakbundel\(state.groupedTests.count == 1 ? " wordt" : "s worden") geëxporteerd")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(8)
            }
        }
    }
}

/// A test in the sidebar. Page thumbnails can be dropped on it to move them into this test.
struct SidebarRow: View {
    @EnvironmentObject var state: AppState
    let test: TestItem
    @State private var dropTargeted = false

    var body: some View {
        HStack(spacing: 8) {
            if let thumb = test.pages.first?.thumbnail {
                Image(decorative: thumb, scale: 1)
                    .resizable().aspectRatio(contentMode: .fit)
                    .frame(width: 26, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(.separator))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(test.name).lineLimit(1)
                Text(dropTargeted ? "Laat los om hierheen te verplaatsen"
                     : "\(test.pages.count) pagina\(test.pages.count == 1 ? "" : "'s")")
                    .font(.caption).foregroundStyle(dropTargeted ? Color.accentColor : .secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: dropTargeted ? 2 : 0))
        .dropDestination(for: String.self) { items, _ in
            let ids = PageDrag.ids(items)
            guard !ids.isEmpty else { return false }
            state.movePages(ids, toTest: test.id)
            return true
        } isTargeted: { dropTargeted = $0 }
        .help("Sleep een pagina hierheen om ze naar deze toets te verplaatsen")
    }
}

// MARK: - Detail

struct TestDetailView: View {
    @EnvironmentObject var state: AppState
    /// The test is tracked by its ID, not its position: when a test is removed, SwiftUI may still
    /// redraw this view once, and a stale position would point past the end of the list.
    let testID: UUID
    @State private var newSubjectSheet = false
    @State private var newSubjectName = ""

    private var index: Int? { state.tests.firstIndex { $0.id == testID } }
    private var test: TestItem {
        index.map { state.tests[$0] } ?? TestItem(name: "", subject: SubjectDetector.unsorted, pages: [])
    }

    private var selectedPage: PageItem? {
        test.pages.first { $0.id == state.selectedPageID } ?? test.pages.first
    }

    var body: some View {
        if index == nil {
            Color.clear   // the test was just removed
        } else {
            content
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let page = selectedPage {
                ContextBar(page: page)
                Divider()
                PageEditorView(page: page)
                    .id(page.id)
            }
            Divider()
            pageStrip
        }
        .toolbar {
            ToolbarItemGroup(placement: .principal) {
                toolPicker([.select])
                toolPicker(EditTool.cleaningTools)
                toolPicker(EditTool.markupTools)
                Button { state.showAdjust.toggle() } label: {
                    Label("Pas aan", systemImage: "slider.horizontal.3")
                }
                .help("Pas belichting, contrast en scherpte aan, of zet recht (⌥⌘C)")
                .popover(isPresented: $state.showAdjust, arrowEdge: .bottom) {
                    if let page = selectedPage { AdjustPanel(page: page) }
                }
                Toggle(isOn: $state.showOriginal) {
                    Label("Toon origineel", systemImage: "eye")
                }
                .help("Vergelijk met de originele scan")
            }
        }
        .alert("Nieuw vak", isPresented: $newSubjectSheet) {
            TextField("Naam van het vak", text: $newSubjectName)
            Button("Voeg toe") {
                if let s = state.addCustomSubject(newSubjectName), let i = index { state.tests[i].subject = s }
                newSubjectName = ""
            }
            Button("Annuleer", role: .cancel) { newSubjectName = "" }
        }
    }

    private func toolPicker(_ tools: [EditTool]) -> some View {
        Picker("Gereedschap", selection: $state.tool) {
            ForEach(tools) { t in
                Label(t.label, systemImage: t.symbol).tag(t).help(t.help)
            }
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        .help(tools.map(\.label).joined(separator: ", "))
    }

    private var header: some View {
        HStack(spacing: 12) {
            TextField("Naam van de toets", text: Binding(
                get: { test.name },
                set: { value in if let i = index { state.tests[i].name = value } }))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 300)
            Picker("Vak", selection: Binding(
                get: { test.subject },
                set: { value in
                    if value == "__new__" { newSubjectSheet = true } else if let i = index { state.tests[i].subject = value }
                })) {
                ForEach(state.subjectChoices, id: \.self) { Text($0).tag($0) }
                Divider()
                Text("Nieuw vak…").tag("__new__")
            }
            .frame(maxWidth: 240)
            Spacer()
            if let page = selectedPage {
                PageActions(page: page, testID: test.id, pageCount: test.pages.count)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private var pageStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(Array(test.pages.enumerated()), id: \.element.id) { index, page in
                    let group = state.pagesForAction(page.id)
                    PageThumb(page: page, index: index,
                              current: page.id == selectedPage?.id,
                              selected: state.selectedPageIDs.contains(page.id))
                        .onTapGesture {
                            let flags = NSEvent.modifierFlags
                            state.clickPage(page.id, command: flags.contains(.command), shift: flags.contains(.shift))
                        }
                        // Dragging a selected page drags the whole selection (IDs separated by commas).
                        .draggable(group.map(\.uuidString).joined(separator: ",")) {
                            DragPreview(page: page, count: group.count)
                        }
                        .dropDestination(for: String.self) { items, _ in
                            let ids = PageDrag.ids(items)
                            guard !ids.isEmpty else { return false }
                            state.movePages(ids, before: page.id)
                            return true
                        }
                        .contextMenu { pageMenu(page: page, index: index, group: group) }
                }
            }
            .padding(10)
        }
        .frame(height: 112)
        .background(.background.secondary)
        .overlay(alignment: .topTrailing) {
            let n = test.pages.filter { state.selectedPageIDs.contains($0.id) }.count
            if n > 1 {
                HStack(spacing: 8) {
                    Text("\(n) pagina's geselecteerd · sleep ze naar een toets links, of klik met de rechtermuisknop")
                    Button("Deselecteer") { if let id = selectedPage?.id { state.clickPage(id, command: false, shift: false) } }
                        .buttonStyle(.link)
                }
                .font(.caption)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(.regularMaterial, in: Capsule())
                .padding(6)
            }
        }
    }

    @ViewBuilder
    private func pageMenu(page: PageItem, index: Int, group: [UUID]) -> some View {
        let many = group.count > 1
        let label = many ? "\(group.count) pagina's" : "pagina"
        if !many {
            Button("Roteer naar links") { state.rotate(page, clockwise: false) }
            Button("Roteer naar rechts") { state.rotate(page, clockwise: true) }
            Button("Spiegel horizontaal") { state.flip(page, horizontal: true) }
            Button("Spiegel verticaal") { state.flip(page, horizontal: false) }
            Button("Zet automatisch recht") { state.autoStraighten(page) }
            Button("Zet terug naar origineel") { state.revert(page) }
            Divider()
        }
        Menu(many ? "Verplaats \(label) naar toets" : "Verplaats naar toets") {
            ForEach(state.groupedTests, id: \.subject) { g in
                let others = g.tests.filter { $0.id != test.id }
                if !others.isEmpty {
                    Section(g.subject) {
                        ForEach(others) { other in
                            Button("\(other.name) (\(other.pages.count) p.)") { state.movePages(group, toTest: other.id) }
                        }
                    }
                }
            }
        }
        .disabled(state.tests.count < 2)
        Button(many ? "Verplaats \(label) naar nieuwe toets" : "Verplaats naar nieuwe toets") { state.movePagesToNewTest(group) }
            .disabled(group.count >= test.pages.count)
        if !many, index > 0 {
            Button("Begin nieuwe toets vanaf deze pagina") { state.splitTest(test.id, atPage: page.id) }
        }
        Divider()
        Button("Selecteer alle pagina's") { state.selectAllPages(in: test.id) }
            .disabled(test.pages.count < 2)
        if test.pages.count > 1 {
            Button("Roteer alle pagina's naar links") { state.rotateAllPages(testID: test.id, clockwise: false) }
            Button("Roteer alle pagina's naar rechts") { state.rotateAllPages(testID: test.id, clockwise: true) }
        }
        Divider()
        Button(many ? "Verwijder \(label)" : "Verwijder pagina", role: .destructive) { state.deletePages(group) }
    }
}

/// Page IDs carried by a drag (one string, IDs separated by commas).
enum PageDrag {
    static func ids(_ items: [String]) -> [UUID] {
        items.flatMap { $0.split(separator: ",") }.compactMap { UUID(uuidString: String($0)) }
    }
}

struct DragPreview: View {
    @ObservedObject var page: PageItem
    let count: Int
    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let thumb = page.thumbnail {
                Image(decorative: thumb, scale: 1).resizable().aspectRatio(contentMode: .fit).frame(height: 70)
            }
            if count > 1 {
                Text("\(count) pagina's")
                    .font(.caption.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor, in: Capsule())
                    .offset(x: 10, y: -8)
            }
        }
        .padding(10)
    }
}

struct PageThumb: View {
    @ObservedObject var page: PageItem
    let index: Int
    /// Shown in the editor.
    let current: Bool
    /// Part of the multi-page selection.
    let selected: Bool
    var body: some View {
        VStack(spacing: 3) {
            if let thumb = page.thumbnail {
                Image(decorative: thumb, scale: 1)
                    .resizable().aspectRatio(contentMode: .fit)
                    .frame(height: 78)
                    .overlay(Rectangle().fill(Color.accentColor.opacity(selected && !current ? 0.15 : 0)))
                    .overlay(Rectangle().stroke(current || selected ? Color.accentColor : Color.secondary.opacity(0.3),
                                                lineWidth: current ? 3 : (selected ? 2 : 1)))
            }
            Text("\(index + 1)")
                .font(.caption2.weight(selected ? .bold : .regular))
                .foregroundStyle(selected ? Color.accentColor : .secondary)
        }
        .help("Klik om te kiezen, ⌘-klik of ⇧-klik om meerdere pagina's te kiezen. Sleep om de volgorde te wijzigen, of naar een toets links om te verplaatsen.")
    }
}

/// Rotate, flip, more actions and undo/redo, at the right of the header.
struct PageActions: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var page: PageItem
    let testID: UUID
    let pageCount: Int

    var body: some View {
        HStack(spacing: 4) {
            Button { state.undo() } label: { Label("Herstel", systemImage: "arrow.uturn.backward") }
                .disabled(!state.canUndo)
                .help(state.undoManager.undoMenuItemTitle + " (⌘Z)")
            Button { state.redo() } label: { Label("Opnieuw", systemImage: "arrow.uturn.forward") }
                .disabled(!state.canRedo)
                .help(state.undoManager.redoMenuItemTitle + " (⇧⌘Z)")
            Divider().frame(height: 18).padding(.horizontal, 4)
            Button { state.rotate(page, clockwise: false) } label: { Label("Roteer naar links", systemImage: "rotate.left") }
                .help("Roteer naar links (⌘L)")
            Button { state.rotate(page, clockwise: true) } label: { Label("Roteer naar rechts", systemImage: "rotate.right") }
                .help("Roteer naar rechts (⌘R)")
            Menu {
                Button("Spiegel horizontaal") { state.flip(page, horizontal: true) }
                Button("Spiegel verticaal") { state.flip(page, horizontal: false) }
                Divider()
                Button("Zet automatisch recht") { state.autoStraighten(page) }
                Button("Pas aan…") { state.showAdjust = true }
                Divider()
                if pageCount > 1 {
                    Button("Roteer alle pagina's naar links") { state.rotateAllPages(testID: testID, clockwise: false) }
                    Button("Roteer alle pagina's naar rechts") { state.rotateAllPages(testID: testID, clockwise: true) }
                    Button("Draai alle pagina's ondersteboven") { state.rotateAllPages(testID: testID, clockwise: true, halfTurn: true) }
                    Divider()
                }
                Button("Wis alle wis- en bewaargebieden") { state.clearRegions(page) }
                    .disabled(page.regions.isEmpty)
                Button("Zet automatische afbeeldingsherkenning terug") { state.restoreAutomaticPictures(page) }
                    .disabled(page.edits.autoPictures)
                Button("Zet pagina terug naar origineel") { state.revert(page) }
                    .disabled(page.edits == PageEdits())
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Meer: spiegelen, rechtzetten, aanpassen, terugzetten")
        }
        .labelStyle(.iconOnly)
    }
}

/// Second row: what the current tool needs (crop buttons, markup style), or a hint.
struct ContextBar: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var page: PageItem

    private var selected: Annotation? {
        page.annotations.first { $0.id == state.selectedAnnotationID }
    }

    var body: some View {
        HStack(spacing: 12) {
            if state.tool == .crop {
                Image(systemName: "crop").foregroundStyle(.secondary)
                Text(state.pendingCrop == nil ? "Sleep over het deel van de pagina dat je wilt bewaren." : "Klik op Snijd bij om alleen het geselecteerde deel te bewaren.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Annuleer") { state.pendingCrop = nil; state.tool = .select }
                Button("Snijd bij") { state.applyPendingCrop() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(state.pendingCrop == nil)
            } else if let area = state.selectedArea {
                Image(systemName: areaIcon(area)).foregroundStyle(areaColor(area))
                Text(areaTitle(area)).fontWeight(.medium)
                Text("Sleep aan de grepen om de grootte te wijzigen, of sleep binnenin om te verplaatsen.")
                    .foregroundStyle(.secondary)
                Spacer()
                if case .picture = area {
                    Text("Door aan te passen worden de herkende afbeeldingen op deze pagina vaste gebieden.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button(role: .destructive) { state.deleteSelectedArea() } label: {
                    Label(isPicture(area) ? "Niet bewaren" : "Verwijder", systemImage: "trash")
                }
                .help(isPicture(area) ? "Bescherm dit gebied niet langer als afbeelding (⌫)" : "Verwijder dit gebied (⌫)")
            } else if state.tool.isMarkup || selected != nil {
                let kind = selected?.kind ?? state.tool.annotationKind
                Picker("Kleur", selection: $state.markupGray) {
                    Text("Zwart").tag(0.0)
                    Text("Donkergrijs").tag(0.35)
                    Text("Grijs").tag(0.6)
                }
                .frame(width: 170)
                if kind == .text {
                    Picker("Grootte", selection: $state.markupFontSize) {
                        ForEach([9.0, 10, 12, 14, 18, 24, 32, 48], id: \.self) { Text("\(Int($0)) pt").tag($0) }
                    }
                    .frame(width: 130)
                } else {
                    Picker("Lijn", selection: $state.markupLineWidth) {
                        ForEach([0.75, 1, 2, 3, 5, 8], id: \.self) { Text($0 < 1 ? "Haarlijn" : "\(Int($0)) pt").tag($0) }
                    }
                    .frame(width: 140)
                }
                Spacer()
                if selected != nil {
                    Button(role: .destructive) { state.deleteSelectedAnnotation() } label: {
                        Label("Verwijder", systemImage: "trash")
                    }
                }
                Text(state.tool == .select ? "Sleep om te verplaatsen. ⌫ verwijdert." : state.tool.help)
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(hint).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !page.edits.autoPictures {
                    Button("Zet automatische afbeeldingsherkenning terug") { state.restoreAutomaticPictures(page) }
                        .help("Gooi de aangepaste afbeeldingsgebieden weg en herken de afbeeldingen opnieuw")
                }
                if !page.regions.isEmpty {
                    Text("\(page.regions.count) handmatig\(page.regions.count == 1 ? " gebied" : "e gebieden")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: 32)
        .onChange(of: state.markupGray) { state.applyStyleToSelection() }
        .onChange(of: state.markupLineWidth) { state.applyStyleToSelection() }
        .onChange(of: state.markupFontSize) { state.applyStyleToSelection() }
        .onChange(of: state.selectedAnnotationID) {
            // Show the style of the markup that was just selected.
            if let a = selected {
                state.markupGray = a.gray; state.markupLineWidth = a.lineWidth; state.markupFontSize = a.fontSize
            }
        }
    }

    private var hint: String {
        switch state.tool {
        case .erase, .keep: return state.tool.help
        case .select: return "Klik op een blauw afbeeldingskader of een rood/groen gebied om de grootte te wijzigen. Andere gereedschappen staan in de knoppenbalk."
        default: return "Kies een gereedschap in de knoppenbalk: wis gemiste antwoorden, bewaar afbeeldingen, snijd bij, of voeg tekst en vormen toe."
        }
    }

    private func isPicture(_ a: AreaSelection) -> Bool { if case .picture = a { return true } else { return false } }

    private func regionKind(_ a: AreaSelection) -> RegionKind? {
        if case .region(let id) = a { return page.regions.first { $0.id == id }?.kind }
        return nil
    }

    private func areaTitle(_ a: AreaSelection) -> String {
        switch a {
        case .picture: return "Herkende afbeelding"
        case .region(let id):
            let r = page.regions.first { $0.id == id }
            if r?.fromDetection == true { return "Afbeeldingsgebied" }
            return r?.kind == .erase ? "Wisgebied" : "Bewaargebied (afbeelding)"
        }
    }

    private func areaIcon(_ a: AreaSelection) -> String { regionKind(a) == .erase ? "eraser" : "photo" }
    private func areaColor(_ a: AreaSelection) -> Color {
        if isPicture(a) { return .blue }
        return regionKind(a) == .erase ? .red : .green
    }
}

// MARK: - Adjust panel

struct AdjustPanel: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var page: PageItem
    @State private var snapshot: PageEdits?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pas pagina aan").font(.headline)
            slider("Belichting", value: $page.edits.exposure, range: -1.5...1.5, format: "%+.1f EV")
            slider("Contrast", value: $page.edits.contrast, range: 0.5...1.8, format: "%.2f×")
            slider("Scherpte", value: $page.edits.sharpness, range: 0...1, format: "%.0f%%", factor: 100)
            HStack(alignment: .bottom) {
                slider("Rechtzetten", value: $page.edits.straighten, range: -15...15, format: "%+.1f°")
                Button("Automatisch") { state.autoStraighten(page) }
                    .help("Zet de tekstregels automatisch recht")
            }
            HStack {
                Text("Je ziet wijzigingen meteen en kunt ze ongedaan maken.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Zet terug") {
                    state.edit(page, "Zet aanpassingen terug") {
                        $0.exposure = 0; $0.contrast = 1; $0.sharpness = 0; $0.straighten = 0
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 330)
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, format: String, factor: Double = 1) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value.wrappedValue * factor)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range) { editing in
                // One undo step per drag.
                if editing { snapshot = page.edits }
                else if let s = snapshot { state.commitLiveEdit(page, from: s, "Pas \(title.lowercased()) aan"); snapshot = nil }
            }
        }
    }
}

// MARK: - Page editor

struct PageEditorView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var page: PageItem
    @State private var dragStart: CGPoint?
    @State private var dragNow: CGPoint?
    @State private var sketch: [CGPoint] = []
    @State private var movingID: UUID?
    @State private var areaDrag: AreaDrag?
    @State private var processing = false
    @State private var textEntry: TextEntry?
    @State private var textValue = ""

    struct TextEntry { var point: NPoint; var editingID: UUID? }

    /// Moving (handle == nil) or resizing an erase/keep area or a detected picture.
    struct AreaDrag { var selection: AreaSelection; var handle: Handle?; var original: CGRect }

    enum Handle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        func point(in r: CGRect) -> CGPoint {
            switch self {
            case .topLeft: return CGPoint(x: r.minX, y: r.minY)
            case .top: return CGPoint(x: r.midX, y: r.minY)
            case .topRight: return CGPoint(x: r.maxX, y: r.minY)
            case .right: return CGPoint(x: r.maxX, y: r.midY)
            case .bottomRight: return CGPoint(x: r.maxX, y: r.maxY)
            case .bottom: return CGPoint(x: r.midX, y: r.maxY)
            case .bottomLeft: return CGPoint(x: r.minX, y: r.maxY)
            case .left: return CGPoint(x: r.minX, y: r.midY)
            }
        }

        static func hit(_ p: CGPoint, in r: CGRect) -> Handle? {
            allCases.first { h in let q = h.point(in: r); return abs(q.x - p.x) <= 8 && abs(q.y - p.y) <= 8 }
        }

        func resize(_ r: CGRect, dx: CGFloat, dy: CGFloat) -> CGRect {
            var x0 = r.minX, y0 = r.minY, x1 = r.maxX, y1 = r.maxY
            switch self {
            case .topLeft: x0 += dx; y0 += dy
            case .top: y0 += dy
            case .topRight: x1 += dx; y0 += dy
            case .right: x1 += dx
            case .bottomRight: x1 += dx; y1 += dy
            case .bottom: y1 += dy
            case .bottomLeft: x0 += dx; y1 += dy
            case .left: x0 += dx
            }
            return CGRect(x: min(x0, x1), y: min(y0, y1), width: max(8, abs(x1 - x0)), height: max(8, abs(y1 - y0)))
        }
    }

    /// Re-clean when anything that affects cleaning changes (settings, areas, picture detection, image).
    struct Key: Equatable {
        let settings: CleanSettings
        let cleaning: PageEdits
        let imageRevision: Int
    }

    var body: some View {
        GeometryReader { geo in
            let frame = fittedFrame(in: geo.size)
            let scale = frame.width / max(1, page.pointSize.width)
            ZStack(alignment: .topLeading) {
                Color(nsColor: .underPageBackgroundColor)

                let shown = state.showOriginal ? page.image : (page.processed ?? page.image)
                Image(decorative: shown, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: frame.width, height: frame.height)
                    .background(Color.white)
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                    .position(x: frame.midX, y: frame.midY)

                if !state.showOriginal {
                    ForEach(Array(page.pictures.enumerated()), id: \.offset) { i, r in
                        let selected = state.selectedArea == .picture(i)
                        if state.showPictureOutlines || selected {
                            let vr = liveRect(for: .picture(i), stored: r.viewRect(in: frame), frame: frame)
                            Rectangle()
                                .fill(Color.blue.opacity(selected ? 0.08 : 0))
                                .overlay(Rectangle().stroke(Color.blue.opacity(0.75), style: StrokeStyle(lineWidth: selected ? 2 : 1.5, dash: [6, 4])))
                                .frame(width: vr.width, height: vr.height)
                                .position(x: vr.midX, y: vr.midY)
                                .allowsHitTesting(false)
                        }
                    }
                }

                if !state.showOriginal {
                    ForEach(page.regions) { region in regionView(region, frame: frame) }
                }

                // Markup (drawn with the same code as the PDF export).
                if !state.showOriginal {
                    let list = displayedAnnotations(frame: frame)
                    Canvas { ctx, size in
                        ctx.withCGContext { cg in
                            AnnotationDrawer.draw(list, in: cg, size: size, scale: scale)
                        }
                    }
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .allowsHitTesting(false)

                    if let id = state.selectedAnnotationID, let a = list.first(where: { $0.id == id }) {
                        selectionView(a, frame: frame, scale: scale)
                    }
                }

                if !state.showOriginal, let sel = state.selectedArea, let r = viewRect(for: sel, frame: frame) {
                    handlesView(liveRect(for: sel, stored: r, frame: frame))
                }

                // Rectangle being dragged (erase/keep/crop/shapes).
                if let r = dragRectInView(frame: frame), [.erase, .keep, .crop].contains(state.tool) {
                    let color: Color = state.tool == .erase ? .red : (state.tool == .keep ? .green : .white)
                    Rectangle()
                        .fill(color.opacity(state.tool == .crop ? 0.05 : 0.15))
                        .overlay(Rectangle().stroke(state.tool == .crop ? Color.accentColor : color, style: StrokeStyle(lineWidth: 1.5, dash: [4])))
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                }

                if let c = state.pendingCrop, state.tool == .crop, dragStart == nil {
                    cropOverlay(c.viewRect(in: frame), frame: frame)
                }

                if processing || !page.imageIsCurrent {
                    ProgressView()
                        .padding(10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .position(x: frame.maxX - 30, y: frame.minY + 30)
                }
            }
            .contentShape(Rectangle())
            .gesture(editGesture(frame: frame, scale: scale))
        }
        .focusable()
        .focusEffectDisabled()
        .onChange(of: page.pictures) {
            // Detection ran again: a selected detected picture may now be a different one.
            if case .picture = state.selectedArea { state.selectedArea = nil }
        }
        .onDeleteCommand {
            if state.selectedArea != nil { state.deleteSelectedArea() } else { state.deleteSelectedAnnotation() }
        }
        .onKeyPress(.escape) {
            if state.pendingCrop != nil { state.pendingCrop = nil; return .handled }
            if state.selectedAnnotationID != nil { state.selectedAnnotationID = nil; return .handled }
            if state.selectedArea != nil { state.selectedArea = nil; return .handled }
            return .ignored
        }
        .task(id: Key(settings: state.settings, cleaning: page.edits.cleaningKey, imageRevision: page.imageRevision)) {
            await reprocess()
        }
        .alert(textEntry?.editingID == nil ? "Voeg tekst toe" : "Wijzig tekst", isPresented: Binding(
            get: { textEntry != nil }, set: { if !$0 { textEntry = nil } })) {
            TextField("Tekst", text: $textValue)
            Button(textEntry?.editingID == nil ? "Voeg toe" : "Gereed") { commitText() }
            Button("Annuleer", role: .cancel) { textEntry = nil }
        } message: {
            Text("Typ \\n voor een nieuwe regel.")
        }
    }

    // MARK: Pieces

    private func regionView(_ region: EditRegion, frame: CGRect) -> some View {
        let vr = liveRect(for: .region(region.id), stored: region.rect.viewRect(in: frame), frame: frame)
        let color: Color = region.kind == .erase ? .red : .green
        return ZStack(alignment: .topTrailing) {
            Rectangle().fill(color.opacity(0.12))
            Rectangle().stroke(color, lineWidth: 1.5)
            Button { state.removeRegion(region.id, from: page) } label: {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, color)
                    .font(.system(size: 15))
            }
            .buttonStyle(.plain)
            .offset(x: 7, y: -7)
            .help("Verwijder dit gebied")
        }
        .frame(width: vr.width, height: vr.height)
        .position(x: vr.midX, y: vr.midY)
    }

    private func selectionView(_ a: Annotation, frame: CGRect, scale: CGFloat) -> some View {
        let b = AnnotationDrawer.bounds(a, size: frame.size, scale: scale).insetBy(dx: -4, dy: -4)
            .offsetBy(dx: frame.minX, dy: frame.minY)
        return ZStack(alignment: .topTrailing) {
            Rectangle().stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            HStack(spacing: 4) {
                if a.kind == .text {
                    Button { textValue = a.text.replacingOccurrences(of: "\n", with: "\\n"); textEntry = TextEntry(point: a.points[0], editingID: a.id) } label: {
                        Image(systemName: "pencil.circle.fill").font(.system(size: 15))
                    }
                    .buttonStyle(.plain)
                    .help("Wijzig tekst")
                }
                Button { state.deleteSelectedAnnotation() } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 15))
                }
                .buttonStyle(.plain)
                .help("Verwijder (⌫)")
            }
            .foregroundStyle(Color.accentColor)
            .offset(x: 8, y: -10)
        }
        .frame(width: b.width, height: b.height)
        .position(x: b.midX, y: b.midY)
    }

    private func handlesView(_ r: CGRect) -> some View {
        ZStack {
            Rectangle().stroke(Color.accentColor, lineWidth: 1)
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
            ForEach(Handle.allCases, id: \.self) { h in
                let p = h.point(in: r)
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.accentColor, lineWidth: 1.5))
                    .frame(width: 9, height: 9)
                    .position(p)
            }
        }
        .allowsHitTesting(false)
    }

    /// Where an area is on screen (stored position).
    private func viewRect(for sel: AreaSelection, frame: CGRect) -> CGRect? {
        switch sel {
        case .region(let id): return page.regions.first { $0.id == id }?.rect.viewRect(in: frame)
        case .picture(let i): return page.pictures.indices.contains(i) ? page.pictures[i].viewRect(in: frame) : nil
        }
    }

    /// The stored rectangle, or where it is being dragged/resized to right now.
    private func liveRect(for sel: AreaSelection, stored: CGRect, frame: CGRect) -> CGRect {
        guard let d = areaDrag, d.selection == sel, let s = dragStart, let n = dragNow else { return stored }
        return draggedRect(d, dx: n.x - s.x, dy: n.y - s.y, frame: frame)
    }

    private func draggedRect(_ d: AreaDrag, dx: CGFloat, dy: CGFloat, frame: CGRect) -> CGRect {
        if let h = d.handle {
            return h.resize(d.original, dx: dx, dy: dy).intersection(frame)
        }
        // Moving: keep the whole area on the page.
        var r = d.original.offsetBy(dx: dx, dy: dy)
        r.origin.x = min(max(r.minX, frame.minX), frame.maxX - r.width)
        r.origin.y = min(max(r.minY, frame.minY), frame.maxY - r.height)
        return r
    }

    private func cropOverlay(_ r: CGRect, frame: CGRect) -> some View {
        ZStack {
            Path { p in p.addRect(frame); p.addRect(r) }
                .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
            Rectangle()
                .stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
        }
        .allowsHitTesting(false)
    }

    /// Saved markup, with the one being moved shifted and the one being drawn added.
    private func displayedAnnotations(frame: CGRect) -> [Annotation] {
        var list = page.annotations
        if let id = movingID, let s = dragStart, let n = dragNow, let i = list.firstIndex(where: { $0.id == id }) {
            list[i] = list[i].moved(dx: (n.x - s.x) / frame.width, dy: (n.y - s.y) / frame.height)
        }
        if let draft = draftAnnotation(frame: frame) { list.append(draft) }
        return list
    }

    private func draftAnnotation(frame: CGRect) -> Annotation? {
        guard let kind = state.tool.annotationKind, kind != .text else { return nil }
        if kind == .sketch {
            guard sketch.count > 1 else { return nil }
            return newAnnotation(kind, sketch.map { normalized($0, frame) })
        }
        guard let s = dragStart, let n = dragNow else { return nil }
        return newAnnotation(kind, [normalized(s, frame), normalized(n, frame)])
    }

    private func newAnnotation(_ kind: Annotation.Kind, _ pts: [NPoint]) -> Annotation {
        Annotation(kind: kind, points: pts, lineWidth: state.markupLineWidth, fontSize: state.markupFontSize, gray: state.markupGray)
    }

    // MARK: Gesture

    private func editGesture(frame: CGRect, scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let start = clamp(v.startLocation, frame), now = clamp(v.location, frame)
                if dragStart == nil {
                    dragStart = start
                    if state.tool == .select { beginSelect(at: start, frame: frame, scale: scale) }
                    if state.tool == .crop { state.pendingCrop = nil }
                }
                dragNow = now
                if state.tool == .sketch { sketch.append(now) }
            }
            .onEnded { v in
                defer { dragStart = nil; dragNow = nil; sketch = []; movingID = nil; areaDrag = nil }
                guard let s = dragStart else { return }
                let e = clamp(v.location, frame)
                let isClick = hypot(e.x - s.x, e.y - s.y) < 3
                switch state.tool {
                case .select:
                    if let d = areaDrag {
                        areaDrag = nil
                        guard !isClick else { return }
                        let n = normalizedRect(draggedRect(d, dx: e.x - s.x, dy: e.y - s.y, frame: frame), frame)
                        switch d.selection {
                        case .region(let id):
                            state.updateRegionRect(id, to: n, on: page, d.handle == nil ? "Verplaats gebied" : "Wijzig grootte van gebied")
                        case .picture(let i):
                            state.adjustDetectedPicture(i, to: n, on: page)
                        }
                    } else if let id = movingID, !isClick, var a = page.annotations.first(where: { $0.id == id }) {
                        a = a.moved(dx: (e.x - s.x) / frame.width, dy: (e.y - s.y) / frame.height)
                        state.updateAnnotation(a, on: page, "Verplaats markering")
                    }
                case .erase, .keep:
                    guard !isClick, let r = dragRectInView(frame: frame, end: e) else { return }
                    state.addRegion(EditRegion(kind: state.tool == .erase ? .erase : .keep, rect: normalizedRect(r, frame)), to: page)
                case .crop:
                    guard !isClick, let r = dragRectInView(frame: frame, end: e) else { return }
                    state.pendingCrop = normalizedRect(r, frame)
                case .text:
                    textValue = ""
                    textEntry = TextEntry(point: normalized(e, frame), editingID: nil)
                case .sketch:
                    let pts = (sketch + [e]).map { normalized($0, frame) }
                    if pts.count > 2 { state.addAnnotation(newAnnotation(.sketch, pts), to: page) }
                case .rectangle, .oval, .line, .arrow:
                    guard !isClick, let kind = state.tool.annotationKind else { return }
                    state.addAnnotation(newAnnotation(kind, [normalized(s, frame), normalized(e, frame)]), to: page)
                }
            }
    }

    /// Select tool: what is under the pointer? Handles of the selected area first, then markup,
    /// then erase/keep areas, then detected pictures.
    private func beginSelect(at p: CGPoint, frame: CGRect, scale: CGFloat) {
        if let sel = state.selectedArea, let r = viewRect(for: sel, frame: frame), let h = Handle.hit(p, in: r) {
            areaDrag = AreaDrag(selection: sel, handle: h, original: r)
            return
        }
        let local = CGPoint(x: p.x - frame.minX, y: p.y - frame.minY)
        if let hit = AnnotationDrawer.hit(page.annotations, at: local, size: frame.size, scale: scale) {
            state.selectedAnnotationID = hit.id
            state.selectedArea = nil
            movingID = hit.id
            return
        }
        state.selectedAnnotationID = nil
        if let region = page.regions.last(where: { $0.rect.viewRect(in: frame).contains(p) }) {
            let sel = AreaSelection.region(region.id)
            state.selectedArea = sel
            areaDrag = AreaDrag(selection: sel, handle: nil, original: region.rect.viewRect(in: frame))
            return
        }
        if let i = page.pictures.indices.last(where: { page.pictures[$0].viewRect(in: frame).contains(p) }) {
            let sel = AreaSelection.picture(i)
            state.selectedArea = sel
            areaDrag = AreaDrag(selection: sel, handle: nil, original: page.pictures[i].viewRect(in: frame))
            return
        }
        state.selectedArea = nil
    }

    private func commitText() {
        guard let entry = textEntry else { return }
        let text = textValue.replacingOccurrences(of: "\\n", with: "\n").trimmingCharacters(in: .whitespaces)
        textEntry = nil
        if let id = entry.editingID, var a = page.annotations.first(where: { $0.id == id }) {
            if text.isEmpty { state.selectedAnnotationID = id; state.deleteSelectedAnnotation(); return }
            a.text = text
            state.updateAnnotation(a, on: page, "Wijzig tekst")
        } else if !text.isEmpty {
            var a = newAnnotation(.text, [entry.point])
            a.text = text
            state.addAnnotation(a, to: page)
        }
    }

    // MARK: Geometry helpers

    private func dragRectInView(frame: CGRect, end: CGPoint? = nil) -> CGRect? {
        guard let a = dragStart, let b = end ?? dragNow else { return nil }
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        return r.width > 3 && r.height > 3 ? r : nil
    }

    private func normalized(_ p: CGPoint, _ f: CGRect) -> NPoint {
        NPoint(x: (p.x - f.minX) / f.width, y: (p.y - f.minY) / f.height)
    }

    private func normalizedRect(_ r: CGRect, _ f: CGRect) -> NormRect {
        NormRect(x: (r.minX - f.minX) / f.width, y: (r.minY - f.minY) / f.height, w: r.width / f.width, h: r.height / f.height)
    }

    private func fittedFrame(in size: CGSize) -> CGRect {
        let pad: CGFloat = 20
        let avail = CGSize(width: max(10, size.width - pad * 2), height: max(10, size.height - pad * 2))
        let aspect = CGFloat(page.image.width) / CGFloat(page.image.height)
        var w = avail.width, h = w / aspect
        if h > avail.height { h = avail.height; w = h * aspect }
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    private func clamp(_ p: CGPoint, _ f: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, f.minX), f.maxX), y: min(max(p.y, f.minY), f.maxY))
    }

    private func reprocess() async {
        // Wait for the edited image; its render bumps imageRevision and restarts this task.
        guard page.imageIsCurrent else { return }
        let key = state.processKey(for: page)
        if page.processedKey == key, page.processed != nil { return }
        processing = true
        defer { processing = false }
        let image = page.image, settings = state.settings.effective(for: page.edits), regions = page.regions
        let output = await Task.detached(priority: .userInitiated) {
            Cleaner.process(image: image, settings: settings, regions: regions)
        }.value
        guard !Task.isCancelled, let output, page.imageIsCurrent else { return }
        page.processed = output.cgImage
        page.pictures = output.pictures
        page.processedKey = key
    }
}

// MARK: - Settings

struct SettingsPanel: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Form {
            Section("Verwijder antwoorden in") {
                Toggle("Blauwe inkt", isOn: $state.settings.removeBlue)
                Toggle("Rode inkt (verbeteringen)", isOn: $state.settings.removeRed)
                Toggle("Groene inkt", isOn: $state.settings.removeGreen)
                Toggle("Andere kleuren (paars, oranje…)", isOn: $state.settings.removeOtherColors)
                Toggle("Potlood (grijze lijnen)", isOn: $state.settings.removePencil)
                VStack(alignment: .leading) {
                    Slider(value: $state.settings.sensitivity, in: 0...1) {
                        Text("Gevoeligheid")
                    } minimumValueLabel: {
                        Text("Laag").font(.caption)
                    } maximumValueLabel: {
                        Text("Hoog").font(.caption)
                    }
                    Text("Hoger verwijdert ook vage of lichte inkt, maar kan gekleurde drukletters raken.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Afbeeldingen") {
                Toggle("Herken en bescherm afbeeldingen", isOn: $state.settings.protectPictures)
                Toggle("Toon herkende afbeeldingen", isOn: $state.showPictureOutlines)
                Text("Afbeeldingen blijven in volledige grijstinten met extra contrast. Blauwe stippelkaders tonen wat herkend is.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Handmatige correcties") {
                Label {
                    Text("**Wisgebied**: sleep over een gemist antwoord (bv. in zwarte balpen).")
                } icon: { Image(systemName: "eraser").foregroundStyle(.red) }
                Label {
                    Text("**Bewaren als afbeelding**: sleep over een tekening of schema dat niet opgeschoond mag worden.")
                } icon: { Image(systemName: "photo").foregroundStyle(.green) }
                Label {
                    Text("**Markeringen**: tekst en vormen komen bovenop de opgeschoonde pagina en worden nooit gewist.")
                } icon: { Image(systemName: "textformat").foregroundStyle(.secondary) }
                Text("Klik met de rechtermuisknop op een toets of pagina voor meer opties, zoals verplaatsen naar een ander vak of een scan splitsen.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Standaardinstellingen") { state.settings = CleanSettings() }
            }
        }
        .formStyle(.grouped)
    }
}
