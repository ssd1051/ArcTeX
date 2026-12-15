import SwiftUI

/// Keep the selection in LinkMonitor so toolbar and menu changes move the same thumb.
struct SlidePolicyPicker: View {
    @ObservedObject var monitor: LinkMonitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @FocusState private var focus: SlideUpdatePolicy?

    private let choices = SlideUpdatePolicy.allCases
    var selectionIndex: Int { choices.firstIndex(of: monitor.updatePolicy) ?? 0 }

    init(monitor: LinkMonitor) { self.monitor = monitor }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(choices, id: \.self) { policy in
                let selected = monitor.updatePolicy == policy
                Button { select(policy) } label: {
                    Text(policy.title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.86)
                        .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PolicyButtonStyle(selected: selected))
                .focused($focus, equals: policy)
                .accessibilityLabel(policy.title)
                .accessibilityHint(policy.hint)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(policy.hint)
            }
        }
        .background { thumb }
        .padding(3)
        .background(Color.cool, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.line.opacity(0.65), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("PowerPoint Sync Mode", "PPT 同步方式"))
        .onMoveCommand { direction in
            let current = focus ?? monitor.updatePolicy
            let next = adjacent(to: current, direction: direction, rtl: layoutDirection == .rightToLeft)
            guard current != next else { return }
            focus = next
            select(next)
        }
    }

    private var thumb: some View {
        GeometryReader { metrics in
            let width = metrics.size.width / CGFloat(choices.count)
            let position = layoutDirection == .rightToLeft ? choices.count - 1 - selectionIndex : selectionIndex
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.sheet)
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.folio.opacity(0.14), lineWidth: 0.6)
                }
                .shadow(color: .black.opacity(0.09), radius: 2, x: 0, y: 1)
                .frame(width: width, height: metrics.size.height)
                .position(x: (CGFloat(position) + 0.5) * width, y: metrics.size.height / 2)
                .animation(reduceMotion ? nil : .snappy(duration: 0.26, extraBounce: 0.03), value: selectionIndex)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    func select(_ policy: SlideUpdatePolicy) {
        if policy != monitor.updatePolicy { monitor.setUpdatePolicy(policy) }
    }

    func adjacent(to policy: SlideUpdatePolicy, direction: MoveCommandDirection, rtl: Bool = false) -> SlideUpdatePolicy {
        guard let current = choices.firstIndex(of: policy) else { return policy }
        let offset: Int
        switch direction {
        case .left: offset = rtl ? 1 : -1
        case .right: offset = rtl ? -1 : 1
        default: return policy
        }
        return choices[min(choices.count - 1, max(0, current + offset))]
    }
}

private struct PolicyButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        LabelContent(configuration: configuration, selected: selected)
    }

    private struct LabelContent: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @State private var hovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let pressed = configuration.isPressed
            let tint: Color = selected || pressed ? .folio : .ink
            let highlight = pressed ? 0.105 : (hovered && !selected ? 0.055 : 0)
            configuration.label
                .foregroundStyle(tint.opacity(selected || hovered || pressed ? 1 : 0.76))
                .background(Color.folio.opacity(highlight), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .scaleEffect(pressed && !reduceMotion ? 0.965 : 1)
                .opacity(enabled ? 1 : 0.48)
                .onHover { hovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: hovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selected)
                .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: pressed)
        }
    }
}
