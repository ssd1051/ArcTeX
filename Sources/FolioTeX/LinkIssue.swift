import Foundation

/// Keep the failure itself for comparisons. Switching languages must not
/// prevent an old warning from clearing when a presentation reopens.
enum LinkIssue: Equatable {
    case slide(LiveSlideFailure)
    case automation(SlideFailure)
    indirect case autosave(LinkIssue)
    case unreferenced
    case other(String)

    init(_ error: Error) {
        switch error {
        case let failure as LiveSlideFailure: self = .slide(failure)
        case let failure as SlideFailure: self = .automation(failure)
        default: self = .other(error.localizedDescription)
        }
    }

    var message: String {
        switch self {
        case .slide(let failure): return failure.localizedDescription
        case .automation(let failure): return failure.localizedDescription
        case .autosave(let cause): return L("Autosave failed. \(cause.message)", "自动保存失败。\(cause.message)")
        case .unreferenced:
            return L("Updates stopped because the source file no longer references this figure.",
                     "源文件中已没有这张图，已停止更新。")
        case .other(let text): return text
        }
    }
}
