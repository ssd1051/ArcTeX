import SwiftUI

struct StudioView: View {
    @ObservedObject var studio: Studio
    @State private var sideWidth: CGFloat = 194
    @State private var split: CGFloat = 0.51
    @State private var projectMenu = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Hairline()
            GeometryReader { proxy in panes(proxy.size.width) }
            if !studio.showPDF && studio.showLog {
                DiagnosticsPanel(studio:studio).frame(height:280)
            }
            Hairline()
            StatusBar(studio: studio)
        }
        .background(Color.sheet).foregroundStyle(Color.ink).tint(.folio)
        .overlay(alignment: .bottom) { toast }
        .frame(minWidth: 930, minHeight: 570)
        .ignoresSafeArea()
        .environment(\.locale, Locale(identifier: InterfaceLanguage.current.rawValue))
        .sheet(isPresented: $studio.showAISettings) {
            AISettingsSheet(studio: studio, connections: studio.connections)
        }
        .sheet(isPresented: $studio.showCloud) { CloudPanel(studio: studio, session: studio.cloud) }
        .alert("ArcTeX", isPresented: Binding(get: { studio.problem != nil },
                                              set: { if !$0 { studio.problem = nil } })) {
            Button(L("OK", "好"), role: .cancel) { studio.problem = nil }
        } message: { Text(studio.problem ?? "") }
        .modifier(DeckDialogs(studio: studio))
        .transaction { transaction in if reduce { transaction.disablesAnimations = true } }
    }

    private func panes(_ width: CGFloat) -> some View {
        let side = studio.showSidebar ? min(sideWidth, max(144, width - 712)) : 0
        let remaining = max(700, width - side)
        let code = studio.showPDF ? min(remaining - 330, max(370, (remaining * split).rounded())) : remaining
        return HStack(spacing: 0) {
            if studio.showSidebar {
                Sidebar(studio: studio).frame(width: side)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            SourcePane(studio: studio).frame(width: code)
            if studio.showPDF {
                GeometryReader { space in
                    VStack(spacing:0) {
                        if !studio.showLog || studio.pdf != nil {
                            PreviewPane(studio:studio,bridge:studio.preview)
                                .frame(maxWidth:.infinity,maxHeight:.infinity)
                        }
                        if studio.showLog {
                            DiagnosticsPanel(studio:studio)
                                .frame(height:studio.pdf == nil ? space.size.height : min(510,max(295,space.size.height * 0.51)))
                        }
                    }.frame(width:space.size.width,height:space.size.height)
                        .opacity(studio.assetPreview == nil ? 1 : 0)
                        .allowsHitTesting(studio.assetPreview == nil)
                        .accessibilityHidden(studio.assetPreview != nil)
                        .overlay {
                            if let asset = studio.assetPreview {
                                AssetPreviewPane(studio:studio,bridge:studio.assetBridge,asset:asset)
                            }
                        }
                }.transition(.move(edge:.trailing).combined(with:.opacity))
            }
        }
        .overlay(alignment: .leading) {
            if studio.showSidebar {
                Handle(width: side, limits: 144...min(330, max(144, width - 712))) { sideWidth = $0 }
                    .offset(x: side - 4)
            }
            if studio.showPDF {
                Handle(width: code, limits: 370...max(370, remaining - 330)) { split = $0 / remaining }
                    .offset(x: side + code - 4)
            }
        }.clipped()
    }

    private var topBar: some View {
        HStack(spacing: 9) {
            Color.clear.frame(width: 69)
            Tool("sidebar.left", L("Toggle Sidebar  ⌘1", "文件栏  ⌘1"), size: 30) { studio.sidebar() }
            Hairline(vertical: true).frame(height: 18).padding(.horizontal, 3)
            Button { projectMenu.toggle() } label: {
                HStack(spacing: 7) {
                    Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 30, height: 30)
                    Text(studio.root.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        .font(.system(size: 14, weight: .semibold))
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.muted)
                }.padding(.trailing, 7).frame(height: 34)
            }.buttonStyle(SoftButton(tone: .ink))
                .popover(isPresented: $projectMenu, arrowEdge: .bottom) { ProjectMenu(studio: studio, visible: $projectMenu) }
            Spacer(minLength: 5)
            Tool("arrow.triangle.2.circlepath.icloud", L("Overleaf Sync  ⇧⌘O", "Overleaf 双向同步  ⇧⌘O"), size: 30) { studio.showCloud = true }
                .disabled(studio.importing)
            slideButton
            LinkButton(studio: studio, monitor: studio.monitor)
            Tool("slider.horizontal.3", L("AI Settings  ⌘,", "AI 设置  ⌘,"), size: 25) { studio.showAISettings = true }
            Button { studio.toggleAI() } label: {
                Label(L("AI Edit", "AI 编辑"), systemImage: "sparkles")
                    .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 10).frame(height: 31)
            }.buttonStyle(SoftButton(tone: .folio, selected: studio.showAI)).help(L("AI Edit  ⌘K", "AI 编辑  ⌘K"))
            Hairline(vertical: true).frame(height: 19).padding(.horizontal, 3)
            Button { studio.compile() } label: {
                HStack(spacing: 6) {
                    Image(systemName: studio.compiling ? "arrow.triangle.2.circlepath" : "play.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text(studio.compiling ? L("Compiling", "编译中") : L("Compile", "编译"))
                }
            }.buttonStyle(AccentButton()).help(L("Compile Now  ⌘↩", "立即编译  ⌘↩"))
            Menu {
                Toggle(L("Prefer Fast Compilation", "优先快速编译"), isOn: $studio.preferFastBuild)
                Toggle(L("Preview Edits in Place", "在原页预览改动"), isOn: $studio.liveParagraphs)
                    .disabled(!studio.preferFastBuild)
                Divider()
                Button(L("Full Compile  ⇧⌘↩", "完整编译一次  ⇧⌘↩")) { studio.compile(full: true) }
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                    .frame(width: 15, height: 27)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(L("Compile options. Full Compile uses the original images and runs all typesetting passes.", "编译选项 · 完整编译使用原始图片压缩和全部排版流程"))
                .onChange(of: studio.preferFastBuild) { _, enabled in
                    if studio.remember { AppPreferences.shared.set(!enabled, forKey: "preferFullBuild") }
                    if !enabled { studio.clearLocalPreview() }
                }.onChange(of: studio.liveParagraphs) { _, enabled in
                    if studio.remember { AppPreferences.shared.set(!enabled, forKey: "disableLocalProof") }
                    if !enabled { studio.clearLocalPreview() }
                }
            Tool("square.and.arrow.up", L("Export PDF  ⇧⌘E", "导出 PDF  ⇧⌘E"), size: 30) { studio.exportPDF() }
                .disabled(studio.pdf == nil)
            Tool("sidebar.right", L("Toggle Preview  ⌘2", "预览栏  ⌘2"), size: 30) { studio.togglePreview() }
        }.frame(height: 55).padding(.trailing, 15).background(Color.sheet)
    }

    private var slideButton: some View {
        HStack(spacing: 0) {
            Button { studio.chooseSlide(quick: true) } label: {
                HStack(spacing: 7) {
                    if studio.importing || studio.slideQuerying { ProgressView().controlSize(.small) }
                    else { Image(systemName: "rectangle.on.rectangle.angled").foregroundStyle(Color.ppt) }
                    Text(studio.importing ? L("Exporting", "正在导出") : L("Insert Slide", "插入幻灯片"))
                }.font(.system(size: 12.5, weight: .medium)).padding(.horizontal, 8).frame(height: 31)
            }.buttonStyle(SoftButton(tone: .ink)).help(L("Insert or Replace Current PowerPoint Slide  ⇧⌘P", "插入或替换 PowerPoint 当前页  ⇧⌘P"))
            Button { studio.chooseSlide(quick: false) } label: {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).frame(width: 21, height: 31)
            }.buttonStyle(SoftButton()).help(L("Choose a presentation or image", "从本机选择演示文稿或图片"))
        }.disabled(studio.importing || studio.slideQuerying)
            .popover(isPresented: $studio.showSlides, arrowEdge: .bottom) { SlidePicker(studio: studio) }
    }

    @ViewBuilder private var toast: some View {
        if let message = studio.notice {
            Label(message, systemImage: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule()).shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                .padding(.bottom, 44).transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

extension Studio {
    func sidebar() { withAnimation(.snappy(duration: 0.24)) { showSidebar.toggle() } }
    func togglePreview() { withAnimation(.snappy(duration: 0.24)) { showPDF.toggle() } }
}

struct ProjectMenu: View {
    @ObservedObject var studio: Studio
    @Binding var visible: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(studio.root.path).lineLimit(2).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
                .padding(9).textSelection(.enabled)
            Divider()
            row(L("New Project", "新建项目"), "plus.square", "⌘N", studio.createProject)
            row(L("Open Project or File…", "打开项目或文件…"), "folder", "⌘O", studio.openPanel)
            row(L("Show in Finder", "在访达中显示"), "folder.badge.gearshape", "") {
                NSWorkspace.shared.activateFileViewerSelecting([studio.file])
            }
        }.padding(7).frame(width: 255)
    }
    private func row(_ name: String, _ symbol: String, _ hint: String, _ work: @escaping () -> Void) -> some View {
        Button {
            visible = false
            DispatchQueue.main.async { work() }
        } label: {
            HStack { Image(systemName: symbol).frame(width: 17); Text(name); Spacer(); Text(hint).foregroundStyle(.secondary) }
                .padding(8)
        }.buttonStyle(SoftButton(tone: .ink))
    }
}
