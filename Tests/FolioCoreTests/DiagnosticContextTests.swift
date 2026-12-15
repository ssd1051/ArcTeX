import Foundation

func runDiagnosticContextTests() throws {
    let fm = FileManager.default
    let folder = Portable.temp.appendingPathComponent("Context-\(UUID())", isDirectory:true)
    try Portable.requireLocal(folder)
    let project = folder.appendingPathComponent("Paper", isDirectory:true)
    try fm.createDirectory(at: project, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at:folder) }
    let main = project.appendingPathComponent("main.tex")
    func write(_ name:String, _ text:String) throws {
        let location = project.appendingPathComponent(name)
        try fm.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories:true)
        try Data(text.utf8).write(to:location)
    }
    let source = "chapters/方法 2.tex"
    try write("main.tex", #"""
    \documentclass{article}
    \input{cycle}
    % \input{chapters/方法 2}
    \begin{verbatim}
    \input{chapters/方法 2}
    \end{verbatim}
    \input{other}
    \include{parts/contents}
    \bibliography{refs/library}
    """#)
    try write("cycle.tex", #"\input{main}"#)
    try write("parts/contents.tex", #"\input{chapters/方法 2}"#)
    try write("other.tex", #"UNRELATED_CHAPTER \includegraphics{figures/other.pdf}"#)
    try write("refs/library.bib", "BIBLIOGRAPHY_MUST_NOT_LEAK")
    try write("figures/plot 1.pdf", "PDF_MUST_NOT_LEAK")
    try write("figures/other.pdf", "UNRELATED_IMAGE")
    let code = [
        #"Distant text \includegraphics{figures/other.pdf}"#,
        #"  \begin{figure}"#,
        #"  \includegraphics[width=\linewidth]{figures/plot 1.pdf}"#,
        "DO_NOT_SEND_MIDDLE_CONTENT", "ordinary", "ordinary", "ordinary",
        "  % HIDDEN_COMMENT", "  api_key=HIDDEN_VALUE",
        #"  \caption{Scale 25\%} % PRIVATE_TAIL"#,
        #"  \end{figure*}"#,
        #"  \includegraphics{figures/other.pdf}"#,
        "  text \(folder.path)/HIDDEN_PATH",
        "Next text", "OUTSIDE_WINDOW", #"We cite \cite{paper}."#
    ]
    try write(source,code.joined(separator:"\r\n"))
    let msg = #"LaTeX Error: \begin{figure} on input line 2 ended by \end{figure*}."#
    let item = TeXDiagnostics.parse(log:"error: \(source):11: \(msg)",main:main,failed:true)[0]
    let context = DiagnosticContext.collect(main:main,item:item)
    try check(context.main == "main.tex" && context.source == source, "主文稿与子文件使用相对路径")
    try check(context.paths == ["main.tex", "parts/contents.tex", source, "figures/plot 1.pdf"],
              "从循环和无关章节中找到真实引入链，限定当前图")
    try check(context.lines.contains { $0.hasPrefix("2:") && $0.contains(#"\begin{figure}"#) } &&
              context.lines.contains { $0.hasPrefix("11:") && $0.contains(#"\end{figure*}"#) } &&
              context.lines.contains { $0.hasPrefix("10:") && $0.contains(#"25\%"#) }, "起止行号和转义百分号")
    let encoded = String(decoding:try JSONEncoder().encode(context),as:UTF8.self)
    for excluded in ["UNRELATED","HIDDEN","MUST_NOT_LEAK","PRIVATE_TAIL","DO_NOT_SEND","OUTSIDE_WINDOW",
                     folder.lastPathComponent, "other.pdf", "library.bib"] {
        try check(!encoded.contains(excluded), "上下文不应夹带无关内容")
    }
    let cite = TeXDiagnostics.parse(log:"error: \(source):16: Citation 'paper' undefined",main:main,failed:true)[0]
    let references = DiagnosticContext.collect(main:main,item:cite)
    try check(references.paths.contains("refs/library.bib") && !references.paths.contains("figures/other.pdf"),
              "引用错误包含文献路径，不读取其它图")
    let bib = TeXDiagnostic(severity:.error,file:project.appendingPathComponent("refs/library.bib"),line:1,
                            message:"invalid bibliography",title:"",advice:"")
    let bibData = DiagnosticContext.collect(main:main,item:bib)
    try check(bibData.lines.isEmpty && bibData.source == "refs/library.bib", "非 TeX 不发送文件内容")
    try verifyContextBoundary(main:main,folder:folder)
    try verifyDiagnosticPrivacy(main: main, write: write)
    try verifyPrivateBlocks(main: main, write: write)
    try verifyFigureScope(main:main,write:write)
    try write(source, "EXTERNAL_EDIT")
    let changed = DiagnosticContext.collect(main:main,item:item)
    try check(changed.lines.isEmpty && !changed.paths.contains("figures/plot 1.pdf"), "文稿更新后不发送过期上下文")
}

private func verifyContextBoundary(main:URL, folder:URL) throws {
    let fm = FileManager.default
    let root = main.deletingLastPathComponent()
    let outer = folder.appendingPathComponent("outside.tex")
    try Data("LEAK".utf8).write(to:outer)
    try fm.createSymbolicLink(at:root.appendingPathComponent("linked.tex"),withDestinationURL:outer)
    try fm.createSymbolicLink(at:root.appendingPathComponent("redirect"),withDestinationURL:folder)
    try fm.linkItem(at:outer,to:root.appendingPathComponent("hard.tex"))
    try Data("LEAK".utf8).write(to:root.appendingPathComponent("secret.tex"))
    func context(_ path:String, file:URL? = nil) -> DiagnosticContext {
        let d = TeXDiagnostic(severity:.error,file:file,line:1,message:"LaTeX Error: File '\(path)' not found.",
                              title:"",advice:"")
        return DiagnosticContext.collect(main:main,item:d)
    }
    for unsafe in ["../outside.tex", "/tmp/unsafe.pdf", "secrets/a.tex", ".env", "credentials.tex",
                   "linked.tex","redirect/fake.pdf","hard.tex","secret.tex","file:///tmp/not.pdf","hello.exe",
                   "http://example.com/image.pdf", "secret/token.txt", "a/../../bad.tex"] {
        let item = context(unsafe,file:root.appendingPathComponent(unsafe))
        try check(item.source == nil && item.paths == ["main.tex"] && item.lines.isEmpty,
                  "不附带越界、无关或敏感文件")
    }
    let missing = context("figures/missing image.png")
    try check(missing.paths == ["main.tex","figures/missing image.png"], "保留安全的缺失图片相对路径")
    let nested = context("figures/missing image.png",file:outer)
    try check(nested.source == nil && nested.lines.isEmpty, "工程外报错不能读取源码")
    let invalid = DiagnosticContext.collect(main:root.appendingPathComponent("linked.tex"),
        item:TeXDiagnostic(severity:.error, message:"error",title:"",advice:""))
    try check(invalid.paths.isEmpty && invalid.lines.isEmpty && invalid.source == nil, "不可用的主文稿不收集路径")
}

private func verifyFigureScope(main: URL, write: (String,String) throws -> Void) throws {
    try write("images/chart.pdf","IMAGE")
    try write("figures/extra.png","IMAGE")
    try write("local/chart.png","IMAGE")
    try write("graphics.tex", #"""
    \graphicspath{{figures/}{images/}}
    \input{chapter}
    \graphicspath{{local/}}
    """#)
    try write("chapter.tex", #"""
    \begin{figure}\includegraphics{other}\end{figure}
    \begin{figure*}
      \includegraphics[width=0.9\linewidth]{chart}
      % \includegraphics{other}
      \caption{Example}
    \end{figure*}
    \caption{Outside}
    \graphicspath{{local/}}
    \begin{figure}
      \caption{Before image}
      text
      text
      text
      \includegraphics{chart}
    \end{figure}
    \graphicspath{{redirect/}}
    \includegraphics{outside}
    \graphicspath{{../}}
    \includegraphics{outside}
    """#)
    let root = main.deletingLastPathComponent()
    let entry = root.appendingPathComponent("graphics.tex")
    let outer = root.deletingLastPathComponent().appendingPathComponent("outside.pdf")
    try Data("OUTSIDE".utf8).write(to:outer)
    func paths(_ line:Int) -> [String] {
        let issue = TeXDiagnostics.parse(log:"error: chapter.tex:\(line): Missing $ inserted.",main:entry,failed:true)[0]
        return DiagnosticContext.collect(main:entry,item:issue).paths
    }
    let base = ["graphics.tex", "chapter.tex"]
    try check(paths(5) == base + ["images/chart.pdf"], "caption 仅带当前双栏图，主文稿的图片目录应在引入前生效")
    try check(paths(7) == base, "图外报错不携带相邻图片")
    try check(paths(10) == base + ["local/chart.png"], "章节内路径覆盖主文件，标题在图片前也可定位")
    try check(paths(17) == base && paths(19) == base, "拒绝把图片目录指向链接或上级")
    try write("chapter.tex", #"""
    \begin{figure}
    \includegraphics{extra}
    \caption{Alpha}
    \end{figure}
    \begin{figure}
    \includegraphics{chart}
    \caption{Beta}
    \end{figure}
    """#)
    try check(paths(3) == base + ["figures/extra.png"] && paths(7) == base + ["images/chart.pdf"],
              "相邻两张图各自保留其包含的资源")
}

private func verifyDiagnosticPrivacy(main: URL, write: (String, String) throws -> Void) throws {
    let marker = UUID().uuidString
    let address = "sender" + marker + "@example.invalid"
    let local = "/" + ["Research files", marker, "paper.tex"].joined(separator: "/")
    let secrets = [
        local, "Invalid input '\(local)'", local.replacingOccurrences(of: "/", with: "%2F"),
        "file:" + "//" + local, #"C:\Work\"# + marker, address,
        #"api\_key="# + marker, "refresh_token: \(marker)", "token = \(marker)",
        "Bearer \(marker)", "\\author{\(marker)}", "\\email{\(marker)}"
    ]
    for row in secrets {
        try check(DiagnosticHint.sanitized(row) == "<redacted>", "Sensitive information must not enter the request")
        try check(DiagnosticHint.safeReplacement(row) == nil, "Reject sensitive replacement text")
    }
    for token in ["<redacted>", "<已隐藏>"] {
        try check(DiagnosticHint.safeReplacement(token) == nil, "Neither placeholder can replace source text")
    }
    let title = #"  \section{Rate 50\%}"#
    let excerpt = title + " % " + marker
    try write("focus.tex", [local, address, excerpt, "token=\(marker)", "Use a/b."].joined(separator:"\n"))
    let issue = TeXDiagnostics.parse(log:"error: focus.tex:3: Missing $ inserted.", main:main, failed:true)[0]
    let context = DiagnosticContext.collect(main:main, item:issue)
    let prompt = try DiagnosticHint.prompt(for:issue, context:context)
    try check(!prompt.contains(marker) && context.lines.contains("5: Use a/b."), "Hide local names and TeX comments")
    let payload = try JSONSerialization.jsonObject(with:Data(prompt.split(separator:"\n").last!.utf8)) as? [String:Any]
    try check((payload?["line"] as? String)?.contains(title.trimmingCharacters(in:.whitespaces)) == true,
              "Retain an escaped percent before a private comment")
    try check(!DiagnosticHint.allowsReplacement(for:issue) && payload?["allow_replacement"] as? String == "no",
              "The omitted comment must not be discarded by a whole-line AI replacement")
    let summary = TeXDiagnostic(severity:.error, message:"Bad \(local)", title:"", advice:"")
    let forged = DiagnosticContext(main:local, source:address, paths:[local,"../\(marker).tex"], lines:["6: password=\(marker)"])
    try check(try !DiagnosticHint.prompt(for:summary, context:forged).contains(marker),
              "Check the final payload even for a manually supplied context")
}

private func verifyPrivateBlocks(main: URL, write: (String, String) throws -> Void) throws {
    let marker = UUID().uuidString
    let hidden = "Anonymous \(marker)"
    let samples = [
        [#"\author[short]{"#, #"\textbf{A} % }"#, hidden, "}"],
        [#"\thanks"#, "{", hidden, "}"],
        [#"\email{"#, hidden, "}"],
        [#"\affiliation{"#, #"\{ \}"#, hidden, "}"],
        [#"\begin{comment}"#, hidden, #"\end{comment}"#],
        [#"\begin{acknowledgments}"#, hidden, #"\end{acknowledgments}"#],
        [#"\author{"#] + Array(repeating: "anonymous", count: 145) + [hidden, "}"]
    ]
    for block in samples {
        let text = (block + ["Public sentence.", "Second sentence."]).joined(separator:"\n")
        try write("metadata.tex", text)
        func issue(_ number: Int, _ message: String) -> TeXDiagnostic {
            TeXDiagnostics.parse(log: "error: metadata.tex:\(number): \(message)", main: main, failed: true)[0]
        }
        let nearby = issue(block.count + 1, "Missing $ inserted.")
        let context = DiagnosticContext.collect(main: main, item: nearby)
        try check(context.lines.contains(where: { $0.hasSuffix("Second sentence.") }) &&
                  DiagnosticHint.allowsReplacement(for: nearby), "A closed private block must not hide later prose")
        try check(try !DiagnosticHint.prompt(for: nearby, context: context).contains(marker),
                  "Private metadata and comment bodies must not enter the context window")
        let target = issue(block.firstIndex(of: hidden)! + 1, "Missing $ inserted. \(marker)")
        let packet = try DiagnosticHint.prompt(for: target, context: .collect(main: main, item: target))
        try check(!packet.contains(marker) && !DiagnosticHint.allowsReplacement(for: target),
                  "Do not send a private target or compiler echo, or automatically analyze it")
        let hint = DiagnosticHint(explanation: "sample", replacement: "different")
        try check(hint.restricted(to: target).replacement == nil, "Do not offer AI edits for hidden lines")
    }
}
