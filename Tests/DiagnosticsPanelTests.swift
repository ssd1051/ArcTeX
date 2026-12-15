import AppKit
import SwiftUI

@MainActor
func runDiagnosticsPanelTests() throws {
    let studio = Studio(remember: false)
    defer { studio.stop() }
    let file = Portable.temp.appendingPathComponent("章节/实验结果.tex")
    let original = #"A \textbf{result"#
    let error = TeXDiagnostic(id: "broken", severity: .error, file: file, line: 18,
                              message: "Missing } inserted.", title: "缺少右花括号",
                              advice: "请补全命令参数的右花括号。", excerpt: original, replacement: original + "}")
    let warning = TeXDiagnostic(id: "warning", severity: .warning, file: nil, line: nil,
                                message: "Overfull hbox", title: "文字超出栏宽", advice: "尝试调整换行。",
                                excerpt: nil, replacement: nil)
    let list = DiagnosticPanelList([warning, error])
    try check(list.errors.count == 1 && list.warnings.count == 1, "按严重程度计数")
    try check(list.rows(.all).map(\.id) == [error.id, warning.id], "默认优先显示错误")
    try check(list.rows(.warnings) == [warning] && list.rows(.errors) == [error], "独立筛选错误和警告")
    let batch = DiagnosticBatch(id: UUID(), date: Date(), diagnostics: [error, warning], log: "older log")
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio), width: 330)
    studio.main = file
    studio.file = file
    studio.text = String(repeating: "段落 😺\r\n", count: 17) + original + "\r\n"
    studio.diagnosticHistory = [batch]
    studio.diagnostics = [warning, error]
    studio.diagnosticRevision = studio.revision
    studio.log = "Missing } inserted.\n" + String(repeating: "verylongfilename", count: 45)
    let before = studio.text
    let context = DiagnosticContext.collect(main:file,item:error)
    try renderDiagnosticPanel(DiagnosticContextList(context:context),width:330)
    let sample = DiagnosticContext(main:"main.tex",source:"章节/实验结果.tex",
        paths:["main.tex","章节/实验结果.tex","figures/示例图.pdf"],lines:["18: "+original])
    try renderDiagnosticPanel(DiagnosticContextList(context:sample),width:330)
    try renderDiagnosticPanel(DiagnosticContextDetails(entry:file,item:error,sent:sample,open:true),width:330)
    try renderDiagnosticPanel(DiagnosticContextDetails(entry:file,item:error,sent:nil,open:true),width:330)
    let same = DiagnosticContext(main:"main.tex",source:"main.tex",paths:["main.tex"],lines:["1: Body"])
    try renderDiagnosticPanel(DiagnosticContextList(context:same),width:330)
    studio.diagnosticContexts[error.id] = sample
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio), width: 330)
    studio.analyzingID = error.id
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio), width: 420)
    studio.analyzingID = nil
    studio.diagnosticErrors[error.id] = "请在 AI 设置中配置服务。"
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio), width: 330)
    studio.diagnosticErrors = [:]
    studio.diagnosticHints[error.id] = DiagnosticHint(explanation: "在最后加右花括号。", replacement: original + "}")
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio), width: 330)
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio, selection: .init(history: batch.id)), width: 330)
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio, selection: .init(history: batch.id, mode: .raw)), width: 450)
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio, selection: .init(mode: .warnings)), width: 330)
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio, selection: .init(mode: .errors)), width: 360)
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio, selection: .init(mode: .raw)), width: 850)
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio, selection: .init(history: UUID())), width: 330)
    try testPanelLanguages(studio)
    try testRepairEligibility(studio, error: error, warning: warning)
    try testPendingDiagnostics(studio)
    try check(studio.text == before && studio.analyzingID == nil, "浏览记录、查看修复前后不发请求也不改源码")
}

@MainActor
private func testPanelLanguages(_ studio: Studio) throws {
    let original = InterfaceLanguage.current
    defer { InterfaceLanguage.activate(original) }
    for language in InterfaceLanguage.allCases {
        InterfaceLanguage.activate(language)
        let expected = language == .english ? "Local Fix" : "本地修复"
        try check(DiagnosticPanelChange.Origin.local.title == expected, "Use the active language in diagnostic comparisons")
        try renderDiagnosticPanel(DiagnosticsPanel(studio: studio), width: 330)
    }
}

@MainActor
private func testRepairEligibility(_ studio: Studio, error: TeXDiagnostic, warning: TeXDiagnostic) throws {
    let token = studio.revision
    let original = studio.text
    let provider = studio.provider
    func ai(_ text: String?) -> DiagnosticPanelChange? {
        let hint = DiagnosticHint(explanation: "替换", replacement: text)
        return DiagnosticPanelChange(item: error, origin: .ai(provider, hint), revision: token)
    }
    try check(DiagnosticPanelChange(item: warning, origin: .local, revision: token) == nil, "缺少行号")
    try check(DiagnosticPanelChange(item: error, origin: .local, revision: nil) == nil, "未完成编译")
    try check(ai(error.excerpt) == nil && ai("two\nlines") == nil && ai(#"\input{bad}"#) == nil, "不安全的替换不提供修复")
    guard let hint = studio.diagnosticHints[error.id],
          let change = DiagnosticPanelChange(item: error, origin: .local, revision: token),
          let suggestion = DiagnosticPanelChange(item: error, origin: .ai(provider, hint), revision: token)
    else { throw CheckFailure(message: "缺少可预览的替换") }
    try check(change.before == error.excerpt && change.after == error.replacement && change.line == 18, "单行修复")
    try check(change.unavailable(in: studio, historical: false) == nil, "有效的本地修复")
    try check(change.unavailable(in: studio, historical: true) != nil, "历史记录只读")
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio, selection: .init(change: change)), width: 330)
    studio.compiling = true
    try check(change.unavailable(in: studio, historical: false) != nil, "编译过程中不能确认")
    studio.compiling = false
    studio.text = original + "x"
    studio.dirty = true
    try check(change.unavailable(in: studio, historical: false) != nil, "未保存的文稿")
    studio.dirty = false
    studio.text = "目标行已经不存在"
    try check(change.unavailable(in: studio, historical: false) != nil, "目标行越界")
    studio.text = original.replacingOccurrences(of: "result", with: "new")
    try check(change.unavailable(in: studio, historical: false) != nil, "当前行已变化")
    studio.text = original
    try check(suggestion.unavailable(in: studio, historical: false) == nil, "有效的 AI 修复")
    studio.analyzingID = error.id
    try check(suggestion.unavailable(in: studio, historical: false) != nil, "重新分析中不采用旧回复")
    studio.analyzingID = nil
    studio.diagnosticHints[error.id] = DiagnosticHint(explanation: "新答复", replacement: "different")
    try check(suggestion.unavailable(in: studio, historical: false) != nil, "旧 AI 替换即使等于本地替换也应无效")
    try check(change.unavailable(in: studio, historical: false) == nil, "AI 重新分析不影响本地修复")
    studio.diagnosticHints[error.id] = hint
    studio.provider = provider == .codex ? .claude : .codex
    try check(suggestion.unavailable(in: studio, historical: false) != nil, "切换服务后不采用旧回复")
    studio.provider = provider
    studio.revision = UUID()
    studio.diagnosticRevision = studio.revision
    try check(change.unavailable(in: studio, historical: false) != nil, "同样错误的新一轮编译也不复用旧对比")
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio, selection: .init(change: change)), width: 330)
}

@MainActor
private func testPendingDiagnostics(_ studio: Studio) throws {
    studio.beginSourceChange()
    studio.buildError = true
    try check(DiagnosticPanelActivity(studio) == .pending, "编辑后上次错误归档，不能把旧日志当作当前结果")
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio), width: 330)
    studio.compiling = true
    try check(DiagnosticPanelActivity(studio) == .compiling, "编译时显示等待状态")
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio, selection: .init(mode: .raw)), width: 330)
    studio.compiling = false
    studio.autoCompile = false
    try check(DiagnosticPanelActivity(studio) == .manual, "关闭自动编译后提供手动入口")
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio), width: 330)
    studio.saveError = "另一个程序已修改目标文件。"
    try check(DiagnosticPanelActivity(studio) == .blocked, "保存冲突阻止下一轮自动编译")
    try renderDiagnosticPanel(DiagnosticsPanel(studio: studio), width: 330)
    if let batch = studio.diagnosticHistory.first {
        try renderDiagnosticPanel(DiagnosticsPanel(studio: studio, selection: .init(history: batch.id)), width: 330)
    }
}

@MainActor
private func renderDiagnosticPanel<V: View>(_ view: V, width: CGFloat) throws {
    let host = NSHostingView(rootView: view.frame(width: width, height: 360))
    host.frame = NSRect(x: 0, y: 0, width: width, height: 360)
    host.layoutSubtreeIfNeeded()
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw CheckFailure(message: "诊断面板离屏绘制失败")
    }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try check(host.fittingSize.width <= width + 1, "诊断面板适应分栏宽度")
}
