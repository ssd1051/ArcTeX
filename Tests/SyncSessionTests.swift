import AppKit
import SwiftUI

@MainActor func runSyncSessionTests() async throws {
    let environment = ExternalProcessHome.environment()
    try check(environment["HOME"] == Portable.home.path &&
              environment["CFFIXED_USER_HOME"] == Portable.home.path, "子进程使用独立用户目录")
    try check(environment["TMPDIR"] == Portable.temp.path + "/" &&
              environment["XDG_CACHE_HOME"] == Portable.home.appendingPathComponent("Library/Caches").path,
              "临时文件与缓存均写入独立目录")
    let id = String(repeating: "a", count: 24)
    for raw in [id, "https://www.overleaf.com/project/\(id)", "https://git@git.overleaf.com/\(id)"] {
        try check(try ProjectAddress.parse(raw) == id, "可识别 Overleaf 网址与项目 ID")
    }
    for value in ["", "file:///tmp/link", "https://user:custom@git.overleaf.com/\(id)",
                  "https://fake.com/project/\(id)", "https://git.overleaf.com/\(id)?foo=bar"] {
        try expectFailure { _ = try ProjectAddress.parse(value) }
    }
    let fm = FileManager.default
    let scratch = Portable.temp.appendingPathComponent("exchange-\(UUID())")
    defer { try? fm.removeItem(at: scratch) }
    try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
    let localDeck = scratch.appendingPathComponent("Test Slides.pptx")
    try Data().write(to: localDeck, options: .withoutOverwriting)
    try LiveSlides.requireLocalPresentation(localDeck.path)
    try LiveSlides.requireLocalPresentation(localDeck.absoluteString)
    try expectFailure { try LiveSlides.requireLocalPresentation("https://example.com/deck.pptx") }
    try expectFailure { try LiveSlides.requireLocalPresentation("/System/Library/missing.pptx") }
    let local = scratch.appendingPathComponent("test")
    let main = try Workspace.create(at: local)
    let original = try Data(contentsOf: main)
    let model = Studio(remember: false)
    try model.openMain(main, live: false)
    defer { model.stop() }
    let session = CloudSession()
    let host = NSHostingView(rootView: CloudPanel(studio:model, session:session))
    host.frame = NSRect(x:0,y:0,width:630,height:510)
    host.layoutSubtreeIfNeeded()
    try check(host.fittingSize.width > 350, "Overleaf 操作窗口布局")
    let archive = scratch.appendingPathComponent("archive.zip")
    try await session.compare(studio:model, source:.package)
    try check(session.rows.count == 1, "识别本地稿件")
    session.choose(.upload, path:"main.tex")
    try await session.commit(studio:model, destination:archive)
    try check(fm.fileExists(atPath:archive.path), "成功导出勾选的文件")
    let second = Data("local changes".utf8)
    try second.write(to:main)
    try model.reload()
    try await session.compare(studio:model, source:.archive(archive))
    try check(session.rows.first?.conflict == true && session.choices["main.tex"] == .skip, "冲突保护")
    session.choose(.download, path:"main.tex")
    try await session.commit(studio:model)
    try check(try Data(contentsOf:main) == original && model.text == String(decoding:original,as:UTF8.self), "下载后载入正文")
    guard let backup = session.backup else { throw UserIssue("无备份") }
    try check(try Data(contentsOf:backup.appendingPathComponent("main.tex")) == second, "可恢复被替换文件")
    session.reset()
}

@MainActor func runSyncRoundTrip() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("FolioRoundTrip-\(UUID())")
    let local = root.appendingPathComponent("A")
    let empty = root.appendingPathComponent("B")
    let seed = root.appendingPathComponent("sample")
    let bare = root.appendingPathComponent("cloud.git")
    defer { try? fm.removeItem(at: root) }
    for url in [root,local,empty,seed] { try fm.createDirectory(at:url,withIntermediateDirectories:false) }
    let preferencesFile = root.appendingPathComponent("session.json")
    let prefs = AppPreferences(file: preferencesFile)
    try gitFixture(root,["init","-q","--bare","-b","main",bare.path])
    try gitFixture(root,["init","-q","-b","main",seed.path])
    try Data("Remote".utf8).write(to:seed.appendingPathComponent("main.tex"))
    try gitFixture(seed,["add","main.tex"])
    try gitFixture(seed,["commit","-qm","seed"])
    try gitFixture(seed,["push","-q",bare.path,"HEAD"])
    let id = String(repeating:"f",count:24)
    let target = local.appendingPathComponent("main.tex")
    try Data("Local".utf8).write(to:target)
    let studio = Studio(remember:false)
    defer { studio.stop() }
    try studio.openMain(target,live:false)
    let session = CloudSession(preferences:prefs)
    let connection = CloudSource.git(id,try OverleafGit(testRepository:bare,token:UUID().uuidString))
    session.alternate = empty
    try await session.compare(studio:studio, source:connection)
    let keyA = CloudSession.addressKey(local)
    let keyB = CloudSession.addressKey(empty)
    try check(prefs.string(forKey:keyA) == nil && prefs.string(forKey:keyB) == nil, "只比较不保存项目关联")
    try check(session.down == 1 && session.up == 0, "空目录只选择远端文件")
    try await session.commit(studio:studio)
    try check(prefs.string(forKey:keyA) == nil && prefs.string(forKey:keyB) == id, "只关联下载目标")
    try check(AppPreferences(file: preferencesFile).string(forKey:keyB) == id, "项目关联可从偏好文件恢复")
    try check(studio.text == "Remote" && !studio.autoCompile, "新项目以仅编辑模式载入")
    session.close()
    studio.edit("Local revision")
    try await session.compare(studio:studio,source:connection)
    try check(session.up == 0 && session.rows.first?.suggested == .upload, "显式选择上传")
    session.chooseSuggested(clear:false)
    try check(session.up == 1, "可选上传")
    try await session.commit(studio:studio)
    try await session.compare(studio:studio,source:connection)
    try check(session.rows.isEmpty, "再次连接应无差异")
    try await session.commit(studio:studio)
    try check(try String(contentsOf:target,encoding:.utf8) == "Local", "未修改最初目录")
}
