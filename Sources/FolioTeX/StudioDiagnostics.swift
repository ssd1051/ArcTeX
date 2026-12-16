import AppKit
import CryptoKit

@MainActor extension Studio {
    private var automaticSetting: String {
        let identity = [root.path, provider.rawValue, connections.path(provider), connections.model(provider),
                        connections.authorizationSource(provider)].joined(separator:"\0")
        return "autoAI.paths-v1." + SHA256.hash(data:Data(identity.utf8)).map {String(format:"%02x",$0)}.joined()
    }

    func configureDiagnostics() {
        let scope = automaticSetting
        autoDiagnose = remember && !editOnly && AppPreferences.shared.bool(forKey:scope)
        authorizedDiagnosisScope = autoDiagnose ? scope : nil
        editor.onDiagnostic = { [weak self] line in
            guard let self, let match = self.diagnostics.first(where: {
                $0.file == self.file && $0.line == line && $0.severity == .error
            }) else { return }
            self.closeAssetPreview()
            self.showLog = true
            self.focusedDiagnostic = match.id
            self.goToDiagnostic(match)
        }
    }

    func changeProvider() {
        resetAI()
        cancelDiagnosis()
        diagnosticContexts = [:]
        diagnosticHints = [:]
        diagnosticErrors = [:]
        autoRequestKey = nil
        if remember { AppPreferences.shared.set(provider.rawValue, forKey:"provider") }
        configureDiagnostics()
    }

    func setAutoDiagnose(_ enabled: Bool) {
        if enabled {
            guard !editOnly else { return }
            do { _ = try connections.save(provider) }
            catch { problem = error.localizedDescription; return }
        }
        let scope = enabled ? automaticSetting : authorizedDiagnosisScope
        autoDiagnose = enabled
        authorizedDiagnosisScope = enabled ? scope : nil
        if remember, let scope { AppPreferences.shared.set(enabled,forKey:scope) }
        if enabled { offerAutomaticDiagnosis() }
        else { cancelDiagnosis(); autoRequestKey = nil }
    }

    func toggleDiagnostics() {
        if assetPreview != nil {
            closeAssetPreview()
            showLog = true
        } else { showLog.toggle() }
        if showLog { focusedDiagnostic = nil }
    }

    func refreshErrorMarks() {
        var marks = [Int:String]()
        if diagnosticRevision == revision {
            for issue in diagnostics where issue.file == file && issue.severity == .error {
                if let line = issue.line, marks[line] == nil { marks[line] = issue.title + " · " + issue.advice }
            }
        }
        editor.diagnosticMarks = marks
    }

    func archiveDiagnostics() {
        guard diagnostics.contains(where:{ $0.severity == .error }) else { return }
        guard diagnosticHistory.first?.diagnostics != diagnostics else { return }
        let batch = DiagnosticBatch(id:UUID(),date:diagnosticDate,diagnostics:diagnostics,log:log)
        diagnosticHistory = [batch] + diagnosticHistory.prefix(9)
    }

    func beginSourceChange() {
        cancelDiagnosis()
        repairJob?.cancel()
        repairJob = nil
        if !diagnostics.isEmpty { archiveDiagnostics(); diagnostics = [] }
        if buildError { log = "" }
        buildError = false
        diagnosticRevision = nil
        editor.diagnosticMarks = [:]
        diagnosticContexts = [:]
        diagnosticHints = [:]
        diagnosticErrors = [:]
        focusedDiagnostic = nil
    }

    func resetDiagnostics() {
        beginSourceChange()
        diagnosticHistory = []
        openedForError = false
        autoRequestKey = nil
        showLog = false
    }

    func publishDiagnostics(_ items: [TeXDiagnostic], log newLog: String, failed: Bool) {
        if diagnostics != items {
            archiveDiagnostics()
            diagnosticContexts = [:]
            diagnosticHints = [:]
            diagnosticErrors = [:]
            cancelDiagnosis()
            focusedDiagnostic = nil
        }
        diagnosticRevision = revision
        diagnosticDate = Date()
        diagnostics = items
        log = newLog
        buildError = failed
        compiling = false
        refreshErrorMarks()
        if failed {
            showLog = true
            offerAutomaticDiagnosis()
        } else {
            autoRequestKey = nil
            if openedForError { showLog = false }
        }
        openedForError = failed
    }

    func goToDiagnostic(_ item: TeXDiagnostic) {
        guard let url = item.file else { return }
        attempt {
            try validateDiagnosticURL(url)
            try select(url)
            let range = try diagnosticRange(item.line ?? 1, in:text)
            selection = range
            navigationJob?.cancel()
            navigationJob = Task { [weak self] in
                guard let self, await self.waitForEditor(url), self.selection == range else { return }
                self.editor.reveal(range)
            }
        }
    }

    private func validateDiagnosticURL(_ url: URL) throws {
        try Portable.requireLocal(url)
        guard url.standardizedFileURL.pathComponents.starts(with:root.standardizedFileURL.pathComponents),
              Workspace.editable.contains(url.pathExtension.lowercased()) else { throw UserIssue(L("This location is outside the current project.", "此位置不在当前项目内。")) }
    }

    private func diagnosticRange(_ line: Int, in text:String) throws -> NSRange {
        let starts = EditorLines(text).starts
        guard line > 0, line <= starts.count else { throw UserIssue(L("Line numbers changed. Compile again.", "行号已改变，请重新编译。")) }
        let start = starts[line-1]
        var end = 0
        (text as NSString).getLineStart(nil,end:nil,contentsEnd:&end,for:NSRange(location:start,length:0))
        return NSRange(location:start,length:max(0,end-start))
    }

    private func waitForEditor(_ url: URL) async -> Bool {
        for _ in 0..<40 {
            guard file == url, !Task.isCancelled else { return false }
            if let view = editor.textView, view.string.utf8.elementsEqual(text.utf8), !view.hasMarkedText() { return true }
            do { try await Task.sleep(for:.milliseconds(15)) } catch { return false }
        }
        return false
    }

    private func checkAutomaticPermission() -> Bool {
        guard autoDiagnose, !editOnly else { return false }
        guard authorizedDiagnosisScope == automaticSetting else {
            setAutoDiagnose(false)
            inform(L("AI settings or sign-in changed. Re-enable automatic diagnostics in AI Settings.", "AI 配置或登录来源已变更，自动诊断已暂停。请在设置中重新开启。"))
            return false
        }
        return true
    }

    private func requestFingerprint(for item: TeXDiagnostic) -> String {
        // Consent and duplicate suppression only need an opaque identifier.
        let fields = [automaticSetting, item.id, item.excerpt ?? ""].joined(separator: "\0")
        return Data(SHA256.hash(data: Data(fields.utf8))).base64EncodedString()
    }

    private func offerAutomaticDiagnosis() {
        guard buildError, checkAutomaticPermission(), let error = diagnostics.first(where: { $0.severity == .error }),
              DiagnosticHint.allowsReplacement(for: error) else { return }
        let key = requestFingerprint(for: error)
        guard key != autoRequestKey, diagnosticHints[error.id] == nil else { return }
        requestDiagnosis(error, automaticKey:key)
    }

    func cancelDiagnosis() {
        diagnosisJob?.cancel()
        diagnosisJob = nil
        diagnosisID = UUID()
        analyzingID = nil
    }

    func askAbout(_ item: TeXDiagnostic) { requestDiagnosis(item,automaticKey:nil) }

    private func requestDiagnosis(_ item:TeXDiagnostic, automaticKey:String?) {
        guard !compiling, diagnostics.contains(item), diagnosticRevision == revision else {
            diagnosticErrors[item.id] = L("This diagnostic is out of date. Compile again.", "这条记录已过期，请重新编译。"); return
        }
        cancelDiagnosis()
        let id = diagnosisID
        let token = revision
        let service = provider
        let entry = main
        let diagnose = services.diagnose
        analyzingID = item.id
        diagnosticErrors[item.id] = nil
        diagnosisJob = Task { [weak self] in
            guard let self else { return }
            defer { if self.diagnosisID == id { self.analyzingID = nil; self.diagnosisJob = nil } }
            do {
                if automaticKey != nil { try await Task.sleep(for:.milliseconds(550)) }
                guard !Task.isCancelled, self.revision == token, self.diagnosisID == id else { return }
                if automaticKey != nil, !self.checkAutomaticPermission() { return }
                let connection = try await self.connections.authorizedInvocation(service)
                guard !Task.isCancelled, self.revision == token, self.diagnosisID == id,
                      self.provider == service, self.diagnostics.contains(item) else { return }
                let packet = try await Self.diagnosticPacket(entry:entry, item:item)
                guard self.diagnosisID == id, self.revision == token, self.main == entry,
                      self.provider == service, !Task.isCancelled else { return }
                guard let (context,payload) = packet else {
                    self.diagnosticErrors[item.id] = L("The source changed. ArcTeX skipped the request. Compile again.", "源文件已改变，未发送旧诊断。请重新编译。")
                    return
                }
                if let key = automaticKey {
                    guard self.checkAutomaticPermission(), context.source != nil, DiagnosticHint.allowsReplacement(for:item),
                          key == self.requestFingerprint(for: item) else { return }
                    // A cancelled debounce or a failed sign-in must not use up a request.
                    self.autoRequestKey = key
                }
                self.diagnosticContexts[item.id] = context
                let reply = try await diagnose(connection,payload)
                try Task.checkCancellation()
                guard self.revision == token, self.diagnosisID == id, self.provider == service else { return }
                let hint = try DiagnosticHint.decode(reply).restricted(to: item)
                self.diagnosticHints[item.id] = context.source == nil
                    ? DiagnosticHint(explanation:hint.explanation,replacement:nil) : hint
            } catch is CancellationError { return }
            catch {
                guard self.diagnosisID == id && self.revision == token else { return }
                self.diagnosticErrors[item.id] = (error as? AIWriterError)?.localizedDescription ?? L("AI analysis failed. Check your connection in AI Settings.", "AI 分析失败，请检查连接设置。")
            }
        }
    }

    private nonisolated static func diagnosticPacket(entry:URL, item:TeXDiagnostic) async throws -> (DiagnosticContext,String)? {
        try Task.checkCancellation()
        let context = DiagnosticContext.collect(main:entry,item:item)
        try Task.checkCancellation()
        guard item.sourceDigest == nil || TeXDiagnosticSources.matches(item) else { return nil }
        return (context,try DiagnosticHint.prompt(for:item,context:context))
    }

    private func currentRepair(_ item: TeXDiagnostic, _ replacement: String) -> Bool {
        guard !compiling, !dirty, diagnostics.contains(item), diagnosticRevision == revision,
              item.sourceDigest != nil,
              DiagnosticHint.safeReplacement(replacement) == replacement else { return false }
        if replacement == item.replacement { return true }
        return DiagnosticHint.allowsReplacement(for: item) && replacement == diagnosticHints[item.id]?.replacement
    }

    // All coordinates and source bytes come from the compiler and editor, never from AI.
    func applyDiagnostic(_ item: TeXDiagnostic, replacement:String) {
        guard let url = item.file, let number = item.line, let before = item.excerpt,
              currentRepair(item, replacement) else {
            problem = L("This fix is no longer available. Compile again.", "这条修复建议已失效或不适合直接应用，请重新编译。")
            return
        }
        let token = revision
        repairJob?.cancel()
        repairJob = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                try self.validateDiagnosticURL(url)
                guard self.revision == token, self.currentRepair(item, replacement),
                      TeXDiagnosticSources.matches(item) else {
                    throw UserIssue(L("The source or suggestion changed. No fix was applied. Compile again.", "源文件或建议已改变，未应用修改。请重新编译。"))
                }
                try self.select(url)
                guard await self.waitForEditor(url), !Task.isCancelled, self.revision == token,
                      self.file == url, self.currentRepair(item, replacement) else {
                    if !Task.isCancelled { throw UserIssue(L("The document or suggestion changed. Compile again.", "文稿或建议已改变，请重新编译。")) }
                    return
                }
                try self.validateDiagnosticURL(url)
                let range = try self.diagnosticRange(number,in:self.text)
                guard (self.text as NSString).substring(with:range).utf8.elementsEqual(before.utf8),
                      TeXDiagnosticSources.matches(item, expectedText:self.text) else {
                    throw UserIssue(L("The line or file on disk changed. No fix was applied. Compile again.", "目标行或磁盘文件已变化，未应用修改。请重新编译。"))
                }
                self.repairJob = nil
                try self.apply(replacement,at:EditTarget(file:url,original:self.text,range:range))
                try self.flush()
                if !self.editOnly { self.compile() }
                self.inform(L("Updated line \(number). Press ⌘Z to undo.", "已修改第 \(number) 行，⌘Z 可撤销"))
            } catch { if !Task.isCancelled { self.problem = error.localizedDescription } }
        }
    }
}
