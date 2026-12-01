import Foundation
import MailCore

/// Interface language. Views read `@AppStorage(AppLanguage.key)` so a change redraws them at once.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, zh, en
    static let key = "language"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: L("跟隨系統", "System")
        case .zh: "中文"
        case .en: "English"
        }
    }

    static var current: AppLanguage { UserDefaults.standard.string(forKey: key).flatMap(AppLanguage.init) ?? .system }

    /// Following the system means the language macOS picked for this app (System Settings › General › Language & Region
    /// can set one per app).
    static var english: Bool {
        switch current {
        case .system: Bundle.main.preferredLocalizations.first?.hasPrefix("en") ?? false
        case .zh: false
        case .en: true
        }
    }
}

/// Interface text in the current language.
func L(_ zh: String, _ en: String) -> String { AppLanguage.english ? en : zh }

extension MailCategory {
    /// Built-in names are stored in Chinese and matched that way; only what is shown is translated.
    var displayName: String {
        switch id {
        case "work": L("工作", "Work")
        case "people": L("關係", "People")
        case "transactions": L("交易", "Transactions")
        case "notifications": L("通知", "Notifications")
        case "dev": L("開發", "Developer")
        case "newsletter": L("電子報", "Newsletters")
        case "promo": L("促銷", "Promotions")
        case "other": L("其他", "Other")
        default: name
        }
    }
}
