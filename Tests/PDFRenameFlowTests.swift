import AppKit
import PDFKit
import SwiftUI

@MainActor func runPDFRenameFlowTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("Rename-\(UUID())",isDirectory:true)
    let main = try Workspace.create(at:root)
    let chapter = root.appendingPathComponent("sections/图.tex")
    let studio = Studio(remember:false)
    defer { studio.stop(); try? fm.removeItem(at:root) }
    try fm.createDirectory(at:chapter.deletingLastPathComponent(),withIntermediateDirectories:false)
    let pdf = try Data(contentsOf:URL(fileURLWithPath:"Resources/Example/figures/prism.pdf"))
    let path = try Workspace.writeFigure(pdf,in:root)
    let image = root.appendingPathComponent(path)
    let item = ProjectItem(url:image,folder:false,depth:1)
    let input = "\\includegraphics[width=.3\\linewidth]{\(path)}"
    let tail = " Text after."
    let original = "😀\n\(input) \(input)\(tail)"
    let document = "\\documentclass{article}\n\\usepackage{graphicx}\n\\begin{document}\n\(input)\n\\end{document}\n"
    try Data(original.utf8).write(to:chapter)
    try Data(document.utf8).write(to:main)
    let untouched = root.appendingPathComponent("description.md")
    try Data(input.utf8).write(to:untouched)
    try studio.openMain(main,active:chapter,live:false,editOnly:false)
    let host = NSHostingView(rootView:StudioView(studio:studio))
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1250,height:780),styleMask:[.titled],backing:.buffered,defer:false)
    window.contentView = host
    window.layoutIfNeeded()
    defer { window.orderOut(nil) }
    try await waitUntil { studio.editor.textView?.string == original }
    let slide = try SlideLink(deckPath:root.appendingPathComponent("Diagram.pptx").path,slideID:173,title:"Diagram.pptx",initialPage:2)
    try studio.monitor.add(path:path,slide:slide,bytes:pdf,replacing:nil)
    try check(PDFName.complete("双栏图 2",for:image) == "双栏图 2.pdf" &&
              PDFName.complete("V1.2.pdf",for:image) == "V1.2.pdf" && PDFName.complete("v1.2",for:image) == "v1.2.pdf",
              "文件树内改名默认保留 PDF 扩展名")
    for unsafe in ["", "../ab", ".abc", "hello%", "bad#name", "a{b}"] {
        try check(PDFName.complete(unsafe,for:image) == nil, "拒绝无效文件名")
    }
    let collision = root.appendingPathComponent("figures/exists.pdf")
    try pdf.write(to:collision)
    try expectFailure { try studio.renameItem(item,to:"exists.pdf") }
    try check(try Workspace.read(chapter) == original && studio.monitor.links.first?.path == path,"同名冲突不影响引用")
    let newPath = "figures/双栏图 2.pdf"
    let target = root.appendingPathComponent(newPath)
    let selection = (original as NSString).range(of:"Text after")
    studio.editor.reveal(selection)
    try await waitUntil { studio.selection == selection }
    try await performSidebarRename(studio,item:item,stem:"双栏图 2")
    let result = original.replacingOccurrences(of:path,with:newPath)
    try await waitUntil { studio.editor.textView?.string == result }
    try check(studio.text == result && studio.baseline == result && !studio.dirty,"活动编辑器与保存基准同步")
    try check(studio.selection == (result as NSString).range(of:"Text after"),"替换多次引用后仍选中原文")
    try check(try Workspace.read(chapter) == result && Workspace.read(main) == document.replacingOccurrences(of:path,with:newPath),
              "一次改名同步活动章节和主文件")
    try check(try !fm.fileExists(atPath:image.path) && Data(contentsOf:target) == pdf && Workspace.read(untouched) == input,
              "只改 PDF 和 LaTeX 引用")
    try check(studio.monitor.links.first?.path == newPath && studio.monitor.links.first?.slide == slide,
              "改名保留原幻灯片")
    let output = try await TeXEngine.compile(main:main,fast:true,cache:root.appendingPathComponent(".ref-cache"))
    try check(PDFDocument(data:output.pdf)?.pageCount == 1,"重命名为带中文和空格的图，Tectonic 仍能编译")
    studio.edit(result.replacingOccurrences(of:newPath,with:"figures/exists.pdf"))
    try studio.flush()
    try check(studio.monitor.links.first?.path == newPath && fm.fileExists(atPath:target.path) && fm.fileExists(atPath:collision.path),
              "在源码里换图不能改名或重绑")
    try testReferenceRollback(root:root,source:main,asset:target)
    try studio.select(main)
    let external = try Workspace.read(main) + "% EXTERNAL\n"
    try Data(external.utf8).write(to:main)
    try expectFailure { try studio.renameItem(ProjectItem(url:target,folder:false,depth:1),to:"do-not-overwrite.pdf") }
    try check(try Workspace.read(main) == external && fm.fileExists(atPath:target.path), "外部更改触发保护")
}

private func testReferenceRollback(root:URL,source:URL,asset:URL) throws {
    let before = try Workspace.read(source)
    let secondary = root.appendingPathComponent("copy.ltx")
    try Data(before.utf8).write(to:secondary)
    let to = asset.deletingLastPathComponent().appendingPathComponent("rollback.pdf")
    let plan = try PDFRenamePlan(main:source,from:asset,to:to,active:source,baseline:before)
    try check(plan.changes.count == 2,"应计划两个源文件变动")
    try expectFailure {
        try plan.apply {
            try check(try Workspace.read(source).contains("rollback.pdf"),"提交链接前已经保存引用")
            throw UserIssue("模拟链接保存失败")
        }
    }
    try check(try Workspace.read(source) == before && Workspace.read(secondary) == before,"关联写入失败时恢复各文件")
    try Data("changed externally".utf8).write(to:secondary)
    try expectFailure { try plan.apply {} }
    try check(try Workspace.read(source) == before && Workspace.read(secondary) == "changed externally","不覆盖外部写入")
}

@MainActor private func performSidebarRename(_ studio:Studio, item:ProjectItem, stem:String) async throws {
    var finished = false
    let form = PDFNameField(studio:studio,item:item) { finished = true }.frame(width:180)
    let host = NSHostingView(rootView:form)
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:180,height:34),styleMask:[.titled],backing:.buffered,defer:false)
    window.contentView = host
    window.layoutIfNeeded()
    defer { window.orderOut(nil) }
    try await Task.sleep(for:.milliseconds(150))
    func fieldIn(_ view:NSView) -> NSTextField? {
        if let field = view as? NSTextField { return field }
        for child in view.subviews { if let field = fieldIn(child) { return field } }
        return nil
    }
    guard let field = fieldIn(host), window.makeFirstResponder(field),
          let editor = field.currentEditor() as? NSTextView else { throw UserIssue("文件树改名框无法编辑") }
    editor.selectAll(nil)
    editor.insertText(stem,replacementRange:editor.selectedRange())
    editor.insertNewline(nil)
    try await waitUntil { finished || studio.problem != nil }
    try check(finished && studio.problem == nil,"确认后关闭行内改名框并保留 PDF 后缀")
}
