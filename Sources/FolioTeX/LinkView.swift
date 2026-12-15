import SwiftUI

struct LinkButton: View {
    @ObservedObject var studio: Studio
    @ObservedObject var monitor: LinkMonitor

    var body: some View {
        Button { studio.chooseSlide(quick: false, linking: true) } label: {
            HStack(spacing: 6) {
                Image(systemName: "link").foregroundStyle(Color.ppt)
                Text(L("Link Slide", "链接 PPT"))
            }.font(.system(size: 12.5, weight: .medium))
                .padding(.horizontal, 8).frame(height: 31)
        }.buttonStyle(SoftButton(tone: .ink, selected: studio.showLinkPicker))
            .disabled(studio.importing)
            .help(L("Link a figure to the current PowerPoint slide", "将文稿中的一幅插图链接到 PowerPoint 当前页"))
            .popover(isPresented: $studio.showLinkPicker, arrowEdge: .bottom) {
                LinkPicker(studio: studio)
            }
    }
}

struct LinkPicker: View {
    @ObservedObject var studio: Studio
    var hasTarget: Bool { studio.linkImages.indices.contains(studio.linkSelection) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(L("Link a PowerPoint Slide", "链接 PowerPoint 幻灯片"), systemImage: "link")
                    .font(.headline).foregroundStyle(Color.ink)
                Spacer()
                Tool("arrow.clockwise", L("Refresh open presentations", "刷新已打开的演示文稿")) {
                    studio.chooseSlide(quick: false, linking: true)
                }.disabled(studio.slideQuerying)
            }
            if studio.linkImages.isEmpty {
                Text(L("This file has no figures to link. Open a file with \\includegraphics or use Insert Slide to add one.",
                       "当前文件没有可链接的图片。请打开含有 \\includegraphics 的文稿，或先用「插入幻灯片」添加图片。"))
                    .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                targetPicker
                Divider()
                sourcePicker
                Text(L("Save the presentation first. Use PPT Links to choose when figures update and control autosave for the entire presentation.",
                       "请先保存一次演示文稿。可在底部「PPT 链接」设置同步时机，或管理整份演示文稿的自动保存。"))
                    .font(.caption).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(16).frame(width: 365)
    }

    private var targetPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Figure to replace", "要替换的插图")).font(.subheadline.weight(.medium))
            let choice = Binding<Int>(get: { hasTarget ? studio.linkSelection : -1 },
                                      set: { if $0 >= 0 { studio.selectLinkImage($0) } })
            Picker(L("Figure", "插图"), selection: choice) {
                Text(L("Choose a figure in this file", "请选择文稿中的一幅图")).tag(-1)
                ForEach(studio.linkImages.indices, id: \.self) { i in
                    let name = (studio.linkImages[i].path as NSString).lastPathComponent
                    Text("\(i + 1)  ·  \(name)").lineLimit(1).truncationMode(.middle).tag(i)
                }
            }.labelsHidden().frame(maxWidth: .infinity)
            if hasTarget {
                let path = studio.linkImages[studio.linkSelection].path
                Text(path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(Color.muted).help(path)
            }
        }
    }

    @ViewBuilder private var sourcePicker: some View {
        if studio.slideQuerying {
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text(L("Reading PowerPoint slides…", "正在读取 PowerPoint…")).foregroundStyle(Color.muted)
            }
        } else if studio.slides.isEmpty {
            Text(studio.slidesError ?? L("In PowerPoint, open the presentation and select the slide to link. Then click Refresh above.",
                                         "在 PowerPoint 中打开演示文稿，停在要链接的页面，然后点右上角刷新。"))
                .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        } else {
            if let problem = studio.slidesError {
                Text(problem).font(.callout).foregroundStyle(Color.ppt).fixedSize(horizontal: false, vertical: true)
            }
            Text(L("Choose a slide to link", "选择当前页并链接")).font(.subheadline.weight(.medium))
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(studio.slides) { slide in
                        Button { studio.importSlide(slide) } label: {
                            HStack(spacing: 9) {
                                Image(systemName: slide.isShow ? "play.rectangle" : "rectangle.on.rectangle")
                                    .foregroundStyle(Color.ppt)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(slide.title).lineLimit(1).truncationMode(.middle)
                                    Text(L("\(slide.isShow ? "Slide Show" : "Editing") · Slide \(slide.page) of \(slide.count)",
                                           "\(slide.isShow ? "放映" : "编辑") · 第 \(slide.page) / \(slide.count) 页"))
                                        .font(.caption).foregroundStyle(Color.muted)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "link").foregroundStyle(Color.folio)
                            }.padding(8)
                        }.buttonStyle(SoftButton(tone: .ink))
                            .disabled(!hasTarget || studio.importing)
                    }
                }
            }.frame(height: CGFloat(min(4, studio.slides.count)) * 55)
        }
    }
}

struct LinkBadge: View {
    @ObservedObject var studio: Studio
    @ObservedObject var monitor: LinkMonitor
    @State private var visible = false
    private var issue: Bool { monitor.failure != nil || !monitor.problems.isEmpty }
    private var paused: Bool { monitor.links.allSatisfy(\.paused) }
    private var title: String {
        if monitor.manualRefresh { return L("Syncing", "同步中") }
        if issue { return L("Link Issue", "链接异常") }
        if paused { return L("Paused", "已暂停") }
        return L("PPT Links", "PPT 链接")
    }

    var body: some View {
        if visible || !monitor.links.isEmpty || issue {
            Button { visible.toggle() } label: {
                HStack(spacing: 5) {
                    if monitor.manualRefresh { ProgressView().controlSize(.mini) }
                    else { Image(systemName: issue ? "exclamationmark.triangle" : paused ? "pause.circle" : "link") }
                    Text(title)
                    if !monitor.links.isEmpty {
                        Text("\(monitor.links.count)").monospacedDigit().contentTransition(.numericText())
                    }
                }.lineLimit(1).frame(height: 23).padding(.horizontal, 5)
            }.buttonStyle(SoftButton(tone: issue ? .ppt : paused ? .muted : .folio))
                .help(L("Manage PowerPoint links", "查看与管理 PowerPoint 链接"))
                .background(LinkPopover(studio: studio, monitor: monitor, visible: $visible))
                .onChange(of: studio.main) { _, _ in visible = false }
        }
    }
}

struct LinkManager: View {
    @ObservedObject var studio: Studio
    @ObservedObject var monitor: LinkMonitor
    var close: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("PowerPoint Links", "PowerPoint 链接")).font(.headline)
                Spacer()
                if monitor.manualRefresh {
                    ProgressView().controlSize(.small)
                } else {
                    Button { monitor.refreshNow() } label: {
                        Label(monitor.updatePolicy == .onSave ? L("Check for Saves", "检查保存") : L("Refresh Now", "立即刷新"),
                              systemImage: "arrow.clockwise").font(.callout).padding(5)
                    }.buttonStyle(SoftButton(tone: .folio)).disabled(monitor.links.allSatisfy(\.paused))
                }
            }
            SlidePolicyPicker(monitor: monitor)
            Text(monitor.updatePolicy.hint).font(.caption).foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(L("Autosave linked PowerPoint presentations", "自动保存已链接的 PowerPoint 文稿"), isOn: Binding(
                get: { monitor.shouldSavePresentations }, set: { monitor.setSavePresentations($0) }
            )).toggleStyle(.switch).controlSize(.small)
                .disabled(monitor.updatePolicy == .onSave)
                .help(monitor.updatePolicy == .onSave
                      ? L("ArcTeX restores your autosave setting when you leave On Save mode.",
                          "保存同步期间暂停主动保存，切换模式后恢复原设置。")
                      : L("Saves all changes in presentations that are syncing with this project.",
                          "仅保存当前工程正在同步的演示稿，文件中所有已提交的改动都会被保存。"))
            if let failure = monitor.failure {
                Text(failure).foregroundStyle(Color.ppt).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if !monitor.links.isEmpty {
                ViewThatFits(in: .vertical) {
                    if monitor.links.count <= 4 {
                        VStack(alignment: .leading, spacing: 0) { rows }
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) { rows }
                    }.frame(height: 338)
                }.frame(maxHeight: 338)
            }
            if let last = monitor.lastSync {
                HStack(spacing: 4) {
                    Text(L("Last synced", "上次同步"))
                    Text(last, style: .time)
                }.font(.caption).foregroundStyle(Color.muted)
            }
            Text(L("Unlinking keeps the latest PDF in your project.", "断开链接后，文稿会保留最后一次更新的 PDF。"))
                .font(.caption).foregroundStyle(Color.muted)
        }.padding(15).frame(width: 375).fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(Color.ink).tint(.folio)
    }

    private var rows: some View {
        ForEach(monitor.links) { link in
            Divider()
            LinkRow(studio: studio, monitor: monitor, link: link, dismiss: close)
        }
    }
}

struct LinkRow: View {
    @ObservedObject var studio: Studio
    @ObservedObject var monitor: LinkMonitor
    let link: FigureLink
    var dismiss: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Button {
                    dismiss()
                    studio.locateLink(link)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text((link.path as NSString).lastPathComponent).font(.callout.weight(.medium))
                        Text(link.source).font(.caption).foregroundStyle(Color.muted)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 3).padding(.horizontal, 2)
                }.buttonStyle(SoftButton(tone: .ink)).help(L("Find \(link.path) in the source file", "在源文件中定位 \(link.path)"))
                Tool("pencil", L("Edit in PowerPoint and resume syncing", "在 PowerPoint 中编辑并恢复同步")) {
                    dismiss()
                    studio.editFigure(path: link.path)
                }
                let action = link.paused ? L("Resume automatic sync", "继续自动同步") : L("Pause automatic sync", "暂停自动同步")
                Tool(link.paused ? "play.fill" : "pause.fill", action) {
                    monitor.toggle(link)
                }
                Tool("xmark.circle", L("Unlink and keep the PDF", "断开链接并保留 PDF")) { monitor.remove(link) }
            }
            HStack(spacing: 5) {
                Image(systemName: "rectangle.on.rectangle").foregroundStyle(Color.ppt)
                Text(link.slide.title).help(link.slide.title)
                Text(L("· Originally slide \(link.slide.initialPage)", "· 初始第 \(link.slide.initialPage) 页")).fixedSize()
                if link.paused { Text(L("Paused", "已暂停")).fixedSize() }
            }.foregroundStyle(Color.muted).font(.caption)
            if let issue = monitor.problems[link.path] {
                Text(issue).font(.caption).foregroundStyle(Color.ppt)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true).help(issue)
            }
        }.lineLimit(1).truncationMode(.middle).padding(.vertical, 8)
    }
}
