import SwiftUI

/// Observe loading state directly. The sheet's item stays stable through retries.
struct DeckPanel: View {
    @ObservedObject var studio: Studio
    let request: DeckRequest

    var body: some View {
        if let draft = studio.cropDraft {
            CropPicker(title: draft.title, preview: draft.preview, initial: draft.initial,
                       editing: draft.editing, onConfirm: studio.confirmCrop, onCancel: studio.cancelDeck)
                .disabled(studio.savingCrop)
                .overlay { if studio.savingCrop { ProgressView().padding(13).background(.regularMaterial, in: Circle()) } }
        } else {
            DeckPicker(filename: request.title, snapshot: studio.deckSnapshot,
                       error: studio.deckError, preferredSlideID: request.existing?.slide.slideID,
                       relinking: request.existing != nil, onChoose: studio.confirmDeckPage,
                       onCancel: studio.cancelDeck, onRetry: studio.retryDeck)
        }
    }
}

struct DeckDialogs: ViewModifier {
    @ObservedObject var studio: Studio

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { studio.deckRequest }, set: { next in
                if next == nil, studio.deckRequest != nil { studio.cancelDeck() }
            })) { DeckPanel(studio: studio, request: $0) }
            .alert(L("Couldn’t Open Linked Slide", "无法打开关联的幻灯片"), isPresented: Binding(
                get: { studio.missingFigure != nil },
                set: { if !$0 { studio.missingFigure = nil } }
            ), presenting: studio.missingFigure) { missing in
                Button(L("Relink…", "重新链接…")) {
                    studio.missingFigure = nil
                    DispatchQueue.main.async { studio.chooseAsset(relinking: missing.link) }
                }
                Button(L("Not Now", "暂不处理"), role: .cancel) { studio.missingFigure = nil }
            } message: { missing in
                let page = missing.link.slide.initialPage
                let position = L("Originally slide \(page)", "原第 \(page) 页")
                let help = L("Choose a presentation and slide to relink the figure. Choose Not Now to keep the current PDF and link.",
                             "可重新选择演示文稿和页面。选择「暂不处理」将保留当前 PDF 和原链接。")
                Text("\(missing.link.slide.title) · \(position)\n\(missing.message)\n\n\(help)")
            }
    }
}
