import SwiftUI

struct CropPicker: View {
    let title: String
    let preview: CropPreview
    let initial: SlideCrop
    let editing: Bool
    let onConfirm: (SlideCrop) -> Void
    let onCancel: () -> Void
    @State private var selection: SlideCrop

    init(title: String, preview: CropPreview, initial: SlideCrop, editing: Bool,
         onConfirm: @escaping (SlideCrop) -> Void, onCancel: @escaping () -> Void) {
        self.title = title
        self.preview = preview
        self.initial = initial
        self.editing = editing
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _selection = State(initialValue: initial)
    }

    private var panelSize: CGSize {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        let maxWidth = min(856, max(550, screen.width - 88))
        let maxHeight = min(760, max(370, screen.height - 100))
        let ratio = CGFloat(preview.image.width) / CGFloat(preview.image.height)
        let height = min(maxHeight, max(390, (maxWidth - 36) / ratio + 166))
        let width = min(maxWidth, max(590, (height - 166) * ratio + 36))
        return CGSize(width: width, height: height)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            CropSurface(image: preview.image, selection: $selection)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.rail)
                .help(L("Drag an edge or corner to resize, drag inside to move, or drag outside to draw a new crop.",
                        "拖动边角调整大小，在框内拖动可移动，在框外拖动可重新框选。"))
            Hairline()
            controls
        }
        .frame(width: panelSize.width, height: panelSize.height)
        .background(Color.sheet).foregroundStyle(Color.ink).tint(.folio)
    }

    private var dimensions: String {
        let w = max(1, Int((CGFloat(preview.image.width) * selection.rect.width).rounded()))
        let h = max(1, Int((CGFloat(preview.image.height) * selection.rect.height).rounded()))
        return "\(w) × \(h) px"
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "crop")
                .font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.ppt)
                .frame(width: 36, height: 36)
                .background(Color.ppt.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(editing ? L("Adjust Crop", "调整裁切范围") : L("Crop Slide", "裁切幻灯片")).font(.system(size: 15, weight: .semibold))
                Text(title).font(.callout).foregroundStyle(Color.muted)
                    .lineLimit(1).truncationMode(.middle).help(title)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 3) {
                Text(dimensions).font(.system(size: 12, weight: .medium, design: .monospaced))
                Text(L("Preview size", "预览尺寸")).font(.caption).foregroundStyle(Color.muted)
            }.fixedSize()
        }.padding(.horizontal, 20).frame(height: 68)
    }

    private var controls: some View {
        HStack(spacing: 5) {
            option(L("Auto Crop", "自动贴边"), "wand.and.stars", preview.suggested)
            option(L("Full Slide", "整页"), "rectangle", .full)
            if editing {
                option(L("Reset", "还原"), "arrow.uturn.backward", initial, highlight: false)
                    .disabled(selection == initial)
            }
            Spacer(minLength: 8)
            Button(L("Cancel", "取消"), action: onCancel).keyboardShortcut(.cancelAction)
            Button(editing ? L("Save Crop", "保存裁切") : L("Confirm", "确定")) { onConfirm(selection) }
                .buttonStyle(AccentButton()).keyboardShortcut(.defaultAction).padding(.leading, 5)
        }.padding(.horizontal, 18).frame(height: 60)
    }

    private func option(_ name: String, _ icon: String, _ crop: SlideCrop, highlight: Bool = true) -> some View {
        Button { selection = crop } label: {
            Label(name, systemImage: icon).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 9).frame(height: 29)
        }.buttonStyle(SoftButton(tone: .ink, selected: highlight && selection == crop))
    }
}
