import SwiftUI
import AppKit

@MainActor
func runSlidePolicyPickerTests() async throws {
    let policies = SlideUpdatePolicy.allCases
    try checkPolicyLabels(policies)
    let monitor = LinkMonitor()
    defer { monitor.stop() }
    let picker = SlidePolicyPicker(monitor: monitor)
    let host = NSHostingView(rootView: picker.frame(width: 345))
    let size = host.fittingSize
    try check(abs(size.width - 345) < 1 && (28...38).contains(size.height), "分段按钮在弹窗内有固定高度")
    host.frame = NSRect(origin: .zero, size: size)
    for (index, policy) in policies.enumerated() {
        picker.select(policy)
        try check(monitor.updatePolicy == policy, "点击后同步方式更新为 \(policy.title)")
        try await Task.sleep(for: .milliseconds(20))
        host.layoutSubtreeIfNeeded()
        try check(abs(host.fittingSize.height - size.height) < 0.5, "切换方式不能改变弹窗高度")
        let next = picker.adjacent(to: policy, direction: .right)
        let previous = picker.adjacent(to: policy, direction: .left)
        try check(next == policies[min(index + 1, policies.count - 1)], "右键移动或停在末项")
        try check(previous == policies[max(0, index - 1)], "左键移动或停在首项")
        try check(picker.adjacent(to: policy, direction: .down) == policy, "纵向按键不会切换模式")
    }
    monitor.setUpdatePolicy(policies[0])
    try await Task.sleep(for: .milliseconds(30))
    try check(picker.selectionIndex == 0, "菜单切换同步方式后，按钮同步更新")
    let reduced = NSHostingView(rootView: picker.environment(\.colorScheme, .dark).frame(width: 345))
    reduced.frame = host.frame
    reduced.layoutSubtreeIfNeeded()
    guard let bitmap = reduced.bitmapImageRepForCachingDisplay(in: reduced.bounds) else {
        throw CheckFailure(message: "无法绘制同步按钮")
    }
    reduced.cacheDisplay(in: reduced.bounds, to: bitmap)
    try check(abs(reduced.fittingSize.height - size.height) < 0.5, "深色外观下仍正常布局")
}

@MainActor
private func checkPolicyLabels(_ policies: [SlideUpdatePolicy]) throws {
    let saved = InterfaceLanguage.current
    defer { InterfaceLanguage.activate(saved) }
    let names: [(InterfaceLanguage, [String])] = [
        (.english, ["Live", "On Save", "On Return", "Manual"]),
        (.chinese, ["实时同步", "保存同步", "安静同步", "手动同步"])
    ]
    let available = (345.0 - 6.0) / CGFloat(policies.count)
    for (language, labels) in names {
        InterfaceLanguage.activate(language)
        try check(policies.map(\.title) == labels, "Localized sync mode names and order")
        for policy in policies {
            let text = policy.title as NSString
            let width = text.size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width
            try check(width <= available, "Sync mode titles must fit without truncation")
            try check(!policy.hint.isEmpty, "Each mode explains its trigger")
        }
    }
}
