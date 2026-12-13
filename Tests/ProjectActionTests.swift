import AppKit

@MainActor func runProjectActionTests() throws {
    let fm = FileManager.default
    let dir = Portable.temp.appendingPathComponent("ProjectActions-\(UUID())",isDirectory:true)
    let main = try Workspace.create(at:dir)
    let studio = Studio(remember:false)
    defer { studio.stop(); try? fm.removeItem(at:dir) }
    try studio.openMain(main,live:false,editOnly:false)
    func item(_ relative: String) throws -> ProjectItem {
        guard let hit = studio.items.first(where: { $0.url.path == dir.appendingPathComponent(relative).path }) else {
            throw CheckFailure(message:"侧栏缺少 \(relative)")
        }
        return hit
    }
    try studio.createProjectFolder("第一章", in:dir)
    try studio.createProjectFile("methods.tex",in:item("第一章").url)
    let old = try item("第一章/methods.tex")
    try check(studio.file == old.url,"新文件自动打开")
    studio.edit("有未保存内容")
    try studio.renameItem(old,to:"methods2.tex")
    let changed = try item("第一章/methods2.tex")
    try check(try Workspace.read(changed.url) == "有未保存内容" && studio.file == changed.url && !studio.dirty,"先保存再改名")
    try studio.renameItem(item("第一章"),to:"正文")
    let current = try item("正文/methods2.tex")
    try check(studio.file == current.url, "跟随父目录改名")
    try studio.moveItem(current,into:dir)
    let moved = try item("methods2.tex")
    try check(studio.file == moved.url, "跟随移动")
    try studio.duplicateItem(moved)
    try check(studio.items.filter { $0.url.pathExtension == "tex" }.count == 3,"制作副本")
    try studio.select(moved.url)
    try expectFailure { try studio.renameItem(moved,to:"main.tex") }
    try expectFailure { try studio.trashItem(item("main.tex")) }
    try expectFailure { try studio.moveItem(item("main.tex"),into:item("正文").url) }
    try studio.trashItem(moved)
    guard let deleted = studio.lastTrashed else { throw UserIssue("缺少恢复记录") }
    try check(try Workspace.read(deleted) == "有未保存内容" && studio.file == main,"删除当前文件后安全回主文件")
    try check(deleted.path.hasPrefix(Portable.trash.path+"/") && !fm.fileExists(atPath:moved.url.path),"只移入应用废纸篓")
    try studio.restoreLastTrash()
    try check(try Workspace.read(moved.url) == "有未保存内容", "恢复文件")
    try studio.renameItem(item("main.tex"),to:"paper.tex")
    try check(studio.main.lastPathComponent == "paper.tex" && studio.file == studio.main, "跟随主文件重命名")
    try studio.select(moved.url)
    let data = try Data(contentsOf:URL(fileURLWithPath:"Resources/Example/figures/prism.pdf"))
    let image = try Workspace.writeFigure(data,in:dir)
    studio.edit("\\includegraphics{\(image)}")
    try studio.flush()
    let slide = try SlideLink(deckPath:dir.appendingPathComponent("demo.pptx").path,slideID:567,title:"demo.pptx",initialPage:1)
    try studio.monitor.add(path:image,slide:slide,bytes:data,replacing:nil)
    try studio.renameItem(moved,to:"renamed.tex")
    try check(studio.monitor.links.first?.source == "renamed.tex","章节改名保留关联")
    try studio.trashItem(item("renamed.tex"))
    try check(studio.monitor.links.isEmpty,"移除章节的旧链接")
    try studio.restoreLastTrash()
    try check(studio.monitor.links.first?.source == "renamed.tex","恢复文件和链接")
    try studio.select(try item("renamed.tex").url)
    studio.edit("local")
    try Data("external".utf8).write(to:studio.file)
    try expectFailure { try studio.renameItem(item("renamed.tex"),to:"lost.tex") }
    try check(studio.dirty && studio.text == "local","外部冲突不丢失当前草稿")
}
