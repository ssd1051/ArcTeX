import Foundation
import os

enum InterfaceLanguage: String, CaseIterable, Sendable {
    case english = "en"
    case chinese = "zh-Hans"

    static let key = "interfaceLanguage"
    var title: String { self == .english ? "English" : "简体中文" }

    static func saved(in preferences: AppPreferences) -> Self {
        preferences.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .english
    }

    // Background TeX and slide jobs can also produce localized diagnostics.
    private static let active = OSAllocatedUnfairLock(initialState: Self.english)
    static var current: Self { active.withLock { $0 } }

    @MainActor static func activate(_ language: Self) {
        active.withLock { $0 = language }
    }
}

/// Keep interpolation type-checked and evaluate only the displayed translation.
func L(_ english: @autoclosure () -> String, _ chinese: @autoclosure () -> String) -> String {
    InterfaceLanguage.current == .chinese ? chinese() : english()
}
