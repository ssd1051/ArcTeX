import AppKit
import SwiftUI

@MainActor func runAIConnectionsTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("AI Connections \(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let cli = root.appendingPathComponent("codex")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cli)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    try check(AIDiscovery.find(.codex, in: [root.path]) == cli, "Find a local executable")
    try check(AIDiscovery.find(.codex, in: ["."]) == nil, "Do not search the current project")
    try check(AIDiscovery.find(.gemini, in: [root.path]) == nil, "Do not substitute other providers")
    let file = root.appendingPathComponent("prefs.plist")
    let setup = AIConnections(preferences: AppPreferences(file: file))
    try check(setup.useLocalCodex, "Prefer the existing local Codex login on a new install")
    var requests = 0
    setup.discover = { _ in cli }
    setup.auth = { _ in false }
    setup.request = { connection in
        guard connection.executable == cli else { throw UserIssue("Incorrect executable") }
        requests += 1
    }
    setup.findAndTest(.codex)
    try await waitUntil { setup.busy == nil }
    try check(setup.displayName(.codex) == "codex" && setup.path(.codex) == cli.path,
              "Show only the executable name until the user edits the path")
    try check(setup.state(.codex).needsLogin && requests == 0, "No model call before authentication")
    do {
        _ = try await setup.authorizedInvocation(.codex)
        throw CheckFailure(message: "Do not send text before sign-in")
    } catch AIWriterError.notLoggedIn {}
    let key = UUID().uuidString
    setup.setKey(key, for: .codex)
    let scope = setup.authorizationSource(.codex)
    try check(!setup.canLoginCodex && scope.hasPrefix("session-") && !scope.contains(key),
              "A session key takes precedence without exposing its value")
    setup.setKey(UUID().uuidString, for: .codex)
    try check(setup.authorizationSource(.codex) != scope, "A new key requires new consent")
    setup.setKey("", for: .codex)
    setup.setUseLocalCodex(false)
    let reloaded = AIConnections(preferences: AppPreferences(file: file))
    try check(!reloaded.useLocalCodex && reloaded.canLoginCodex, "Allow a separate ArcTeX login")
    try checkAuthorizationLanguage(reloaded)
    try checkEnvironmentConsent()
    setup.login = { _ in }
    setup.auth = { _ in true }
    setup.connectCodex()
    try await waitUntil { setup.busy == nil }
    try check(setup.state(.codex).connected && requests == 1, "Test the connection after the user signs in")
    try await checkConnectionValidation(setup, cli: cli, file: file)
    try await checkConnectionErrors(setup)
    try renderConnections(setup)
}

@MainActor private func checkAuthorizationLanguage(_ setup: AIConnections) throws {
    let initial = InterfaceLanguage.current
    defer { InterfaceLanguage.activate(initial) }
    for language in InterfaceLanguage.allCases {
        InterfaceLanguage.activate(language)
        try check(setup.authorizationSource(.codex) == "separate", "Diagnosis consent is language-independent")
        try check(setup.codexSource.contains("ArcTeX"), "Identify the separate account")
    }
}

@MainActor private func checkConnectionValidation(_ setup: AIConnections, cli: URL, file: URL) async throws {
    for bad in ["codex", cli.deletingLastPathComponent().path, cli.path + "\n", cli.path + "\0"] {
        setup.setPath(bad, for: .gemini)
        try expectFailure { _ = try setup.invocation(.gemini) }
    }
    setup.setPath(cli.path, for: .gemini)
    setup.setModel("--invalid", for: .gemini)
    try expectFailure { _ = try setup.invocation(.gemini) }
    setup.setModel("gemini-test", for: .gemini)
    let key = UUID().uuidString
    setup.setKey(key, for: .gemini)
    try check(try setup.invocation(.gemini).apiKey == key, "Keep the session key in memory")
    setup.test(.gemini)
    try await waitUntil { setup.busy == nil }
    let restart = AIConnections(preferences: AppPreferences(file: file))
    try check(try restart.invocation(.gemini).model == "gemini-test" && restart.key(.gemini).isEmpty,
              "Only the CLI path and model persist")
    try check(try Data(contentsOf: file).range(of: Data(key.utf8)) == nil, "Never write API keys to preferences")
    setup.setPath("", for: .gemini)
    try check(setup.key(.gemini).isEmpty && setup.displayName(.gemini).isEmpty, "Changing the path clears the key")
    setup.setPath(cli.path, for: .gemini)
}

@MainActor private func checkConnectionErrors(_ setup: AIConnections) async throws {
    let privateDetail = UUID().uuidString
    setup.request = { _ in throw UserIssue(privateDetail) }
    setup.test(.gemini)
    try await waitUntil { setup.busy == nil }
    try check(!setup.state(.gemini).connected && !setup.state(.gemini).detail.contains(privateDetail),
              "Do not display raw tool diagnostics")
    setup.request = { _ in try await Task.sleep(for: .seconds(1)) }
    setup.test(.gemini)
    setup.cancel()
    try check(setup.busy == nil, "Cancellation returns settings to the idle state")
}

@MainActor private func renderConnections(_ setup: AIConnections) throws {
    let studio = Studio(remember: false)
    defer { studio.stop() }
    let host = NSHostingView(rootView: AISettingsSheet(studio: studio, connections: setup))
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    try check(host.bounds.width >= 500 && host.bounds.height <= 720, "Settings fit on a laptop screen")
    try capture(host, as: "ai-settings")
}

@MainActor private func checkEnvironmentConsent() throws {
    let cases: [(AIProvider, String)] = [
        (.codex, "CODEX_API_KEY"), (.codex, "OPENAI_API_KEY"),
        (.claude, "ANTHROPIC_API_KEY"), (.claude, "CLAUDE_CODE_OAUTH_TOKEN"),
        (.gemini, "GEMINI_API_KEY"), (.gemini, "GOOGLE_API_KEY")
    ]
    for (provider, name) in cases {
        let value = UUID().uuidString
        let simulated = [name: value]
        let connected = AIConnections(environment: simulated)
        let source = connected.authorizationSource(provider)
        try check(source.hasPrefix("environment-") && !source.contains(value), "Scope consent to this environment")
        try check(source == connected.authorizationSource(provider), "Keep consent within the same session")
        try check(source != AIConnections(environment: simulated).authorizationSource(provider),
                  "Do not carry environment authorization across launches")
        let other: AIProvider = provider == .gemini ? .claude : .gemini
        try check(connected.authorizationSource(other) == "cli", "Unrelated services retain their own login")
        try check(!AIConnections(environment: [name: ""]).authorizationSource(provider).hasPrefix("environment-"),
                  "Empty credentials do not override the normal login")
    }
}
