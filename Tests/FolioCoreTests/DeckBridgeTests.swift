import AppKit
import PDFKit

func runDeckBridgeTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("ArcTeX-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let file = root.appendingPathComponent("图 '名' #1.PPTX")
    do {
        _ = try await DeckBridge.load(file)
        throw CheckFailure(message: "已移动文件不能调用 PowerPoint")
    } catch DeckBridgeError.missingFile {}
    let link = try SlideLink(deckPath: file.path, slideID: 17, title: file.lastPathComponent, initialPage: 1)
    do {
        try await DeckBridge.focus(link)
        throw CheckFailure(message: "未报告丢失的 PPT")
    } catch DeckBridgeError.missingFile {}
    try Data("test".utf8).write(to: file)
    try check(try DeckBridge.checkedFile(file).lastPathComponent == file.lastPathComponent, "大写扩展名")
    for invalid in [root, root.appendingPathComponent("other.html"), URL(string: "https://example.com/A.pptx")!] {
        do {
            _ = try DeckBridge.checkedFile(invalid)
            throw CheckFailure(message: "不能打开非本地演示文稿")
        } catch is DeckBridgeError {}
    }
    let hfs = try Slides.invoke("on run argv\nreturn (POSIX file (item 1 of argv)) as text\nend run",
                                arguments: [file.path])
    let identity = String(decoding: hfs, as: UTF8.self).trimmingCharacters(in: .newlines)
    for input in [identity, file.path, file.absoluteString] {
        try check(try DeckBridge.localFile(input)?.resolvingSymlinksInPath() == file.resolvingSymlinksInPath(),
                  "识别本地路径 \(input)")
    }
    try check(try DeckBridge.localFile("https://example.com/X.pptx") == nil, "在线演示稿仅在已打开时定位")
    try await compileDeckBridge()
    try await Slides.scheduled { try testDeckBridgeScript(file: file, root: root) }
}

@MainActor
private func compileDeckBridge() throws {
    guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.Powerpoint") != nil else { return }
    var info: NSDictionary?
    let script = NSAppleScript(source: DeckBridge.script)
    try check(script?.compileAndReturnError(&info) == true, "PowerPoint 打开与定位脚本 \(String(describing: info))")
}

private func testDeckBridgeScript(file: URL, root: URL) throws {
    let stub = #"""
    property didExport : false
    on hostCount()
        return 2
    end hostCount
    on deckAt(n)
        return n as integer
    end deckAt
    on identityOf(d)
        if d is 1 then return "/tmp/other/A.pptx"
        return "/tmp/view/A.pptx"
    end identityOf
    on titleOf(d)
        return "A.pptx"
    end titleOf
    on identifiersOf(d)
        return {400, 300}
    end identifiersOf
    on copyPDF(d, outputPath)
        if d is not 2 then error "wrong deck"
        set didExport to true
    end copyPDF
    on focusSlide(nativeName, pageNumber, wanted)
        if nativeName is "/tmp/view/A.pptx" and pageNumber is 2 and wanted is 300 then return "ok"
        return "wrong"
    end focusSlide
    """#
    let script = DeckBridge.controller + "\n" + stub
    let path = "/tmp/view/A.pptx"
    func run(_ op: String, _ arg: String, _ text: String = script, _ target: String = path) throws -> Data {
        try Slides.invoke(text, arguments: [op, arg, target])
    }
    try DeckBridge.checkFocus(try run("focus", "300"))
    for (id, target) in [("301", path), ("300", "/tmp/View/A.pptx")] {
        do {
            try DeckBridge.checkFocus(try run("focus", id, script, target))
            throw CheckFailure(message: "不能使用相同文件名或旧页号猜测")
        } catch is LiveSlideFailure {}
    }
    let result = try run("load", "/tmp/mock.pdf")
    let data = try deckFixture()
    let snapshot = try DeckBridge.readSnapshot(result, data: data)
    try check(snapshot.slides.map(\.slideID) == [400, 300], "顺序与永久 ID")
    try check(snapshot.slides.map(\.initialPage) == [1, 2] && snapshot.slides.last?.deckPath == path,
              "缩略图和导出页一一对应")
    try check(snapshot.pdf == data, "原始 PDF")
    let changed = script.replacingOccurrences(of: "return {400, 300}",
        with: "if didExport then return {300, 400}\nreturn {400, 300}")
    let duplicate = script.replacingOccurrences(of: "/tmp/other/A.pptx", with: path)
    for response in [try run("load", "mock", changed), try run("load", "mock", duplicate),
                     Data(#"{"path":"/tmp/A.pptx","title":"A","ids":[1,1]}"#.utf8),
                     Data(#"{"path":"/tmp/A.pptx","title":"A","ids":[1]}"#.utf8), Data("bad".utf8)] {
        do {
            _ = try DeckBridge.readSnapshot(response, data: data)
            throw CheckFailure(message: "不应接受有歧义的导出")
        } catch is LiveSlideFailure {} catch is SlideFailure {}
    }
}

private func deckFixture() throws -> Data {
    let output = NSMutableData()
    guard let sink = CGDataConsumer(data: output as CFMutableData),
          let pdf = CGContext(consumer: sink, mediaBox: nil, nil) else { throw SlideFailure.invalidPage }
    for width in [200, 300] {
        var rect = CGRect(x: 0, y: 0, width: width, height: 150)
        pdf.beginPage(mediaBox: &rect)
        pdf.fill(rect)
        pdf.endPage()
    }
    pdf.closePDF()
    return output as Data
}

#if DECK_BRIDGE_CHECK
@main struct DeckBridgeChecks {
    static func main() async {
        do {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.accessory)
            try await runDeckBridgeTests()
            print("PASS  PowerPoint host and script checks")
            if let path = ProcessInfo.processInfo.environment["ARCTEX_TEST_DECK"] {
                let url = URL(fileURLWithPath: path)
                let snapshot = try await DeckBridge.load(url)
                try check(snapshot.slides.count == 2, "使用双页测试文稿")
                for slide in snapshot.slides.reversed() {
                    try await DeckBridge.focus(slide)
                    let windows = try await Slides.list()
                    let front = windows.first(where: { !$0.isShow })
                    print("Windows \(windows.count), target present \(windows.contains { $0.deckPath == slide.deckPath }), front matches \(front?.deckPath == slide.deckPath), ID \(front?.slideID as Any)")
                    try check(front?.slideID == slide.slideID && front?.deckPath == slide.deckPath, "实际可见页")
                    print("PASS  Slide \(slide.initialPage), ID \(slide.slideID)")
                }
                let pages = try await LiveSlides.export(snapshot.slides)
                try check(pages.count == 2, "实时链接读取全部两页")
                print("PASS  PowerPoint opened, exported and focused both pages")
            }
        } catch { print("FAIL", error); exit(1) }
    }
}
#endif
