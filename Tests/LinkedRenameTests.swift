import Foundation

@MainActor
func runLinkedRenameTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("LinkedRename-\(UUID())", isDirectory:true)
    let main = try Workspace.create(at:root)
    let studio = Studio(remember:false)
    defer { studio.stop(); try? fm.removeItem(at:root) }
    let slide = try SlideLink(deckPath:root.appendingPathComponent("测试.pptx").path,
                              slideID:257, title:"测试.pptx", initialPage:2)
    let crop = try SlideCrop(CGRect(x:0.1,y:0.15,width:0.7,height:0.65))
    let original = try Data(contentsOf:URL(fileURLWithPath:"Resources/Example/figures/prism.pdf"))
    let bytes = try SlideCropEngine.apply(crop,to:original)
    let first = try Workspace.writeFigure(bytes,in:root)
    let row = "\\includegraphics[width=.4\\linewidth]{\(first)}\n"
    try Data((row + row).utf8).write(to:main)
    let store = LinkStore(root:root, storage:root.appendingPathComponent(".folio-test-links"))
    let cache = SlideOriginals(root:root, storage:root.appendingPathComponent(".folio-test-originals"))
    let link = try store.makeLink(path:first,source:main,slide:slide,data:bytes,crop:crop)
    try store.save([link])
    try cache.save(original,for:link)
    try studio.openMain(main,live:false)
    let monitor = studio.monitor
    try check(monitor.links.first?.paused == true, "仅编辑模式临时暂停")
    let image = ProjectItem(url:root.appendingPathComponent(first),folder:false,depth:1)
    studio.edit(row.replacingOccurrences(of:first,with:"./"+first) + row)
    try studio.flush()
    let renamed = "对比图 01.pdf"
    try studio.renameItem(image,to:renamed)
    let path = "figures/" + renamed
    guard let moved = monitor.links.first else { throw UserIssue("改名丢失 PPT 链接") }
    try check(moved.path == path && moved.paused && moved.crop == crop && moved.slide == slide &&
              moved.checksum == link.checksum && moved.source == link.source, "迁移原链接和临时暂停状态")
    try check(try store.load() == [moved.pausing(false)], "临时暂停不应被写成永久暂停")
    try check(try cache.read(moved) == original && store.currentData(moved) == bytes, "离线保留未裁切原页和输出")
    try check(FigureEdit.referencedPaths(in:studio.text) == [path,path],"绑定的图片改名统一为明确的项目相对路径")
    try check(studio.editor.linkedFigurePaths == [path] && store.isReferenced(moved),
              "源码和编辑栏按钮都指向新文件名")
    try check(!fm.fileExists(atPath:image.url.path), "旧文件名不再存在")
    try studio.openMain(main,live:false,editOnly:false)
    try check(monitor.links == [moved.pausing(false)], "重开后继续同步")
    try await verifyLinkedUpdate(studio,store:store,old:image.url,original:original)
    try verifyRefusal(studio,store:store)
}

@MainActor
private func verifyLinkedUpdate(_ studio:Studio, store:LinkStore, old:URL, original:Data) async throws {
    let monitor = studio.monitor
    let first = monitor.links[0]
    monitor.setUpdatePolicy(.manual)
    monitor.toggle(first)
    let current = ProjectItem(url:studio.root.appendingPathComponent(first.path),folder:false,depth:1)
    try studio.renameItem(current,to:"图 2-局部.pdf")
    let path = "figures/图 2-局部.pdf"
    guard let moved = monitor.links.first else { throw UserIssue("二次改名时丢失链接") }
    try check(try store.load() == [moved] && moved.paused && moved.path == path &&
              monitor.updatePolicy == .manual, "手动暂停和策略在第二次改名后保留")
    let offline = try await monitor.originalPage(for:moved)
    try check(offline == original, "重命名后仍能从原图重新裁切")
    let changed = try SlideCropEngine.apply(SlideCrop(CGRect(x:0,y:0,width:0.85,height:1)),to:original)
    monitor.fetch = { slides in
        try check(slides == [moved.slide], "保持演示稿和页面标识")
        return [moved.slide:changed]
    }
    monitor.toggle(moved)
    monitor.refreshNow()
    try await waitUntil { !monitor.syncing }
    guard let live = monitor.links.first else { throw UserIssue("刷新后链接缺失") }
    try check(try live.path == path && live.checksum != moved.checksum && live.crop == first.crop &&
              store.load() == [live], "更新结果和校验值写回新路径")
    try check(try PageFingerprint.digest(store.currentData(live)) ==
              PageFingerprint.digest(SlideCropEngine.apply(live.crop ?? .full,to:changed)), "在新文件上应用原裁切")
    try check(!FileManager.default.fileExists(atPath:old.path) &&
              !FileManager.default.fileExists(atPath:current.url.path), "同步不可重新创建任一旧文件")
    try studio.openMain(studio.main,live:false,editOnly:false)
    try check(monitor.links == [live], "刷新结果可重新载入")
    let expanded = try await monitor.originalPage(for:live)
    try check(expanded == changed, "改名后的最新原页仍可用于离线裁切")
}

@MainActor
private func verifyRefusal(_ studio:Studio, store:LinkStore) throws {
    let fm = FileManager.default
    let monitor = studio.monitor
    let link = monitor.links[0]
    let item = ProjectItem(url:studio.root.appendingPathComponent(link.path),folder:false,depth:1)
    let source = studio.text
    let untouched = try store.currentData(link)
    let fake = "figures/another.pdf"
    try untouched.write(to:studio.root.appendingPathComponent(fake))
    studio.edit(source.replacingOccurrences(of:link.path,with:fake))
    try studio.flush()
    try check(try monitor.links == [link] && store.currentData(link) == untouched,
              "手改源码不会重新指派或重命名已绑定的图片")
    try expectFailure {
        _ = try monitor.adjustProjectLinks(item,root:studio.root,destination:studio.root.appendingPathComponent(fake))
    }
    try expectFailure { _ = try store.makeLink(path:fake,source:studio.file,slide:link.slide,data:untouched) }
    try check(try store.load() == [link] && monitor.links == [link], "不能接管手工复制出来的同内容 PDF")
    studio.edit(source)
    try studio.flush()
    let external = Data("external".utf8)
    try external.write(to:item.url)
    try expectFailure { try studio.renameItem(item,to:"invalid.pdf") }
    try check(try fm.fileExists(atPath:item.url.path) && Data(contentsOf:item.url) == external &&
              store.load() == [link] && monitor.links == [link] && Workspace.read(studio.file) == source,
              "外部修改后重命名失败时保留图片、原链接和源码")
}
