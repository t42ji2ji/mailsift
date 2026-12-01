import Foundation
import MailCore

enum Fmt {
    static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func count(_ n: Int) -> String { n.formatted(.number) }

    /// List dates: 14:20 today, 10/08 this year, 2022/06/30 otherwise.
    static func short(_ d: Date) -> String {
        let cal = Calendar.current
        let f = DateFormatter()
        if cal.isDateInToday(d) {
            f.dateFormat = "HH:mm"
        } else if cal.isDateInYesterday(d) {
            return L("昨天", "Yesterday")
        } else if cal.component(.year, from: d) == cal.component(.year, from: .now) {
            f.dateFormat = "M/d"
        } else {
            f.dateFormat = "yyyy/M/d"
        }
        return f.string(from: d)
    }

    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    static func sender(_ m: MessageMeta) -> String { m.senderName.isEmpty ? m.senderAddress : m.senderName }

    static func phase(_ p: IndexStatus.Phase) -> String {
        switch p {
        case .idle: L("閒置", "Idle")
        case .syncing: L("同步中", "Syncing")
        case .embedding: L("建立語意索引中", "Building semantic index")
        case .done: L("完成", "Done")
        case .failed: L("失敗", "Failed")
        }
    }

    static func model(_ m: AppModel.ModelState) -> String {
        switch m {
        case .notLoaded: L("未載入", "Not loaded")
        case .loading(let file, let bytes):
            file.isEmpty ? L("載入中", "Loading") : L("載入中 \(file) \(bytes > 0 ? Fmt.bytes(bytes) : "")", "Loading \(file) \(bytes > 0 ? Fmt.bytes(bytes) : "")")
        case .loaded: L("已載入", "Loaded")
        case .failed(let e): L("載入失敗：\(e)", "Failed to load: \(e)")
        }
    }
}
