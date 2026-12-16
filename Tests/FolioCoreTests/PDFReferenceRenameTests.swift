import Foundation

func runPDFReferenceRenameTests() throws {
    let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        .appendingPathComponent("Build/RenamePDF-\(UUID())", isDirectory: true)
    let fixture = RenamePDFFixture(root: directory)
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: directory) }
    for name in [fixture.old, "main.tex", "chapters/article.tex", "images/slide-foo.pdf"] { try fixture.add(name) }
    try testRenameDirect(fixture)
    try testRenameExcluded(fixture)
    try testRenameSearch(fixture)
    try testRenameSafety(fixture)
    try testPDFRenameCollisions(fixture)
}

private struct RenamePDFFixture {
    let root: URL
    let old = "figures/slide-foo.pdf"
    let new = "figures/我的图 2.pdf"

    func add(_ name: String) throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(name.utf8).write(to: url, options: .withoutOverwriting)
    }

    func replace(_ text: String, main: String? = nil, target: String? = nil) throws -> String {
        let file = root.appendingPathComponent(main == nil ? "main.tex" : "chapters/article.tex")
        let changes = try PDFReferenceRename.rewrite(text, from: old, to: target ?? new,
                                                    mainText: main ?? text, root: root, file: file)
        var end = 0
        for change in changes {
            try check(change.range.location >= end && Range(change.range, in: text) != nil && change.isReplacement,
                      "补丁按 UTF-16 升序排列且不重叠")
            end = NSMaxRange(change.range)
        }
        return changes.reversed().reduce(text) {
            ($0 as NSString).replacingCharacters(in: $1.range, with: $1.replacement)
        }
    }
}

private func testRenameDirect(_ f: RenamePDFFixture) throws {
    let lines = [
        "标题 🪐 e\u{301}",
        #"\includegraphics[width=\linewidth]{figures/slide-foo.pdf}"#,
        #"\includegraphics * [page=5,trim={0 1 2 3},clip] % 注释保留"#,
        #" { ./figures/slide-foo.pdf }"#,
        #"\includegraphics*[width=.53\textwidth]{figures/slide-foo}\includegraphics{./figures/slide-foo}"#,
        #"\includepdf[pages={1,3},pagecommand={\thispagestyle{empty}}]{figures/slide-foo.pdf}"#,
        #"\includegraphics[1,2][3,4]{figures/slide-foo.pdf}"#,
        #"50\% \includegraphics{figures/slide-foo.pdf}"#
    ]
    let text = lines.joined(separator: "\r\n")
    let expected = text.replacingOccurrences(of: "slide-foo", with: "我的图 2")
    try check(try f.replace(text) == expected, "跨行、星号、可选参数、多个引用和页码均保留")
    try check(try f.replace(text, target: f.old) == text, "同名时不修改")
}

private func testRenameExcluded(_ f: RenamePDFFixture) throws {
    let untouched = #"""
    figures/slide-foo.pdf
    \texttt{figures/slide-foo.pdf}
    % \includegraphics{figures/slide-foo.pdf}
    \\includegraphics{figures/slide-foo.pdf}
    \verb|\includegraphics{figures/slide-foo.pdf}|
    \verb*!\includepdf{figures/slide-foo.pdf}!
    \begin{verbatim}
      \includegraphics{figures/slide-foo.pdf}
    \end{verbatim}
    \begin{lstlisting}[language=tex]
    \includepdf{figures/slide-foo.pdf}
    \end{lstlisting}
    \begin{minted}{tex}
    \includegraphics{figures/slide-foo.pdf}
    \end{minted}
    \includegraphics{images/slide-foo.pdf}
    \includegraphics{figures/slide-foo.pdf.old}
    \includegraphics{figures/slide-foo-2.pdf}
    \includegraphics{\mydir/slide-foo.pdf}
    \includegraphics{figures/\name.pdf}
    \includegraphics{../figures/slide-foo.pdf}
    \includegraphics{/figures/slide-foo.pdf}
    \includegraphics{\detokenize{figures/slide-foo.pdf}}
    \includegraphics{figures/slide-foo.png}
    \includegraphics{figures/slide-foo.pdf
    """#
    try check(try f.replace(untouched) == untouched, "排除示例环境、注释、相似文件、宏和不完整命令")
    let verb = #"\verb|%| \includegraphics{figures/slide-foo.pdf}"#
    try check(try f.replace(verb) == verb.replacingOccurrences(of:f.old,with:f.new), "行内示例中的百分号不影响真命令")
}

private func testRenameSearch(_ f: RenamePDFFixture) throws {
    let ref = #"\includegraphics{slide-foo.pdf} \includepdf[pages=-]{slide-foo}"#
    let expected = ref.replacingOccurrences(of: "slide-foo", with: "我的图 2")
    let inherited = #"\graphicspath{{./figures/}{images/}}\input{chapters/article}\graphicspath{{images/}}"#
    try check(try f.replace(ref, main: inherited) == expected, "子文件沿用引入前生效的 graphicspath")
    try check(try f.replace(ref, main: #"\graphicspath{{figures/}}\input{independent}"#) == ref,
              "未被主文件引用的另一份文稿不继承其短路径")
    let prefix = #"\graphicspath{{images/}{figures/}}"#
    try check(try f.replace(prefix + ref) == prefix + ref, "尊重目录优先级")
    let scoped = #"\graphicspath{{figures/}}{\graphicspath{{images/}}"# + ref + "}"
    try check(try f.replace(scoped + ref) == scoped + expected, "分组内的图片目录不外泄")
    try check(try f.replace(ref, main: #"\graphicspath{{\dir/}{figures/}}"#) == ref, "动态目录有歧义时跳过")
    try check(try f.replace(ref, main: #"%\graphicspath{{figures/}}"#) == ref, "不识别注释中的搜索路径")
    try f.add("我的图 2.pdf")
    let explicit = #"\includegraphics{figures/我的图 2.pdf} \includepdf[pages=-]{figures/我的图 2.pdf}"#
    try check(try f.replace(ref, main: inherited) == explicit, "短路径重命名后被同名文件遮蔽则改用明确路径")
    try f.add("slide-foo.pdf")
    try check(try f.replace(ref, main: inherited) == ref, "根目录同名文件优先")
    try f.add("figures/slide-foo.png")
    let ambiguous = #"\includegraphics{figures/slide-foo}"#
    try check(try f.replace(ambiguous) == ambiguous, "不同扩展名冲突时不猜测")
    try check(try f.replace(#"\includegraphics{figures/slide-foo.pdf}"#) == #"\includegraphics{figures/我的图 2.pdf}"#,
              "有明确扩展名时忽略同名 PNG")
}

private func testRenameSafety(_ f: RenamePDFFixture) throws {
    let ref = #"\includegraphics{figures/slide-foo.pdf}"#
    for target in ["figures/../escape.pdf", f.root.appendingPathComponent("bad.pdf").path, "figures/a%more.pdf", "figures/a#b.pdf",
                   "figures/inject}\\evil{.pdf", "figures/invalid\nname.pdf", "figures/noext", "figures/image.png"] {
        try expectFailure { _ = try f.replace(ref, target: target) }
    }
    let other = f.root.deletingLastPathComponent().appendingPathComponent("outside.tex")
    try expectFailure {
        _ = try PDFReferenceRename.rewrite(ref, from:f.old, to:f.new, mainText:ref, root:f.root, file:other)
    }
    try check(try Data(contentsOf:f.root.appendingPathComponent(f.old)) == Data(f.old.utf8), "生成补丁不写文件")
}

private func testPDFRenameCollisions(_ fixture: RenamePDFFixture) throws {
    let original = fixture.root.appendingPathComponent(fixture.old)
    let target = fixture.root.appendingPathComponent(fixture.new)
    let ref = #"\includegraphics{figures/slide-foo.pdf}"#
    let fm = FileManager.default
    try fm.createSymbolicLink(at: target, withDestinationURL: original)
    try expectFailure { _ = try fixture.replace(ref) }
    try fm.removeItem(at: target)
    try fixture.add(fixture.new)
    try expectFailure { _ = try fixture.replace(ref) }
    try check(try Data(contentsOf: target) == Data(fixture.new.utf8), "Never overwrite an existing PDF")
    try check(try Data(contentsOf: original) == Data(fixture.old.utf8), "Keep the source PDF on collision")
}
