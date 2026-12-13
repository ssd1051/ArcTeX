import Foundation
import Darwin

/// A transport is bound to the private clone it created. Never run git against
/// the author's working tree or reuse an arbitrary repository supplied by a project.
struct OverleafGit: Sendable {
    private let session: OverleafGitSession

    init(id: String, token: String) throws {
        guard id.utf8.count == 24, id.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              !token.isEmpty, token.utf8.count <= 4096, token.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw OverleafGitError.invalid }
        session = OverleafGitSession(remote: "https://git.overleaf.com/\(id.lowercased())", token: token, local: false)
    }

    #if CHECK
    init(testRepository: URL, token: String) throws {
        guard testRepository.isFileURL else { throw OverleafGitError.invalid }
        session = OverleafGitSession(remote: testRepository.path, token: token, local: true)
    }
    #endif

    func download(to folder: URL) async throws -> String {
        try await session.download(to: folder)
    }

    func upload(from folder: URL, revision: String, paths: [String]) async throws {
        try await session.upload(from: folder, revision: revision, paths: paths)
    }
}

private actor OverleafGitSession {
    private struct Snapshot {
        let root: URL
        let config: Data
        let branch: String
        let revision: String
    }

    private let remote: String
    private let token: String
    private let local: Bool
    private var snapshot: Snapshot?
    private var working = false
    private let fm = FileManager.default

    init(remote: String, token: String, local: Bool) {
        self.remote = remote
        self.token = token
        self.local = local
    }

    private func git(_ args: [String], _ folder: URL, online: Bool = false) async throws -> Data {
        try await OverleafGitRunner.run(args, in: folder, token: online ? token : nil, local: local)
    }

    private func text(_ args: [String], _ folder: URL, online: Bool = false) async throws -> String {
        let data = try await git(args, folder, online: online)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    func download(to folder: URL) async throws -> String {
        guard !working else { throw OverleafGitError.busy }
        working = true
        defer { working = false }
        let root = try validatedRoot(folder)
        guard try fm.contentsOfDirectory(atPath: root.path).isEmpty else { throw OverleafGitError.temporary }
        let args = ["clone", "--quiet", "--no-local", "--no-checkout", "--no-tags",
                    "--single-branch", "--no-recurse-submodules", "--template=", "--", remote, "."]
        _ = try await git(args, root, online: true)
        let branch = try await text(["symbolic-ref", "--short", "HEAD"], root)
        guard ["main", "master"].contains(branch) else { throw OverleafGitError.branch }
        let revision = try await text(["rev-parse", "--verify", "HEAD^{commit}"], root)
        guard Self.validHash(revision) else { throw OverleafGitError.branch }
        let tree = try await git(["ls-tree", "-r", "-l", "-z", "--full-tree", revision], root)
        try Self.validateRemoteTree(tree)
        _ = try await git(["read-tree", revision], root)
        _ = try await git(["checkout-index", "--all"], root)
        snapshot = Snapshot(root: root, config: try config(root), branch: branch, revision: revision)
        return revision
    }

    func upload(from folder: URL, revision: String, paths: [String]) async throws {
        guard !working else { throw OverleafGitError.busy }
        working = true
        defer { working = false }
        let root = try validatedRoot(folder)
        guard let snapshot, snapshot.root == root, snapshot.revision == revision,
              try config(root) == snapshot.config else { throw OverleafGitError.changed }
        guard !paths.isEmpty else { return }
        try validateUploads(paths, root: root)
        guard try await text(["rev-parse", "--verify", "HEAD"], root) == revision else { throw OverleafGitError.changed }
        _ = try await git(["read-tree", revision], root)
        for start in stride(from: 0, to: paths.count, by: 64) {
            _ = try await git(["add", "--force", "--"] + paths[start..<min(paths.count, start + 64)], root)
        }
        let changed = try await git(["diff", "--cached", "--no-renames", "--name-only", "-z", revision], root)
        let actual = Set(changed.split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
        guard actual.isSubset(of: Set(paths)) else { throw OverleafGitError.unsafe }
        guard !actual.isEmpty else { return }
        let tree = try await text(["write-tree"], root)
        guard Self.validHash(tree) else { throw OverleafGitError.unsafe }
        try Self.validateRemoteTree(try await git(["ls-tree", "-r", "-l", "-z", "--full-tree", tree], root))
        let commit = try await text(["commit-tree", tree, "-p", revision, "-m", "docs: sync selected LaTeX files"], root)
        guard Self.validHash(commit) else { throw OverleafGitError.unsafe }
        try await publish(commit: commit, snapshot: snapshot)
        self.snapshot = nil
    }

    private func publish(commit: String, snapshot: Snapshot) async throws {
        let branch = "refs/heads/" + snapshot.branch
        let head = try await text(["ls-remote", "--symref", "--", remote, "HEAD", branch], snapshot.root, online: true)
        let refs = Set(head.split(separator: "\n").map(String.init))
        guard refs.contains(snapshot.revision + "\t" + branch),
              refs.contains(snapshot.revision + "\tHEAD") else { throw OverleafGitError.changed }
        // A collaborator can still change the tip between ls-remote and push.
        // A normal, non-forced push rejects a divergent or newer remote tip.
        _ = try await git(["push", "--quiet", "--no-verify", "--", remote, "\(commit):\(branch)"], snapshot.root, online: true)
    }

    private func validatedRoot(_ folder: URL) throws -> URL {
        guard folder.isFileURL, folder.path != "/",
              try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw OverleafGitError.temporary }
        return folder.standardizedFileURL
    }

    private func config(_ root: URL) throws -> Data {
        let git = root.appendingPathComponent(".git")
        let config = git.appendingPathComponent("config")
        guard try fm.attributesOfItem(atPath: git.path)[.type] as? FileAttributeType == .typeDirectory,
              try fm.attributesOfItem(atPath: config.path)[.type] as? FileAttributeType == .typeRegular else {
            throw OverleafGitError.unsafe
        }
        return try Data(contentsOf: config)
    }

    private static func validHash(_ hash: String) -> Bool {
        [40,64].contains(hash.utf8.count) && hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    }

    private static func components(_ path: String) throws -> [String] {
        let parts = path.components(separatedBy: "/")
        guard !path.isEmpty, path.utf8.count <= 2048, parts.count <= 64,
              !path.contains(":"), !path.contains("\\"),
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              parts.allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." && $0.lowercased() != ".git" })
        else { throw OverleafGitError.unsafe }
        return parts
    }

    private func validateUploads(_ paths: [String], root: URL) throws {
        guard paths.count <= 5000, Set(paths).count == paths.count else { throw OverleafGitError.unsafe }
        for path in paths {
            let parts = try Self.components(path)
            var url = root
            for (index, part) in parts.enumerated() {
                url.appendPathComponent(part, isDirectory: false)
                let attributes = try fm.attributesOfItem(atPath: url.path)
                let last = index == parts.count - 1
                guard attributes[.type] as? FileAttributeType == (last ? .typeRegular : .typeDirectory) else {
                    throw OverleafGitError.unsafe
                }
                if last, (attributes[.referenceCount] as? NSNumber)?.intValue != 1 { throw OverleafGitError.unsafe }
            }
        }
    }

    private static func validateRemoteTree(_ tree: Data) throws {
        var bytes = 0
        var names = Set<String>()
        for entry in tree.split(separator: 0) {
            guard let row = String(data: entry, encoding: .utf8), let tab = row.firstIndex(of: "\t") else {
                throw OverleafGitError.unsafe
            }
            let metadata = row[..<tab].split(separator: " ")
            let path = String(row[row.index(after: tab)...])
            _ = try components(path)
            guard metadata.count == 4, metadata[1] == "blob", ["100644","100755"].contains(metadata[0]),
                  let length = Int(metadata[3]), (0...100_000_000).contains(length),
                  names.insert(path.lowercased()).inserted, names.count <= 5000
            else { throw OverleafGitError.unsafe }
            bytes += length
            guard bytes <= 500_000_000 else { throw OverleafGitError.unsafe }
        }
    }
}
