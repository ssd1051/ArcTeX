import AppKit
import os
import Foundation
import PDFKit

private enum SlideTestError: Error { case invalidFixture }

private func sampleDeckPDF() throws -> Data {
    let bytes = NSMutableData()
    guard let destination = CGDataConsumer(data: bytes as CFMutableData),
          let context = CGContext(consumer: destination, mediaBox: nil, nil) else {
        throw SlideTestError.invalidFixture
    }
    for width in [400, 500, 600] {
        var box = CGRect(x: 0, y: 0, width: width, height: 360)
        context.beginPage(mediaBox: &box)
        context.setFillColor(gray: 0.3, alpha: 1)
        context.fill(CGRect(x: 12, y: 42, width: 100, height: 80))
        context.endPage()
    }
    context.closePDF()
    return bytes as Data
}

private func checkSlideError(_ label: String, _ operation: () throws -> Void) throws {
    do {
        try operation()
    } catch is SlideFailure {
        return
    }
    try check(false, label)
}

private func testSlideExtraction() throws {
    let source = try sampleDeckPDF()
    try check(PDFDocument(data: source)?.pageCount == 3, "Three-page input PDF")
    for index in 1...3 {
        let output = try Slides.extract(source, page: index)
        let result = PDFDocument(data: output)
        try check(result?.pageCount == 1, "Only one exported page")
        let width = result?.page(at: 0)?.bounds(for: .mediaBox).width
        try check(width == CGFloat(300 + index * 100), "Correct one-based slide")
    }
    for index in [Int.min, -1, 0, 4, Int.max] {
        try checkSlideError("Rejected nonexistent slide") { _ = try Slides.extract(source, page: index) }
    }
    try checkSlideError("Rejected broken PDF") { _ = try Slides.extract(Data(), page: 1) }
}

private func testSlideMetadata() throws -> SlideWindow {
    let title = "中文 \"稿\"\n新稿.pptx"
    let row = ["show", "1", title, "/tmp/" + title, "2", "3", "279", "4"]
    let second = ["edit", "1", title, "/tmp/" + title, "1", "3", "256", "5"]
    let payload = try JSONEncoder().encode([row, second])
    let items = try Slides.parse(payload)
    try check(items.count == 2 && items[0].id != items[1].id, "Distinct windows for same document")
    let refresh = try Slides.parse(payload)
    try check(Set(items).count == 2 && items == refresh, "Window identities survive refresh")
    try check(items[0].title == title && items[0].isShow && !items[1].isShow, "Unicode-safe titles")
    try check(items[0].page == 2 && items[0].count == 3, "Correct page and total")
    let noWindows = try Slides.parse(Data("[]".utf8))
    try check(noWindows.isEmpty, "Empty PowerPoint list")
    for invalid in ["oops", "[[]]", "[[1]]", #"[["edit","1","Bad","","4","3","256",""]]"#] {
        try checkSlideError("Malformed PowerPoint output") { _ = try Slides.parse(Data(invalid.utf8)) }
    }
    return items[0]
}

private func testSlideExport(_ selection: SlideWindow) throws {
    let source = try sampleDeckPDF()
    let temporary = Portable.temp.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let fm = FileManager.default
    let first = try Slides.withExportFile(base: temporary) { $0 }
    let second = try Slides.withExportFile(base: temporary) { $0 }
    try check(first.deletingLastPathComponent().path == second.deletingLastPathComponent().path,
              "PowerPoint needs a stable parent to avoid repeated file grants")
    try check(first != second, "Exports need independent filenames")
    let officeBase = temporary.appendingPathComponent("Library/Group Containers/UBF8T346G9.Office/TemporaryItems")
    try fm.createDirectory(at: officeBase, withIntermediateDirectories: true)
    try check(Slides.stagingBase.path.hasPrefix(Portable.temp.path), "Never rely on write access to the Office group container")
    let single = try Slides.performExport(selection, base: officeBase) { arguments in
        try check(arguments.first == "export" && arguments[3] == selection.title, "Literal AppleScript arguments")
        try source.write(to: URL(fileURLWithPath: arguments.last!))
        return Data("ok".utf8)
    }
    let width = PDFDocument(data: single)?.page(at: 0)?.bounds(for: .mediaBox).width
    try check(width == 500, "Export pulls selected slide")
    try checkSlideError("Mismatched page counts must fail closed") {
        _ = try Slides.performExport(selection, base: temporary) { arguments in
            try single.write(to: URL(fileURLWithPath: arguments.last!))
            return Data("ok".utf8)
        }
    }
    try checkSlideError("Stale window rejected") {
        _ = try Slides.performExport(selection, base: temporary) { _ in Data("stale".utf8) }
    }
    let officeFiles = try fm.contentsOfDirectory(atPath: officeBase.path)
    try check(officeFiles.isEmpty, "Office staging area cleaned up")
    let children = try fm.contentsOfDirectory(atPath: temporary.path).filter { $0 != "Library" }
    try check(children.isEmpty, "No temporary material left")
}

@MainActor
private func testSlideScript() throws {
    guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.Powerpoint") != nil else {
        return // The AppleScript terminology is supplied by the optional PowerPoint install.
    }
    var info: NSDictionary?
    let script = NSAppleScript(source: Slides.script)
    try check(script?.compileAndReturnError(&info) == true, "PowerPoint script failed to compile \(String(describing: info))")
}

private func testAppleScriptTransport() async throws {
    let payload = ["show", "1", "会议 \"不运行\"\n-e", "/tmp/A B", "2", "3", "258", ""]
    let stub = """
    use framework "Foundation"
    on run argv
        set encoded to current application's NSJSONSerialization's dataWithJSONObject:{argv} options:0 |error|:(missing value)
        return (current application's NSString's alloc()'s initWithData:encoded encoding:4) as text
    end run
    """
    let parsed = try await Slides.scheduled {
        try Slides.parse(try Slides.invoke(stub, arguments: payload))
    }
    try check(parsed.first?.title == payload[2], "osascript literal argument transport")
    try checkSlideError("AppleScript errors reach the caller") {
        _ = try Slides.invoke("error \"denied\" number -1743", arguments: [])
    }
    for (code, word) in [(-1743, "Automation"), (-1744, "Automation"), (-1712, "timed out"),
                         (-1728, "changed"), (-600, "changed"), (-2701, "Normal view"), (-21, "PowerPoint")] {
        let error = Slides.scriptError("test (\(code))")
        try check(error.localizedDescription.contains(word), "Actionable PowerPoint error \(code)")
    }
    let redacted = Slides.scriptError("private-name (-21)").localizedDescription
    try check(redacted.contains("-21") && !redacted.contains("private-name"),
              "Do not display raw PowerPoint diagnostics or personal paths")
    for issue in [SlideFailure.invalidResponse, .missingPDF, .invalidPage, .countMismatch] {
        try check(!issue.localizedDescription.isEmpty, "Slide error is readable")
    }
}

private func testQueuedSlideCancellation() async throws {
    let gate = DispatchSemaphore(value: 0)
    let oldWork = OSAllocatedUnfairLock(initialState: false)
    let (events, sink) = AsyncStream.makeStream(of: Int.self)
    var iterator = events.makeAsyncIterator()
    let running = Task.detached {
        try await Slides.scheduled {
            sink.yield(1)
            guard gate.wait(timeout: .now() + 3) == .success else { throw SlideFailure.timeout }
        }
    }
    let first = await iterator.next()
    try check(first == 1, "First operation owns the serial queue")
    let obsolete = Task.detached {
        sink.yield(2)
        try await Slides.scheduled { oldWork.withLock { $0 = true } }
    }
    _ = await iterator.next()
    try await Task.sleep(for: .milliseconds(40))
    obsolete.cancel()
    gate.signal()
    try await running.value
    do {
        _ = try await obsolete.value
        try check(false, "Cancelled operation must throw")
    } catch is CancellationError {
        try check(!oldWork.withLock { $0 }, "Cancelled queued script must not start")
    }
    sink.finish()
}

private func testScriptDeadline() async throws {
    let started = ContinuousClock.now
    do {
        _ = try await Slides.scheduled {
            try Slides.invoke("delay 10\nreturn 3", arguments: [], timeout: .milliseconds(180))
        }
        try check(false, "Sleeping osascript should time out")
    } catch SlideFailure.timeout {
        try check(started.duration(to: .now) < .seconds(3), "Bounded subprocess shutdown")
    }
    let large = """
    set payload to "x"
    repeat 18 times
        set payload to payload & payload
    end repeat
    return payload
    """
    let data = try await Slides.scheduled { try Slides.invoke(large, arguments: [], timeout: .seconds(5)) }
    try check(data.count == 262145 && data.last == 10, "Drain stdout beyond pipe capacity after timeout")
}

func runSlideTests() async throws {
    try testSlideExtraction()
    let selection = try testSlideMetadata()
    try testSlideExport(selection)
    try await testSlideScript()
    try await testAppleScriptTransport()
    try await testQueuedSlideCancellation()
    try await testScriptDeadline()
}
