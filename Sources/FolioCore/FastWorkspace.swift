import Foundation

/// Each invocation gets a private view of the project. Only the main document
/// and the small set of reference files are copied. TeX writes to a separate
/// output directory, never to the source tree.
struct FastWorkspace {
    private let input: URL
    private let original: URL
    private let imageCache: URL
    private let scratch: URL
    private let binary: URL
    private let state: AuxiliaryCache
    private let fm = FileManager.default

    init?(main: URL, binary: URL, scratch: URL, cache: URL?) throws {
        let root = main.deletingLastPathComponent()
        let source = try Workspace.read(main)
        guard let prepared = Self.acceleratedSource(source) else { return nil }
        let contents = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let job = main.deletingPathExtension().lastPathComponent
        let reserved = Set(AuxiliaryCache.extensions.map { (job + "." + $0).lowercased() })
        guard contents.count <= 512,
              !contents.contains(where: { reserved.contains($0.lastPathComponent.lowercased()) }) else { return nil }
        original = main
        imageCache = (cache ?? TeXStorage.current.arcCache).appendingPathComponent("Images-v1", isDirectory: true)
        self.scratch = scratch
        self.binary = binary
        let src = scratch.appendingPathComponent("source", isDirectory: true)
        try fm.createDirectory(at: src, withIntermediateDirectories: false)
        input = src.appendingPathComponent(main.lastPathComponent)
        state = AuxiliaryCache(main: main, binary: binary, source: source, cache: cache)
        try Data(prepared.utf8).write(to: input, options: .withoutOverwriting)
        for url in contents where url.lastPathComponent != main.lastPathComponent {
            let destination = src.appendingPathComponent(url.lastPathComponent)
            try fm.createSymbolicLink(at: destination, withDestinationURL: url)
        }
    }

    static func acceleratedSource(_ text: String) -> String? {
        guard !text.contains("../"), !text.contains("dvipdfmx:config"), !text.contains("pdfcompresslevel"),
              !text.contains(#"\includeonly"#), !text.contains(#"\nofiles"#),
              !text.contains(#"\AtBeginDvi"#),
              let start = text.range(of: #"(?m)^[ \t]*\\begin\{document\}"#, options: .regularExpression),
              text[..<start.lowerBound].contains(#"\documentclass"#) else { return nil }
        // Lower lossless compression effort. The image streams keep their
        // original pixels, transparency and dimensions. Do not shift line numbers.
        let option = #"\AtBeginDvi{\special{dvipdfmx:config z 1}}"#
        return String(text[..<start.lowerBound]) + option + String(text[start.lowerBound...])
    }

    func compile(started: TimeInterval) async throws -> BuildResult {
        let count = try await ImageOverlay.prepare(main: original, staged: input, binary: binary, cache: imageCache)
        let build: BuildResult
        if let seed = state.read(), let result = try await warmed(seed: seed, started: started) {
            build = result
        } else { build = try await cold(started: started) }
        let label = count > 0 ? L(" · \(count) cached \(count == 1 ? "image" : "images")", " · 使用图片缓存 \(count) 张") : ""
        return BuildResult(pdf: build.pdf, log: L("Fast build", "快速编译") + label + "\n" + build.log,
                           seconds: build.seconds, fast: true, sync: build.sync,
                           auxiliary: build.auxiliary, imageCount: count, logTruncated: build.logTruncated)
    }

    private func warmed(seed: [String: Data], started: TimeInterval) async throws -> BuildResult? {
        var previous = seed
        for pass in 1...2 {
            try Task.checkCancellation()
            try state.replaceInputs(in: input.deletingLastPathComponent(), with: previous)
            let dir = try directory("pass-\(pass)")
            let output = try await TeXEngine.typeset(main: input, binary: binary, output: dir,
                                                   options: ["--keep-intermediates", "--reruns", "0"], original: original)
            guard let next = try state.collect(from: dir) else { return nil }
            if previous == next {
                guard !output.logTruncated, !Self.needsRerun(output.log) else { return nil }
                try Task.checkCancellation()
                if next != seed { state.commit(next) }
                let info = pass == 1
                    ? L("Reference cache hit · One pass", "引用缓存命中 · 单轮排版")
                    : L("References updated · Two passes", "引用已更新 · 两轮排版")
                return finish(output, info: info, started: started)
            }
            previous = next
        }
        return nil
    }

    private func cold(started: TimeInterval) async throws -> BuildResult {
        try Task.checkCancellation()
        try state.replaceInputs(in: input.deletingLastPathComponent(), with: [:])
        let dir = try directory("cold")
        let output = try await TeXEngine.typeset(main: input, binary: binary, output: dir,
                                               options: ["--keep-intermediates"], original: original)
        try Task.checkCancellation()
        if !output.logTruncated, let values = try? state.collect(from: dir), !Self.needsRerun(output.log) {
            state.commit(values)
        }
        return finish(output, info: L("Automatic typesetting · Repeat as needed", "自动排版 · 按需多轮校对"), started: started)
    }

    private func directory(_ name: String) throws -> URL {
        let dir = scratch.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    private static func needsRerun(_ log: String) -> Bool {
        ["rerun to get", "rerun latex", "rerun to ensure", "might need reruns",
         "please (re)run", "undefined references", "undefined citations",
         "label(s) may have changed", "reruns were still needed"].contains { log.localizedCaseInsensitiveContains($0) }
    }

    private func finish(_ result: BuildResult, info: String, started: TimeInterval) -> BuildResult {
        BuildResult(pdf: result.pdf, log: info + "\n" + result.log,
                    seconds: ProcessInfo.processInfo.systemUptime - started, fast: true,
                    sync: result.sync, auxiliary: result.auxiliary, imageCount: 0, logTruncated: result.logTruncated)
    }
}
