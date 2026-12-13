import Foundation
import SwiftUI

enum ProjectAddress {
    static func parse(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = ["https://www.overleaf.com/project/", "https://overleaf.com/project/",
                       "https://git.overleaf.com/", "https://git@git.overleaf.com/"]
        let part = allowed.first(where: value.hasPrefix).map { String(value.dropFirst($0.count)) } ?? value
        let id = part.hasSuffix("/") ? String(part.dropLast()) : part
        guard id.utf8.count == 24, id.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { throw UserIssue(L("Paste an Overleaf project URL, Git URL or 24-character project ID. Leave tokens out of the URL.", "请粘贴 Overleaf 项目网址、Git 网址或 24 位项目 ID。网址中不要包含令牌。")) }
        return id.lowercased()
    }
}

enum CloudSource: Sendable {
    case git(String, OverleafGit)
    case archive(URL)
    case package
    var key: String {
        if case .git(let id, _) = self { return id }
        return "zip"
    }
    var online: Bool { if case .git = self { return true }; return false }
    var exporting: Bool { if case .package = self { return true }; return false }
}

private final class ExchangeDirectory: Sendable {
    let folder: URL
    init() throws {
        try Portable.requireLocal(Portable.temp)
        folder = Portable.temp.appendingPathComponent("Folio-Sync-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }
    deinit {
        do { try FileManager.default.removeItem(at: folder) }
        catch { NSLog(L("ArcTeX couldn’t remove its temporary sync folder.", "ArcTeX 临时同步目录未能清理。")) }
    }
}

private struct Exchange: Sendable {
    let directory: ExchangeDirectory
    let local: URL
    let originalRoot: URL
    let source: CloudSource
    let revision: String
    let plan: TransferPlan

    static func compare(root: URL, main: URL, original: URL, source: CloudSource, storage: URL?) async throws -> Exchange {
        let directory = try ExchangeDirectory()
        let revision: String
        switch source {
        case .git(_, let client):
            revision = try await client.download(to: directory.folder)
        case .archive(let file):
            try await OverleafZIP.unpack(file, to: directory.folder)
            revision = ""
        case .package: revision = ""
        }
        try Task.checkCancellation()
        let plan = try TransferPlan(root: root, cloud: directory.folder, main: main, key: source.key, storage: storage)
        return Exchange(directory: directory, local: root, originalRoot: original,
                        source: source, revision: revision, plan: plan)
    }

    func perform(_ choices: [String:TransferAction], output: URL?) async throws -> URL? {
        try Portable.requireLocal(local)
        let uploads = try plan.stage(choices)
        try Task.checkCancellation()
        switch source {
        case .git(_, let client):
            if !uploads.isEmpty {
                try await client.upload(from: directory.folder, revision: revision, paths: uploads)
                do { return try plan.apply(choices) }
                catch { throw UserIssue(L("Upload complete, but local sync failed. Compare again. \(error.localizedDescription)", "上传已完成，但本地同步未完成。请重新比较两端。\(error.localizedDescription)")) }
            }
        case .archive:
            guard uploads.isEmpty else { throw UserIssue(L("You can only import files from a ZIP.", "ZIP 导入只能下载文件。")) }
        case .package:
            guard let output, !uploads.isEmpty else { throw UserIssue(L("Choose files to export.", "请选择要导出的文件。")) }
            let temp = try ExchangeDirectory()
            let zip = temp.folder.appendingPathComponent("sources.zip")
            try await OverleafZIP.pack(uploads, from: directory.folder, to: zip)
            try Task.checkCancellation()
            try Portable.requireLocal(output)
            try Data(contentsOf: zip, options: .mappedIfSafe).write(to: output, options: .atomic)
            return nil
        }
        return try plan.apply(choices)
    }

    func preview(_ row: TransferRow, localSide: Bool) -> String {
        let base = localSide ? local : directory.folder
        guard (localSide ? row.local : row.remote) != nil else { return L("File missing on this side", "此端没有该文件") }
        guard Workspace.editable.contains((row.path as NSString).pathExtension.lowercased()) else {
            return L("Binary file. Check the name and transfer direction.", "二进制资源，请核对文件名和同步方向。")
        }
        guard let data = try? TransferTree(base).read(row.path), let string = String(data:data,encoding:.utf8)
        else { return L("Can’t preview this file. Compare again.", "无法预览此文件。请重新检查差异。") }
        return String(string.prefix(80_000))
    }
}

@MainActor final class CloudSession: ObservableObject {
    private let preferences: AppPreferences?
    init(preferences: AppPreferences? = nil) { self.preferences = preferences }

    @Published private(set) var rows = [TransferRow]()
    @Published private(set) var choices = [String: TransferAction]()
    @Published private(set) var reviewed = false
    @Published private(set) var result: String?
    @Published private(set) var backup: URL?
    @Published var message: String?
    @Published var busy = false
    @Published var address = ""
    @Published var token = ""
    @Published var alternate: URL?
    private var exchange: Exchange?
    var online: Bool { exchange?.source.online == true }
    var exporting: Bool { exchange?.source.exporting == true }
    var location: URL? { exchange?.local }
    var destinationName: String { online ? "Overleaf · \(exchange?.source.key ?? "")" : L("Source ZIP", "源码 ZIP") }
    var up: Int { choices.values.filter { $0 == .upload }.count }
    var down: Int { choices.values.filter { $0 == .download }.count }
    var canApply: Bool { reviewed && !busy && (up + down > 0 || (online && rows.isEmpty)) }

    func reset() {
        rows = []
        choices = [:]
        exchange = nil
        message = nil
        backup = nil
        reviewed = false
        result = nil
    }

    func close() {
        reset()
        token = ""
        address = ""
        alternate = nil
    }

    func compare(studio: Studio, source: CloudSource) async throws {
        reset()
        try studio.flush()
        let current = studio.root
        let folder = (source.exporting ? nil : alternate) ?? current
        try Portable.requireLocal(folder)
        if folder != current {
            guard try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                               options: .skipsHiddenFiles).isEmpty else {
                throw UserIssue(L("Choose an empty folder to download a new project.", "下载到新项目时，请选择一个空文件夹。"))
            }
        }
        let main = folder == current ? studio.main : folder.appendingPathComponent("main.tex")
        let storage = studio.remember
            ? Portable.support.appendingPathComponent("Sync", isDirectory: true)
            : current.deletingLastPathComponent().appendingPathComponent("temp-sync", isDirectory: true)
        try Portable.requireLocal(storage)
        let check = try await Exchange.compare(root: folder, main: main, original: current,
                                               source: source, storage: storage)
        try Task.checkCancellation()
        guard studio.root == current else { throw UserIssue(L("You switched projects. Compare again.", "项目已切换，请重新比较。")) }
        exchange = check
        rows = check.plan.rows.filter { source.online || source.exporting || $0.remote != nil }
        // Nothing is sent or replaced just by connecting an account.
        choices = Dictionary(uniqueKeysWithValues: rows.map { row in
            (row.path, row.remote != nil && row.local == nil && !row.conflict ? TransferAction.download : .skip)
        })
        reviewed = true
    }

    static func addressKey(_ root: URL) -> String {
        "overleafID." + TransferTree.digest(Data(root.standardizedFileURL.path.utf8))
    }

    func choose(_ action: TransferAction, path: String) {
        guard let row = rows.first(where: { $0.path == path }) else { return }
        if action == .upload && (row.local == nil || (!online && !exporting)) { return }
        if action == .download && (row.remote == nil || exporting) { return }
        choices[path] = action
    }

    func chooseSuggested(clear: Bool) {
        choices = Dictionary(uniqueKeysWithValues: rows.map { row in
            let direction: TransferAction = clear || row.conflict ? .skip : row.suggested
            return (row.path, direction == .upload && !online && !exporting ? .skip : direction)
        })
    }

    func preview(_ row: TransferRow, localSide: Bool) -> String {
        exchange?.preview(row, localSide:localSide) ?? ""
    }

    func commit(studio: Studio, destination: URL? = nil) async throws {
        guard let stage = exchange, stage.originalRoot == studio.root, !studio.dirty else {
            throw UserIssue(L("The document changed. Save it and compare again.", "当前文稿已经变化，请保存后重新比较。"))
        }
        let chosen = choices
        let uploaded = up, downloaded = down
        let newFolder = stage.local != studio.root
        guard uploaded + downloaded > 0 || (stage.source.online && rows.isEmpty) else {
            throw UserIssue(L("Choose files and a transfer direction.", "请选择文件和同步方向。"))
        }
        defer {
            exchange = nil
            reviewed = false
            token = ""
        }
        if stage.source.exporting {
            guard let destination, destination.isFileURL, destination.pathExtension.lowercased() == "zip" else {
                throw UserIssue(L("Choose where to save the ZIP.", "请选择 ZIP 的保存位置。"))
            }
        }
        if downloaded > 0, !newFolder {
            studio.buildJob?.cancel()
            studio.changeJob?.cancel()
            studio.clearLocalPreview()
            studio.compiling = false
        }
        let saved = try await stage.perform(chosen, output: destination)
        backup = saved
        if stage.source.online, studio.remember || preferences != nil {
            (preferences ?? .shared).set(stage.source.key, forKey: Self.addressKey(stage.local))
        }
        if stage.source.exporting {
            result = L("Files exported: \(uploaded). You can upload the ZIP to Overleaf.", "已导出 \(uploaded) 个文件。可在 Overleaf 网页中手动上传。")
            return
        }
        result = stage.source.online ? L("Uploaded \(uploaded) · Downloaded \(downloaded)", "已上传 \(uploaded) 个文件，下载 \(downloaded) 个文件。") : L("Files imported: \(downloaded).", "已导入 \(downloaded) 个文件。")
        guard downloaded > 0, studio.root == stage.originalRoot, !studio.dirty else { return }
        if newFolder {
            if let entry = try? Workspace.entry(for: stage.local) { try studio.openMain(entry, live: false) }
            else { result = L("Download complete. Choose the main file in the new folder.", "文件已下载。请在新目录内选择主文稿。") }
        } else {
            studio.refresh()
            let relative = studio.file.pathComponents.dropFirst(studio.root.pathComponents.count).joined(separator:"/")
            if chosen[relative] == .download { try studio.reload() }
            else {
                studio.previewStale = true
                if studio.autoCompile { studio.compile() }
            }
        }
    }
}
