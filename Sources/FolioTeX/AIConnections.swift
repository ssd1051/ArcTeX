import AppKit
import Foundation

enum AIDiscovery {
    static func find(_ provider: AIProvider, in paths: [String]? = nil) -> URL? {
        let candidates = (paths ?? AIProvider.searchPaths).compactMap { folder -> URL? in
            guard folder.hasPrefix("/"), !folder.utf8.contains(0) else { return nil }
            return URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(provider.rawValue)
        }
        let urls = paths == nil ? candidates + bundledExecutables(provider) : candidates
        return urls.first { url in
            guard FileManager.default.isExecutableFile(atPath: url.path) else { return false }
            let target = url.resolvingSymlinksInPath()
            return (try? Portable.requireLocal(target)) != nil &&
                (try? target.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
    }

    private static func bundledExecutables(_ provider: AIProvider) -> [URL] {
        switch provider {
        case .codex: return LocalCodex.bundledExecutables
        case .claude:
            return FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).map {
                $0.appendingPathComponent("Claude.app/Contents/Resources/claude")
            }
        case .gemini: return []
        }
    }
}

enum ConnectionState: Equatable {
    case missing, found, checking, loggingIn, testing, loginRequired, authorized, passed, failed(String)
    var connected: Bool { self == .passed }
    var needsLogin: Bool { self == .loginRequired }
    var title: String {
        switch self {
        case .missing: return L("Missing", "未找到")
        case .found: return L("Ready to test", "待测试")
        case .checking: return L("Checking", "检查登录")
        case .loggingIn: return L("Signing in", "等待授权")
        case .testing: return L("Testing", "正在测试")
        case .loginRequired: return L("Sign in required", "需要登录")
        case .authorized: return L("Signed in", "已登录")
        case .passed: return L("Connected", "连接正常")
        case .failed: return L("Failed", "连接失败")
        }
    }
    var detail: String {
        switch self {
        case .missing: return L("Choose an installed command-line tool or enter its path.", "未找到命令行工具。可以手动指定已安装的可执行文件。")
        case .found: return L("Select Test Connection to verify access to the model.", "已检测到本地工具。点「测试连接」确认账号、网络和模型可用。")
        case .checking: return L("Checking sign-in locally. No document text is sent.", "正在本机检查登录状态，不发送文稿…")
        case .loggingIn: return L("Finish signing in to Codex in your browser. ArcTeX will then test the connection.", "请在浏览器完成 Codex 登录，完成后会自动测试连接。")
        case .testing: return L("Sending a test message without document text.", "正在发送一条固定的测试消息，不包含论文内容。")
        case .loginRequired: return L("Sign in with the Codex CLI, or use a separate ArcTeX sign-in.", "请先在本机 Codex 登录，或使用 ArcTeX 的独立登录。")
        case .authorized: return L("Signed in. Select Test Connection to verify that the model responds.", "已检测到登录。点「测试连接」验证实际模型响应。")
        case .passed: return L("The model responded. AI edits and diagnostics use this connection.", "已收到模型的正确回复，AI 编辑与编译诊断使用相同配置。")
        case .failed(let text): return text
        }
    }
}

@MainActor final class AIConnections: ObservableObject {
    @Published private var paths = [AIProvider:String]()
    @Published private var models = [AIProvider:String]()
    @Published private var keys = [AIProvider:String]()
    @Published private var states = [AIProvider:ConnectionState]()
    @Published private(set) var busy: AIProvider?
    @Published private(set) var useLocalCodex: Bool
    var discover: (AIProvider) -> URL? = { AIDiscovery.find($0) }
    var auth: (URL) async throws -> Bool = CodexLogin.isLoggedIn
    var login: (URL) async throws -> Void = CodexLogin.login
    var request: (AIInvocation) async throws -> Void = AIWriter.test
    private let preferences: AppPreferences?
    private var job: Task<Void,Never>?
    private var token = UUID()
    private var testedLogin = false
    private var keyScopes = [AIProvider: UUID]()
    private let environmentScope = UUID()
    private let environmentProviders: Set<AIProvider>

    init(preferences: AppPreferences? = nil, environment: [String: String] = AIProvider.loginEnvironment) {
        // Only retain provider names. A new session with shell credentials requires fresh consent.
        environmentProviders = Set(AIProvider.allCases.filter { $0.hasCredential(in: environment) })
        self.preferences = preferences
        useLocalCodex = !(preferences?.bool(forKey:"ai.codex.separateLogin") ?? false)
        for provider in AIProvider.allCases {
            paths[provider] = preferences?.string(forKey:"ai.path."+provider.rawValue) ?? discover(provider)?.path ?? ""
            models[provider] = preferences?.string(forKey:"ai.model."+provider.rawValue) ?? ""
        }
    }

    func setUseLocalCodex(_ enabled: Bool) {
        guard useLocalCodex != enabled else { return }
        invalidate(.codex)
        useLocalCodex = enabled
        preferences?.set(!enabled,forKey:"ai.codex.separateLogin")
        testedLogin = false
    }

    var usesCodexKey: Bool {
        !key(.codex).isEmpty || environmentProviders.contains(.codex)
    }

    var canLoginCodex: Bool {
        !usesCodexKey && available(.codex) && (try? invocation(.codex))?.localCodex == nil
    }

    // Automatic diagnosis consent is scoped to a particular session key. The
    // identifier never includes the key itself, and is independent of UI language.
    func authorizationSource(_ p: AIProvider) -> String {
        if let scope = keyScopes[p] { return "session-\(scope.uuidString)" }
        if environmentProviders.contains(p) { return "environment-\(environmentScope.uuidString)" }
        guard p == .codex else { return "cli" }
        return (try? invocation(p))?.localCodex == nil ? "separate" : "local"
    }

    var codexSource: String {
        if usesCodexKey { return L("Using API key", "优先使用 API 密钥") }
        if (try? invocation(.codex))?.localCodex != nil {
            return L("Local Codex · Read-only", "本机 Codex · 只读")
        }
        return L("ArcTeX · Separate sign-in", "ArcTeX · 独立登录")
    }

    /// Reveal the full local path only when the user explicitly edits it.
    func displayName(_ p: AIProvider) -> String {
        let value = path(p)
        guard value.hasPrefix("/"), value.rangeOfCharacter(from: .controlCharacters) == nil else { return "" }
        return (value as NSString).lastPathComponent
    }

    func path(_ p:AIProvider) -> String { paths[p] ?? "" }
    func model(_ p:AIProvider) -> String { models[p] ?? "" }
    func key(_ p:AIProvider) -> String { keys[p] ?? "" }
    func state(_ p:AIProvider) -> ConnectionState { states[p] ?? (available(p) ? .found : .missing) }
    func available(_ p:AIProvider) -> Bool { (try? invocation(p)) != nil }

    func setPath(_ value:String,for p:AIProvider) {
        guard path(p) != value else { return }
        invalidate(p)
        paths[p] = value
        keys[p] = nil
        keyScopes[p] = nil
        if p == .codex { testedLogin = false }
    }
    func setModel(_ value:String,for p:AIProvider) {
        guard model(p) != value else { return }
        invalidate(p)
        models[p] = value
    }
    func setKey(_ value:String,for p:AIProvider) {
        guard key(p) != value else { return }
        invalidate(p)
        keys[p] = value
        keyScopes[p] = value.isEmpty ? nil : UUID()
        if p == .codex { testedLogin = false }
    }

    private func invalidate(_ p:AIProvider) {
        if busy == p { cancel() }
        states[p] = nil
    }
    func invocation(_ p:AIProvider) throws -> AIInvocation {
        let candidate = path(p)
        guard candidate.hasPrefix("/"), candidate.rangeOfCharacter(from: .controlCharacters) == nil, candidate.utf8.count <= 4096 else {
            throw AIWriterError.missing(p)
        }
        let url = URL(fileURLWithPath:candidate)
        guard (try? Portable.requireLocal(url.resolvingSymlinksInPath())) != nil else {
            throw AIWriterError.missing(p)
        }
        let local = p == .codex && useLocalCodex && !usesCodexKey ? LocalCodex.detect(url) : nil
        let value = AIInvocation(provider:p,executable:url,model:model(p),apiKey:key(p),localCodex:local)
        try value.validate()
        return value
    }

    private func authorized(_ value: AIInvocation) async throws -> Bool {
        guard value.provider == .codex, !usesCodexKey else { return true }
        if let session = value.localCodex { return try await CodexLogin.localStatus(session) }
        return try await auth(value.executable)
    }

    func authorizedInvocation(_ p: AIProvider) async throws -> AIInvocation {
        let value = try invocation(p)
        guard try await authorized(value) else { throw AIWriterError.notLoggedIn }
        try Task.checkCancellation()
        let latest = try invocation(p)
        guard latest.executable == value.executable, latest.model == value.model, latest.apiKey == value.apiKey,
              latest.localCodex?.executable == value.localCodex?.executable else { throw CancellationError() }
        return value
    }

    @discardableResult func save(_ p:AIProvider) throws -> AIInvocation {
        let value = try invocation(p)
        preferences?.set(value.executable.path, forKey:"ai.path."+p.rawValue)
        preferences?.set(value.model,forKey:"ai.model."+p.rawValue)
        return value
    }

    func findAndTest(_ p:AIProvider) {
        cancel()
        for candidate in AIProvider.allCases {
            if let match = discover(candidate), candidate == p || !available(candidate) {
                setPath(match.path,for:candidate)
            }
        }
        test(p)
    }

    func cancel() {
        token = UUID()
        job?.cancel()
        job = nil
        if let busy { states[busy] = nil }
        busy = nil
    }

    func test(_ provider:AIProvider) { start(provider, loginFirst:false, statusOnly:false) }
    func connectCodex() {
        guard canLoginCodex else { return }
        start(.codex,loginFirst:true,statusOnly:false)
    }

    // Do not run user-selected executables just by displaying their preferences.
    func inspectCodex() {
        guard !testedLogin, busy == nil, !usesCodexKey, state(.codex) == .found,
              let allowed = AIDiscovery.find(.codex), path(.codex) == allowed.path, LocalCodex.trusted(allowed) else { return }
        testedLogin = true
        start(.codex,loginFirst:false,statusOnly:true)
    }

    private func start(_ p:AIProvider, loginFirst:Bool, statusOnly:Bool) {
        cancel()
        let invocation: AIInvocation
        do { invocation = try statusOnly ? self.invocation(p) : save(p) }
        catch { states[p] = Self.message(error); return }
        let id = token
        busy = p
        states[p] = loginFirst ? .loggingIn : .checking
        job = Task { [weak self] in
            guard let self, !Task.isCancelled, self.token == id else { return }
            defer { if self.token == id { self.busy = nil; self.job = nil } }
            do {
                if loginFirst { try await self.login(invocation.executable) }
                guard self.token == id else { return }
                if p == .codex && !self.usesCodexKey {
                    let authorized = try await self.authorized(invocation)
                    guard self.token == id else { return }
                    if !authorized { self.states[p] = .loginRequired; return }
                    if statusOnly { self.states[p] = .authorized; return }
                } else if statusOnly { self.states[p] = .found; return }
                self.states[p] = .testing
                try await self.request(invocation)
                if self.token == id { self.states[p] = .passed }
            } catch {
                if self.token == id { self.states[p] = Self.message(error) }
            }
        }
    }

    private static func message(_ error:Error) -> ConnectionState {
        if let issue = error as? AIWriterError {
            if issue == .notLoggedIn { return .loginRequired }
            if case .missing = issue { return .missing }
            return .failed(issue.localizedDescription)
        }
        if let issue = error as? CodexLogin.Failure { return .failed(issue.localizedDescription) }
        return .failed(L("Could not test the connection. Check the CLI path, sign-in and network.", "无法完成测试，请检查命令行路径、登录状态和网络。"))
    }
}
