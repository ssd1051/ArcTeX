import Foundation

enum SlideUpdatePolicy: String, CaseIterable {
    case live, onSave, onReturn, manual

    static let preference = "slideUpdatePolicy"
    var title: String {
        switch self {
        case .live: return L("Live", "实时同步")
        case .onSave: return L("On Save", "保存同步")
        case .onReturn: return L("On Return", "安静同步")
        case .manual: return L("Manual", "手动同步")
        }
    }

    var hint: String {
        switch self {
        case .live:
            return L("Update while editing in PowerPoint. A PDF export window may appear briefly.",
                     "在 PowerPoint 中编辑时也更新预览。导出 PDF 时可能短暂显示进度窗口。")
        case .onSave:
            return L("Update after PowerPoint saves, including AutoSave. ArcTeX pauses its own autosave.",
                     "PPT 保存完成后才更新图片。此模式暂停 ArcTeX 主动保存，PowerPoint 自带的自动保存也会触发更新。")
        case .onReturn:
            return L("Keep the presentation open. ArcTeX updates all changes together when you return.",
                     "编辑时暂缓导出。保持 PPT 打开，切回 ArcTeX 后合并更新一次，无需手动保存。")
        case .manual:
            return L("Only update when you click Refresh Now. The autosave setting still applies.",
                     "只在点击「立即刷新」时导出图片。PPT 自动保存设置独立生效。")
        }
    }
}

struct PostponeSlideExport: Error {}

// A live update due in the middle of a drag or typing burst can share
// the next timer tick. Continuous edits must never starve the preview.
struct SlideEditBurst {
    private var waitingSince: TimeInterval?

    mutating func shouldWait(at now: TimeInterval, idle: TimeInterval) -> Bool {
        if idle.isFinite && idle < 0.5 && idle >= 0 {
            if let start = waitingSince {
                if now >= start && now - start < 0.9 { return true }
            } else {
                waitingSince = now
                return true
            }
        }
        waitingSince = nil
        return false
    }
}
