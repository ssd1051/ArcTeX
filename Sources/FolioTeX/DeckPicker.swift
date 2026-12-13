import SwiftUI

enum DeckSelection {
    static let columns = 3

    static func initial(_ slides: [SlideLink], preferred: Int?) -> Int? {
        guard let preferred else { return slides.indices.first }
        return slides.firstIndex { $0.slideID == preferred }
    }

    static func move(_ selection: Int?, _ direction: MoveCommandDirection, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let selection, (0..<count).contains(selection) else { return 0 }
        switch direction {
        case .left: return max(0, selection - 1)
        case .right: return min(count - 1, selection + 1)
        case .up: return selection >= columns ? selection - columns : selection
        case .down: return min(count - 1, selection + columns)
        @unknown default: return selection
        }
    }
}

struct DeckPicker: View {
    let filename: String
    let snapshot: DeckSnapshot?
    let error: String?
    let preferredSlideID: Int?
    let relinking: Bool
    let onChoose: (Int) -> Void
    let onCancel: () -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            if let error {
                status(error)
            } else if let snapshot {
                if snapshot.slides.isEmpty {
                    status(L("This presentation has no slides to choose from.", "演示文稿中没有可供选择的幻灯片。"))
                } else {
                    DeckGallery(snapshot: snapshot, preferred: preferredSlideID, relinking: relinking,
                                onChoose: onChoose, onCancel: onCancel)
                }
            } else {
                status(nil)
            }
        }
        .frame(width: 688, height: 490)
        .background(Color.sheet).foregroundStyle(Color.ink).tint(.folio)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "rectangle.on.rectangle.angled")
                .font(.system(size: 18, weight: .medium)).foregroundStyle(Color.ppt)
                .frame(width: 38, height: 38)
                .background(Color.ppt.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(relinking ? L("Relink Slide", "重新链接幻灯片") : L("Choose a Slide", "选择要导入的幻灯片"))
                    .font(.system(size: 15, weight: .semibold))
                Text(filename).lineLimit(1).truncationMode(.middle).help(filename)
                    .font(.callout).foregroundStyle(Color.muted)
            }
            Spacer(minLength: 12)
            if let count = snapshot?.slides.count, count > 0, error == nil {
                Text(count == 1 ? L("1 slide", "共 1 页") : L("\(count) slides", "共 \(count) 页"))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(Color.muted).fixedSize()
            }
        }.padding(.horizontal, 20).frame(height: 72)
    }

    @ViewBuilder private func status(_ failure: String?) -> some View {
        VStack(spacing: 12) {
            if let failure {
                Image(systemName: "exclamationmark.triangle").font(.title).foregroundStyle(Color.ppt)
                Text(L("Couldn’t Load Slides", "无法载入幻灯片")).font(.headline)
                Text(failure).foregroundStyle(Color.muted).multilineTextAlignment(.center)
                    .frame(maxWidth: 500).lineLimit(8).help(failure)
            } else {
                ProgressView().controlSize(.regular)
                Text(L("Loading slides from PowerPoint…", "正在从 PowerPoint 读取幻灯片…")).foregroundStyle(Color.muted)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.rail)
        Hairline()
        HStack(spacing: 10) {
            Spacer()
            cancel
            if failure != nil {
                Button(L("Try Again", "重试"), action: onRetry).buttonStyle(AccentButton()).keyboardShortcut(.defaultAction)
            }
        }.padding(.horizontal, 20).frame(height: 60)
    }

    private var cancel: some View {
        Button(L("Cancel", "取消"), action: onCancel).keyboardShortcut(.cancelAction)
    }
}

private struct DeckGallery: View {
    let count: Int
    let relinking: Bool
    let onChoose: (Int) -> Void
    let onCancel: () -> Void
    @State private var selection: Int?
    @State private var visibleID: Int?
    @State private var thumbnails: DeckThumbnails
    @FocusState private var focused: Bool
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 15), count: DeckSelection.columns)

    init(snapshot: DeckSnapshot, preferred: Int?, relinking: Bool,
         onChoose: @escaping (Int) -> Void, onCancel: @escaping () -> Void) {
        count = snapshot.slides.count
        self.relinking = relinking
        self.onChoose = onChoose
        self.onCancel = onCancel
        let initial = DeckSelection.initial(snapshot.slides, preferred: preferred)
        _selection = State(initialValue: initial)
        _visibleID = State(initialValue: initial)
        _thumbnails = State(initialValue: DeckThumbnails(pdf: snapshot.pdf))
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(0..<count, id: \.self) { index in
                        DeckPageTile(index: index, selected: selection == index, thumbnails: thumbnails,
                                     onSelect: { selection = index; focused = true },
                                     onConfirm: { onChoose(index) })
                            .id(index)
                    }
                }.scrollTargetLayout().padding(20)
            }.background(Color.rail)
                .scrollPosition(id: $visibleID, anchor: .center)
                .focusable().focusEffectDisabled().focused($focused)
                .onAppear { focused = true }
                .onMoveCommand { direction in
                    selection = DeckSelection.move(selection, direction, count: count)
                    if let selection { reader.scrollTo(selection) }
                }
        }
        Hairline()
        footer
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let selection {
                Label(L("Slide \(selection + 1) selected", "已选第 \(selection + 1) 页"), systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium).monospacedDigit()).foregroundStyle(Color.folio)
                Text(L("Double-click or press Return to crop.", "双击或按回车，下一步调整裁切范围。"))
                    .font(.callout).foregroundStyle(Color.muted)
            } else {
                Text(L("The original slide is missing. Choose another slide.", "未找到原幻灯片，请重新选择一页。")).font(.callout).foregroundStyle(Color.ppt)
            }
            Spacer(minLength: 8)
            Button(L("Cancel", "取消"), action: onCancel).keyboardShortcut(.cancelAction)
            Button(L("Next", "下一步")) {
                if let selection { onChoose(selection) }
            }.buttonStyle(AccentButton()).keyboardShortcut(.defaultAction).disabled(selection == nil)
        }.padding(.horizontal, 20).frame(height: 60)
    }
}

private struct DeckPageTile: View {
    let index: Int
    let selected: Bool
    let thumbnails: DeckThumbnails
    let onSelect: () -> Void
    let onConfirm: () -> Void
    @State private var image: CGImage?
    @State private var unavailable = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        VStack(spacing: 7) {
            Color.sheet.aspectRatio(16 / 9, contentMode: .fit)
                .overlay { preview }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(selected ? Color.folio : hovering ? Color.folio.opacity(0.5) : .line,
                                      lineWidth: selected ? 2.5 : 1)
                }
                .shadow(color: Color.black.opacity(hovering ? 0.09 : 0.035), radius: 3, y: 2)
            HStack(spacing: 4) {
                if selected { Image(systemName: "checkmark.circle.fill") }
                Text("\(index + 1)").monospacedDigit()
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(selected ? Color.folio : .muted)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(reduce ? nil : .easeOut(duration: 0.13), value: hovering)
        .animation(reduce ? nil : .easeOut(duration: 0.13), value: selected)
        .onTapGesture(count: 2, perform: onConfirm)
        .simultaneousGesture(TapGesture().onEnded { onSelect() })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Slide \(index + 1)", "第 \(index + 1) 页"))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
        .task(id: index) { await load() }
        .onDisappear { image = nil }
    }

    @ViewBuilder private var preview: some View {
        if let image {
            Image(decorative: image, scale: 2).resizable().scaledToFit()
        } else if unavailable {
            Label(L("Preview unavailable", "无法预览"), systemImage: "photo").font(.caption).foregroundStyle(Color.muted)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func load() async {
        unavailable = false
        do {
            let result = try await thumbnails.image(at: index)
            try Task.checkCancellation()
            image = result
        } catch is CancellationError {
            return
        } catch {
            unavailable = true
        }
    }
}
