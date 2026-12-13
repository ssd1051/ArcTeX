import Foundation

func runOverleafZIPTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("ZIP 论文 \(UUID())")
    try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: root) }
    let local = root.appendingPathComponent("from")
    let target = root.appendingPathComponent("to")
    let archive = root.appendingPathComponent("out.zip")
    for folder in [local, target, local.appendingPathComponent("章节")] {
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    }
    let paths = ["main.tex", "章节/内容 和符号$.tex", "a file.bib", "image.pdf"]
    for (n, relative) in (paths + ["private.tex", ".env"]).enumerated() {
        try Data(repeating: UInt8(n), count: n * 50_000).write(to: local.appendingPathComponent(relative))
    }
    try await OverleafZIP.pack(paths, from: local, to: archive)
    try await OverleafZIP.unpack(archive, to: target)
    let names = try fm.subpathsOfDirectory(atPath: target.path)
    try check(Set(names) == Set(paths + ["章节"]), "只归档选定文件，保留嵌套路径")
    for name in paths {
        try check(try Data(contentsOf: local.appendingPathComponent(name)) == Data(contentsOf: target.appendingPathComponent(name)),
                  "应该逐字节保留每个文件，包括空文件")
    }
    try await rejectArchive { try await OverleafZIP.unpack(archive, to: target) }
    let original = try Data(contentsOf: archive)
    try await rejectArchive { try await OverleafZIP.pack(["main.tex"], from: local, to: archive) }
    try check(try Data(contentsOf: archive) == original, "已存在的导出文件不能被覆盖")
    let link = local.appendingPathComponent("loop")
    try fm.createSymbolicLink(at: link, withDestinationURL: root)
    try fm.createSymbolicLink(at: local.appendingPathComponent("link.tex"), withDestinationURL: local.appendingPathComponent("main.tex"))
    try fm.linkItem(at: local.appendingPathComponent("private.tex"), to: local.appendingPathComponent("hard.tex"))
    for invalid in [[], ["../x"], ["/x"], [".env"], ["x\\y"], ["loop/out.zip"], ["link.tex"], ["hard.tex"],
                    ["missing.tex"], ["main.tex", "MAIN.tex"], ["main.tex", "main.tex"], ["章节"]] {
        let output = root.appendingPathComponent(UUID().uuidString)
        try await rejectArchive { try await OverleafZIP.pack(invalid, from: local, to: output) }
        try check(!fm.fileExists(atPath: output.path), "失败时不保留残缺 ZIP")
    }
    try await verifyBadZips(root: root, valid: original)
    try await verifyExternalZips(root: root, local: local)
}

private func rejectArchive(_ action: () async throws -> Void) async throws {
    do { try await action() } catch { return }
    throw CheckFailure(message: "应拒绝危险、损坏或相互冲突的压缩文件")
}

private func verifyBadZips(root: URL, valid: Data) async throws {
    let target = root.appendingPathComponent("empty")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
    let archive = root.appendingPathComponent("bad.zip")
    let name = Data("main.tex".utf8)
    var invalid = [Data(), Data("broken".utf8), Data(valid.dropLast(16))]
    for altered in ["../x.tex", "/abc.tex", "C:/x.tex", "aa\\x.tex"] {
        var bytes = valid
        while let range = bytes.range(of: name) { bytes.replaceSubrange(range, with: Data(altered.utf8)) }
        invalid.append(bytes)
    }
    guard let central = valid.range(of: Data([80,75,1,2])) else { throw CheckFailure(message: "缺失 ZIP 中央目录") }
    var massive = valid
    massive.replaceSubrange(central.lowerBound+24..<central.lowerBound+28, with: [0, 0, 0, 96])
    invalid.append(massive)
    for bad in invalid {
        try bad.write(to: archive)
        try await rejectArchive { try await OverleafZIP.unpack(archive, to: target) }
        try check(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty, "拒绝时不留下部分文件")
    }
}

private func verifyExternalZips(root: URL, local: URL) async throws {
    let fm = FileManager.default
    let target = root.appendingPathComponent("external")
    try fm.createDirectory(at: target, withIntermediateDirectories: false)
    for (file, args) in [("symlinks.zip", ["-y","link.tex"]), ("folder.zip", ["-r","章节"])] {
        let archive = root.appendingPathComponent(file)
        let task = Process()
        task.currentDirectoryURL = local
        task.environment = ExternalProcessHome.environment().merging(["PATH": "/usr/bin:/bin"]) { _, value in value }
        task.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        task.arguments = ["-q", args[0], archive.path, args[1]]
        try task.run()
        task.waitUntilExit()
        try check(task.terminationStatus == 0, "创建系统 ZIP 样例")
        if file == "symlinks.zip" {
            try await rejectArchive { try await OverleafZIP.unpack(archive, to: target) }
        } else {
            try await OverleafZIP.unpack(archive, to: target)
            try check(fm.fileExists(atPath: target.appendingPathComponent("章节/内容 和符号$.tex").path), "外部 ZIP 保留顶层文件夹")
        }
    }
}
