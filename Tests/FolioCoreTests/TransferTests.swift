import Foundation

func runTransferTests() throws {
    let fm = FileManager.default
    let folder = Portable.temp.appendingPathComponent("Transfer-\(UUID())")
    defer { try? fm.removeItem(at: folder) }
    try transferOutputNames(TransferFixture(folder.appendingPathComponent("names")))
    let pair = try TransferFixture(folder)
    try transferComparison(pair)
    try transferConflicts(pair)
    try transferRaces(pair)
    try transferSafety(pair)
    try transferZIP(pair)
    try transferRollback(pair)
}

private struct TransferFixture {
    let root: URL, cloud: URL, storage: URL
    let fm = FileManager.default
    init(_ folder: URL) throws {
        root = folder.appendingPathComponent("论文 本地")
        cloud = folder.appendingPathComponent("remote")
        storage = folder.appendingPathComponent("meta")
        for url in [root, cloud] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
    func write(_ path: String, _ content: String, at directory: URL? = nil) throws {
        let file = (directory ?? root).appendingPathComponent(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: file, options: .atomic)
    }
    func read(_ path: String, at directory: URL? = nil) throws -> String {
        try String(contentsOf: (directory ?? root).appendingPathComponent(path), encoding: .utf8)
    }
    func plan(_ key: String = "project") throws -> TransferPlan {
        try TransferPlan(root: root, cloud: cloud, main: root.appendingPathComponent("main.tex"),
                         key: key, storage: storage)
    }
}

private func transferReject(_ name: String, _ block: () throws -> Void) throws {
    do { try block() } catch { return }
    throw CheckFailure(message: "未阻止\(name)")
}

private func transferOutputNames(_ f: TransferFixture) throws {
    let figures = ["main-ArcTeX-figure.pdf", "main-ArcTeX-assets/plot.pdf", "main-FolioTeX-notes.pdf",
                   "main-ArcTeX-01.pdf", "main-ArcTeX-10000.pdf", "figures/main-ArcTeX.pdf"]
    for path in figures { try f.write(path, "figure") }
    for path in ["main-ARCTEX-12.PDF", "main-FolioTeX-9999.pdf"] { try f.write(path, "output") }
    try check(try Set(f.plan().rows.map(\.path)) == Set(figures), "仅排除预览输出，保留前缀相同的插图")
}

private func transferComparison(_ f: TransferFixture) throws {
    for path in ["main.pdf", "main-FolioTeX.pdf", "main-FolioTeX-2.pdf",
                 "main-ArcTeX.pdf", "main-ArcTeX-2.pdf", ".git/config.tex",
                 ".hidden.tex", "private/notes.tex", "secrets.txt", "credentials.md", "backup.bak",
                 "build/discard.pdf", "cache/t.tex", "figures/.hidden.png", "notes.log", "test.pptx"] {
        try f.write(path, "private")
    }
    try f.write("chapters/intro.tex", "local")
    try f.write("images/图 1.pdf", "image")
    try f.write("main.tex", "remote", at: f.cloud)
    for dir in [f.root,f.cloud] { try f.write("refs.bib", "same", at: dir) }
    let plan = try f.plan()
    let chosen = Dictionary(uniqueKeysWithValues: plan.rows.map { ($0.id, $0.suggested) })
    try check(chosen == ["main.tex":.download,"images/图 1.pdf":.upload,"chapters/intro.tex":.upload], "首次差异与过滤")
    try check(try plan.stage(chosen) == ["chapters/intro.tex","images/图 1.pdf"], "仅暂存用户勾选的本地图")
    try check(try plan.apply(chosen) == nil, "首次下载没有旧文件")
    try check(try f.read("main.tex") == "remote", "下载主文件")
    try check(try f.read("images/图 1.pdf", at: f.cloud) == "image", "上传中文文件")
    try check(try f.plan().rows.isEmpty, "相同项目没有差异")
}

private func transferConflicts(_ f: TransferFixture) throws {
    try f.write("refs.bib", "cloud update", at:f.cloud)
    try f.write("main.tex", "local update")
    let plan = try f.plan()
    try check(plan.rows.first { $0.path == "refs.bib" }?.suggested == .download, "只改远端")
    try check(plan.rows.first { $0.path == "main.tex" }?.suggested == .upload, "只改本地")
    try check(try f.plan("other-project").rows.allSatisfy(\.conflict), "项目基线隔离")
    let choices: [String:TransferAction] = ["refs.bib":.download,"main.tex":.skip]
    try check(try plan.stage(choices).isEmpty, "没有上传内容")
    guard let backup = try plan.apply(choices) else { throw CheckFailure(message:"必须备份") }
    try check(try f.read("refs.bib",at:backup) == "same", "备份保留原文")
    try check(try f.read("refs.bib") == "cloud update", "下载新版本")
    try check(try f.plan().rows.first?.suggested == .upload, "跳过上传不改变基线")
    try f.write("main.tex","other",at:f.cloud)
    let conflict = try f.plan()
    try check(conflict.rows.first?.conflict == true && conflict.rows.first?.suggested == .skip, "双向改动冲突")
    _ = try conflict.stage(["main.tex":.upload])
    _ = try conflict.apply(["main.tex":.upload])
    try check(try f.read("main.tex",at:f.cloud) == "local update", "明确覆盖冲突")
    try f.fm.removeItem(at: f.cloud.appendingPathComponent("refs.bib"))
    let missing = try f.plan()
    try check(missing.rows.first?.suggested == .skip, "远端已删除不应自动重建")
    try transferReject("无效方向") { _ = try missing.stage(["refs.bib":.download]) }
    _ = try missing.stage(["refs.bib":.upload])
    _ = try missing.apply(["refs.bib":.upload])
}

private func transferRaces(_ f: TransferFixture) throws {
    try f.write("main.tex","modified")
    let current = try f.plan()
    try transferReject("无效路径") { _ = try current.stage(["../secret.tex":.upload]) }
    try transferReject("未暂存") { _ = try current.apply(["main.tex":.upload]) }
    try f.write("main.tex","changed again")
    try transferReject("上传前本地变化") { _ = try current.stage(["main.tex":.upload]) }
    let staged = try f.plan()
    _ = try staged.stage(["main.tex":.upload])
    try f.write("main.tex","changed since preview")
    try transferReject("应用前本地变化") { _ = try staged.apply(["main.tex":.upload]) }
    let download = try f.plan()
    try f.write("main.tex","remote changed",at:f.cloud)
    try transferReject("应用前云端变化") { _ = try download.apply(["main.tex":.download]) }
    try check(try f.read("main.tex") == "changed since preview","未覆盖外部更改")
}

private func transferSafety(_ f: TransferFixture) throws {
    let link = f.root.appendingPathComponent("unsafe.tex")
    try f.fm.createSymbolicLink(at:link,withDestinationURL:f.cloud.appendingPathComponent("main.tex"))
    try transferReject("符号链接") { _ = try f.plan() }
    try f.fm.removeItem(at:link)
    try f.fm.linkItem(at:f.root.appendingPathComponent("main.tex"),to:link)
    try transferReject("硬链接") { _ = try f.plan() }
    try f.fm.removeItem(at:link)
    let isolated = f.root.appendingPathComponent("Parts")
    try f.fm.createDirectory(at:isolated,withIntermediateDirectories:false)
    try f.write("parts/a.tex","case",at:f.cloud)
    try transferReject("大小写歧义") { _ = try f.plan() }
    try f.fm.removeItem(at:isolated)
    let plan = try f.plan()
    try f.fm.createSymbolicLink(at:f.root.appendingPathComponent("parts"),withDestinationURL:f.storage)
    try transferReject("竞态父目录链接") { _ = try plan.apply(["parts/a.tex":.download]) }
    try f.fm.removeItem(at:f.root.appendingPathComponent("parts"))
    try transferReject("重叠目录") {
        _ = try TransferPlan(root:f.root,cloud:f.root,main:f.root.appendingPathComponent("main.tex"),
                             key:"bad",storage:f.storage)
    }
}

private func transferZIP(_ f: TransferFixture) throws {
    let plan = try f.plan("zip")
    try check(plan.rows.first { $0.path == "main.tex" }?.conflict == true, "ZIP 不猜测在线基线")
    _ = try plan.apply(["parts/a.tex":.download])
    try check(try f.read("parts/a.tex") == "case", "ZIP 新增")
}

private func transferRollback(_ f: TransferFixture) throws {
    try f.write("z-version.tex", "preserve")
    try f.write("z-version.tex", "remote", at: f.cloud)
    try f.write("a-new.tex", "new", at: f.cloud)
    let plan = try f.plan()
    let blocked = f.storage.appendingPathComponent("blocked")
    try Data("not a directory".utf8).write(to:blocked)
    let unavailable = try TransferPlan(root:f.root,cloud:f.cloud,main:f.root.appendingPathComponent("main.tex"),
                                       key:"no-metadata",storage:blocked)
    try transferReject("无法记录同步状态时撤回本轮新增文件") {
        _ = try unavailable.apply(["a-new.tex":.download])
    }
    try check(!f.fm.fileExists(atPath:f.root.appendingPathComponent("a-new.tex").path), "不留下部分写入")
    _ = try plan.apply(["z-version.tex":.skip])
    try check(try f.read("z-version.tex") == "preserve", "忽略冲突时保护原文件")
}
