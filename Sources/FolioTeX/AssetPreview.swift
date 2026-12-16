import AppKit
import PDFKit
import Darwin
import SwiftUI

struct AssetPreview {
    struct Stamp: Equatable {
        let inode: ino_t
        let bytes: off_t
        let seconds: Int
        let nanos: Int

        init?(_ url: URL) {
            var metadata = stat()
            guard (try? Portable.requireLocal(url)) != nil, lstat(url.path,&metadata) == 0,
                  metadata.st_mode & S_IFMT == S_IFREG else { return nil }
            inode = metadata.st_ino
            bytes = metadata.st_size
            seconds = metadata.st_mtimespec.tv_sec
            nanos = metadata.st_mtimespec.tv_nsec
        }
    }

    let url: URL
    let document: PDFDocument?
    let stamp: Stamp?
    let error: String?
}

@MainActor extension Studio {
    var visiblePreview: PreviewBridge { assetPreview == nil ? preview : assetBridge }

    func previewAsset(_ url:URL) {
        guard let relative = SidebarPath.relative(url,to:root), !relative.isEmpty,
              Workspace.assets.contains(url.pathExtension.lowercased()) else {
            problem = L("Choose an image or PDF in this project.", "请选择项目内的图片或 PDF。")
            return
        }
        showPDF = true
        preferZoom(.preview)
        if assetPreview?.url == url && assetPreview?.error == nil {
            refreshAssetPreview()
        } else { loadAsset(url) }
    }

    func closeAssetPreview() {
        assetJob?.cancel()
        assetJob = nil
        assetPreview = nil
    }

    func refreshAssetPreview() {
        guard let current = assetPreview, current.stamp != AssetPreview.Stamp(current.url) else { return }
        loadAsset(current.url, retaining:current.document)
    }

    func followAssetMove(_ item:ProjectItem, to next:URL) {
        guard let current = assetPreview, current.url == item.url ||
                (item.folder && current.url.pathComponents.starts(with:item.url.pathComponents)) else { return }
        let suffix = current.url.pathComponents.dropFirst(item.url.pathComponents.count)
        let new = suffix.reduce(next) { $0.appendingPathComponent($1) }
        if assetJob == nil, let document = current.document, let stamp = current.stamp, AssetPreview.Stamp(new) == stamp {
            assetJob?.cancel()
            assetJob = nil
            assetPreview = AssetPreview(url:new,document:document,stamp:stamp,error:nil)
        } else { loadAsset(new) }
    }

    func loadAsset(_ url:URL, retaining previous:PDFDocument? = nil) {
        assetJob?.cancel()
        let folder = root
        let stamp = AssetPreview.Stamp(url)
        assetPreview = AssetPreview(url:url,document:previous,stamp:stamp,error:nil)
        assetJob = Task { [weak self] in
            do {
                let document = try await AssetLoader.load(url,root:folder)
                guard let self, !Task.isCancelled, self.root == folder, self.assetPreview?.url == url else { return }
                self.assetPreview = AssetPreview(url:url,document:document,stamp:stamp,error:nil)
                self.assetJob = nil
            } catch {
                guard let self, !Task.isCancelled, self.root == folder, self.assetPreview?.url == url else { return }
                self.assetPreview = AssetPreview(url:url,document:nil,stamp:stamp,error:error.localizedDescription)
                self.assetJob = nil
            }
        }
    }
}

struct AssetPreviewPane: View {
    @ObservedObject var studio: Studio
    @ObservedObject var bridge: PreviewBridge
    let asset: AssetPreview

    var body: some View {
        VStack(spacing:0) {
            header
            Hairline()
            if let document = asset.document {
                PaperPreview(document:document,bridge:bridge)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
                    .help(L("Hold ⌘ and scroll to zoom. Click Paper to return to the manuscript.", "⌘ 加滚轮缩放。点击左上角返回论文。"))
            } else if let message = asset.error {
                VStack(spacing:12) {
                    Image(systemName:"exclamationmark.triangle").font(.title2)
                    Text(L("Can’t Preview File", "无法预览此文件")).font(.headline).foregroundStyle(Color.ink)
                    Text(verbatim:message).font(.callout).multilineTextAlignment(.center).textSelection(.enabled)
                    Button(L("Reload", "重新载入")) { studio.loadAsset(asset.url) }
                }.foregroundStyle(Color.muted).padding(24).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ProgressView(L("Loading preview…", "正在载入预览")).controlSize(.small).frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }.background(Color.cool).clipped()
    }

    private var header: some View {
        HStack(spacing:3) {
            Button { studio.closeAssetPreview() } label: {
                Label(L("Paper", "论文"),systemImage:"chevron.left")
                    .font(.system(size:12,weight:.medium)).padding(.horizontal,6).frame(height:26)
            }.buttonStyle(SoftButton(tone:.folio)).fixedSize().help(L("Return to the paper at the same reading position", "返回论文预览，保留阅读位置"))
            Hairline(vertical:true).frame(height:15).padding(.horizontal,4)
            Text(verbatim:asset.url.lastPathComponent).font(.system(size:12,weight:.medium))
                .truncationMode(.middle).layoutPriority(-1).help(SidebarPath.relative(asset.url, to: studio.root) ?? asset.url.lastPathComponent)
            Spacer(minLength:0)
            if let document = asset.document {
                if document.pageCount > 1 {
                    Tool("chevron.up",L("Previous Page", "上一页"),size:22) { bridge.step(-1) }.disabled(bridge.page <= 1)
                    Text("\(bridge.page)/\(document.pageCount)").monospacedDigit().fixedSize()
                    Tool("chevron.down",L("Next Page", "下一页"),size:22) { bridge.step(1) }.disabled(bridge.page >= document.pageCount)
                }
                Tool("minus",L("Zoom Out  ⌘−", "缩小  ⌘−"),size:23) { bridge.zoom(1/1.15) }
                Button("\(bridge.percent)%") { bridge.fit() }
                    .buttonStyle(SoftButton(tone:.ink)).monospacedDigit().frame(minWidth:39).help(L("Fit Width  ⌘0", "适合宽度  ⌘0"))
                Tool("plus",L("Zoom In  ⌘+", "放大  ⌘+"),size:23) { bridge.zoom(1.15) }
            }
        }.font(.system(size:11.5)).lineLimit(1).frame(height:41)
            .padding(.horizontal,10).background(Color.sheet)
    }
}
