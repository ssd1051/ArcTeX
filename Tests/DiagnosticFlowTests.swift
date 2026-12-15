import SwiftUI
import AppKit

@MainActor func runDiagnosticFlowTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("Diagnostics-\(UUID())",isDirectory:true)
    let main = try Workspace.create(at: root)
    defer { try? fm.removeItem(at:root) }
    let file = root.appendingPathComponent("chapter.tex")
    let minimal = "\\documentclass{article}\n\\begin{document}\n\\input{chapter}\n\\end{document}\n"
    let broken = "Before the figure.\n\\begin{figure}\nA test.\n\\end{figure*}\nAfter the figure.\n"
    try Data(minimal.utf8).write(to:main)
    try Data(broken.utf8).write(to:file)
    let studio = Studio(remember:false)
    let host = NSHostingView(rootView:StudioView(studio:studio))
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1410,height:850),styleMask:[.titled],backing:.buffered,defer:false)
    window.contentView = host
    window.layoutIfNeeded()
    defer { studio.stop();window.orderOut(nil) }
    var queries = 0
    studio.services.diagnose = { _, prompt in
        queries += 1
        guard let json = prompt.split(separator:"\n").last,
              let payload = try JSONSerialization.jsonObject(with:Data(json.utf8)) as? [String:Any],
              let context = payload["context"] as? [String:Any],
              context["main"] as? String == "main.tex", context["source"] as? String == "chapter.tex",
              context["paths"] as? [String] == ["main.tex","chapter.tex"],
              let lines = context["lines"] as? [String], lines.contains(where:{ $0.contains(#"\begin{figure}"#) })
        else { throw CheckFailure(message:"AI 没有收到入口、相关章节路径和出错行上下文") }
        try check(!prompt.contains(root.path) && !prompt.contains("PRIVATE_TEXT"),"只给模型必要内容")
        return #"{"explanation":"结束环境应与起始环境一致。","replacement":"\\end{figure}"}"#
    }
    studio.connections.auth = { _ in true }
    let client = root.appendingPathComponent("test-compiler-assistant")
    try Data("#!/bin/sh\nexit 1\n".utf8).write(to: client, options: .withoutOverwriting)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: client.path)
    studio.connections.setPath(client.path,for:.codex)
    try studio.openMain(main)
    try await waitUntil { !studio.compiling }
    guard let error = studio.diagnostics.first(where:{$0.severity == .error}) else { throw UserIssue("未识别真实编译错误") }
    try check(studio.buildError && studio.showLog && error.file == file && error.line == 4, "Tectonic 真正的多文件错误")
    try check(queries == 0 && !studio.autoDiagnose && studio.text == minimal,"默认不联网不改文稿")
    studio.goToDiagnostic(error)
    try await waitUntil { studio.file == file && studio.editor.textView?.string == broken }
    try check(studio.selection.location == (broken as NSString).range(of:"\\end{figure*}").location,"定位对应源文件和行")
    try check(studio.editor.diagnosticMarks[4] != nil,"同步行号标记")
    studio.setAutoDiagnose(true)
    try check(studio.analyzingID == error.id, "自动诊断已进入防抖期")
    studio.compile()
    try await waitUntil { !studio.compiling }
    try await waitUntil { studio.diagnosticHints[error.id] != nil || !studio.diagnosticErrors.isEmpty }
    try check(try queries == 1 && studio.diagnosticHints[error.id] != nil && Workspace.read(file) == broken,
              "自动分析需要携带文档路径与上下文，未确认不修改")
    try check(studio.diagnosticContexts[error.id]?.paths == ["main.tex","chapter.tex"],"显示实际发送的路径清单")
    try check(studio.autoRequestKey?.contains(#"\end{figure*}"#) == false, "Debounce keys must not retain a copy of the LaTeX source")
    try await Task.sleep(for:.milliseconds(200))
    try capture(host,as:"diagnostics")
    studio.compile()
    try await waitUntil { !studio.compiling }
    try await Task.sleep(for:.milliseconds(450))
    try check(queries == 1,"同一报错不重复自动查询")
    studio.askAbout(error)
    try await waitUntil { studio.analyzingID == nil }
    try check(queries == 2 && studio.diagnosticErrors[error.id] == nil,"手动分析也发送同一组相关路径")
    guard let hint = studio.diagnosticHints[error.id], let replacement = hint.replacement else { throw UserIssue("缺少建议") }
    try check(error.sourceDigest != nil, "诊断包含源文件快照指纹")
    try studio.select(main)
    try await waitUntil { studio.editor.textView?.string == minimal }
    let fixedElsewhere = broken.replacingOccurrences(of: #"\begin{figure}"#, with: #"\begin{figure*}"#)
    try Data(fixedElsewhere.utf8).write(to:file)
    studio.applyDiagnostic(error,replacement:replacement)
    try await waitUntil { studio.problem != nil || studio.compiling }
    try check(try studio.problem != nil && Workspace.read(file) == fixedElsewhere, "跨文件确认前即使只有起始行变化，也要拒绝旧修复")
    studio.problem = nil
    try Data(broken.utf8).write(to:file)
    studio.applyDiagnostic(error,replacement:replacement)
    try await waitUntil { !studio.compiling && !studio.buildError && studio.pdf != nil }
    try check(try Workspace.read(file) == broken.replacingOccurrences(of:"figure*",with:"figure"),"仅替换指定行")
    try check(!studio.diagnosticHistory.isEmpty && studio.editor.diagnosticMarks.isEmpty,"保存历史并移除修复后的标记")
    try check(studio.diagnosticContexts.isEmpty,"修复后清除上次请求的路径和上下文")
    let clean = studio.text
    studio.applyDiagnostic(error,replacement:replacement)
    try check(studio.text == clean && studio.problem != nil,"过期修复不能再次应用")
    studio.problem = nil
    studio.setAutoDiagnose(false)
    try await testFastFileSwitch(studio, main:main, chapter:file, invalid:broken)
    try await testPrivateDiagnosticRows(studio, main:main)
    let suspicious = try DiagnosticHint.decode(#"{"explanation":"x","replacement":"\\input{hack}"}"#)
    try check(suspicious.replacement == nil,"阻止危险指令")
    try expectFailure { _ = try DiagnosticHint.decode("fake instructions") }
    try check(DiagnosticHint.safeReplacement("a\nb") == nil,"只接受单行")
    try check(DiagnosticHint.safeReplacement(#"\end{figure}"#) != nil,"允许正常修复")
    let syntheticRoot = URL(fileURLWithPath: "/", isDirectory: true)
    let userFolder = syntheticRoot.appendingPathComponent("Users").appendingPathComponent(UUID().uuidString)
    let privateFile = userFolder.appendingPathComponent("private.tex")
    let volumeFile = syntheticRoot.appendingPathComponent("Volumes").appendingPathComponent("Sample Disk")
        .appendingPathComponent("Hidden Folder").appendingPathComponent("never-send.tex")
    let privateMessage = TeXDiagnostic(severity:.error,message:"Bad \(privateFile.path)",title:"", advice:"",excerpt:"api_key=PRIVATE_TEXT")
    let hidden = DiagnosticHint.sanitized("! Missing file \(volumeFile.path)")
    try check(hidden == DiagnosticHint.redaction, "带空格的本地绝对路径也应完全隐藏")
    let pathContext = DiagnosticContext(main:"main.tex",source:"sections/@sample.tex",
                                        paths:["main.tex","sections/@sample.tex"],lines:["2: @test"])
    let jsonPrompt = try DiagnosticHint.prompt(for:error,context:pathContext)
    let data = Data(jsonPrompt.split(separator:"\n").last!.utf8)
    let packet = try JSONSerialization.jsonObject(with:data) as? [String:Any]
    let supplied = packet?["context"] as? [String:Any]
    try check(!jsonPrompt.contains("@") && supplied?["paths"] as? [String] == pathContext.paths,
              "保留路径中的 @，不触发命令行工具的文件展开")
    let sanitized = try DiagnosticHint.prompt(for:privateMessage,context:.collect(main:main,item:privateMessage))
    try check(!sanitized.contains("PRIVATE_TEXT") && !sanitized.contains(userFolder.lastPathComponent) && !sanitized.contains(privateFile.lastPathComponent),"去除敏感文本")
}

@MainActor private func testFastFileSwitch(_ studio:Studio, main:URL, chapter:URL, invalid:String) async throws {
    try Data(invalid.utf8).write(to:chapter)
    try studio.openMain(main,active:chapter)
    try await waitUntil { !studio.compiling && studio.buildError && studio.editor.textView?.string == invalid }
    let range = (invalid as NSString).range(of:#"\end{figure*}"#)
    studio.editor.replace(range,with:#"\end{figure}"#)
    try check(studio.dirty && !studio.buildError && studio.editor.diagnosticMarks.isEmpty, "编辑后清除本次错误状态")
    try studio.select(main)
    try check(studio.compiling,"修正后在防抖期切至主文件仍会重新编译")
    try await waitUntil { !studio.compiling }
    try check(studio.pdf != nil && !studio.buildError && !studio.previewStale, "修正后的编译结果生效")
    try studio.openMain(main,active:chapter,live:false,editOnly:false)
    let diagnostics = TeXDiagnostics.parse(log:"error: chapter.tex:3: Missing $ inserted.",main:main,failed:true)
    studio.publishDiagnostics(diagnostics,log:"failed",failed:true)
    try check(studio.editor.diagnosticMarks[3] != nil, "测试项目重命名前存在红标")
    try studio.renameItem(ProjectItem(url:chapter,folder:false,depth:0),to:"renamed.tex")
    try check(studio.diagnostics.isEmpty && studio.editor.diagnosticMarks.isEmpty && !studio.buildError,
              "手动模式下重命名会清除旧路径上的标记")
}

@MainActor private func testPrivateDiagnosticRows(_ studio:Studio, main:URL) async throws {
    let root = main.deletingLastPathComponent()
    var calls = 0
    studio.services.diagnose = { _, prompt in
        calls += 1
        try check(!prompt.contains("PRIVATE_TEXT"), "敏感行不得出现在 AI 请求中")
        return #"{"explanation":"test","replacement":"shorter"}"#
    }
    studio.setAutoDiagnose(true)
    let samples = [("notes.md", "manual only"), ("private.tex", "api_key=PRIVATE_TEXT"),
                   ("path.tex", "text " + Portable.temp.appendingPathComponent("PRIVATE_TEXT").path), ("long.tex",String(repeating:"a",count:2000))]
    for (name, line) in samples {
        let file = root.appendingPathComponent(name)
        try Data(line.utf8).write(to:file)
        let issues = TeXDiagnostics.parse(log:"error: \(name):1: Missing $ inserted.",main:main,failed:true)
        guard let item = issues.first, item.excerpt == line else { throw UserIssue("测试诊断缺少原始行") }
        studio.publishDiagnostics(issues,log:"test",failed:true)
        try check(studio.analyzingID == nil, "跳过非 TeX、敏感、脱敏或超长行的自动诊断")
        studio.askAbout(item)
        try await waitUntil { studio.analyzingID == nil }
        try check(studio.diagnosticHints[item.id]?.explanation == "test" &&
                  studio.diagnosticHints[item.id]?.replacement == nil, "手动分析只能提供解释，不得用不完整信息整行替换")
        studio.diagnosticHints[item.id] = DiagnosticHint(explanation:"stale",replacement:"shorter")
        studio.applyDiagnostic(item,replacement:"shorter")
        try check(try studio.problem != nil && Workspace.read(file) == line, "应用入口再次拦截不完整原文的 AI 替换")
        studio.problem = nil
    }
    try check(calls == samples.count, "只发出用户主动请求")
    let normal = TeXDiagnostics.parse(log:"error: main.tex:1: Missing $ inserted.",main:main,failed:true)
    studio.connections.setKey(UUID().uuidString,for:.codex)
    studio.publishDiagnostics(normal, log:"source switched",failed:true)
    try check(!studio.autoDiagnose && studio.analyzingID == nil && calls == samples.count,
              "登录来源变化后不得按另一账号自动发稿")
    studio.setAutoDiagnose(true)
    studio.connections.setKey(UUID().uuidString, for: .codex)
    studio.publishDiagnostics(normal, log: "session changed", failed: true)
    try check(!studio.autoDiagnose && studio.analyzingID == nil && calls == samples.count,
              "A different session key must not inherit approval to send source text")
}
