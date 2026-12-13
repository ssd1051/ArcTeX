import AppKit
import PDFKit

private func liveWindow(_ id: Int, _ path: String = "/tmp/中文 \"稿\".pptx") throws -> SlideWindow {
    let fields = ["edit", "1", "中文 \"稿\".pptx", path, "1", "3", String(id), "232"]
    let data = try JSONEncoder().encode([fields])
    guard let window = try Slides.parse(data).first else { throw SlideFailure.invalidResponse }
    return window
}

private func expectLiveError(_ label: String, _ operation: () throws -> Void) throws {
    do {
        try operation()
    } catch let error as LiveSlideFailure {
        try check(!error.localizedDescription.isEmpty, "Localized live link error")
        return
    } catch SlideFailure.countMismatch {
        return
    }
    try check(false, label)
}

private func testLinkRoundTrip() throws {
    let window = try liveWindow(276)
    let link = try SlideLink(window: window)
    try check(link.deckPath == window.deckPath && link.slideID == 276, "Link stores both identities")
    try check(link.initialPage == window.page && link.title == window.title, "Link display metadata")
    let restored = try JSONDecoder().decode(SlideLink.self, from: JSONEncoder().encode(link))
    try check(link == restored, "Link survives relaunch")
    for path in ["", "Presentation1", "missing value", "中文 \"稿\".pptx"] {
        try expectLiveError("Only saved presentations can be linked") {
            _ = try SlideLink(window: liveWindow(276, path))
        }
    }
    let invalid = #"{"deckPath":"/tmp/A.pptx","slideID":-1,"title":"A.pptx","initialPage":1}"#
    try expectLiveError("Persisted slide IDs validated") {
        _ = try JSONDecoder().decode(SlideLink.self, from: Data(invalid.utf8))
    }
    for path in ["Macintosh HD:Users:user:稿.pptx", "https://example.test/slides/A.pptx"] {
        let saved = try SlideLink(window: liveWindow(276, path))
        try check(saved.deckPath == path, "Preserve native file references")
    }
}

private func liveSamplePDF() throws -> Data {
    let bytes = NSMutableData()
    guard let output = CGDataConsumer(data: bytes as CFMutableData),
          let pdf = CGContext(consumer: output, mediaBox: nil, nil) else { throw SlideFailure.invalidPage }
    for width in [400, 500, 600] {
        var bounds = CGRect(x: 0, y: 0, width: width, height: 350)
        pdf.beginPage(mediaBox: &bounds)
        pdf.fill(CGRect(x: 0, y: 0, width: 45, height: 45))
        pdf.endPage()
    }
    pdf.closePDF()
    return bytes as Data
}

private func testLiveBatch() throws {
    let source = try liveSamplePDF()
    let directory = Portable.temp.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let a = try SlideLink(window: liveWindow(276))
    let b = try SlideLink(window: liveWindow(269))
    let missing = try SlideLink(window: liveWindow(320))
    let other = try SlideLink(window: liveWindow(269, "/tmp/project2/A.pptx"))
    let requests = [a, b, missing, b]
    var calls = 0
    let results = try LiveSlides.performExport(requests, base: directory) { args in
        calls += 1
        try check(args[0] == a.deckPath && args.dropFirst(2).contains("320"), "Stable identifiers as arguments")
        try source.write(to: URL(fileURLWithPath: args[1]))
        return Data("[269,270,276]".utf8)
    }
    try check(calls == 1 && results.count == 2 && results[missing] == nil, "One export per deck, omit missing")
    let widths = results.mapValues { PDFDocument(data: $0)?.page(at: 0)?.bounds(for: .mediaBox).width }
    try check(widths[a] == 600 && widths[b] == 400, "Follow slide ID after inserts regardless of current page")
    try expectLiveError("Do not mix decks") {
        _ = try LiveSlides.performExport([a, other], base: directory) { _ in throw SlideFailure.invalidPage }
    }
    for invalid in ["closed", "stale", "ambiguous", "garbage", "[276,276,269]", "[276]", "[0,1,2]"] {
        try expectLiveError("Reject invalid snapshots") {
            _ = try LiveSlides.performExport([a], base: directory) { args in
                try source.write(to: URL(fileURLWithPath: args[1]))
                return Data(invalid.utf8)
            }
        }
    }
    let removed = try LiveSlides.performExport([a], base: directory) { _ in Data("missing".utf8) }
    try check(removed.isEmpty, "Deletion leaves previous figure untouched")
    let children = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    try check(children.isEmpty, "Remove staged presentations after success and error")
}

@MainActor
private func compileLiveScript() throws {
    guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.Powerpoint") != nil else {
        return
    }
    var info: NSDictionary?
    let script = NSAppleScript(source: LiveSlides.script)
    try check(script?.compileAndReturnError(&info) == true, "Live script must compile \(String(describing: info))")
}

private func testLiveController() throws {
    // Execute the actual lookup algorithm with a fake host and no Office application commands.
    let stub = #"""
    property exported : false
    on hostCount()
        return 2
    end hostCount
    on deckAt(n)
        return n as integer
    end deckAt
    on identityOf(d)
        if d is 1 then return "/tmp/other/A.pptx"
        return "/tmp/live/A.pptx"
    end identityOf
    on identifiersOf(d)
        return {280, 301, 256}
    end identifiersOf
    on copyPDF(d, outputPath)
        if d is not 2 then error "wrong deck"
        set exported to true
    end copyPDF
    """#
    let script = LiveSlides.controller + "\n" + stub
    let args = ["/tmp/live/A.pptx", "/tmp/unused.pdf", "256"]
    let output = try Slides.invoke(script, arguments: args)
    let ids = try JSONDecoder().decode([Int].self, from: output)
    try check(ids == [280, 301, 256], "Locate non-frontmost deck by full name and return current IDs")
    let closed = try Slides.invoke(script, arguments: ["/tmp/LIVE/A.pptx", args[1], "256"])
    try check(String(decoding: closed, as: UTF8.self).hasPrefix("closed"), "Do not guess by file name or case")
    let duplicate = script.replacingOccurrences(of: "/tmp/other/A.pptx", with: args[0])
    let conflict = try Slides.invoke(duplicate, arguments: args)
    try check(String(decoding: conflict, as: UTF8.self).hasPrefix("ambiguous"), "Refuse duplicate full paths")
    let deleted = try Slides.invoke(script, arguments: [args[0], args[1], "512"])
    try check(String(decoding: deleted, as: UTF8.self).hasPrefix("missing"), "Deleted slide never exported")
    let reordered = script.replacingOccurrences(of: "return {280, 301, 256}",
        with: "if exported then return {301, 280, 256}\nreturn {280, 301, 256}")
    let stale = try Slides.invoke(reordered, arguments: args)
    try check(String(decoding: stale, as: UTF8.self).hasPrefix("stale"), "Reject reorder during PDF export")
}

func runLiveSlidesTests() async throws {
    try testLinkRoundTrip()
    try testLiveBatch()
    try await compileLiveScript()
    try await Slides.scheduled { try testLiveController() }
    let empty = try await LiveSlides.export([])
    try check(empty.isEmpty, "No PowerPoint call for empty batch")
}
