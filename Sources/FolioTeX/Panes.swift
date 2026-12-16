import SwiftUI

struct Sidebar: View {
    @ObservedObject var studio: Studio
    @ObservedObject private var monitor: LinkMonitor
    @State private var hoverURL: URL?
    @State private var renamingPDF: URL?
    @State private var outlineOpen = true

    init(studio: Studio) {
        self.studio = studio
        self.monitor = studio.monitor
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 1) {
                caption(L("Files", "项目文件"))
                Spacer()
                Tool("folder", L("Open Project  ⌘O", "打开项目  ⌘O"), size: 24) { studio.openPanel() }
                Menu {
                    newItems(in: studio.root)
                    Divider()
                    if let last = studio.lastTrashed {
                        Button(L("Restore “\(last.lastPathComponent)”", "恢复「\(last.lastPathComponent)」"), systemImage:"arrow.uturn.backward") {
                            studio.attempt { try studio.restoreLastTrash() }
                        }
                    }
                    Button(L("Open ArcTeX Trash", "打开 ArcTeX 废纸篓"), systemImage:"trash") { studio.showProjectTrash() }
                    Button(L("Refresh Files", "刷新文件列表"), systemImage: "arrow.clockwise") { studio.refresh() }
                } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.ink).frame(width: 24, height: 24).contentShape(Rectangle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help(L("Create a file or folder, or refresh the list", "新建文件、文件夹或刷新列表")).accessibilityLabel(L("File Actions", "项目文件操作"))
            }.frame(height: 41).padding(.leading, 16).padding(.trailing, 10)
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(studio.items) { item in
                        if item.url == renamingPDF {
                            PDFNameField(studio:studio,item:item) {
                                if renamingPDF == item.url { renamingPDF = nil }
                            }
                        } else { fileRow(item) }
                    }
                }.padding(.horizontal, 8).padding(.vertical, 4)
            }.scrollIndicators(.hidden)
            Spacer(minLength: 5)
            Hairline()
            Button { withAnimation(.snappy) { outlineOpen.toggle() } } label: {
                HStack {
                    caption(L("Outline", "文档大纲"))
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(outlineOpen ? 90 : 0))
                }.padding(.horizontal, 16).frame(height: 40)
            }.buttonStyle(SoftButton())
            if outlineOpen {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if studio.headings.isEmpty {
                            Text(L("No sections in this file", "本文件暂无章节")).font(.caption).foregroundStyle(Color.muted)
                                .padding(.leading, 9).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(Array(studio.headings.enumerated()), id: \.element.id) { i, heading in
                            Button { studio.editor.reveal(heading.range) } label: {
                                HStack(spacing: 7) {
                                    Text(String(i + 1)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.muted)
                                        .frame(width: 15)
                                    Text(heading.title).font(.system(size: 12)).lineLimit(1)
                                    Spacer(minLength: 0)
                                }.padding(.leading, CGFloat(heading.depth) * 11 + 7).padding(.trailing, 4).frame(height: 27)
                            }.buttonStyle(SoftButton(tone: .ink))
                        }
                    }.padding(.horizontal, 8)
                }.frame(height: min(194, max(60, CGFloat(studio.headings.count) * 29 + 15)))
            }
        }.background(Color.rail)
            .onChange(of:studio.main) { _, _ in renamingPDF = nil }
    }

    private func caption(_ name: String) -> some View {
        Text(name).font(.system(size: 11.5, weight: .semibold)).tracking(0.4).foregroundStyle(Color.muted)
    }

    private func fileRow(_ item: ProjectItem) -> some View {
        let selected = (studio.assetPreview?.url ?? studio.file) == item.url
        let isPDF = !item.folder && item.url.pathExtension.lowercased() == "pdf"
        let open = !studio.collapsed.contains(item.url)
        let link = item.folder ? nil : monitor.links.first { studio.root.appendingPathComponent($0.path) == item.url }
        let editing = (link != nil || isPDF) && hoverURL == item.url
        return HStack(spacing: 1) {
            fileButton(item, selected: selected, open: open, link: link)
            if editing && isPDF {
                Tool("pencil", L("Rename PDF and update LaTeX references", "重命名 PDF 并更新 LaTeX 引用"), size: 22) { renamingPDF = item.url }
                    .disabled(studio.importing || studio.openingFigure != nil)
            }
            if let link, editing {
                Button { studio.editFigure(path: link.path) } label: {
                    Text(L("Edit", "编辑")).font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 6).frame(height: 22)
                        .background(Color.ppt.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(SoftButton(tone: .ppt))
                    .accessibilityLabel(L("Edit ", "编辑 ") + item.url.lastPathComponent)
                    .help(L("Open the linked slide in \(link.slide.title) and resume syncing", "打开 \(link.slide.title) 中关联的幻灯片并恢复同步"))
                    .disabled(studio.openingFigure != nil || studio.importing)
                    .transition(.opacity)
            }
        }.contentShape(Rectangle())
            .onHover { inside in
                if inside, link != nil || isPDF { hoverURL = item.url }
                else if hoverURL == item.url { hoverURL = nil }
            }.animation(.easeOut(duration: 0.11), value: editing)
    }

    private func fileButton(_ item: ProjectItem, selected: Bool, open: Bool, link: FigureLink?) -> some View {
        Button { studio.show(item) } label: {
            HStack(spacing: 7) {
                if item.folder {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.muted).rotationEffect(.degrees(open ? 90 : 0))
                        .animation(.snappy(duration: 0.2), value: open)
                } else { Color.clear.frame(width: 6) }
                fileSymbol(item, selected: selected)
                Text(item.url.lastPathComponent).font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if item.url == studio.main {
                    Image(systemName: "pin.fill").font(.system(size: 10))
                        .foregroundStyle(Color.folio.opacity(0.72)).help(L("Main Document", "主文稿"))
                }
            }.padding(.leading, 5 + CGFloat(item.depth) * 12).padding(.trailing, 8).frame(height: 31)
        }.buttonStyle(SoftButton(tone: .ink, selected: selected, rounded: 7))
            .help(SidebarPath.relative(item.url, to: studio.root) ?? item.url.lastPathComponent)
            .contextMenu { itemActions(item, link: link) }
    }

    @ViewBuilder
    private func newItems(in folder: URL, prefix: String = "") -> some View {
        Button(prefix + L("New File…", "新建文件…"), systemImage: "doc.badge.plus") { studio.addFile(in: folder) }
        Button(prefix + L("New Folder…", "新建文件夹…"), systemImage: "folder.badge.plus") { studio.promptName(.folder, in: folder) }
    }

    @ViewBuilder
    private func itemActions(_ item: ProjectItem, link: FigureLink?) -> some View {
        let parent = item.url.deletingLastPathComponent()
        let isMain = item.url == studio.main
        if let link {
            Button(L("Edit in PowerPoint", "在 PowerPoint 中编辑"), systemImage: "pencil") { studio.editFigure(path: link.path) }
            Button(L("Adjust Crop…", "调整裁切范围…"), systemImage: "crop") { studio.cropFigure(path: link.path) }
            Button(L("Relink Presentation…", "重新链接演示文稿…"), systemImage: "link") { studio.chooseAsset(relinking: link) }
            Button(L("Reveal Figure in Source", "定位插图代码"), systemImage: "scope") { studio.locateLink(link) }
            Divider()
        }
        if !item.folder && item.depth == 0 && item.url.pathExtension.lowercased() == "tex" && !isMain {
            Button(L("Set as Main Document", "设为主文稿"), systemImage: "pin") {
                studio.attempt { try studio.openMain(item.url, live: studio.autoCompile, editOnly: studio.editOnly) }
            }
            Divider()
        }
        newItems(in: item.folder ? item.url : parent, prefix: item.folder ? L("", "在此") : L("", "同级"))
        Divider()
        Button(L("Rename…", "重命名…"), systemImage: "pencil") {
            if !item.folder && item.url.pathExtension.lowercased() == "pdf" { renamingPDF = item.url }
            else { studio.promptName(.rename(item), in: parent) }
        }
        Button(L("Duplicate", "制作副本"), systemImage: "plus.square.on.square") { studio.attempt { try studio.duplicateItem(item) } }
        Button(L("Move to Folder…", "移到文件夹…"), systemImage: "folder") { studio.promptMove(item) }.disabled(isMain)
        Divider()
        Button(L("Copy Relative Path", "复制相对路径"), systemImage: "doc.on.doc") { studio.copyItemPath(item) }
        Button(L("Copy Absolute Path", "复制绝对路径"), systemImage: "doc.on.clipboard") {
            studio.copyItemPath(item, format: .absolute)
        }
        Button(L("Show in Finder", "在访达中显示"), systemImage: "magnifyingglass") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        Button(L("Refresh Files", "刷新文件列表"), systemImage: "arrow.clockwise") { studio.refresh() }
        Divider()
        Button(L("Move to Trash…", "移到废纸篓…"), systemImage: "trash", role: .destructive) { studio.confirmTrash(item) }.disabled(isMain)
    }

    private func fileSymbol(_ item: ProjectItem, selected: Bool) -> some View {
        let ext = item.url.pathExtension.lowercased()
        let icon = ["tex": "doc.text", "bib": "books.vertical", "sty": "slider.horizontal.3",
                    "pdf": "doc.richtext", "cls": "curlybraces"][ext] ?? "photo"
        return Image(systemName: item.folder ? "folder.fill" : icon)
            .font(.system(size: 14, weight: .regular)).frame(width: 16)
            .foregroundStyle(item.folder ? Color(adaptive: 0x7DA6E0, dark: 0x89AFF3)
                             : selected ? Color.folio : ext == "pdf" ? Color.ppt : Color.muted)
    }
}

struct SourcePane: View {
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                Image(systemName: "doc.text").foregroundStyle(Color.folio)
                Text(studio.file.lastPathComponent).font(.system(size: 13, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle).padding(.leading, 4)
                if studio.dirty { Circle().fill(Color.folio).frame(width: 6, height: 6).padding(.leading, 4) }
                Spacer()
                Tool("photo.badge.plus", L("Insert Image or PowerPoint File  ⇧⌘I", "插入图片或 PowerPoint  ⇧⌘I")) { studio.chooseAsset() }
                    .disabled(studio.importing || studio.slideQuerying)
                Tool("magnifyingglass", L("Find and Replace  ⌘F", "查找和替换  ⌘F")) { studio.editor.find() }
                Menu {
                    Button(L("Increase Font Size    ⌘+", "放大字号    ⌘+")) { studio.zoomSource(.larger) }
                    Button(L("Decrease Font Size    ⌘−", "缩小字号    ⌘−")) { studio.zoomSource(.smaller) }
                    Button(L("Reset Font Size    ⌘0", "恢复默认字号    ⌘0")) { studio.zoomSource(.reset) }
                    Divider()
                    Button(L("Save a Copy…", "另存副本…")) { studio.saveCopy() }
                    Button(L("Reload from Disk", "从磁盘重新载入")) { studio.confirmReload() }
                } label: { Image(systemName: "textformat.size").frame(width: 24, height: 26) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(L("Editor Options", "编辑器选项"))
            }.frame(height: 41).padding(.leading, 16).padding(.trailing, 12)
            Hairline()
            if let message = studio.saveError {
                VStack(alignment: .leading, spacing: 5) {
                    Text(message).foregroundStyle(.red)
                    HStack {
                        Button(L("Save a Copy", "另存副本")) { studio.saveCopy() }
                        Button(L("Reload", "重新载入")) { studio.confirmReload() }
                    }
                }.font(.caption).padding(10)
            }
            SourceEditor(text: Binding(get: { studio.text }, set: { studio.edit($0) }),
                         selection: $studio.selection, file: studio.file, fontSize: studio.font, bridge: studio.editor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if studio.showAI {
                AssistantPane(studio: studio).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }.background(Color.sheet).clipped()
    }
}

struct PreviewPane: View {
    @ObservedObject var studio: Studio
    @ObservedObject var bridge: PreviewBridge
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Image(systemName: "doc.richtext").font(.system(size: 13)).foregroundStyle(Color.muted)
                Text(L("PDF Preview", "PDF 预览")).font(.system(size: 12, weight: .medium)).padding(.leading, 4)
                Spacer(minLength: 4)
                Tool("chevron.up", L("Previous Page", "上一页"), size: 22) { bridge.step(-1) }.disabled(bridge.page <= 1)
                Text("\(bridge.page) / \(studio.pdf?.pageCount ?? 0)").monospacedDigit().padding(.horizontal, 4)
                Tool("chevron.down", L("Next Page", "下一页"), size: 22) { bridge.step(1) }
                    .disabled(bridge.page >= studio.pdf?.pageCount ?? 0)
                Hairline(vertical: true).frame(height: 16).padding(.horizontal, 6)
                Tool("minus", L("Zoom Out  ⌘−", "缩小  ⌘−"), size: 23) { bridge.zoom(1/1.15) }
                Button("\(bridge.percent)%") { bridge.fit() }.buttonStyle(SoftButton(tone: .ink))
                    .monospacedDigit().frame(minWidth: 39).help(L("Fit Width  ⌘0", "适合宽度  ⌘0"))
                Tool("plus", L("Zoom In  ⌘+", "放大  ⌘+"), size: 23) { bridge.zoom(1.15) }
                Tool("arrow.left.and.right.square", L("Fit Width", "适合宽度")) { bridge.fit() }
            }.font(.system(size: 11.5)).lineLimit(1).frame(height: 41).padding(.horizontal, 13).background(Color.sheet)
            Hairline()
            if studio.buildError || (studio.previewStale && !studio.autoCompile && studio.pdf != nil) {
                HStack {
                    Image(systemName: "exclamationmark.triangle")
                    Text(studio.buildError ? L("Compile failed", "编译失败") : L("Preview out of date", "预览尚未更新"))
                    if studio.pdf != nil { Text(L("· Last successful PDF", "· 上次成功版本")) }
                    Spacer()
                    Button(studio.buildError ? (studio.showLog ? L("Hide Diagnostics", "收起诊断") : L("View Diagnostics", "查看诊断")) : L("Compile", "编译")) {
                        if studio.buildError { studio.toggleDiagnostics() } else { studio.compile() }
                    }
                }.font(.caption).padding(10).background(Color.orange.opacity(0.13))
            }
            if let document = studio.pdf {
                PaperPreview(document: document, bridge: bridge, proof: studio.localPreview)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .help(L("Double-click PDF text to jump to its source. Hold ⌘ and scroll to zoom.", "双击 PDF 文字定位源码。按住 ⌘ 滚动可缩放。"))
            } else {
                VStack(spacing: 12) {
                    if studio.compiling {
                        ProgressView().controlSize(.small)
                        Text(L("Compiling… The first run may download TeX packages.", "正在编译，首次使用可能需要下载宏包"))
                    } else {
                        Image(systemName: "doc.text.magnifyingglass").font(.title)
                        Text(studio.buildError ? L("See build diagnostics", "请查看编译诊断") : L("Your PDF will appear here after compilation", "编译后在这里查看 PDF"))
                        Button(L("Compile Document", "编译文稿")) { studio.compile() }
                    }
                }.font(.callout).foregroundStyle(Color.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.background(Color.cool).clipped()
    }
}
