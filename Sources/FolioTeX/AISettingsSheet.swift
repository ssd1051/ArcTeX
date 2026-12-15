import AppKit
import SwiftUI

struct AISettingsSheet: View {
    @ObservedObject var studio: Studio
    @ObservedObject var connections: AIConnections
    @State private var saveError: String?
    @State private var autoPaused = false
    @State private var editingPath = false
    @FocusState private var focus: Field?

    private enum Field: Hashable { case path, model, key }
    private var provider: AIProvider { studio.provider }
    private var status: ConnectionState { connections.state(provider) }
    private var busy: Bool { connections.busy != nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            ScrollView {
                VStack(spacing: 12) {
                    services
                    configuration
                    verification
                    diagnosis
                }.padding(.horizontal, 20).padding(.vertical, 15)
            }.background(Color.rail)
            Hairline()
            footer
        }
        .frame(width: 640, height: min(626, max(440, (NSScreen.main?.visibleFrame.height ?? 760) - 80)))
        .background(Color.sheet).foregroundStyle(Color.ink).tint(.folio)
        .onAppear { inspectIfNeeded() }
        .onChange(of: focus) { old, next in
            if old == .path && next != .path { editingPath = false }
        }
        .onChange(of: provider) { _, _ in
            focus = nil
            editingPath = false
            saveError = nil
            inspectIfNeeded()
        }
    }

    private var header: some View {
        HStack(spacing: 11) {
            Image(systemName: "sparkles").font(.system(size: 18, weight: .medium)).foregroundStyle(Color.folio)
                .frame(width: 35, height: 35)
                .background(Color.folio.opacity(0.095), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(L("AI Settings", "AI 设置")).font(.system(size: 15, weight: .semibold))
                Text(L("AI editing and compilation diagnostics share this provider.", "AI 编辑和编译诊断共用所选服务。")).font(.callout).foregroundStyle(Color.muted)
            }
            Spacer()
            Button(action:close) { Image(systemName:"xmark") }
                .buttonStyle(AISettingsButtonStyle(.icon))
                .accessibilityLabel(L("Close AI Settings", "关闭 AI 设置")).help(L("Close AI Settings", "关闭 AI 设置"))
        }.padding(.horizontal, 20).frame(height: 62)
    }

    private var services: some View {
        HStack(spacing: 8) {
            ForEach(AIProvider.allCases) { service in
                let selected = service == provider
                let state = connections.state(service)
                Button {
                    guard !selected else { return }
                    if busy { connections.cancel() }
                    autoPaused = studio.autoDiagnose
                    studio.provider = service
                } label: {
                    HStack(spacing: 6) {
                        Text(service.title)
                        Spacer(minLength: 3)
                        Circle().fill(color(state)).frame(width: 6, height: 6)
                        Text(label(state)).font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(color(state))
                    }.padding(.horizontal, 12)
                }.buttonStyle(AISettingsButtonStyle(.service(selected)))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help(state.detail)
            }
        }.lineLimit(1)
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                caption(L("CLI Path", "CLI 路径"))
                entry(.path, placeholder: L("Enter the full path to \(provider.rawValue)", "输入 \(provider.rawValue) 可执行文件的绝对路径"))
                AISettingsButton(.browse, action:browse)
            }
            HStack(spacing: 9) {
                caption(L("Model", "模型"))
                entry(.model, placeholder: L("Optional. Leave blank for the CLI default.", "可选，留空使用客户端默认模型"))
            }
            HStack(spacing: 9) {
                caption(L("API Key", "API 密钥"))
                entry(.key, placeholder: L("Optional. Use the CLI sign-in by default.", "可选，可沿用命令行登录状态"))
                AISettingsButton(.clear) { edit(.key, value:"", service:provider) }
                    .disabled(connections.key(provider).isEmpty)
            }
            if provider == .codex {
                HStack {
                    Toggle(isOn:Binding(get:{ connections.useLocalCodex },set:{ value in
                        pauseAutomaticDiagnosis()
                        connections.setUseLocalCodex(value)
                        inspectIfNeeded()
                    })) {
                        HStack {
                            Text(L("Use existing Codex login", "优先沿用本机 Codex 登录")).font(.system(size:12.5,weight:.medium))
                            Spacer()
                            Text(connections.codexSource).font(.caption).foregroundStyle(Color.folio)
                        }
                    }.toggleStyle(.switch).controlSize(.small).disabled(connections.usesCodexKey)
                }.help(L("Use the existing sign-in with a supported Codex installation. Turn this off for a separate ArcTeX sign-in.", "支持从标准位置安装的 Codex。仅由 CLI 只读使用已有登录。关闭后可在 ArcTeX 中单独登录。"))
            }
            Label(L("Keys last for this session only. Changing the CLI path clears the key.", "密钥仅在本次会话中使用，更换 CLI 路径时会清除。"), systemImage: "lock")
                .font(.caption).foregroundStyle(Color.muted)
        }
        .disabled(busy)
        .settingsCard()
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 12.5, weight: .medium)).frame(width: 63, alignment: .leading)
    }

    private func entry(_ field: Field, placeholder: String) -> some View {
        let service = provider
        let binding = Binding<String>(
            get: { value(field, service: service) },
            set: { edit(field, value: $0, service: service) })
        return Group {
            if field == .key {
                SecureField(placeholder, text: binding)
            } else if field == .path && !editingPath {
                pathSummary(service, placeholder: placeholder)
            } else {
                TextField(placeholder, text: binding)
                    .onAppear { if field == .path { focus = .path } }
                    .onSubmit { focus = nil }
            }
        }
        .textFieldStyle(.plain).font(.system(size: 12.5))
        .focused($focus, equals: field)
        .accessibilityLabel(field == .path ? L("Command-line tool path", "命令行工具路径") : field == .model ? L("Model", "模型") : L("Session API key", "会话密钥"))
        .padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: AISettingsButtonStyle.height)
        .background(Color.rail, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(focus == field ? Color.folio.opacity(0.7) : .line, lineWidth: focus == field ? 1.4 : 0.65)
                .allowsHitTesting(false)
        }.id(service)
    }

    private func pathSummary(_ service: AIProvider, placeholder: String) -> some View {
        let name = connections.displayName(service)
        return Button { editingPath = true } label: {
            HStack(spacing: 6) {
                Text(verbatim: name.isEmpty ? placeholder : name)
                    .foregroundStyle(name.isEmpty ? Color.muted : Color.ink)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "pencil").foregroundStyle(Color.muted)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("Show or edit the full CLI path", "显示或编辑命令行工具的完整路径"))
        .accessibilityValue(name)
    }

    private var verification: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                if busy { ProgressView().controlSize(.small) }
                else {
                    Image(systemName: symbol(status)).foregroundStyle(color(status))
                }
                Text(provider.title + " · " + label(status)).font(.system(size: 12.5, weight: .semibold))
                Spacer()
                if busy {
                    AISettingsButton(.cancel, action:connections.cancel)
                } else if provider == .codex && connections.canLoginCodex {
                    AISettingsButton(.login) {
                        saveError = nil
                        connections.connectCodex()
                    }.help(L("Sign in through the browser, then test the connection", "在浏览器中登录，授权完成后自动测试连接"))
                }
            }.frame(minHeight:AISettingsButtonStyle.height)
            Text(verbatim: status.detail).font(.callout).foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .frame(minHeight: 32, alignment: .topLeading)
            HStack(spacing: 8) {
                AISettingsButton(.discover) {
                    saveError = nil
                    if let match = connections.discover(provider), match.path != connections.path(provider) {
                        pauseAutomaticDiagnosis()
                    }
                    connections.findAndTest(provider)
                }.help(L("Find the local CLI and send a test message to \(provider.title)", "重新查找本机工具，向 \(provider.title) 发送一条测试消息"))
                AISettingsButton(.test) {
                    saveError = nil
                    connections.test(provider)
                }
                Spacer(minLength: 4)
                Text(L("Tests send a fixed message without document text. Charges may apply.", "测试仅发送固定消息，不含文稿，可能计费。"))
                    .font(.caption).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }.disabled(busy)
        }.settingsCard()
    }

    private var diagnosisIssue: String? {
        if studio.editOnly { return L("Open this project with compilation enabled to use automatic diagnostics.", "当前项目处于仅编辑模式。请在信任并编译后开启自动诊断。") }
        do {
            _ = try connections.invocation(provider)
            return nil
        } catch AIWriterError.missing(_) {
            return L("Choose a valid CLI executable first.", "请先设置可用的命令行工具路径。")
        } catch { return error.localizedDescription }
    }

    private var diagnosis: some View {
        let issue = diagnosisIssue
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { studio.autoDiagnose }, set: { enabled in
                autoPaused = false
                studio.setAutoDiagnose(enabled)
            })) {
                HStack(spacing: 8) {
                    Text(L("Automatic AI diagnostics for this project", "本项目自动 AI 诊断")).font(.system(size: 12.5, weight: .semibold))
                    if autoPaused && !studio.autoDiagnose {
                        Text(L("Settings changed. Enable again.", "配置已更改，请重新开启")).font(.caption).foregroundStyle(Color.ppt)
                    }
                    Spacer()
                }
            }.toggleStyle(.switch).controlSize(.small)
                .disabled(!studio.autoDiagnose && (issue != nil || busy))
            if let issue {
                Text(verbatim: issue).font(.caption).foregroundStyle(Color.ppt)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(L("Send the first eligible error, project-relative paths and nearby source lines to \(provider.title). Charges may apply. Edits require your approval.", "开启后会检查当前错误，并将首条可分析的错误、相关文件的项目相对路径和出错行附近的源码发给 \(provider.title)，可能计费。修改前需由你确认。"))
                .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }.settingsCard()
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let saveError {
                Text(verbatim: saveError).font(.caption).foregroundStyle(Color.ppt)
                    .lineLimit(3).help(saveError).textSelection(.enabled)
            } else {
                Text(L("The CLI path and model are saved locally.", "当前服务的路径和模型保存在本机。")).font(.caption).foregroundStyle(Color.muted)
            }
            Spacer(minLength: 8)
            AISettingsButton(.close, action:close).keyboardShortcut(.cancelAction)
            AISettingsButton(.finish, action:finish).keyboardShortcut(.defaultAction).disabled(busy)
        }.padding(.horizontal, 20).frame(height: 55)
    }

    private func color(_ state: ConnectionState) -> Color {
        switch state {
        case .passed: return .success
        case .missing, .found: return .muted
        case .loginRequired, .failed: return .ppt
        case .authorized, .checking, .testing, .loggingIn: return .folio
        }
    }

    private func symbol(_ state: ConnectionState) -> String {
        switch state {
        case .passed: return "checkmark.circle.fill"
        case .found: return "terminal"
        case .missing: return "questionmark.circle"
        case .loginRequired: return "person.crop.circle.badge.exclamationmark"
        case .authorized: return "person.crop.circle.badge.checkmark"
        case .failed: return "exclamationmark.triangle.fill"
        case .checking, .testing, .loggingIn: return "clock"
        }
    }

    private func label(_ state: ConnectionState) -> String {
        state == .found ? L("Found", "已找到") : state.title
    }

    private func inspectIfNeeded() {
        if studio.remember && provider == .codex { connections.inspectCodex() }
    }

    private func pauseAutomaticDiagnosis() {
        studio.cancelDiagnosis()
        studio.resetAI()
        studio.diagnosticContexts = [:]
        studio.diagnosticHints = [:]
        studio.diagnosticErrors = [:]
        guard studio.autoDiagnose else { return }
        studio.setAutoDiagnose(false)
        autoPaused = true
    }

    private func value(_ field: Field, service: AIProvider) -> String {
        switch field {
        case .path: return connections.path(service)
        case .model: return connections.model(service)
        case .key: return connections.key(service)
        }
    }

    private func edit(_ field: Field, value: String, service: AIProvider) {
        guard service == provider, value != self.value(field, service: service) else { return }
        saveError = nil
        pauseAutomaticDiagnosis()
        switch field {
        case .path: connections.setPath(value, for: service)
        case .model: connections.setModel(value, for: service)
        case .key: connections.setKey(value, for: service)
        }
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.directoryURL = Portable.home
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        panel.prompt = L("Choose", "选择")
        panel.message = L("Select a trusted \(provider.title) command-line tool.", "选择可信的 \(provider.title) 命令行工具。")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        edit(.path, value: url.path, service: provider)
    }

    private func finish() {
        guard !connections.path(provider).isEmpty else { close(); return }
        do {
            try connections.save(provider)
            close()
        } catch { saveError = error.localizedDescription }
    }

    private func close() {
        if busy { connections.cancel() }
        studio.showAISettings = false
    }
}

private extension View {
    func settingsCard() -> some View {
        self.padding(.horizontal, 15).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.sheet, in: RoundedRectangle(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11).strokeBorder(Color.line, lineWidth: 0.7).allowsHitTesting(false)
            }
    }
}
