import Foundation
import CryptoKit

/// A cache entry contains only reference state. A preview is never reused
/// without processing the current source, bibliography and graphics again.
struct AuxiliaryCache {
    static let extensions = ["aux", "bbl", "out", "toc", "lof", "lot"]
    private let job: String
    private let directory: URL
    private let file: URL
    private let fm = FileManager.default
    private let limit = 4 * 1024 * 1024

    init(main: URL, binary: URL, source: String, cache: URL?) {
        job = main.deletingPathExtension().lastPathComponent
        let base = cache ?? TeXStorage.current.arcCache.appendingPathComponent("References-v1", isDirectory: true)
        directory = base
        let preamble = source.components(separatedBy: #"\begin{document}"#).first ?? source
        let compilerDate = (try? binary.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let key = [main.standardizedFileURL.path, binary.path, String(compilerDate?.timeIntervalSince1970 ?? 0), preamble]
            .joined(separator: "\0")
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        file = base.appendingPathComponent(digest + ".json")
    }

    private func paths(_ dir: URL) -> [(String, URL)] {
        Self.extensions.map { ($0, dir.appendingPathComponent(job + "." + $0)) }
    }

    private func valid(_ state: [String: Data]) -> Bool {
        guard let aux = state["aux"], !aux.isEmpty,
              state.keys.allSatisfy(Self.extensions.contains),
              state.values.reduce(0, { $0 + $1.count }) <= limit else { return false }
        // Nested \include files maintain independent auxiliary state.
        let text = String(decoding: aux, as: UTF8.self)
        return !text.contains(#"\@input{"#) && (!text.contains(#"\bibdata{"#) || state["bbl"] != nil)
    }

    func read() -> [String: Data]? {
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) < 2 * limit,
              let data = try? Data(contentsOf: file),
              let values = try? JSONDecoder().decode([String: Data].self, from: data), valid(values)
        else { return nil }
        return values
    }

    func collect(from dir: URL) throws -> [String: Data]? {
        let outputs = try fm.contentsOfDirectory(atPath: dir.path)
        let allowed = Set(paths(dir).map { $0.1.lastPathComponent } + [job + ".pdf", job + ".synctex.gz", job + ".synctex", "compiler.txt"])
        guard Set(outputs).isSubset(of: allowed) else { return nil }
        let entries: [(String, Data)] = try paths(dir).compactMap { ext, url in
            guard outputs.contains(url.lastPathComponent) else { return nil }
            let attr = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard attr.isRegularFile == true, attr.isSymbolicLink != true, (attr.fileSize ?? 0) <= limit
            else { throw UserIssue(L("This auxiliary file cannot be cached.", "辅助文件不适合缓存。")) }
            return (ext, try Data(contentsOf: url))
        }
        let values = Dictionary(uniqueKeysWithValues: entries)
        return valid(values) ? values : nil
    }

    func replaceInputs(in dir: URL, with state: [String: Data]) throws {
        for (ext, url) in paths(dir) {
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            if let bytes = state[ext] { try bytes.write(to: url, options: .withoutOverwriting) }
        }
    }

    func commit(_ values: [String: Data]) {
        guard valid(values), !Task.isCancelled else { return }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard (try directory.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { return }
            try JSONEncoder().encode(values).write(to: file, options: .atomic)
        } catch {
            NSLog("ArcTeX skipped the auxiliary cache (error %ld).", (error as NSError).code)
        }
    }
}
