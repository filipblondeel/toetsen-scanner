import SwiftUI
import PDFKit

/// Shows the export result (the real PDF, made by the same code as Export) without saving it anywhere.
struct PreviewSheet: View {
    @EnvironmentObject var state: AppState
    let document: PreviewDocument
    @State private var pdf: PDFDocument?
    @State private var currentPage = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "doc.text.magnifyingglass").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Voorvertoning: \(document.subject).pdf").font(.headline)
                    Text("Precies wat Exporteer zal maken · pagina \(currentPage + 1) van \(document.pageCount) · nog niet bewaard")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(14)
            Divider()
            PDFKitView(document: pdf, startPage: document.startPage, currentPage: $currentPage)
                .frame(minWidth: 760, minHeight: 640)
            Divider()
            HStack {
                Button { NSWorkspace.shared.open(document.url) } label: {
                    Label("Open in Voorvertoning", systemImage: "arrow.up.forward.app")
                }
                Button { print() } label: { Label("Druk af…", systemImage: "printer") }
                    .disabled(pdf == nil)
                Spacer()
                Button("Sluit") { state.closePreview() }
                    .keyboardShortcut(.cancelAction)
                Button("Exporteer…") {
                    state.closePreview()
                    state.exportBundles()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .onAppear { pdf = PDFDocument(url: document.url) }
    }

    private func print() {
        guard let op = pdf?.printOperation(for: NSPrintInfo.shared, scalingMode: .pageScaleToFit, autoRotate: true) else { return }
        op.showsPrintPanel = true
        op.run()
    }
}

struct PDFKitView: NSViewRepresentable {
    let document: PDFDocument?
    let startPage: Int
    @Binding var currentPage: Int

    func makeCoordinator() -> Coordinator { Coordinator(currentPage: $currentPage) }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.backgroundColor = .underPageBackgroundColor
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.pageChanged(_:)),
                                               name: .PDFViewPageChanged, object: view)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        guard let document, view.document !== document else { return }
        view.document = document
        if let page = document.page(at: min(startPage, max(0, document.pageCount - 1))) {
            DispatchQueue.main.async { view.go(to: page) }
        }
    }

    static func dismantleNSView(_ view: PDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }

    final class Coordinator: NSObject {
        let currentPage: Binding<Int>
        init(currentPage: Binding<Int>) { self.currentPage = currentPage }
        @objc func pageChanged(_ note: Notification) {
            guard let view = note.object as? PDFView, let page = view.currentPage, let doc = view.document else { return }
            currentPage.wrappedValue = doc.index(for: page)
        }
    }
}
