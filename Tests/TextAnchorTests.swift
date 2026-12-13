import AppKit
import PDFKit

@MainActor func runTextAnchorTests() async throws {
    let fm = FileManager.default
    let folder = Portable.temp.appendingPathComponent("anchors \(UUID())")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder) }
    let intro = folder.appendingPathComponent("intro.tex")
    let main = folder.appendingPathComponent("main.tex")
    let first = #"The first paragraph with uncommon syllables."#
    let second = #"Another paragraph with stable signals."#
    let src = "\\documentclass{article}\n\\begin{document}\n\\input{intro}\n\\end{document}"
    try Data(src.utf8).write(to: main)
    try Data((first + "\n\n" + second).utf8).write(to: intro)
    let result = try await TeXEngine.compile(main: main)
    guard let document = PDFDocument(data: result.pdf), let page = document.page(at: 0),
          let selection = document.findString("signals", withOptions: []).first else {
        throw UserIssue("测试页缺失")
    }
    let source = try Workspace.read(intro)
    let expected = selection.bounds(for: page)
    let index = SyncIndex(spots: [], inputFiles: [main, intro])
    let studio = Studio(remember: false)
    try studio.openMain(main, live: false)
    defer { studio.stop() }
    studio.pdf = document
    studio.syncIndex = index
    let spot = studio.matchPDF(word:"signals", text:source, line:3, hint:nil)
    try check(spot?.page == 0 && abs((spot?.rect.midX ?? 0) - expected.midX) < 2, "无 SyncTeX 点的摘要词也能正向定位")
    let clicked = CGPoint(x:expected.midX, y:page.bounds(for:.mediaBox).maxY-expected.midY)
    studio.jumpToSource(page:0,point:clicked,word:"signals")
    try check(studio.file == intro && studio.target.selected == "signals","反向文字回退应定位原文")
    let repeated = studio.matchPDF(word: "paragraph", text:source, line:3, hint:nil)
    let correct = document.findString("paragraph", withOptions: []).last?.bounds(for: page) ?? .zero
    try check(abs((repeated?.rect.midX ?? 0)-correct.midX)<2, "重词按上下文区分")
    try check(studio.matchPDF(word:"",text:source,line:3,hint:nil) == nil, "跳过空白")
    let singleLine = first + " " + second
    let choice = (singleLine as NSString).range(of: "paragraph", options: .backwards)
    studio.selection = choice
    let repeatedLong = studio.matchPDF(word:"paragraph",text:singleLine,line:1,hint:nil)
    try check(abs((repeatedLong?.rect.midX ?? 0)-correct.midX)<2, "以双击的词为中心，避免跳到同一源码行的第一个同名词")
    let formula = Studio.sourceSelection(text:"Line\n\\alpha + \\beta",line:2,word:"")
    try check(formula.location == 5 && formula.length == 0, "无匹配文字时只定位光标")
}
