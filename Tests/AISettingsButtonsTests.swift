import AppKit
import SwiftUI

@MainActor func runAISettingsButtonsTests() async throws {
    let initial = InterfaceLanguage.current
    defer { InterfaceLanguage.activate(initial) }
    for language in InterfaceLanguage.allCases {
        InterfaceLanguage.activate(language)
        let expected: Set<String> = language == .english
            ? ["Browse…", "Clear", "Sign In", "Cancel", "Find & Test", "Test Connection", "Close", "Done"]
            : ["浏览…", "清除", "登录 Codex", "取消", "自动查找并测试", "测试连接", "关闭", "完成"]
        try check(Set(AISettingsAction.allCases.map(\.title)) == expected, "All setting actions use localized labels")
        try check(ConnectionState.passed.title == (language == .english ? "Connected" : "连接正常"),
                  "Connection status responds to the interface language")
        try checkSettingsButtonSizes()
        try await renderSettingsStates(suffix: language == .english ? "" : "-zh")
    }
}

@MainActor private func checkSettingsButtonSizes() throws {
    for action in AISettingsAction.allCases {
        let button = AISettingsButton(action) {}
        for disabled in [false, true] {
            let host = NSHostingView(rootView: button.disabled(disabled))
            try check(host.fittingSize == CGSize(width: 132, height: 32), "\(action.title) has a stable size")
        }
        let label = NSHostingView(rootView: button.label.fixedSize())
        try check(label.fittingSize.width <= 116, "\(action.title) text and symbol fit without clipping")
    }
    for selected in [false, true] {
        let choice = Button("Codex") {}.buttonStyle(AISettingsButtonStyle(.service(selected))).frame(width: 194)
        try check(NSHostingView(rootView: choice).fittingSize == CGSize(width: 194, height: 32), "Equal provider tabs")
    }
    let icon = Button {} label: { Image(systemName: "xmark") }.buttonStyle(AISettingsButtonStyle(.icon))
    try check(NSHostingView(rootView: icon).fittingSize == CGSize(width: 32, height: 32), "Square dismiss button")
}

@MainActor private func renderSettingsStates(suffix: String) async throws {
    let studio = Studio(remember: false)
    let connections = studio.connections
    defer { connections.cancel(); studio.stop() }
    connections.setPath("/usr/bin/true", for: .codex)
    connections.auth = { _ in true }
    connections.request = { _ in try await Task.sleep(for: .seconds(15)) }
    let sheet = AISettingsSheet(studio: studio, connections: connections)
    let host = NSHostingView(rootView: sheet)
    let size = host.fittingSize
    host.frame = NSRect(origin: .zero, size: size)
    func snapshot(_ name: String) throws {
        host.layoutSubtreeIfNeeded()
        try check(host.fittingSize == size && size.width == 640, "Settings layout is stable")
        try capture(host, as: "settings-" + name + suffix)
    }
    try snapshot("idle")
    connections.setKey(UUID().uuidString, for: .codex)
    try await Task.sleep(for: .milliseconds(80))
    try snapshot("key")
    connections.test(.codex)
    try await waitUntil { connections.state(.codex) == .testing }
    try await Task.sleep(for: .milliseconds(80))
    try snapshot("busy")
    connections.cancel()
    connections.setKey("", for: .codex)
    connections.setPath("", for: .gemini)
    studio.provider = .gemini
    let dark = NSHostingView(rootView: sheet.environment(\.colorScheme, .dark))
    dark.appearance = NSAppearance(named: .darkAqua)
    dark.frame = NSRect(origin: .zero, size: size)
    dark.layoutSubtreeIfNeeded()
    try check(dark.fittingSize == size, "Dark mode uses the same settings frame")
    try capture(dark, as: "settings-dark" + suffix)
}
