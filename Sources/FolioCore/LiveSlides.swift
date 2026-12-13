import AppKit
import PDFKit

struct SlideLink: Codable, Hashable, Sendable {
    let deckPath: String
    let slideID: Int
    let title: String
    let initialPage: Int

    init(window: SlideWindow) throws {
        try self.init(deckPath: window.deckPath, slideID: window.slideID,
                      title: window.title, initialPage: window.page)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(deckPath: values.decode(String.self, forKey: .deckPath),
                      slideID: values.decode(Int.self, forKey: .slideID),
                      title: values.decode(String.self, forKey: .title),
                      initialPage: values.decode(Int.self, forKey: .initialPage))
    }

    init(deckPath: String, slideID: Int, title: String, initialPage: Int) throws {
        guard !deckPath.utf8.contains(0), deckPath != title, SlideLink.savedPath(deckPath) else {
            throw LiveSlideFailure.unsaved
        }
        guard slideID > 0, slideID <= Int32.max, initialPage > 0, !title.isEmpty else {
            throw LiveSlideFailure.invalid
        }
        self.deckPath = deckPath
        self.slideID = slideID
        self.title = title
        self.initialPage = initialPage
    }

    private static func savedPath(_ value: String) -> Bool {
        // Preserve PowerPoint's spelling. Its full name may be POSIX, HFS or a OneDrive URL.
        if value.hasPrefix("/") { return value.count > 1 && !value.hasSuffix("/") }
        if let url = URL(string: value), ["https", "file"].contains(url.scheme?.lowercased()) {
            return !url.lastPathComponent.isEmpty && (url.isFileURL || url.host != nil)
        }
        return value.split(separator: ":", omittingEmptySubsequences: true).count >= 3
    }
}

enum LiveSlideFailure: LocalizedError {
    case unsaved, closed, deleted, ambiguous, stale, mixed, invalid

    var errorDescription: String? {
        switch self {
        case .unsaved:
            return L(
                "Save the presentation in PowerPoint before linking this figure.",
                "请先在 PowerPoint 中保存演示文稿，再关联这张图。"
            )
        case .closed:
            return L(
                "Open the linked presentation in PowerPoint. If you renamed or moved it, link it again.",
                "请在 PowerPoint 中打开关联的演示文稿。改名或移动后需要重新关联。"
            )
        case .deleted:
            return L(
                "The linked slide is missing from the presentation. Choose a slide again.",
                "演示文稿中找不到关联的幻灯片，请重新选择。"
            )
        case .ambiguous:
            return L(
                "Several presentations share this path. Close the extra copies and try again.",
                "发现多个路径相同的演示文稿，请关闭多余的副本后重试。"
            )
        case .stale:
            return L(
                "The presentation or slide order changed during export. Try again.",
                "导出时演示文稿或幻灯片顺序发生了变化，请稍后重试。"
            )
        case .mixed: return L("Update linked figures one presentation at a time.", "请按演示文稿分别更新关联的图片。")
        case .invalid: return L("The slide identifier is invalid. ArcTeX kept the original figure.", "幻灯片标识无效，已保留原图。")
        }
    }
}

enum LiveSlides {
    static func export(_ link: SlideLink) async throws -> Data {
        guard let result = try await export([link])[link] else { throw LiveSlideFailure.deleted }
        return result
    }

    static func export(_ links: [SlideLink]) async throws -> [SlideLink: Data] {
        guard !links.isEmpty else { return [:] }
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.microsoft.Powerpoint").isEmpty
        else { throw LiveSlideFailure.closed }
        return try await Slides.scheduled {
            let base = Slides.stagingBase
            return try performExport(links, base: base) { try Slides.invoke(script, arguments: $0) }
        }
    }

    static func performExport(
        _ links: [SlideLink], base: URL, run: ([String]) throws -> Data
    ) throws -> [SlideLink: Data] {
        guard let first = links.first else { return [:] }
        guard links.allSatisfy({ $0.deckPath == first.deckPath }) else { throw LiveSlideFailure.mixed }
        return try Slides.withExportFile(base: base) { file in
            let requested = Set(links.map(\.slideID)).sorted().map(String.init)
            let status = try run([first.deckPath, file.path] + requested)
            let order = try orderedIDs(status)
            guard !order.isEmpty else { return [:] }
            let pdf = try Slides.exportedPDF(file, count: order.count)
            let pages = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0 + 1) })
            let entries = try Set(links).compactMap { link -> (SlideLink, Data)? in
                guard let page = pages[link.slideID] else { return nil }
                return (link, try Slides.singlePage(pdf, page: page))
            }
            return Dictionary(uniqueKeysWithValues: entries)
        }
    }

    static func orderedIDs(_ data: Data) throws -> [Int] {
        switch String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
        case "closed": throw LiveSlideFailure.closed
        case "ambiguous": throw LiveSlideFailure.ambiguous
        case "stale": throw LiveSlideFailure.stale
        case "missing": return []
        default:
            guard let ids = try? JSONDecoder().decode([Int].self, from: data),
                  !ids.isEmpty, ids.allSatisfy({ $0 > 0 && $0 <= Int32.max }),
                  Set(ids).count == ids.count else { throw LiveSlideFailure.invalid }
            return ids
        }
    }
}
