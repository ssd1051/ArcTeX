import Foundation

enum TransferAction: String, CaseIterable, Sendable {
    case skip, upload, download
}

struct TransferRow: Identifiable, Sendable {
    var id: String { path }
    let path: String
    let local: String?
    let remote: String?
    let conflict: Bool
    let suggested: TransferAction

    init(path: String, local: String?, remote: String?, prior: String?) {
        self.path = path
        self.local = local
        self.remote = remote
        if local == nil || remote == nil {
            conflict = prior != nil
            suggested = prior != nil ? .skip : (local == nil ? .download : .upload)
        } else if prior == local {
            conflict = false
            suggested = .download
        } else if prior == remote {
            conflict = false
            suggested = .upload
        } else {
            conflict = true
            suggested = .skip
        }
    }
}

struct TransferPlan: Sendable {
    let rows: [TransferRow]
    private let local: TransferTree
    private let remote: TransferTree
    private let base: URL
    private let manifest: URL?
    private let prior: [String: String]
    private let agreed: [String: String]
    private let entry: String

    init(root: URL, cloud: URL, main: URL, key: String, storage: URL? = nil) throws {
        let local = try TransferTree(root)
        let remote = try TransferTree(cloud)
        let base = (storage ?? Portable.support.appendingPathComponent("Sync", isDirectory: true))
            .standardizedFileURL
        let left = local.root.resolvingSymlinksInPath().pathComponents
        let right = remote.root.resolvingSymlinksInPath().pathComponents
        let records = base.resolvingSymlinksInPath().pathComponents
        guard !key.isEmpty, key.utf8.count <= 512, base.isFileURL,
              !left.starts(with: right), !right.starts(with: left),
              !records.starts(with: left), !records.starts(with: right),
              main.deletingLastPathComponent().standardizedFileURL.path == local.root.path
        else {
            throw UserIssue(L(
                "Choose separate folders for the local project and the sync copy.",
                "请选择独立的本地项目和同步目录。"
            ))
        }

        let source = local.root.path.precomposedStringWithCanonicalMapping + "\0" + key
        let record = base.appendingPathComponent(TransferTree.digest(Data(source.utf8)) + ".json")
        let manifest = key == "zip" ? nil : record
        let prior = try Self.baseline(manifest)
        let entry = main.lastPathComponent
        var identities = [String: String]()
        let lhs = try local.scan(main: entry, identities: &identities)
        let rhs = try remote.scan(main: entry, identities: &identities)
        let paths = Set(lhs.keys).union(rhs.keys).sorted()
        self.rows = paths.compactMap { path in
            guard lhs[path] != rhs[path] else { return nil }
            return TransferRow(path: path, local: lhs[path], remote: rhs[path], prior: prior[path])
        }
        self.local = local
        self.remote = remote
        self.base = base
        self.manifest = manifest
        self.prior = prior
        self.agreed = lhs.filter { rhs[$0.key] == $0.value }
        self.entry = entry
    }

    /// Only the disposable clone receives proposed uploads. Caller pushes the
    /// resulting path list without force, then invokes apply after a successful push.
    func stage(_ choices: [String: TransferAction]) throws -> [String] {
        let selected = try verified(choices, staged: false)
        let uploads = selected.filter { choices[$0.path] == .upload }
        for item in uploads {
            try Task.checkCancellation()
            let data = try checked(local, item.path, item.local)
            try remote.write(data, path: item.path, replacing: item.remote)
        }
        return uploads.map(\.path)
    }

    /// A failed push never reaches this step. Check both sides again before
    /// applying reviewed downloads. Never propagate deletions from either side.
    func apply(_ choices: [String: TransferAction]) throws -> URL? {
        let selected = try verified(choices, staged: true)
        let downloads = selected.filter { choices[$0.path] == .download }
        let backup = try prepareBackup(downloads)
        var installed: [TransferRow] = []
        do {
            for item in downloads {
                try Task.checkCancellation()
                let data = try checked(remote, item.path, item.remote)
                try local.write(data, path: item.path, replacing: item.local)
                installed.append(item)
            }
            if let manifest { try record(selected, choices, manifest) }
        } catch {
            try rollback(installed, backup: backup)
            throw error
        }
        return backup?.root
    }

    private func verified(_ choices: [String: TransferAction], staged: Bool) throws -> [TransferRow] {
        try Task.checkCancellation()
        let selected = rows.filter { (choices[$0.path] ?? .skip) != .skip }
        guard Set(choices.keys).isSubset(of: Set(rows.map(\.path))) else {
            throw UserIssue(L("The sync list is out of date. Compare the files again.", "同步列表已过期，请重新比较。"))
        }
        var identities = [String: String]()
        let here = try local.scan(main: entry, identities: &identities)
        let there = try remote.scan(main: entry, identities: &identities)
        for item in selected {
            let upload = choices[item.path] == .upload
            guard upload ? item.local != nil : item.remote != nil else {
                throw UserIssue(L("The source file for this sync direction is missing.", "所选方向的源文件不存在，不能同步。"))
            }
            let currentCloud = upload && staged ? item.local : item.remote
            guard here[item.path] == item.local, there[item.path] == currentCloud else {
                throw TransferTree.changed(item.path)
            }
        }
        for (name, value) in agreed where here[name] != value || there[name] != value {
            throw TransferTree.changed(name)
        }
        guard try Self.baseline(manifest) == prior else {
            throw UserIssue(L("Another window synced this project. Compare the files again.", "该项目已在其他窗口同步，请重新比较。"))
        }
        return selected
    }

    private func checked(_ tree: TransferTree, _ path: String, _ digest: String?) throws -> Data {
        let bytes = try tree.read(path)
        guard TransferTree.digest(bytes) == digest else { throw TransferTree.changed(path) }
        return bytes
    }

    private func prepareBackup(_ downloads: [TransferRow]) throws -> TransferTree? {
        let overwritten = downloads.filter { $0.local != nil }
        guard !overwritten.isEmpty else { return nil }
        let folder = base.appendingPathComponent("Backup-" + UUID().uuidString)
        try prepareStorage()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let backup = try TransferTree(folder)
        for row in overwritten {
            let bytes = try checked(local, row.path, row.local)
            try backup.write(bytes, path: row.path, replacing: nil)
        }
        return backup
    }

    private func rollback(_ installed: [TransferRow], backup: TransferTree?) throws {
        var failed: [String] = []
        for row in installed.reversed() {
            do {
                if let expected = row.local, let backup {
                    let old = try checked(backup, row.path, expected)
                    try local.write(old, path: row.path, replacing: row.remote)
                } else if let checksum = row.remote {
                    try local.removeNew(row.path, hash: checksum)
                }
            } catch { failed.append(row.path) }
        }
        if !failed.isEmpty {
            let files = failed.joined(separator: L(", ", "、"))
            let folder = backup?.root.path ?? base.path
            throw UserIssue(L(
                "These files changed during sync and could not be fully restored. \(files)\nFind the backup in \(folder).",
                "下列文件在同步期间发生变化，无法完全还原。\(files)\n备份目录 \(folder)"
            ))
        }
    }

    private func record(_ selected: [TransferRow], _ choices: [String: TransferAction], _ file: URL) throws {
        try prepareStorage()
        let differences = Set(rows.map(\.path))
        var next = prior.filter { differences.contains($0.key) }.merging(agreed) { _, new in new }
        for row in selected {
            next[row.path] = choices[row.path] == .upload ? row.local : row.remote
        }
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
    }

    private func prepareStorage() throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        _ = try TransferTree(base)
    }

    private static func baseline(_ file: URL?) throws -> [String: String] {
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let bytes = try TransferTree(file.deletingLastPathComponent()).read(file.lastPathComponent)
        guard bytes.count <= 8_388_608, let hashes = try? JSONDecoder().decode([String:String].self, from: bytes) else {
            throw UserIssue(L(
                "Could not read the local sync baseline. Check the sync records.",
                "本机同步基线无法读取。请检查同步记录。"
            ))
        }
        return hashes
    }
}
