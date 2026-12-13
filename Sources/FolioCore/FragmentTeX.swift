import CoreGraphics
import Foundation

/// This isolated proof cannot replace final pagination, float placement or counters.
enum FragmentTeX {
    private enum Unavailable: LocalizedError {
        case unsupported, cacheMiss, invalidPDF
        var errorDescription: String? {
            switch self {
            case .unsupported: return L("This fragment requires a full build.", "该片段需要整篇排版。")
            case .cacheMiss:
                return L(
                    "The preview needs an uncached package or the fragment is incomplete.",
                    "局部预览的宏包未缓存或内容暂时不完整。"
                )
            case .invalidPDF: return L("Could not read the temporary preview for this paragraph.", "无法读取该段落的临时预览。")
            }
        }
    }

    static func render(fragment: String, preamble: String, aux: Data?,
                       width: Double, size: Double, indent: Bool, leading: Double? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard let binary = TeXEngine.executable, (48...1800).contains(width), (5...36).contains(size),
              fragment.utf8.count <= 32_768, !fragment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw Unavailable.unsupported }
        let header = String(preamble.prefix(128_000))
        let macros = definitions(header)
        guard permitted(fragment, additional: macros.names) else { throw Unavailable.unsupported }
        let fm = FileManager.default
        let work = TeXStorage.current.temporaryDirectory.appendingPathComponent("Folio-part-\(UUID())")
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let refs = referenceRecords(aux)
        let body = fragment.range(of: #"^\s*\\item\b"#, options: .regularExpression) == nil
            ? fragment : "\\begin{itemize}\n" + fragment + "\n\\end{itemize}"
        let contents = document(body, header, macros.lines, refs, width, size, indent, leading)
        try Data(contents.utf8).write(to: work.appendingPathComponent("part.tex"), options: .withoutOverwriting)
        if !refs.isEmpty {
            try Data(refs.utf8).write(to: work.appendingPathComponent("part.aux"), options: .withoutOverwriting)
        }
        try await typeset(binary: binary, in: work)
        let bytes = try Data(contentsOf: work.appendingPathComponent("part.pdf"))
        try Task.checkCancellation()
        guard let stream = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(stream),
              pdf.numberOfPages == 1, let page = pdf.page(at: 1),
              (0.5...4000).contains(page.getBoxRect(.mediaBox).height) else { throw Unavailable.invalidPDF }
        return bytes
    }

    private static func typeset(binary: URL, in work: URL) async throws {
        let job = Process()
        job.executableURL = binary
        job.arguments = ["--untrusted", "--only-cached", "--reruns", "0", "--color", "never", "part.tex"]
        job.currentDirectoryURL = work
        job.standardInput = FileHandle.nullDevice
        job.standardOutput = FileHandle.nullDevice
        #if TEST_FRAGMENT
        job.standardError = FileHandle.standardError
        #else
        job.standardError = FileHandle.nullDevice
        #endif
        try await TeXEngine.run(job, timeout: .seconds(2))
        guard job.terminationStatus == 0 else { throw Unavailable.cacheMiss }
    }

    private static func document(_ body: String, _ header: String, _ definitions: [String],
                                 _ refs: String, _ width: Double, _ size: Double, _ indent: Bool, _ leading: Double?) -> String {
        let acm = header.contains("{acmart}")
        let cjk = body.range(of: #"[\u2e80-\u9fff\uf900-\ufaff]"#, options: .regularExpression) != nil
        let usesCites = body.contains(#"\cite"#) || body.contains(#"\nocite"#) || refs.contains(#"\bibcite"#)
        let authorYear = header.contains("authoryear") ||
            refs.range(of: #"\\bibcite\{[^}\n]+\}\{\{[^}\n]*\}\{\d{4}"#, options: .regularExpression) != nil
        var config = [#"\documentclass{article}"#, #"\usepackage{amsmath,amssymb,xcolor}"#]
        if usesCites {
            config.append(authorYear ? #"\usepackage[authoryear,round]{natbib}"# : #"\usepackage[numbers]{natbib}"#)
        }
        if body.contains(#"\begin{tabular"#) { config.append(#"\usepackage{booktabs}"#) }
        if cjk {
            config.append(#"\usepackage{xeCJK}\setCJKmainfont[BoldFont=FandolSong-Bold.otf]{FandolSong-Regular.otf}"#)
        }
        config += definitions
        let font = acm ? #"\font\FolioRoman="[LinLibertine_R.otf]" at \#(size)bp\FolioRoman"# : ""
        return config.joined(separator: "\n") + "\n" + #"""
        \begin{document}
        \pagestyle{empty}
        \hoffset=-1in \voffset=-1in
        \hsize=\#(width)bp \textwidth=\hsize \columnwidth=\hsize \linewidth=\hsize
        \fontsize{\#(size)bp}{\#(leading ?? size * 1.2)bp}\selectfont
        \#(font)
        \parindent=\#(indent ? size : 0)bp
        \setbox0=\vbox{\hsize=\#(width)bp \linewidth=\hsize \textwidth=\hsize
        \emergencystretch=1em
        \#(body)
        \par}
        \setbox2=\vbox{\kern3bp\hbox{\kern3bp\box0\kern3bp}\kern3bp}
        \shipout\hbox{\special{papersize=\the\wd2,\the\ht2}\box2}
        \end{document}
        """#
    }

    // Accept a bounded subset of LaTeX. No arbitrary manuscript class, file
    // commands or aux program can run in the extra typesetting process.
    private static let commands = Set("""
    begin end paragraph subparagraph section subsection subsubsection emph textit textbf texttt textsc
    textrm textnormal textsf textsl textup textsuperscript textsubscript underline hbox mbox fbox
    textcolor color colorbox normalfont bfseries itshape scshape sffamily ttfamily rmfamily footnotesize
    scriptsize small normalsize large Large tiny noindent indent newline linebreak par quad qquad hfill
    vspace hspace bigskip medskip smallskip relax space textendash textemdash textasciitilde textbackslash
    LaTeX TeX ldots dots cdots vdots ddots item label ref pageref eqref cite citep citet
    citeauthor citeyear citeyearpar nocite shortstack centering raggedright raggedleft toprule
    midrule bottomrule cmidrule multicolumn addlinespace hline tabularnewline natexlab
    frac tfrac dfrac sqrt binom dbinom text mathrm mathit mathbf mathbb mathcal mathsf mathfrak
    mathop mathbin mathrel mathord mathnormal operatorname boldsymbol boxed overset
    underset stackrel substack overline underline overbrace underbrace vec hat widehat bar tilde
    widetilde dot ddot acute grave breve check mathring displaystyle textstyle scriptstyle scriptscriptstyle
    alpha beta gamma delta epsilon varepsilon zeta eta theta vartheta iota kappa lambda mu nu xi
    pi varpi rho varrho sigma varsigma tau upsilon phi varphi chi psi omega
    Gamma Delta Theta Lambda Xi Pi Sigma Upsilon Phi Psi Omega left right big Big bigg Bigg bigl bigr
    Bigl Bigr biggl biggr Biggl Biggr langle rangle lvert rvert lVert rVert Vert vert
    lfloor rfloor lceil rceil backslash mid colon sum prod coprod int iint iiint oint partial nabla
    infty limits nolimits min max log sin cos tan tanh exp lim inf sup arg det gcd ln arcsin arccos
    arctan times cdot ast star circ otimes oplus odot div pm mp le leq ge geq ne neq approx equiv
    sim simeq propto ll gg prec succ subset supset subseteq supseteq in notin ni forall exists neg
    emptyset varnothing cup cap land lor wedge vee perp parallel top bot implies iff rightarrow
    leftarrow Leftarrow Rightarrow leftrightarrow Leftrightarrow mapsto to gets longrightarrow
    longleftarrow longleftrightarrow Longrightarrow nonumber notag tag intertext phantom
    hphantom vphantom rule mod bmod pmod ell hbar Re Im prime triangle square
    """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let environments = Set("""
    equation equation* align align* alignat alignat* alignedat flalign flalign* aligned split gather gather* gathered multline multline*
    cases matrix bmatrix pmatrix vmatrix Vmatrix smallmatrix itemize enumerate description
    center flushleft flushright quote quotation tabular math displaymath
    """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let token = try! NSRegularExpression(pattern: #"\\(?:([A-Za-z]+)|(.))"#)
    private static let definition = try! NSRegularExpression(
        pattern: #"^\\newcommand\s*\{\\([A-Za-z]+)\}\s*(?:\[[1-9]\])?\s*\{(.*)\}$"#)
    private static let label = try! NSRegularExpression(
        pattern: #"^\\newlabel\{([A-Za-z0-9:_.,+-]+)\}\{\{([^{}\\%#]*)\}\{([^{}\\%#]*)\}"#)

    private static func permitted(_ text: String, additional: Set<String> = []) -> Bool {
        guard !text.contains("^^"), !text.utf8.contains(0) else { return false }
        let raw = text as NSString
        let matches = token.matches(in: text, range: NSRange(location: 0, length: raw.length))
        for match in matches {
            if match.range(at: 1).location == NSNotFound {
                guard #"\\[](){}_$%&#^,;:! |~'".-=>/"#.contains(raw.substring(with: match.range(at: 2))) else { return false }
                continue
            }
            let command = raw.substring(with: match.range(at: 1))
            guard commands.contains(command) || additional.contains(command) else { return false }
            if command == "begin" || command == "end" {
                let tail = raw.substring(from: NSMaxRange(match.range)).drop(while: \.isWhitespace)
                guard tail.hasPrefix("{"), let end = tail.firstIndex(of: "}"),
                      environments.contains(String(tail[tail.index(after: tail.startIndex)..<end])) else { return false }
            }
        }
        return true
    }

    private static func definitions(_ header: String) -> (names: Set<String>, lines: [String]) {
        var names = Set<String>()
        var lines = [String]()
        for line in header.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            let raw = text as NSString
            guard text.utf8.count <= 2048, lines.count < 64,
                  let match = definition.firstMatch(in: text, range: NSRange(location: 0, length: raw.length)) else { continue }
            let name = raw.substring(with: match.range(at: 1))
            let replacement = raw.substring(with: match.range(at: 2))
            guard !commands.contains(name), !names.contains(name),
                  permitted(replacement, additional: names) else { continue }
            names.insert(name)
            lines.append(text)
        }
        return (names, lines)
    }

    private static func referenceRecords(_ aux: Data?) -> String {
        guard let aux, aux.count <= 4 * 1024 * 1024, let source = String(data: aux, encoding: .utf8) else { return "" }
        return source.split(whereSeparator: \.isNewline).compactMap { record -> String? in
            let line = String(record)
            let ns = line as NSString
            if line.hasPrefix(#"\newlabel{"#),
               let match = label.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                let parts = (1...3).map { ns.substring(with: match.range(at: $0)) }
                guard !line.contains("^^") else { return nil }
                return #"\newlabel{\#(parts[0])}{{\#(parts[1])}{\#(parts[2])}}"#
            }
            guard line.hasPrefix(#"\bibcite{"#), line.utf8.count <= 4096,
                  permitted(line, additional: ["bibcite"]) else { return nil }
            return line
        }.joined(separator: "\n") + "\n"
    }
}
