import AppKit
import SwiftUI

struct DiagnosticPanelCard: View {
    @ObservedObject var studio: Studio
    let item: TeXDiagnostic
    let historical: Bool
    let preview: (DiagnosticPanelChange) -> Void
    @State private var expanded = false

    private var error: Bool { item.severity == .error }
    private var busy: Bool { studio.analyzingID == item.id }
    private var provider: String { studio.provider.title }
    private var hint: DiagnosticHint? { studio.diagnosticHints[item.id] }
    private var failure: String? { studio.diagnosticErrors[item.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: error ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(error ? Color.red : Color.orange)
                    .accessibilityLabel(error ? L("Error", "错误") : L("Warning", "警告"))
                Text(verbatim: item.title).font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 1)
                Tool("doc.on.doc", L("Copy compiler message", "复制编译器原文"), size: 22, action: copyMessage)
            }
            if let file = item.file { sourceLocation(file) }
            Text(verbatim: item.advice).font(.system(size: 12.5)).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let excerpt = item.excerpt, !excerpt.isEmpty {
                Text(verbatim: excerpt).font(.system(size: 11.5, design: .monospaced)).lineLimit(3)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(7).background(Color.cool, in: RoundedRectangle(cornerRadius: 5)).help(excerpt)
            }
            if item.message != item.title {
                DisclosureGroup(L("Compiler Message", "编译器原文"), isExpanded: $expanded) {
                    Text(verbatim: item.message).font(.system(size: 11.5, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                }.font(.caption).foregroundStyle(Color.muted)
            }
            if !historical {
                DiagnosticContextDetails(entry:studio.main,item:item,sent:studio.diagnosticContexts[item.id])
                actions
                if let failure, !busy { failed(failure) }
                else if let hint { suggestion(hint) }
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sheet, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Color.line, lineWidth: 0.65).allowsHitTesting(false) }
    }

    private func sourceLocation(_ file: URL) -> some View {
        let path = SidebarPath.relative(file, to: studio.root) ?? file.lastPathComponent
        return Button { studio.goToDiagnostic(item) } label: {
            HStack(spacing: 4) {
                Image(systemName: "scope")
                Text(verbatim: path).lineLimit(1).truncationMode(.middle)
                if let line = item.line { Text(L("Line \(line)", "第 \(line) 行")).fixedSize() }
            }.font(.system(size: 11.5, weight: .medium)).padding(.vertical, 2)
        }.buttonStyle(SoftButton(tone: .folio)).help(L("Go to \(path)", "定位到 \(path)"))
    }

    private var actions: some View {
        HStack(spacing: 5) {
            if let change = DiagnosticPanelChange(item: item, origin: .local, revision: studio.diagnosticRevision) {
                Button { preview(change) } label: {
                    Label(L("Preview Fix", "预览修复"), systemImage: "wrench").padding(.horizontal, 6).frame(height: 25)
                }.buttonStyle(SoftButton(tone: .ink))
            }
            Spacer(minLength: 2)
            if busy {
                ProgressView().controlSize(.mini)
                Text(L("Analyzing…", "分析中…")).foregroundStyle(Color.muted)
                Button(L("Cancel", "取消")) { studio.cancelDiagnosis() }.controlSize(.small)
            } else {
                Button { studio.askAbout(item) } label: {
                    Label(failure != nil ? L("Retry", "重试") : hint != nil ? L("Analyze Again", "重新分析") : L("Ask \(provider)", "请 \(provider) 分析"), systemImage: "sparkles")
                        .lineLimit(1).padding(.horizontal, 8).frame(height: 25)
                        .background(Color.folio.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(SoftButton(tone: .folio))
                    .disabled(studio.analyzingID != nil || studio.compiling || studio.diagnosticRevision != studio.revision)
                    .help(L("Send the error, project-relative paths, and nearby lines to \(provider). Changes require your approval.", "将错误、项目相对路径及出错行附近的源码发送给 \(provider)，建议需确认后才会应用"))
            }
        }.font(.system(size: 11.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.88)
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Color.ppt)
            Button(L("Open AI Settings…", "打开 AI 设置…")) { studio.showAISettings = true }.buttonStyle(.link)
        }.font(.callout)
    }

    private func suggestion(_ hint: DiagnosticHint) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(L("AI Suggestion", "AI 建议"), systemImage: "sparkles").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.folio)
            Text(verbatim: hint.explanation).lineSpacing(2).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).font(.system(size: 12.5))
            if let change = DiagnosticPanelChange(item: item, origin: .ai(studio.provider, hint), revision: studio.diagnosticRevision) {
                Button { preview(change) } label: {
                    Label(L("Review AI Fix", "对比 AI 修改"), systemImage: "rectangle.split.2x1")
                        .font(.system(size: 12, weight: .medium)).padding(.vertical, 4)
                }.buttonStyle(SoftButton(tone: .folio)).disabled(busy)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(9)
            .background(Color.folio.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
    }

    private func copyMessage() {
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        if clipboard.setString(item.message, forType: .string) { studio.inform(L("Compiler message copied", "已复制编译器原文")) }
        else { studio.problem = L("Could not copy the message. Try again.", "无法写入剪贴板，请重试。") }
    }
}

struct DiagnosticPanelChange {
    enum Origin {
        case local
        case ai(AIProvider, DiagnosticHint)

        var title: String {
            switch self {
            case .local: return L("Local Fix", "本地修复")
            case .ai: return L("AI Suggestion", "AI 建议")
            }
        }
    }

    let item: TeXDiagnostic
    let file: URL
    let line: Int
    let before: String
    let after: String
    let origin: Origin
    let revision: UUID

    init?(item: TeXDiagnostic, origin: Origin, revision: UUID?) {
        let value: String?
        switch origin {
        case .local: value = item.replacement
        case .ai(_, let hint): value = hint.replacement
        }
        guard let revision, let file = item.file, let line = item.line, line > 0,
              let before = item.excerpt, let after = DiagnosticHint.safeReplacement(value),
              !before.utf8.elementsEqual(after.utf8) else { return nil }
        self.item = item
        self.file = file
        self.line = line
        self.before = before
        self.after = after
        self.origin = origin
        self.revision = revision
    }

    @MainActor func unavailable(in studio: Studio, historical: Bool) -> String? {
        if historical { return L("History is read-only.", "历史记录仅供查看。") }
        if studio.compiling { return L("Select a fix again after compilation.", "正在编译，完成后请重新选择修复。") }
        guard studio.diagnosticRevision == revision, studio.revision == revision,
              studio.diagnostics.contains(item) else { return L("Diagnostics changed. Go back and select a fix again.", "诊断已更新，请返回后重新选择。") }
        if case .ai(let provider, let hint) = origin {
            guard studio.analyzingID != item.id, studio.provider == provider,
                  studio.diagnosticHints[item.id] == hint, studio.diagnosticErrors[item.id] == nil
            else { return L("The AI suggestion changed. Go back to review it.", "AI 建议已变化，请返回查看最新结果。") }
        }
        guard !studio.dirty, studio.saveError == nil else { return L("Save your changes and compile again.", "请先保存修改，再重新编译。") }
        if studio.file == file {
            guard studio.editor.textView?.hasMarkedText() != true, unchanged(in: studio.text) else {
                return L("The target line changed. Compile again.", "目标行已改变，请重新编译。")
            }
        }
        return nil
    }

    private func unchanged(in text: String) -> Bool {
        let starts = EditorLines(text).starts
        guard line <= starts.count else { return false }
        let start = starts[line - 1]
        let source = text as NSString
        var end = 0
        source.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: start, length: 0))
        let original = source.substring(with: NSRange(location: start, length: max(0, end - start)))
        return original.utf8.elementsEqual(before.utf8)
    }
}

struct DiagnosticComparison: View {
    @ObservedObject var studio: Studio
    let change: DiagnosticPanelChange
    let historical: Bool
    let close: () -> Void

    private var reason: String? { change.unavailable(in: studio, historical: historical) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(change.origin.title).foregroundStyle(Color.folio).fixedSize()
                Text(verbatim: change.file.lastPathComponent).lineLimit(1).truncationMode(.middle).help(SidebarPath.relative(change.file, to: studio.root) ?? change.file.lastPathComponent)
                Text(L("Line \(change.line)", "第 \(change.line) 行")).fixedSize()
                Spacer(minLength: 0)
            }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 13).padding(.bottom, 9)
            Hairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    line(L("Before", "修改前"), value: change.before, tint: .red)
                    line(L("After", "修改后"), value: change.after, tint: .success)
                    if let reason {
                        Label(reason, systemImage: "exclamationmark.circle").foregroundStyle(Color.ppt)
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(12)
            }
            Hairline()
            HStack {
                Button(L("Back", "返回"), action: close)
                Spacer(minLength: 4)
                Button {
                    guard reason == nil else { return }
                    studio.applyDiagnostic(change.item, replacement: change.after)
                    close()
                } label: {
                    Text(L("Apply to Line \(change.line)", "确认修改第 \(change.line) 行"))
                }.buttonStyle(AccentButton()).disabled(reason != nil)
            }.padding(.horizontal, 13).padding(.vertical, 9)
        }
    }

    private func line(_ title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(tint)
            Text(verbatim: value.isEmpty ? L("(empty line)", "（空行）") : value)
                .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(9)
            .background(tint.opacity(0.065), in: RoundedRectangle(cornerRadius: 7))
    }
}
