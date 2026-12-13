import AppKit

extension LiveSlides {
    static func saveLinked(_ links: [SlideLink]) async throws {
        guard let first = links.first else { return }
        guard links.allSatisfy({ $0.deckPath == first.deckPath }) else { throw LiveSlideFailure.mixed }
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.microsoft.Powerpoint").isEmpty
        else { throw LiveSlideFailure.closed }
        try await Slides.scheduled {
            try requireLocalPresentation(first.deckPath)
            let ids = Set(links.map(\.slideID)).sorted().map(String.init)
            let response = try Slides.invoke(script, arguments: [first.deckPath, "save-linked"] + ids)
            try checkSave(response)
        }
    }

    static func requireLocalPresentation(_ identity: String) throws {
        guard let file = try DeckBridge.localFile(identity) else {
            throw UserIssue(L(
                "Cloud presentations cannot be autosaved here. You can still preview changes. Save a local copy to enable autosave.",
                "在线文稿未自动保存。仍可预览更改，请将演示文稿另存到本机以启用自动保存。"
            ))
        }
        do {
            try Portable.requireLocal(file)
            let actual = try DeckBridge.checkedFile(file)
            try Portable.requireLocal(actual)
        } catch is DeckBridgeError {
            throw UserIssue(L(
                "Could not find a readable local presentation to autosave. Link the local file again.",
                "未找到可读取的本地演示文稿，无法自动保存。请重新链接本地文件。"
            ))
        } catch {
            throw UserIssue(L(
                "ArcTeX cannot safely autosave this presentation. Link a local file without symbolic links to enable autosave.",
                "无法安全地自动保存演示文稿。请重新链接不含符号链接的本地文件。"
            ))
        }
    }

    static func checkSave(_ data: Data) throws {
        switch String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
        case "saved", "clean": return
        case "closed": throw LiveSlideFailure.closed
        case "missing": throw LiveSlideFailure.deleted
        case "ambiguous": throw LiveSlideFailure.ambiguous
        case "stale": throw LiveSlideFailure.stale
        case "read-only":
            throw UserIssue(L(
                "PowerPoint cannot autosave this read-only presentation.",
                "PowerPoint 文稿为只读，无法自动保存。"
            ))
        default:
            throw UserIssue(L(
                "PowerPoint did not confirm the save. Check the presentation in PowerPoint.",
                "PowerPoint 未确认写入，请检查文稿的保存状态。"
            ))
        }
    }
}
