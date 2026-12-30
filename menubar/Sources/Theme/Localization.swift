import Foundation

// MARK: - Zero-Resource Bilingual Localization (zh-Hans / English)
// Inline `L("中文", "English")` keeps both languages side-by-side at each call site:
// no .strings key drift, works in both the SwiftUI app and the headless CLI, zero runtime cost.

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zh
    case en

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return L("跟随系统", "System")
        case .zh: return "简体中文"
        case .en: return "English"
        }
    }
}

enum Lang {
    static let defaultsKey = "PulseBarLanguage"

    nonisolated(unsafe) static var isChinese: Bool = resolve()

    static var current: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "system") ?? .system
    }

    static func resolve() -> Bool {
        if let env = ProcessInfo.processInfo.environment["PULSEBAR_LANG"]?.lowercased() {
            if env.hasPrefix("zh") { return true }
            if env.hasPrefix("en") { return false }
        }
        switch current {
        case .zh: return true
        case .en: return false
        case .system:
            return (Locale.preferredLanguages.first ?? "en").lowercased().hasPrefix("zh")
        }
    }

    static func set(_ lang: AppLanguage) {
        UserDefaults.standard.set(lang.rawValue, forKey: defaultsKey)
        isChinese = resolve()
    }
}

/// Returns the Chinese string when the UI language is Chinese, otherwise English.
@inline(__always)
func L(_ zh: String, _ en: String) -> String {
    Lang.isChinese ? zh : en
}
