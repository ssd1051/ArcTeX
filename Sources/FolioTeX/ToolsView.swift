import SwiftUI

struct AssistantPane: View {
    @ObservedObject var studio: Studio
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                Image(systemName: "sparkles").foregroundStyle(Color.folio)
                Picker(L("AI provider", "AI 服务"), selection: $studio.provider) {
                    ForEach(AIProvider.allCases) { provider in
                        Text(provider.title).tag(provider)
                    }
                }.labelsHidden().frame(width: 113).disabled(studio.generating)
                    .onChange(of: studio.provider) { _, _ in studio.resetAI() }
                let range = studio.draft?.range ?? studio.selection
                Text(range.length > 0 ? L("Rewrite selection", "改写选区") : L("Insert at cursor", "在光标处生成"))
                    .font(.system(size: 11)).foregroundStyle(Color.muted)
                Spacer()
                Tool("xmark", L("Close  ⌘K", "关闭  ⌘K"), size: 22) { studio.toggleAI() }
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(L("Try “Shorten this paragraph and keep the math”", "描述修改，例如「精简表述，保留公式」"), text: $studio.prompt, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...4).font(.system(size: 13)).focused($focused)
                    .onSubmit { if canSend { studio.generate() } }
                    .disabled(studio.generating).padding(.vertical, 6)
                if studio.generating {
                    Button(L("Stop", "停止")) { studio.resetAI() }.controlSize(.small)
                } else {
                    Button { studio.generate() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 24))
                            .foregroundStyle(canSend ? Color.folio : Color.muted.opacity(0.5))
                    }.buttonStyle(.plain).disabled(!canSend).help(L("Send  ↩", "发送指令  ↩"))
                }
            }.padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.sheet, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).stroke(focused ? Color.folio.opacity(0.65) : Color.line) }
            if let error = studio.aiError {
                Text(error).foregroundStyle(.red).font(.caption).textSelection(.enabled)
            } else if studio.provider.executable == nil {
                Text(L("\(studio.provider.title) not found. \(studio.provider.setup)", "未检测到 \(studio.provider.title)。\(studio.provider.setup)")).font(.caption).textSelection(.enabled)
            } else if studio.generating || !studio.suggestion.isEmpty {
                result
            } else {
                Text(L("ArcTeX sends your instruction and selected text to \(studio.provider.title). Your account’s usage limits apply.", "发送时只附带选区和指令。使用 \(studio.provider.title) 账号的额度。"))
                    .font(.caption).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(14).background(Color.rail).overlay(alignment: .top) { Hairline() }
            .onAppear { focused = true }
    }

    private var canSend: Bool {
        !studio.generating && !studio.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && studio.provider.executable != nil
    }

    private var result: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !studio.suggestion.isEmpty {
                ScrollView {
                    Text(studio.suggestion).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 135)
            }
            HStack {
                if studio.generating {
                    ProgressView().controlSize(.small)
                    Text(L("Writing suggestion…", "正在生成建议…")).foregroundStyle(Color.muted)
                } else {
                    Button(L("Discard", "放弃")) { studio.resetAI() }
                    Spacer()
                    Button(L("Apply Suggestion", "应用建议")) { studio.acceptAI() }.buttonStyle(AccentButton())
                }
            }
        }
    }
}

struct SlidePicker: View {
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "rectangle.on.rectangle.angled").foregroundStyle(Color.ppt)
                Text(L("Current PowerPoint Slide", "PowerPoint 当前页")).font(.headline)
                Spacer()
                Tool("arrow.clockwise", L("Refresh", "刷新")) { studio.chooseSlide(quick: false) }
            }
            if studio.slideQuerying {
                ProgressView(L("Reading open presentations…", "正在读取已打开的文稿…")).controlSize(.small)
            } else if studio.slides.isEmpty {
                Text(studio.slidesError ?? L("Open a presentation in PowerPoint, select the slide you want and click Refresh.", "请先用 PowerPoint 打开演示文稿，停在要导出的页面，然后刷新。"))
                    .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(studio.slides) { slide in
                            Button { studio.importSlide(slide) } label: {
                                HStack {
                                    Image(systemName: slide.isShow ? "play.rectangle" : "rectangle.on.rectangle")
                                        .foregroundStyle(Color.ppt)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(slide.title).lineLimit(1).truncationMode(.middle)
                                        let mode = slide.isShow ? L("Slide Show", "放映") : L("Editing", "编辑")
                                        Text(L("\(mode) · Slide \(slide.page) of \(slide.count)",
                                               "\(mode) · 第 \(slide.page) / \(slide.count) 页"))
                                            .font(.caption).foregroundStyle(Color.muted)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.down.to.line.compact")
                                }.padding(8)
                            }.buttonStyle(SoftButton(tone: .ink))
                        }
                    }
                }.frame(height: CGFloat(min(studio.slides.count, 5)) * 55)
                Text(L("Insert a one-page PDF linked to the saved presentation. Place the cursor in a figure command to replace only the image.", "插入单页 PDF 并链接已保存的演示稿。光标在插图命令内时只替换图片。"))
                    .font(.caption).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Button {
                studio.showSlides = false
                DispatchQueue.main.async { studio.chooseAsset() }
            } label: { Label(L("Choose Presentation or Image…", "从文件选 PPT 或图片…"), systemImage: "photo.on.rectangle").padding(5) }
                .buttonStyle(SoftButton(tone: .folio))
            Button {
                studio.showSlides = false
                DispatchQueue.main.async { studio.choosePDF() }
            } label: { Label(L("Choose Page from PDF…", "从本地 PDF 选页…"), systemImage: "doc.richtext").padding(5) }
                .buttonStyle(SoftButton(tone: .folio))
        }.padding(15).frame(width: 330)
    }
}

struct StatusBar: View {
    @ObservedObject var studio: Studio
    var body: some View {
        let location = Workspace.location(in: studio.text, at: studio.selection.location)
        return HStack(spacing: 11) {
            Button { studio.showLog.toggle() } label: {
                HStack(spacing: 6) {
                    if studio.compiling { ProgressView().controlSize(.mini) }
                    else { Circle().fill(studio.buildError ? Color.red : studio.previewStale ? Color.orange : Color.success).frame(width: 7, height: 7) }
                    Text(state).lineLimit(1).help(state)
                    if !studio.compiling && !studio.buildError && !studio.previewStale { Text(studio.elapsed).monospacedDigit() }
                    Image(systemName: "chevron.up").font(.system(size: 9, weight: .medium))
                }.padding(.horizontal, 5).frame(height: 23)
            }.buttonStyle(SoftButton(tone: studio.buildError ? .red : .muted))
                .popover(isPresented: $studio.showLog, arrowEdge: .top) { log }
            Hairline(vertical: true).frame(height: 12)
            Toggle(L("Live Compile", "实时编译"), isOn: $studio.autoCompile).toggleStyle(.switch).controlSize(.mini)
                .fixedSize()
                .onChange(of: studio.autoCompile) { _, on in
                    if studio.remember { AppPreferences.shared.set(!on, forKey: "manualOnly") }
                    if on && !studio.compiling { studio.compile() }
                    if !on { studio.clearLocalPreview() }
                }
            LinkBadge(studio: studio, monitor: studio.monitor)
            Spacer(minLength: 0)
            if let error = studio.previewWriteError {
                Button(L("PDF save failed", "PDF 保存失败")) { studio.problem = error }
                    .buttonStyle(.plain).foregroundStyle(.red).lineLimit(1)
            } else if let url = studio.previewFile {
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                    Image(systemName: "doc.badge.checkmark")
                }.buttonStyle(.plain).help(L("Saved to ", "已自动保存至 ") + url.path)
            }
            Text(studio.saveError != nil ? L("Save failed", "保存失败") : studio.dirty ? L("Unsaved", "待保存") : L("Saved", "已保存"))
                .fixedSize()
            Hairline(vertical: true).frame(height: 12)
            Text(L("Ln \(location.0)   Col \(location.1)", "行 \(location.0)   列 \(location.1)")).monospacedDigit()
                .fixedSize()
            if studio.selection.length > 0 {
                Text(L("\(studio.target.selected.count) selected", "选中 \(studio.target.selected.count) 字符")).lineLimit(1)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 11) {
                    Text("UTF-8")
                    Text("Tectonic").fontWeight(.medium)
                }
                Text("Tectonic").fontWeight(.medium)
                Color.clear.frame(width: 0, height: 0)
            }
            LanguagePicker(studio: studio).fixedSize()
        }.font(.system(size: 11)).foregroundStyle(Color.muted)
            .padding(.leading, 12).padding(.trailing, 17).frame(height: 30).background(Color.sheet)
    }
    private var state: String {
        if studio.previousPreview {
            if studio.compiling { return L("Last preview · Updating", "上次预览 · 正在更新") }
            return studio.buildError ? L("Last preview · Build failed", "上次预览 · 编译出错") : L("Last preview · Pending", "上次预览 · 待编译")
        }
        if studio.compiling { return studio.localPreview == nil ? L("Compiling", "编译中") : L("Compiling full document", "整篇校对中") }
        if studio.buildError { return L("Build failed", "编译出错") }
        if studio.previewStale { return L("Build pending", "待编译") }
        return studio.usedFastBuild ? L("Fast build", "快速编译成功") : L("Full build", "完整编译成功")
    }
    private var log: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(L("Build Log", "编译日志")).font(.headline)
                Spacer()
                Text(studio.main.lastPathComponent).foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                Text(studio.log.isEmpty ? L("Waiting for the first build…", "等待首次编译完成…") : studio.log)
                    .font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding().frame(width: 560, height: 310)
    }
}
