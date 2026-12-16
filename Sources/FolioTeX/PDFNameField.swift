import SwiftUI

struct PDFNameField: View {
    @ObservedObject var studio: Studio
    let item: ProjectItem
    let close: () -> Void
    @State private var draft: String
    @FocusState private var focused: Bool

    init(studio:Studio,item:ProjectItem,close:@escaping () -> Void) {
        self.studio = studio
        self.item = item
        self.close = close
        _draft = State(initialValue:item.url.deletingPathExtension().lastPathComponent)
    }

    private var name: String? { PDFName.complete(draft,for:item.url) }

    var body: some View {
        HStack(spacing:3) {
            TextField(L("PDF filename", "PDF 文件名"),text:$draft)
                .textFieldStyle(.plain).font(.system(size:12.5))
                .focused($focused)
                .onSubmit { submit() }
                .onExitCommand { close() }
                .accessibilityLabel(L("Rename PDF and keep its extension", "重命名 PDF，保留扩展名"))
                .help(L("Press Return to update LaTeX references or Esc to cancel. PowerPoint links and crops are preserved.", "回车确认并更新 LaTeX 引用，Esc 取消。PPT 关联和裁切设置将保留。"))
            if !draft.lowercased().hasSuffix(".pdf") {
                Text(".pdf").font(.caption).foregroundStyle(Color.muted).fixedSize()
            }
            Tool("checkmark",L("Rename and update references", "确认重命名并更新引用"),size:20) { submit() }.disabled(name == nil)
            Tool("xmark",L("Cancel rename", "取消重命名"),size:20) { close() }
        }
        .padding(.leading,7).padding(.trailing,3).frame(height:31)
        .background(Color.sheet,in:RoundedRectangle(cornerRadius:7))
        .overlay {
            RoundedRectangle(cornerRadius:7).strokeBorder(name == nil ? Color.ppt : .folio,lineWidth:1.2)
                .allowsHitTesting(false)
        }
        .onAppear { focused = true }
        .onChange(of:focused) { _, editing in
            // A button click can move focus before its action is delivered.
            if !editing && studio.problem == nil {
                DispatchQueue.main.async { if !focused && studio.problem == nil { close() } }
            }
        }
    }

    private func submit() {
        guard let name else { NSSound.beep(); return }
        guard name != item.url.lastPathComponent else { close(); return }
        do {
            try studio.renameItem(item,to:name)
            close()
        } catch {
            studio.problem = error.localizedDescription
            focused = true
        }
    }
}
