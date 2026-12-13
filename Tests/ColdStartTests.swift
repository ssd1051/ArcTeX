import Foundation
import PDFKit

/// First-run downloads can take minutes. Finish them before measuring live
/// editing or running short, intentionally cache-only paragraph previews.
@MainActor
func runColdStartTests() async throws {
    let root = Portable.temp.appendingPathComponent("First run \(UUID())", isDirectory: true)
    let example = URL(fileURLWithPath: "Resources/Example", isDirectory: true)
    try FileManager.default.copyItem(at: example, to: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let main = root.appendingPathComponent("main.tex")
    let sample = try await TeXEngine.compile(main: main)
    try check(PDFDocument(data: sample.pdf)?.pageCount == 1, "The bundled example must compile on first launch")
    let initial = InterfaceLanguage.current
    defer { InterfaceLanguage.activate(initial) }
    for language in InterfaceLanguage.allCases {
        InterfaceLanguage.activate(language)
        let source = ArticleTemplate.starter
        let heading = language == .english ? "Introduction" : "引言"
        try check(source.contains(heading), "New projects follow the selected language")
        try Data(source.utf8).write(to: main)
        let result = try await TeXEngine.compile(main: main)
        try check(PDFDocument(data: result.pdf)?.pageCount == 1, "Starter template failed in \(language.title)")
    }
    let proof = #"""
    \documentclass{article}
    \usepackage{amsmath,amssymb,xcolor,natbib,booktabs}
    \begin{document}
    {\fontsize{9bp}{10.8bp}\selectfont
    \font\FolioRoman="[LinLibertine_R.otf]" at 9bp\FolioRoman
    \paragraph{Preview} An \emph{edited} fragment with $\beta=\sqrt{2}$ and \textbf{a heading}.}
    \paragraph{Text} \emph{Italic text} $\beta=\sqrt{2}$ and $\sum_i x_i = \frac{1}{2}$
    \begin{itemize}\item A list\end{itemize}
    \end{document}
    """#
    try Data(proof.utf8).write(to: main)
    _ = try await TeXEngine.compile(main: main)
}
