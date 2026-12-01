import AppKit
import SwiftUI

/// The app owns its window (instead of a SwiftUI WindowGroup) so that the Continuity Camera
/// receiver sits in the responder chain. macOS enables "Importeer van iPhone of iPad" only when
/// some responder from the focused view up to the window says it accepts images/PDFs.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    let state = AppState()
    private var window: ScanWindow!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMainMenu()
        window = makeWindow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Used by the self-test: same menu and window as a normal launch, without showing them.
    func installMenuForTesting(window: ScanWindow) {
        self.window = window
        NSApp.mainMenu = buildMainMenu()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func makeWindow() -> ScanWindow {
        let receiver = state.continuityReceiver
        let root = AnyView(ContentView().environmentObject(state).frame(minWidth: 1000, minHeight: 650))
        let hosting = ScanHostingView(rootView: root, receiver: receiver)
        hosting.sceneBridgingOptions = [.toolbars, .title]

        let w = ScanWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        w.receiver = receiver
        w.title = "Toetsen scanner"
        w.toolbarStyle = .unified
        w.contentView = hosting
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        w.setFrameAutosaveName("TestCleanerMainWindow")
        return w
    }

    // MARK: - Menu

    private func buildMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Over Toetsen scanner", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let services = NSMenuItem(title: "Voorzieningen", action: nil, keyEquivalent: "")
        services.submenu = NSMenu()
        NSApp.servicesMenu = services.submenu
        appMenu.addItem(services)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Verberg Toetsen scanner", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Verberg andere", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Toon alles", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Stop Toetsen scanner", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(appMenu, title: "Toetsen scanner", to: main)

        let file = NSMenu(title: "Archief")
        file.delegate = self
        file.addItem(item("Scan toetsen…", #selector(scanTests), "k"))
        // Filled in by macOS with the nearby iPhones/iPads: Take Photo, Scan Documents, Add Sketch.
        let importItem = NSMenuItem(title: "Importeer van iPhone of iPad", action: nil, keyEquivalent: "")
        importItem.identifier = NSMenuItem.importFromDeviceIdentifier
        file.addItem(importItem)
        file.addItem(item("Voeg gescande toetsen toe…", #selector(addFiles), "o"))
        file.addItem(.separator())
        let previewItem = item("Voorvertoning bundel…", #selector(previewBundle), "p")
        previewItem.keyEquivalentModifierMask = [.command, .shift]
        file.addItem(previewItem)
        file.addItem(item("Exporteer vakbundels…", #selector(exportBundles), "e"))
        file.addItem(.separator())
        file.addItem(withTitle: "Sluit venster", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        add(file, title: "Archief", to: main)

        let edit = NSMenu(title: "Wijzig")
        // Nil target: text fields undo their typing; otherwise the window's undo manager (page edits).
        edit.addItem(withTitle: "Herstel", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Opnieuw", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Knip", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopieer", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Plak", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Selecteer alles", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        add(edit, title: "Wijzig", to: main)

        let tools = NSMenu(title: "Extra")
        tools.addItem(item("Roteer naar links", #selector(rotateLeft), "l"))
        tools.addItem(item("Roteer naar rechts", #selector(rotateRight), "r"))
        tools.addItem(item("Spiegel horizontaal", #selector(flipHorizontal), ""))
        tools.addItem(item("Spiegel verticaal", #selector(flipVertical), ""))
        tools.addItem(.separator())
        let crop = item("Snijd bij", #selector(cropPage), "k")
        crop.keyEquivalentModifierMask = [.command, .shift]
        tools.addItem(crop)
        tools.addItem(item("Zet automatisch recht", #selector(autoStraighten), ""))
        let adjust = item("Pas aan…", #selector(showAdjust), "c")
        adjust.keyEquivalentModifierMask = [.command, .option]
        tools.addItem(adjust)
        tools.addItem(.separator())
        let markup = NSMenuItem(title: "Markeringen", action: nil, keyEquivalent: "")
        let markupMenu = NSMenu(title: "Markeringen")
        for t in [EditTool.select] + EditTool.markupTools {
            let mi = item(t.label, #selector(chooseTool(_:)), "")
            mi.representedObject = t.rawValue
            markupMenu.addItem(mi)
        }
        markup.submenu = markupMenu
        tools.addItem(markup)
        let del = item("Verwijder selectie", #selector(deleteMarkup), "\u{8}")
        del.keyEquivalentModifierMask = []
        tools.addItem(del)
        tools.addItem(.separator())
        tools.addItem(item("Zet pagina terug naar origineel", #selector(revertPage), ""))
        add(tools, title: "Extra", to: main)

        let view = NSMenu(title: "Weergave")
        let fs = view.addItem(withTitle: "Schermvullende weergave", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fs.keyEquivalentModifierMask = [.command, .control]
        add(view, title: "Weergave", to: main)

        let windowMenu = NSMenu(title: "Venster")
        windowMenu.addItem(withTitle: "Minimaliseer", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(item("Toon hoofdvenster", #selector(showMainWindow), "0"))
        NSApp.windowsMenu = windowMenu
        add(windowMenu, title: "Venster", to: main)
        return main
    }

    private func add(_ menu: NSMenu, title: String, to main: NSMenu) {
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        main.addItem(holder)
    }

    private func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    /// Called just before the File menu is shown and validated.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu.title == "Archief" { ContinuityCameraReceiver.prepareResponderChain(in: window) }
    }

    // MARK: Tools menu

    @objc private func rotateLeft() { if let p = state.currentPage { state.rotate(p, clockwise: false) } }
    @objc private func rotateRight() { if let p = state.currentPage { state.rotate(p, clockwise: true) } }
    @objc private func flipHorizontal() { if let p = state.currentPage { state.flip(p, horizontal: true) } }
    @objc private func flipVertical() { if let p = state.currentPage { state.flip(p, horizontal: false) } }
    @objc private func autoStraighten() { if let p = state.currentPage { state.autoStraighten(p) } }
    @objc private func showAdjust() { state.showAdjust = true }
    @objc private func revertPage() { if let p = state.currentPage { state.revert(p) } }
    @objc private func deleteMarkup() {
        if state.selectedArea != nil { state.deleteSelectedArea() } else { state.deleteSelectedAnnotation() }
    }
    @objc private func cropPage() {
        // Like Preview: crop to the selection; without a selection, start the crop tool.
        if state.pendingCrop != nil { state.applyPendingCrop() } else { state.tool = .crop }
    }
    @objc private func chooseTool(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let t = EditTool(rawValue: raw) { state.tool = t }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(rotateLeft), #selector(rotateRight), #selector(flipHorizontal), #selector(flipVertical),
             #selector(autoStraighten), #selector(showAdjust), #selector(cropPage), #selector(chooseTool(_:)):
            if menuItem.action == #selector(chooseTool(_:)) {
                menuItem.state = (menuItem.representedObject as? String) == state.tool.rawValue ? .on : .off
            }
            return state.currentPage != nil
        case #selector(revertPage):
            return state.currentPage.map { $0.edits != PageEdits() } ?? false
        case #selector(deleteMarkup):
            // Only when markup is selected, so ⌫ still deletes text in text fields.
            return (state.selectedAnnotationID != nil || state.selectedArea != nil) && !(window.firstResponder is NSText)
        case #selector(exportBundles):
            return !state.tests.isEmpty
        case #selector(previewBundle):
            return state.selectedIndex != nil && state.busy == nil
        default:
            return true
        }
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { state.undoManager }

    @objc private func scanTests() { showMainWindow(); state.showScanner = true }
    @objc private func addFiles() { showMainWindow(); state.presentImporter() }
    @objc private func exportBundles() { showMainWindow(); state.exportBundles() }
    @objc private func previewBundle() { showMainWindow(); state.previewCurrentBundle() }
    @objc private func showMainWindow() { window.makeKeyAndOrderFront(nil) }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        return true
    }
}

/// Root view of the window: every SwiftUI view inside forwards responder-chain questions here.
final class ScanHostingView: NSHostingView<AnyView> {
    weak var receiver: ContinuityCameraReceiver?

    init(rootView: AnyView, receiver: ContinuityCameraReceiver) {
        self.receiver = receiver
        super.init(rootView: rootView)
    }

    @MainActor required init(rootView: AnyView) { super.init(rootView: rootView) }
    @MainActor required init?(coder: NSCoder) { fatalError("not used") }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if let receiver, receiver.accepts(sendType: sendType, returnType: returnType) { return receiver }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }
}

/// Also answers when the window itself is the first responder (nothing focused).
final class ScanWindow: NSWindow {
    weak var receiver: ContinuityCameraReceiver?

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if let receiver, receiver.accepts(sendType: sendType, returnType: returnType) { return receiver }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }
}
