import Foundation
import PDFKit

func runFragmentTeXTests() async throws {
    let preamble = #"""
    \documentclass[acmtog,review]{acmart}
    \newcommand{\method}{QuickProof}
    \newcommand{\todo}[1]{\textcolor{red}{[TODO: #1]}}
    \newcommand{\prelim}[1]{\textcolor{blue}{#1}}
    \newcommand{\snoop}{\input{private}}
    """#
    let aux = #"""
    \relax
    \newlabel{sec:one}{{16}{7}{Ignored heading}{section.16}{}}
    \bibcite{sample}{{1}{2025}{{Swift et~al\mbox  {.}}}{{}}}
    \input{private}
    """#
    let start = ProcessInfo.processInfo.systemUptime
    let data = try await FragmentTeX.render(
        fragment: #"\paragraph{Test} \method{} reports \prelim{128} \emph{pixels} in Sec.~\ref{sec:one}. \citet{sample} measured $\beta = \sqrt{2}$. \todo{finish}"#,
        preamble: preamble, aux: Data(aux.utf8), width: 248, size: 9, indent: false)
    print(String(format: "Fragment %.3f s", ProcessInfo.processInfo.systemUptime - start))
    let page = try fragmentPage(data)
    let text = page.string ?? ""
    try check(text.contains("QuickProof") && text.contains("128") && text.contains("16"), "自定义宏与引用 \(text)")
    try check(text.contains("Swift") && text.contains("2025"), "作者年份 \(text)")
    let bounds = page.bounds(for: .mediaBox)
    try check((247...260).contains(bounds.width) && (16...100).contains(bounds.height), "局部尺寸 \(bounds)")
    let simple = try await FragmentTeX.render(fragment: "A short line.", preamble: "", aux: nil,
                                               width: 248, size: 10, indent: true)
    let simplePage = try fragmentPage(simple)
    try check(simplePage.bounds(for: .mediaBox).height < bounds.height, "随段落高度裁切")
    let math = try await FragmentTeX.render(
        fragment: #"\begin{itemize}\item Narrow.\item More.\end{itemize}\begin{equation}\sum_i x_i = \frac{1}{2}\end{equation}"#,
        preamble: "", aux: nil, width: 200, size: 10, indent: false)
    try check(try fragmentPage(math).string?.contains("More.") == true, "公式及列表")
    let missing = try await FragmentTeX.render(fragment: #"See \ref{none}, and \cite{none}."#,
                                                preamble: "", aux: nil, width: 200, size: 10, indent: false)
    try check(try fragmentPage(missing).string?.contains("?") == true, "未解析引用保留问号")
    for invalid in ["", #"\input{secret}"#, #"\csname input\endcsname"#, #"\snoop"#,
                    #"\begin{document} hello\end{document}"#, #"\includegraphics{test.png}"#,
                    #"\write18{test}"#, #"\openin1=secret"#, "^^5cinput", "\\foo{"] {
        do {
            _ = try await FragmentTeX.render(fragment: invalid, preamble: preamble, aux: nil,
                                              width: 220, size: 10, indent: false)
            throw CheckFailure(message: "必须拒绝不支持的片段 \(invalid)")
        } catch let failed as CheckFailure { throw failed } catch { continue }
    }
    let lone = try await FragmentTeX.render(fragment: #"\item A list entry."#, preamble: "",
                                            aux: nil, width: 225, size: 10, indent: false)
    try check(try fragmentPage(lone).string?.contains("list entry") == true, "单独条目")
    let numeric = try await FragmentTeX.render(fragment: #"Sec.~\ref{s}, \cite{n}."#, preamble: "",
                                               aux: Data("\\newlabel{s}{{2}{7}}\n\\bibcite{n}{8}\n".utf8),
                                               width: 225, size: 10, indent: false)
    try check(try fragmentPage(numeric).string?.contains("8") == true, "数字引用")
    let chinese = try await FragmentTeX.render(fragment: "中文论文测试。", preamble: "", aux: nil,
                                                width: 225, size: 10, indent: false)
    try check(try fragmentPage(chinese).string?.contains("中文") == true, "中文排版")
    let pending = Task { try await FragmentTeX.render(fragment: "Cancel", preamble: "", aux: nil,
                                                       width: 248, size: 10, indent: false) }
    pending.cancel()
    do { _ = try await pending.value; throw CheckFailure(message: "预览应可取消") }
    catch is CancellationError {}
}

private func fragmentPage(_ data: Data) throws -> PDFPage {
    guard let pdf = PDFDocument(data: data), pdf.pageCount == 1, let page = pdf.page(at: 0) else {
        throw CheckFailure(message: "局部排版必须生成一页")
    }
    return page
}

#if TEST_FRAGMENT
@main struct FragmentRunner {
    static func main() async {
        do { try await runFragmentTeXTests(); print("PASS") }
        catch { print(error.localizedDescription); exit(1) }
    }
}
#endif
