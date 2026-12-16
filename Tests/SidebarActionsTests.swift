import AppKit
import SwiftUI

@MainActor
func runSidebarActionsTests() throws {
    let root = Portable.temp.appendingPathComponent("ArcTeX UI/论文", isDirectory: true)
    try checkSidebarClipboard(root: root)
    let file = ProjectItem(url: root.appendingPathComponent("章/实验.1.tex"), folder: false, depth: 1)
    let folder = ProjectItem(url: root.appendingPathComponent("章", isDirectory: true), folder: true, depth: 0)
    let image = ProjectItem(url: root.appendingPathComponent("figures/图.pdf"), folder: false, depth: 1)
    try check(SidebarPath.relative(file.url, to: root) == "章/实验.1.tex", "相对路径保留非 ASCII 字符")
    try check(SidebarPath.relative(root, to: root) == "", "项目根目录")
    try check(SidebarPath.relative(URL(fileURLWithPath: root.path + "附录/file"), to: root) == nil, "边界不能按字符串前缀判断")
    try check(SidebarPath.permits(root, root: root, moving: folder), "可返回根目录")
    try check(!SidebarPath.permits(file.url.deletingLastPathComponent(), root: root, moving: folder), "不能选择自己")
    try check(!SidebarPath.permits(folder.url.appendingPathComponent("二"), root: root, moving: folder), "禁止移动到自己的子目录")
    try check(!SidebarPath.permits(root.appendingPathComponent(".git"), root: root, moving: file), "不进入隐藏目录")
    let figures = ProjectItem(url: image.url.deletingLastPathComponent(), folder: true, depth: 0)
    let paths = ["figures/图.pdf", "figures/other.pdf", "figures-v2/3.pdf"]
    try check(SidebarPath.linkCount(image, root: root, paths: paths) == 1, "单个图片的关联")
    try check(SidebarPath.linkCount(figures, root: root, paths: paths) == 2, "图片目录不会误判同前缀相邻文件夹")
    try check(SidebarPath.linkCount(file, root: root, paths: paths) == 0, "章节改名不移除关联")
    let sources = ["章/实验.1.tex", "章/图/模型.tex", "绪论.tex"]
    try check(SidebarPath.linkCount(file, root: root, paths: paths, sources: sources) == 1, "删除章节提醒对应 PPT")
    try check(SidebarPath.linkCount(folder, root: root, paths: paths, sources: sources) == 2, "递归检测文件夹中的章节")
    try check(SidebarPath.linkCount(figures, root: root, paths: paths, sources: ["figures/paper.tex"]) == 2,
              "源文件和插图同目录时按链接去重")
    try check(SidebarName.file.completed("方法") == "方法.tex", "无扩展名默认 .tex")
    for name in ["paper.tex", "refs.bib", "local.sty", "custom.cls", "notes.txt"] {
        try check(SidebarName.file.completed(name) == name, "自定义文本文件扩展名")
    }
    let rename = SidebarName.rename(file)
    try check(rename.selection == NSRange(location: 0, length: "实验.1".utf16.count), "预选文件名保留后缀")
    try check(rename.completed("章节") == "章节.tex", "重命名保留扩展名")
    try check(SidebarName.rename(image).completed("方法") == "方法.pdf", "图片保留原格式")
    try check(SidebarName.rename(folder).completed("方法") == "方法", "目录不追加扩展名")
    for invalid in ["", " ", "../目录", "a/b", "a:b", ".hidden", "a\nb", "foo."] {
        try check(SidebarName.file.completed(invalid) == nil, "无效输入不得提交")
    }
    let panel = SidebarNamePanel(kind: .rename(image), location: "figures", links: 1)
    try check(panel.alert.informativeText.contains("PowerPoint") && panel.alert.informativeText.contains("crop") && panel.field.stringValue == "图.pdf", "PDF rename preserves slide links and cropping")
    try check(!panel.alert.buttons[0].isEnabled, "名称未改时禁用确认")
    panel.field.stringValue = "另一张图"
    panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    try check(panel.alert.buttons[0].isEnabled, "输入有效新名称后可提交")
    let trash = SidebarPath.trashAlert(for: figures, links: 2)
    try check(trash.buttons.first?.title == "Cancel" && trash.buttons.count == 2, "删除需明确确认")
    try check(trash.informativeText.contains("PowerPoint") && trash.informativeText.contains("all its contents"), "整目录和链接风险可见")
}

@MainActor
private func checkSidebarClipboard(root:URL) throws {
    let studio = Studio(remember:false)
    let clipboard = NSPasteboard.withUniqueName()
    defer { clipboard.releaseGlobally(); studio.stop() }
    studio.main = root.appendingPathComponent("main.tex")
    for (name, folder) in [("main.tex",false),("图 片",true),("图 片/实验 01 #2.pdf",false)] {
        let item = ProjectItem(url:root.appendingPathComponent(name,isDirectory:folder),folder:folder,depth:0)
        studio.copyItemPath(item,to:clipboard)
        try check(clipboard.string(forType:.string) == name,"保留原有复制相对路径功能")
        studio.copyItemPath(item,format:.absolute,to:clipboard)
        try check(studio.notice == "Copied absolute path", "Keep local paths out of confirmation banners")
        try check(clipboard.string(forType:.string) == root.path + "/" + name,
                  "复制完整的文件系统路径，保留中文、空格和特殊字符")
    }
    let previous = clipboard.changeCount
    let outside = ProjectItem(url:root.deletingLastPathComponent().appendingPathComponent("其他.tex"),folder:false,depth:0)
    studio.copyItemPath(outside,format:.absolute,to:clipboard)
    try check(clipboard.changeCount == previous,"已切换项目时不覆盖剪贴板")
}
