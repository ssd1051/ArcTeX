import SwiftUI

extension Color {
    static let folio = Color(adaptive: 0x5353D8, dark: 0xAAA8FF)
    static let muted = Color(adaptive: 0x747989, dark: 0xACAFBF)
    static let ink = Color(adaptive: 0x25293B, dark: 0xEBEDF7)
    static let line = Color(adaptive: 0xE1E3EC, dark: 0x393B45)
    static let sheet = Color(adaptive: 0xFFFFFF, dark: 0x1D1E24)
    static let rail = Color(adaptive: 0xF6F7FB, dark: 0x23242C)
    static let cool = Color(adaptive: 0xEDEFF5, dark: 0x16181D)
    static let ppt = Color(adaptive: 0xCE5A35, dark: 0xFFA47D)
    static let success = Color(adaptive: 0x158665, dark: 0x52D9B6)
    init(adaptive light: Int, dark: Int) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let v = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 255) / 255,
                           blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
}

struct Hairline: View {
    var vertical = false
    var body: some View {
        Rectangle().fill(Color.line).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

struct SoftButton: ButtonStyle {
    var tone: Color = .muted
    var selected = false
    var rounded: CGFloat = 6
    func makeBody(configuration: Configuration) -> some View {
        Content(config: configuration, tone: tone, selected: selected, radius: rounded)
    }

    private struct Content: View {
        let config: ButtonStyleConfiguration
        let tone: Color
        let selected: Bool
        let radius: CGFloat
        @State private var hover = false
        @Environment(\.isEnabled) var enabled
        @Environment(\.accessibilityReduceMotion) var reduce
        var body: some View {
            config.label
                .foregroundStyle(selected ? Color.folio : tone)
                .background((selected ? Color.folio : tone).opacity(config.isPressed ? 0.19 : (selected || hover) ? 0.105 : 0),
                            in: RoundedRectangle(cornerRadius: radius))
                .contentShape(Rectangle())
                .scaleEffect(config.isPressed && !reduce ? 0.955 : 1)
                .opacity(enabled ? 1 : 0.42)
                .onHover { hover = $0 }
                .animation(reduce ? nil : .easeOut(duration: 0.14), value: hover)
                .animation(reduce ? nil : .snappy(duration: 0.17), value: config.isPressed)
        }
    }
}

struct Tool: View {
    let symbol: String
    let title: String
    var active = false
    var size: CGFloat = 26
    var action: () -> Void
    init(_ symbol: String, _ title: String, active: Bool = false, size: CGFloat = 26, action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.active = active
        self.size = size
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .frame(width: size, height: size)
        }.buttonStyle(SoftButton(tone: .ink, selected: active))
            .help(title).accessibilityLabel(title)
    }
}

struct AccentButton: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 14).frame(height: 31)
            .foregroundStyle(.white)
            .background(LinearGradient(colors: [Color(red: 0.40, green: 0.39, blue: 0.92),
                                                Color(red: 0.29, green: 0.30, blue: 0.81)],
                                       startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 8))
            .shadow(color: Color.folio.opacity(0.16), radius: 3, y: 2)
            .opacity(enabled ? 1 : 0.45).scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

struct Handle: View {
    let width: CGFloat
    let limits: ClosedRange<CGFloat>
    let set: (CGFloat) -> Void
    @State private var start: CGFloat?
    @State private var hover = false
    var body: some View {
        Color.clear.frame(width: 8)
            .overlay { Rectangle().fill(hover || start != nil ? Color.folio.opacity(0.5) : .line).frame(width: hover ? 2 : 1) }
            .contentShape(Rectangle())
            .onHover { inside in
                hover = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { event in
                if start == nil { start = width }
                set(min(limits.upperBound, max(limits.lowerBound, (start ?? width) + event.translation.width)))
            }.onEnded { _ in start = nil })
    }
}
