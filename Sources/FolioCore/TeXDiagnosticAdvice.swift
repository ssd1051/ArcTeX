import Foundation

/// Classification is independent of the UI language, including stored diagnostics.
enum TeXDiagnosticAdvice: Hashable, Sendable {
    case custom(String, String)
    case mismatchedEnvironment(String, String, Int)
    case duplicateLabel, unknownCommand, braces, math, download, image, package
    case missingFile, reference, badEnvironment, spacing, storage, warning, failure

    var title: String {
        switch self {
        case .custom(let title, _): return title
        case .mismatchedEnvironment: return L("Mismatched environment", "环境起止不匹配")
        case .duplicateLabel: return L("Duplicate label", "标签重复")
        case .unknownCommand: return L("Undefined command", "未定义的命令")
        case .braces: return L("Unmatched brace or incomplete argument", "括号或参数不完整")
        case .math: return L("Math mode or alignment error", "数学模式或对齐错误")
        case .download: return L("TeX resource download failed", "TeX 资源下载失败")
        case .image: return L("Image could not be loaded", "图片文件无法载入")
        case .package: return L("Package or document class issue", "宏包或文档类问题")
        case .missingFile: return L("File not found", "找不到文件")
        case .reference: return L("Unresolved reference", "引用未解析")
        case .badEnvironment: return L("Invalid LaTeX environment", "LaTeX 环境有误")
        case .spacing: return L("Overfull or underfull box", "排版空间不足或过宽")
        case .storage: return L("Insufficient disk space", "编译存储空间不足")
        case .warning: return L("Typesetting warning", "排版警告")
        case .failure: return L("Compilation error", "编译出错")
        }
    }

    var advice: String {
        switch self {
        case .custom(_, let advice): return advice
        case .mismatchedEnvironment(let expected, let found, let start):
            return L("Line \(start) opens \\begin{\(expected)} but this line closes \\end{\(found)}. Check for a missing end command, a misspelled name, or an extra asterisk.",
                     "第 \(start) 行打开了 \\begin{\(expected)}，这里却遇到 \\end{\(found)}。检查是否少了结束命令，并核对环境名和星号。")
        case .duplicateLabel:
            return L("Give each figure or table its own \\label and update the corresponding \\ref commands. Multiple figures can use the same image file.",
                     "复制插图或表格后，请为各自的 \\label 设置不同的名称，再检查相应的 \\ref。重复使用同一个图片文件是允许的。")
        case .unknownCommand:
            return L("Check the spelling and capitalization of the command. Load the required package or define the command in the preamble.",
                     "检查命令的拼写和大小写，确认导言区已载入所需宏包或自定义命令。")
        case .braces:
            return L("Check the preceding commands for unclosed braces, missing optional arguments, or a comment hiding a closing brace.",
                     "从报错行向前检查命令的花括号、可选参数和注释，特别留意复制时遗漏的右括号。")
        case .math:
            return L("Check the math delimiters and alignment environment. Escape underscores, dollar signs, and ampersands in ordinary text.",
                     "核对公式的起止符和对齐环境。正文中的下划线、美元符与 & 需要转义。")
        case .download:
            return L("Check the network connection and cache write permissions. Run a full compile to download missing resources.",
                     "确认网络可用和缓存目录可写，再执行一次完整编译以补齐资源。")
        case .image:
            return L("Check the path, capitalization, and extension in \\includegraphics. Restore the image or update all references if it moved.",
                     "核对 \\includegraphics 的路径、大小写和扩展名。若误删了仍在使用的图片，请恢复原文件或更新全部引用。")
        case .package:
            return L("Check the names, options, and order of \\documentclass and \\usepackage. Restore any missing local style files.",
                     "检查 \\usepackage 和 \\documentclass 的名称、选项及加载顺序。缺少本地样式时请将文件放回工程。")
        case .missingFile:
            return L("Check the main file, path, extension, and capitalization. Update references after moving or renaming a file.",
                     "核对主文稿和引用路径、扩展名、大小写。文件移动或改名后，请同步修改引用。")
        case .reference:
            return L("Check \\label, \\ref, \\cite, and the bibliography keys. Verify that the .bib file is readable, then run a full compile.",
                     "核对 \\label、\\ref、\\cite 和 .bib 的键名。确认文献文件可读后，尝试完整编译。")
        case .badEnvironment:
            return L("Check the environment names, nesting, and asterisks. Make sure the required package is loaded.",
                     "逐项核对环境名、嵌套顺序及星号，检查相应宏包是否已经加载。")
        case .spacing:
            return L("Check long words, equations, image widths, and the line and page breaks around this paragraph.",
                     "检查该段的长单词、公式和图片宽度，以及断行和分页效果。")
        case .storage:
            return L("Check free space on the disks containing the project and temporary build files, then compile again.",
                     "检查工程和临时编译目录所在磁盘的可用空间，再重新编译。")
        case .warning: return L("Inspect the source and log to see whether the output is affected.", "查看对应位置和日志，确认是否影响输出。")
        case .failure: return L("Check the first error and the preceding source, then run a full compile.", "优先检查第一个错误及其上方的源码。修正后可尝试完整编译。")
        }
    }

    private static let mismatch = try! NSRegularExpression(
        pattern: #"\\begin\s*\{([a-zA-Z0-9@*_-]+)\}\s+on input line\s+([0-9]+)\s+ended by\s+\\end\s*\{([a-zA-Z0-9@*_-]+)\}"#)
    private static let closing = try! NSRegularExpression(
        pattern: #"^\s*\\end\s*\{([a-zA-Z0-9@*_-]+)\}\s*(?:%.*)?$"#)
    private static let environment = try! NSRegularExpression(
        pattern: #"\\(begin|end)\s*\{([a-zA-Z0-9@*_-]+)\}"#)

    static func describe(_ message: String, severity: TeXDiagnostic.Severity,
                         source: TeXDiagnosticSource) -> TeXDiagnostic {
        if let match = mismatch.groups(in: message), let start = Int(match[2]) {
            let expected = match[1]
            let found = match[3]
            let replacement = severity == .error ? correction(expected, found, start, source) : nil
            return TeXDiagnostic(severity: severity, file: source.file, line: source.line, message: message,
                                 excerpt: source.excerpt, replacement: replacement, sourceDigest: source.digest,
                                 guidance: .mismatchedEnvironment(expected, found, start), privateTarget: source.privateTarget)
        }
        return TeXDiagnostic(severity: severity, file: source.file, line: source.line, message: message,
                             excerpt: source.excerpt, sourceDigest: source.digest,
                             guidance: category(message.lowercased(), severity: severity), privateTarget: source.privateTarget)
    }

    private static func category(_ lower: String, severity: TeXDiagnostic.Severity) -> Self {
        func has(_ options: String...) -> Bool { options.contains { lower.contains($0) } }
        if has("multiply defined", "multiply-defined", "duplicate label", "already used, duplicate ignored") {
            return .duplicateLabel
        }
        if has("undefined control sequence", "unknown control sequence") {
            return .unknownCommand
        }
        if has("missing }", "missing {", "extra }", "too many }", "extra alignment tab",
               "file ended while scanning", "runaway argument", "paragraph ended before", "unbalanced brace") {
            return .braces
        }
        if has("missing $", "math mode", "math environment", "double subscript", "double superscript",
               "display math", "misplaced alignment tab") {
            return .math
        }
        if has("failed to download", "unable to download", "could not download tex resources", "failed to fetch", "network error", "下载 tex 资源") {
            return .download
        }
        if has("cannot determine size of graphic", "unable to load picture", "cannot load image",
               "unable to load image", "image inclusion failed", "invalid image", "not a pdf",
               "pdf inclusion", "graphicx error", ".png", ".jpeg", ".jpg", ".pdf'", ".pdf’", ".pdf\"", ".eps") {
            return .image
        }
        if has(".sty", ".cls", "package ", "class error", "unknown option") {
            return .package
        }
        if has("not found", "no such file", "cannot find file", "can't find file", "could not open") {
            return .missingFile
        }
        if has("citation", "undefined reference", "reference ", "bibtex", "bibliography") {
            return .reference
        }
        if has("environment ", "\\begin{", "\\end{") {
            return .badEnvironment
        }
        if has("overfull", "underfull") {
            return .spacing
        }
        if has("no space left", "disk full", "空间不足") {
            return .storage
        }
        return severity == .warning ? .warning : .failure
    }

    /// Never infer a fix from a diagnostic alone. Only correct a standalone end
    /// command when the exact opener and all intervening nesting are verifiable.
    private static func correction(_ expected: String, _ actual: String, _ start: Int,
                                   _ source: TeXDiagnosticSource) -> String? {
        guard expected != actual, expected != "document", actual != "document", start > 0,
              let end = source.line, start < end, end - start <= 128, let line = source.excerpt,
              let match = closing.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)),
              (line as NSString).substring(with: match.range(at: 1)) == actual else { return nil }
        var stack = [String]()
        for index in start..<end {
            guard let raw = source.preceding[index] else { return nil }
            let text = DiagnosticContext.withoutComment(raw)
            guard !text.contains(#"\verb"#), !text.contains(#"\input{"#), !text.contains(#"\include{"#),
                  !text.contains(#"\\begin"#), !text.contains(#"\\end"#), !text.contains(#"\if"#) else { return nil }
            let ns = text as NSString
            let commands = environment.matches(in: text, range: NSRange(location: 0, length: ns.length))
            for command in commands {
                let name = ns.substring(with: command.range(at: 2))
                if ns.substring(with: command.range(at: 1)) == "begin" { stack.append(name) }
                else if stack.popLast() != name || stack.isEmpty { return nil }
            }
            if index == start && stack.first != expected { return nil }
        }
        guard stack == [expected] else { return nil }
        return (line as NSString).replacingCharacters(in: match.range(at: 1), with: expected)
    }
}
