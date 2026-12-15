import SwiftUI

enum AISettingsAction: CaseIterable {
    case browse, clear, login, cancel, discover, test, close, finish

    var title: String {
        switch self {
        case .browse: return L("Browse…", "浏览…")
        case .clear: return L("Clear", "清除")
        case .login: return L("Sign In", "登录 Codex")
        case .cancel: return L("Cancel", "取消")
        case .discover: return L("Find & Test", "自动查找并测试")
        case .test: return L("Test Connection", "测试连接")
        case .close: return L("Close", "关闭")
        case .finish: return L("Done", "完成")
        }
    }

    var symbol: String {
        switch self {
        case .browse: return "folder"
        case .clear: return "delete.left"
        case .login: return "arrow.up.right.square"
        case .cancel: return "stop.circle"
        case .discover: return "magnifyingglass"
        case .test: return "bolt.horizontal.circle"
        case .close: return "xmark"
        case .finish: return "checkmark"
        }
    }
}

struct AISettingsButton: View {
    let item: AISettingsAction
    let action: () -> Void

    init(_ item: AISettingsAction, action: @escaping () -> Void) {
        self.item = item
        self.action = action
    }

    var label: some View {
        HStack(spacing: 6) {
            Image(systemName:item.symbol).font(.system(size:12, weight:.medium))
                .frame(width:15,height:15).accessibilityHidden(true)
            Text(verbatim:item.title).font(AISettingsButtonStyle.font).lineLimit(1)
        }
    }

    var body: some View {
        Button(action:action) { label }
            .buttonStyle(AISettingsButtonStyle(.action))
            .accessibilityLabel(item.title)
    }
}

struct AISettingsButtonStyle: ButtonStyle {
    enum Kind { case action, icon, service(Bool) }
    static let height: CGFloat = 32
    static let font = Font.system(size:12,weight:.medium)
    private let kind: Kind

    init(_ kind:Kind) { self.kind = kind }

    func makeBody(configuration: Configuration) -> some View {
        Face(kind:kind, configuration:configuration)
    }

    private struct Face: View {
        let kind: Kind
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var selected: Bool {
            if case .service(let value) = kind { return value }
            return false
        }

        private var width: CGFloat? {
            switch kind {
            case .action: return 132
            case .icon: return AISettingsButtonStyle.height
            case .service: return nil
            }
        }

        var body: some View {
            let pressed = enabled && configuration.isPressed
            let active = enabled && hovering
            let highlighted = pressed || selected || active
            let shape = RoundedRectangle(cornerRadius:8,style:.continuous)
            configuration.label
                .font(AISettingsButtonStyle.font).lineLimit(1)
                .foregroundStyle(highlighted ? Color.folio : .ink)
                .frame(width:width,height:AISettingsButtonStyle.height)
                .frame(maxWidth:width == nil ? .infinity : nil)
                .background(Color.sheet, in:shape)
                .overlay {
                    shape.fill(Color.folio.opacity(pressed ? 0.13 : selected ? 0.065 : active ? 0.04 : 0))
                        .overlay {
                            shape.strokeBorder(highlighted ? Color.folio.opacity(selected ? 0.82 : 0.5) : .line, lineWidth:1)
                        }.allowsHitTesting(false)
                }
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.45)
                .scaleEffect(pressed && !reduceMotion ? 0.975 : 1)
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration:0.14),value:active)
                .animation(reduceMotion ? nil : .easeOut(duration:0.14),value:selected)
                .animation(reduceMotion ? nil : .snappy(duration:0.15),value:pressed)
        }
    }
}
