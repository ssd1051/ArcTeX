import SwiftUI

/// The collapsed card doesn't traverse the project. After an analysis, show
/// the exact context used for that request instead of reading newer files.
struct DiagnosticContextDetails: View {
    let entry: URL
    let item: TeXDiagnostic
    let sent: DiagnosticContext?
    @State var open = false
    @State private var preview: DiagnosticContext?

    private struct PreviewID: Hashable {
        let entry: URL
        let item: TeXDiagnostic
        let hasRequest: Bool
    }

    var body: some View {
        DisclosureGroup(isExpanded:$open) {
            if open {
                Group {
                    if let context = sent ?? preview {
                        DiagnosticContextList(context:context)
                    } else {
                        ProgressView().controlSize(.small).frame(maxWidth:.infinity, alignment:.leading)
                    }
                }
                .task(id:PreviewID(entry:entry,item:item,hasRequest:sent != nil)) {
                    preview = nil
                    guard sent == nil else { return }
                    let snapshot = await Self.load(entry,item)
                    if !Task.isCancelled { preview = snapshot }
                }
            }
        } label: {
            Text(sent == nil ? L("Review AI Context", "查看 AI 分析范围") : L("AI Context · \(sent?.paths.count ?? 0)", "本次 AI 分析范围 · \(sent?.paths.count ?? 0) 条路径"))
        }
        .font(.caption).foregroundStyle(Color.muted)
        .onChange(of:open) { _, expanded in if !expanded { preview = nil } }
    }

    private nonisolated static func load(_ entry:URL, _ item:TeXDiagnostic) async -> DiagnosticContext {
        DiagnosticContext.collect(main:entry,item:item)
    }
}

struct DiagnosticContextList: View {
    let context: DiagnosticContext

    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            Text(L("The request includes the error, the affected line, and these project paths and excerpts.", "除错误信息和出错行外，AI 还会参考以下项目路径和源码片段。"))
                .fixedSize(horizontal:false,vertical:true)
            ForEach(context.paths,id:\.self) { path in
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    Text(role(path)).foregroundStyle(Color.folio).fixedSize()
                    Text(verbatim:path).font(.system(size:11.5,design:.monospaced)).foregroundStyle(Color.ink)
                        .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                }
            }
            if !context.lines.isEmpty {
                Text(verbatim:context.lines.joined(separator:"\n"))
                    .font(.system(size:11.5,design:.monospaced)).foregroundStyle(Color.ink)
                    .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                    .padding(7).frame(maxWidth:.infinity,alignment:.leading)
                    .background(Color.cool,in:RoundedRectangle(cornerRadius:5))
            }
            if context.paths.isEmpty {
                Text(L("No related project paths found.", "未识别出可用的项目路径。"))
            }
        }.font(.caption).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,5)
    }

    private func role(_ path:String) -> String {
        if path == context.main { return path == context.source ? L("Main · Error", "主文件 · 出错") : L("Main", "主文件") }
        return path == context.source ? L("Source", "出错文件") : L("Related", "相关文件")
    }
}
