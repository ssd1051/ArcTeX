import Foundation

@MainActor
func runTeXDiagnosticTests() throws {
    let fm = FileManager.default
    let folder = Portable.temp.appendingPathComponent("TeXDiagnostic-\(UUID())", isDirectory: true)
    try Portable.requireLocal(folder)
    let root = folder.appendingPathComponent("Example", isDirectory: true)
    let sections = root.appendingPathComponent("sections", isDirectory: true)
    try fm.createDirectory(at: sections, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder) }
    let main = root.appendingPathComponent("main.tex")
    let method = sections.appendingPathComponent("layout.tex")
    let colon = sections.appendingPathComponent("chap:2:目录.tex")
    try Data("first\r\n  second \r\nthird".utf8).write(to: main)
    try Data("chapter\n".utf8).write(to: colon)
    var lines = Array(repeating: "plain", count: 19)
    lines[5] = #"  \begin{figure}[ht]"#
    lines[7] = #" \begin{center}"#
    lines[14] = #" \end{center}"#
    lines[18] = #"  \end{figure*}    % keep this"#
    try Data(lines.joined(separator: "\r\n").utf8).write(to: method)
    let mismatch = #"LaTeX Error: \begin{figure} on input line 6 ended by \end{figure*}."#
    let target = "error: sections/layout:19: " + mismatch
    let wrappers = [target, "error: something bad happened inside XeTeX; its output follows:",
                    "error: the XeTeX engine had an unrecoverable error", "! " + mismatch, "l.19 ...", "! Emergency stop.", "l.19 ...",
                    "error: halted on potentially-recoverable error as specified", "note: main.tex:19: context"]
    let unique = TeXDiagnostics.parse(log: wrappers.joined(separator: "\n"), main:main, failed:true)
    try check(unique.count == 1 && unique.first?.file == method, "优先章节文件，跳过同一错误的日志摘要和无文件名副本")
    let warning = "warning: main.tex:2: LaTeX Warning: Label 'fig:x' multiply defined."
    let log = ["note: Running TeX ...",warning,target,target,warning,
               "error: halted on potentially-recoverable error as specified"].joined(separator: "\n")
    let result = TeXDiagnostics.parse(log: log, main: main, failed: true)
    try check(result.count == 2 && result[0].severity == .error && result[1].severity == .warning,
              "保留首个真实错误，去重警告和摘要")
    try check(result[0].file == method && result[0].line == 19 && result[0].excerpt == lines[18],
              "无后缀子文件、行号和原始空格")
    try check(result[0].replacement == #"  \end{figure}    % keep this"# &&
              result[0].advice.contains("6") && result[0].title == "Mismatched environment", "只修改已核对的环境名")
    try check(result[1].title == "Duplicate label" && result[1].replacement == nil, "重复标签不能盲目替换")
    try check(TeXDiagnostics.parse(log:log, main:main, failed:true) == result, "标识稳定")
    let simple = TeXDiagnostic(severity: .warning, message: "m", title: "t", advice: "a")
    try check(!simple.id.isEmpty && simple.file == nil, "可构造无定位诊断")
    let staged = Portable.temp.appendingPathComponent("Folio-build-\(UUID())/source/sections/layout.tex")
    let other = TeXDiagnostics.parse(log: "error: \(staged.path):19: \(mismatch)", main:main,failed:true)
    try check(other.first?.file == method && other.first?.replacement == result[0].replacement,
              "还原快速编译临时视图路径")
    let explicit = TeXDiagnostics.parse(log: "error: \(colon.path):1: Undefined control sequence.", main: main, failed:true)
    try check(explicit.first?.file == colon && explicit.first?.excerpt == "chapter", "含冒号和中文的绝对路径")
    try verifyDiagnosticLanguage(result, log: log, main: main)
    try verifyClassicMessages(main)
    try verifyUnsafeLocations(main, folder:folder)
    try verifyLessCertainEdits(main, method:method, mismatch:target, lines:lines)
}

@MainActor
private func verifyDiagnosticLanguage(_ items: [TeXDiagnostic], log: String, main: URL) throws {
    let original = InterfaceLanguage.current
    defer { InterfaceLanguage.activate(original) }
    let english = try DiagnosticHint.prompt(for: items[0], context: .collect(main: main, item: items[0]))
    try check(english.contains("in English"), "The default diagnosis requests English")
    InterfaceLanguage.activate(.chinese)
    let chinese = try DiagnosticHint.prompt(for: items[0], context: .collect(main: main, item: items[0]))
    try check(chinese.contains("in Simplified Chinese"), "The diagnosis follows the interface language")
    try check(items[0].title == "环境起止不匹配" && items[0].advice.contains("第 6 行") &&
              items[1].title == "标签重复", "Displayed diagnoses switch languages without recompiling")
    let updated = TeXDiagnostics.parse(log: log, main: main, failed: true)
    try check(updated == items && updated[0].replacement == items[0].replacement,
              "Switching languages must not change identity or repair decisions")
    try check(DiagnosticHint.sanitized("password=REDACT") == "<已隐藏>", "Chinese redaction marker")
}

private func verifyClassicMessages(_ main: URL) throws {
    let log = "! Undefined control sequence.\r\n<recently read> \\oops\r\nl.2 \\oops\r\n"
    let classic = TeXDiagnostics.parse(log:log, main:main, failed:true)
    try check(classic.first?.file == main && classic.first?.line == 2 && classic.first?.excerpt == "  second ",
              "经典日志按 l. 定位，保留完整原始行")
    let examples = [
        ("Undefined control sequence.", "Undefined command"),
        ("Missing $ inserted.", "Math mode"),
        ("LaTeX Error: File 'figures/slide-00.pdf' not found.", "Image"),
        ("Unable to load picture or PDF file 'figure.png'.", "Image"),
        ("LaTeX Error: File 'xcolor.sty' not found.", "Package"),
        ("Package amsmath Error: Bad math environment delimiter.", "Math mode"),
        ("File ended while scanning use of a macro.", "brace"),
        ("Extra }, or forgotten $.", "brace"),
        ("LaTeX Error: File 'chapter.tex' not found.", "File"),
        ("failed to download resource", "download"),
        ("unknown failure", "Compilation")
    ]
    for (message, key) in examples {
        let parsed = TeXDiagnostics.parse(log: "error: ./main.tex:1: " + message, main: main, failed: true)
        try check(parsed.count == 1 && parsed[0].title.contains(key) && parsed[0].replacement == nil &&
                  !parsed[0].advice.isEmpty, "分类 " + key)
    }
    let warn = TeXDiagnostics.parse(log: "LaTeX Warning: Reference 'sec:x' on page 1 undefined on input line 2.",
                                    main: main, failed:false)
    try check(warn.first?.severity == .warning && warn.first?.line == 2 && warn.first?.title.contains("reference") == true,
              "经典交叉引用警告")
    let clean = "note: Running TeX ...\nwarning: warnings were issued by the TeX engine; use --print for details."
    try check(TeXDiagnostics.parse(log:clean, main:main, failed:false).isEmpty, "无需显示的摘要")
    try check(TeXDiagnostics.parse(log:clean, main:main, failed:true).first?.severity == .error, "错误兜底")
    try check(TeXDiagnostics.parse(log:"", main:main, failed:true).count == 1, "空日志兜底")
    let noise = (0..<90).map { "warning: main.tex:2: message \($0)" }.joined(separator:"\n")
    let many = TeXDiagnostics.parse(log:noise + "\nerror: main.tex:3: Failure", main:main, failed:true)
    try check(many.count <= 32 && many.first?.line == 3, "限量且优先保留后面的错误")
}

private func verifyUnsafeLocations(_ main: URL, folder: URL) throws {
    let root = main.deletingLastPathComponent()
    let fm = FileManager.default
    let outside = folder.appendingPathComponent("outside.tex")
    try Data("outside".utf8).write(to:outside)
    try fm.createSymbolicLink(at: root.appendingPathComponent("shortcut.tex"), withDestinationURL:outside)
    try fm.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL:folder)
    try fm.linkItem(at: outside, to: root.appendingPathComponent("hard.tex"))
    try Data("not a source".utf8).write(to: root.appendingPathComponent("figure.pdf"))
    for name in ["../outside.tex", "sections/../../outside.tex", "shortcut.tex", "alias/outside.tex",
                 "hard.tex", outside.path, "figure.pdf", "unknown", "/tmp/not-project/source/main.tex",
                 "file:///tmp/main.tex", "main.tex\0x"] {
        let d = TeXDiagnostics.parse(log:"error: \(name):1: Undefined control sequence.", main:main, failed:true)
        try check(d.first?.file == nil && d.first?.excerpt == nil && d.first?.replacement == nil, "不可信来源不能定位")
    }
}

private func verifyLessCertainEdits(_ main: URL, method: URL, mismatch: String, lines: [String]) throws {
    for (index,value) in [(5,#" % \begin{figure}"#), (18,#" % \end{figure*}"#),
                          (18,#" \end{figure*}\end{figure*}"#), (14,"a"),
                          (5,#"\begin{table}"#), (18,#"\end{table}"#)] {
        var changed = lines
        changed[index] = value
        try Data(changed.joined(separator: "\n").utf8).write(to: method)
        let parsed = TeXDiagnostics.parse(log: mismatch, main: main, failed:true)
        try check(parsed.count == 1 && parsed[0].replacement == nil, "注释、嵌套或过期诊断不得产生自动修复")
    }
}
