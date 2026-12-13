import AppKit
import PDFKit

struct DeckSnapshot: Sendable {
    let slides: [SlideLink]
    let pdf: Data
}

enum DeckBridgeError: LocalizedError {
    case missingFile, invalidFile, noPowerPoint, loading, focus

    var errorDescription: String? {
        switch self {
        case .missingFile:
            return L(
                "The linked presentation is missing. Choose the file again or open the cloud copy in PowerPoint.",
                "找不到关联的演示文稿。请重新选择文件，或先在 PowerPoint 中打开云端原件。"
            )
        case .invalidFile: return L("Choose a local PowerPoint presentation.", "请选择本地 PowerPoint 演示文稿。")
        case .noPowerPoint:
            return L(
                "Install Microsoft PowerPoint for Mac and try again.",
                "请安装 Mac 版 Microsoft PowerPoint 后重试。"
            )
        case .loading:
            return L(
                "PowerPoint could not open the file. Check file permissions and look for a read-only or password prompt.",
                "PowerPoint 没有打开指定文件。请检查访问权限、只读或密码提示后重试。"
            )
        case .focus:
            return L(
                "Could not switch to this slide. Open the presentation in Normal view in PowerPoint.",
                "未能切换到这张幻灯片。请确认文稿在 PowerPoint 的普通编辑视图中打开。"
            )
        }
    }
}

enum DeckBridge {
    private static let appID = "com.microsoft.Powerpoint"

    static func load(_ file: URL) async throws -> DeckSnapshot {
        let local = try checkedFile(file)
        return try await withDocument(local) {
            try Slides.withExportFile(base: Slides.stagingBase) { temporary in
                let output = try Slides.invoke(script, arguments: ["load", temporary.path, local.path])
                let meta = try metadata(output)
                _ = try Slides.exportedPDF(temporary, count: meta.ids.count)
                return try snapshot(meta, data: Data(contentsOf: temporary))
            }
        }
    }

    static func focus(_ slide: SlideLink) async throws {
        let local = try await Slides.scheduled { try localFile(slide.deckPath).map(checkedFile) }
        // Launch Services also brings an existing document window to the front;
        // PowerPoint's "activate window" alone can select a different presentation.
        if let local { try await open(local, activate: true) }
        try await withDocument(local, opening: false) {
            let reply = try Slides.invoke(script, arguments: ["focus", String(slide.slideID), slide.deckPath])
            try checkFocus(reply)
        }
    }

    // Probe first: a second open event could interrupt a presentation with unsaved edits.
    private static func withDocument<T>(_ file: URL?, opening: Bool = true, action: @escaping () throws -> T) async throws -> T {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: appID).isEmpty {
            do { return try await Slides.scheduled(action) }
            catch LiveSlideFailure.closed { /* Only an absent document may trigger a launch. */ }
        }
        guard let file else { throw DeckBridgeError.missingFile }
        try Task.checkCancellation()
        if opening { try await open(file, activate: false) }
        for _ in 0..<30 {
            do { return try await Slides.scheduled(action) }
            catch LiveSlideFailure.closed { try await Task.sleep(for: .milliseconds(180)) }
        }
        throw DeckBridgeError.loading
    }

    @MainActor
    private static func open(_ file: URL, activate: Bool) async throws {
        try Portable.requireLocal(file)
        let workspace = NSWorkspace.shared
        guard let powerPoint = workspace.urlForApplication(withBundleIdentifier: appID) else {
            throw DeckBridgeError.noPowerPoint
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate
        _ = try await workspace.open([file], withApplicationAt: powerPoint, configuration: configuration)
    }

    static func checkedFile(_ file: URL) throws -> URL {
        guard file.isFileURL, file.host == nil || file.host == "" || file.host == "localhost",
              !file.path.utf8.contains(0) else { throw DeckBridgeError.invalidFile }
        let local = file.standardizedFileURL.resolvingSymlinksInPath()
        guard ["ppt", "pptx", "pptm", "pps", "ppsx", "ppsm"].contains(local.pathExtension.lowercased()),
              !local.lastPathComponent.hasPrefix("~$") else { throw DeckBridgeError.invalidFile }
        guard (try? local.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw DeckBridgeError.missingFile
        }
        guard FileManager.default.isReadableFile(atPath: local.path) else { throw DeckBridgeError.invalidFile }
        return local
    }

    static func localFile(_ identity: String) throws -> URL? {
        if identity.hasPrefix("/") { return URL(fileURLWithPath: identity) }
        if let url = URL(string: identity) {
            if url.isFileURL { return url }
            if url.scheme?.lowercased() == "https" { return nil }
        }
        guard !identity.contains("://"), identity.contains(":") else { throw DeckBridgeError.invalidFile }
        let script = "on run argv\nreturn POSIX path of (item 1 of argv)\nend run"
        let raw = try Slides.invoke(script, arguments: [identity], timeout: .seconds(4))
        let path = String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .newlines)
        guard path.hasPrefix("/") else { throw DeckBridgeError.missingFile }
        return URL(fileURLWithPath: path)
    }

    private static func status(_ data: Data) throws -> String {
        let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        switch value {
        case "closed": throw LiveSlideFailure.closed
        case "ambiguous": throw LiveSlideFailure.ambiguous
        case "stale": throw LiveSlideFailure.stale
        case "missing": throw LiveSlideFailure.deleted
        case "unfocused": throw DeckBridgeError.focus
        default: return value
        }
    }

    static func checkFocus(_ data: Data) throws {
        guard try status(data) == "ok" else { throw SlideFailure.invalidResponse }
    }

    private struct Metadata: Decodable {
        let path: String
        let title: String
        let ids: [Int]
    }

    private static func metadata(_ output: Data) throws -> Metadata {
        _ = try status(output)
        guard let result = try? JSONDecoder().decode(Metadata.self, from: output),
              !result.ids.isEmpty, Set(result.ids).count == result.ids.count else {
            throw SlideFailure.invalidResponse
        }
        return result
    }

    static func readSnapshot(_ output: Data, data: Data) throws -> DeckSnapshot {
        try snapshot(metadata(output), data: data)
    }

    private static func snapshot(_ meta: Metadata, data: Data) throws -> DeckSnapshot {
        guard let pdf = PDFDocument(data: data), !pdf.isLocked else { throw SlideFailure.invalidPage }
        guard pdf.pageCount == meta.ids.count else { throw SlideFailure.countMismatch }
        let slides = try meta.ids.enumerated().map { index, id in
            try SlideLink(deckPath: meta.path, slideID: id, title: meta.title, initialPage: index + 1)
        }
        return DeckSnapshot(slides: slides, pdf: data)
    }
}
