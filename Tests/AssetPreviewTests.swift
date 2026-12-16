import AppKit
import PDFKit
import SwiftUI

@MainActor func runAssetPreviewTests() async throws {
    let fm = FileManager.default
    let folder = Portable.temp.appendingPathComponent("Preview-\(UUID())",isDirectory:true)
    let main = try Workspace.create(at:folder)
    let studio = Studio(remember:false)
    defer { studio.stop(); try? fm.removeItem(at:folder) }
    let bytes = try Data(contentsOf:URL(fileURLWithPath:"Resources/Example/figures/prism.pdf"))
    let asset = folder.appendingPathComponent("scene.pdf")
    try bytes.write(to:asset)
    let item = ProjectItem(url:asset,folder:false,depth:0)
    let image = folder.appendingPathComponent("grid.png")
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:80,pixelsHigh:42,bitsPerSample:8,samplesPerPixel:4,
          hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
          let pixels = bitmap.bitmapData else { throw UserIssue("无法生成示例图") }
    for y in 0..<bitmap.pixelsHigh {
        for x in 0..<bitmap.pixelsWide {
            let offset = y * bitmap.bytesPerRow + 4 * x
            pixels[offset] = x < 40 ? 36 : 99
            pixels[offset + 1] = y < 21 ? 95 : 148
            pixels[offset + 2] = 208
            pixels[offset + 3] = 255
        }
    }
    guard let png = bitmap.representation(using:.png,properties:[:]) else { throw UserIssue("示例 PNG 编码失败") }
    try png.write(to:image)
    try studio.openMain(main,live:false,editOnly:false)
    let host = NSHostingView(rootView:StudioView(studio:studio))
    let window = ZoomWorkspaceWindow(contentRect:NSRect(x:0,y:0,width:1250,height:750),styleMask:[.titled],backing:.buffered,defer:false)
    window.studio = studio
    window.contentView = host
    window.layoutIfNeeded()
    defer { window.orderOut(nil) }
    let paper = PDFDocument()
    for _ in 1...4 { paper.insert(PDFPage(),at:paper.pageCount) }
    studio.pdf = paper
    studio.previewStale = false
    try await waitUntil { studio.preview.pdfView?.document === paper }
    studio.preview.zoom(1.5)
    studio.preview.step(2)
    let page = studio.preview.page
    let scale = studio.preview.pdfView!.scaleFactor
    let text = studio.text + "\n% draft"
    studio.edit(text)
    studio.show(item)
    try await waitUntil { studio.assetPreview?.document != nil && studio.visiblePreview.pdfView?.document === studio.assetPreview?.document }
    let reader = studio.visiblePreview
    try check(studio.pdf === paper && studio.file == main && studio.text == text && reader !== studio.preview,
              "预览图不替换正文、选区或编译结果")
    try check(reader.onDoubleClick == nil && studio.assetPreview?.url == asset,"图形不误触发正文双击映射")
    try await checkAssetZoom(window,studio)
    let old = studio.assetPreview?.document
    studio.refreshAssetPreview()
    try check(studio.assetPreview?.document === old, "未改变不刷新")
    let more = PDFDocument()
    more.insert(PDFPage(),at:0)
    more.insert(PDFPage(),at:1)
    guard let updated = more.dataRepresentation() else { throw UserIssue("构造多页示例失败") }
    try updated.write(to:asset,options:.atomic)
    studio.refreshAssetPreview()
    try check(studio.assetJob != nil, "改名与后台刷新同时发生")
    try studio.renameItem(item,to:"new.pdf")
    try await waitUntil { studio.assetPreview?.url.lastPathComponent == "new.pdf" && studio.assetPreview?.document?.pageCount == 2 }
    studio.show(ProjectItem(url:image,folder:false,depth:0))
    try await waitUntil { studio.assetPreview?.url == image && studio.assetPreview?.document != nil }
    try check(studio.assetPreview?.document?.pageCount == 1,"PNG 可以在预览区打开")
    guard let imagePage = studio.assetPreview?.document?.page(at:0),
          let data = imagePage.thumbnail(of:NSSize(width:80,height:42),for:.mediaBox).tiffRepresentation,
          let raster = NSBitmapImageRep(data:data),
          let color = raster.colorAt(x:raster.pixelsWide/4,y:raster.pixelsHigh/4)?.usingColorSpace(.deviceRGB)
    else { throw UserIssue("无法渲染图片预览") }
    try check(color.blueComponent > color.redComponent + 0.25, "检查实际预览图像素，避免出现空白预览")
    try capture(host,as:"asset-preview")
    studio.show(ProjectItem(url:main,folder:false,depth:0))
    try await waitUntil { studio.assetPreview == nil && studio.visiblePreview === studio.preview }
    try check(studio.preview.page == page && abs((studio.preview.pdfView?.scaleFactor ?? 0) - scale) < 0.01,"恢复论文页码与缩放")
    studio.showPDF = false
    studio.show(ProjectItem(url:image,folder:false,depth:0))
    try check(studio.showPDF,"预览区收起后单击图会打开预览")
    studio.closeAssetPreview()
    try await Task.sleep(for:.milliseconds(100))
    try check(studio.assetPreview == nil,"过期加载不能抢回面板")
    let missing = ProjectItem(url:folder.appendingPathComponent("deleted.pdf"),folder:false,depth:0)
    studio.show(missing)
    try await waitUntil { studio.assetPreview?.error != nil }
    try check(studio.pdf === paper && studio.text == text,"加载失败仍保留论文")
    studio.show(ProjectItem(url:image,folder:false,depth:0))
    try studio.trashItem(ProjectItem(url:image,folder:false,depth:0))
    try check(studio.assetPreview == nil,"删除正在预览的文件后回到正文")
    try studio.restoreLastTrash()
}

@MainActor private func checkAssetZoom(_ window:ZoomWorkspaceWindow,_ studio:Studio) async throws {
    window.layoutIfNeeded()
    try await Task.sleep(for:.milliseconds(75))
    guard let right = studio.visiblePreview.pdfView, let left = studio.editor.textView?.enclosingScrollView else {
        throw UserIssue("无法定位预览区和编辑区")
    }
    let rightCenter = right.convert(CGPoint(x:right.bounds.midX,y:right.bounds.midY),to:nil)
    let startScale = right.scaleFactor
    let font = studio.font
    try check(window.routeZoomWheel(at:rightCenter,delta:1,precise:false,flags:.command) &&
              right.scaleFactor > startScale && studio.font == font, "从文件栏打开的 PDF 单独可缩放")
    let newScale = right.scaleFactor
    let leftCenter = left.convert(CGPoint(x:left.bounds.midX,y:left.bounds.midY),to:nil)
    try check(window.routeZoomWheel(at:leftCenter,delta:1,precise:false,flags:.command) &&
              right.scaleFactor == newScale && studio.font == font + 1, "文件图预览期间仍可单独缩放编辑器")
    studio.zoomSource(.reset)
}
