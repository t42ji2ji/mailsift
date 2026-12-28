import AppKit
import MailCore
import Observation
import ServiceManagement
import UserNotifications
import os

/// Posts a notification for each new unread message in the inbox, leaving out the categories turned off in Settings.
@MainActor @Observable
final class NewMailNotifier {
    var enabled = UserDefaults.standard.object(forKey: "notify") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "notify")
            if enabled { askPermission() }
        }
    }
    /// Category ids that stay quiet.
    var muted = Set(UserDefaults.standard.stringArray(forKey: "notifyMuted") ?? ["newsletter", "promo", "dev"]) {
        didSet { UserDefaults.standard.set(Array(muted), forKey: "notifyMuted") }
    }
    /// Mail that stays quiet whatever its category.
    var quiet = FoldRule.load("notifyQuiet") {
        didSet { FoldRule.save(quiet, "notifyQuiet") }
    }
    /// Accounts whose notifications Claude sums up in one line.
    var summarized = Set(UserDefaults.standard.stringArray(forKey: "notifySummarized") ?? []) {
        didSet { UserDefaults.standard.set(Array(summarized), forKey: "notifySummarized") }
    }
    /// Notifications are turned off for MailSift in System Settings.
    private(set) var denied = false

    private nonisolated static let log = Logger(subsystem: "app.dorara.mailsift", category: "notify")
    @ObservationIgnored private var library: MailLibrary?
    @ObservationIgnored private var claude: AgentModel.Launcher?
    /// Messages already dealt with, by time and sender: a moved message can come back under another id.
    @ObservationIgnored private var seen = Set(UserDefaults.standard.stringArray(forKey: "notifySeen") ?? [])
    /// Mail from before notifications existed stays quiet.
    @ObservationIgnored private let since: Date
    /// When a message without a category yet was first seen here.
    @ObservationIgnored private var waiting: [String: Date] = [:]
    @ObservationIgnored private var recheck: Task<Void, Never>?

    init() {
        let key = "notifySince"
        if UserDefaults.standard.object(forKey: key) == nil { UserDefaults.standard.set(Date(), forKey: key) }
        since = UserDefaults.standard.object(forKey: key) as? Date ?? Date()
    }

    func start(_ library: MailLibrary) {
        self.library = library
        if enabled { askPermission() }
    }

    private func askPermission() {
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge])
            await refreshPermission()
        }
    }

    func refreshPermission() async {
        denied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    /// Looks for new mail after each index run. A message waits up to a minute for its category; without one it is shown.
    func check() {
        guard let library else { return }
        let from = max(since, Date().addingTimeInterval(-86400))
        Task {
            let arrivals = await Task.detached(priority: .utility) { library.arrivals(after: from) }.value
            let hidden = Set(UserDefaults.standard.stringArray(forKey: "hiddenAccounts") ?? [])
            var show: [Arrival] = []
            var keys = Set<String>()
            var unlabelled = false
            for a in arrivals {
                let key = "\(Int(a.meta.date.timeIntervalSince1970)) \(a.meta.senderAddress)"
                keys.insert(key)
                guard !seen.contains(key) else { continue }
                let wanted = enabled && !a.meta.isRead && !hidden.contains(a.meta.mailbox.account)
                if wanted, a.category == nil, Date().timeIntervalSince(waiting[key, default: Date()]) < 60 {
                    if waiting[key] == nil { waiting[key] = Date() }
                    unlabelled = true
                    continue
                }
                waiting[key] = nil
                seen.insert(key)
                if wanted, !(a.category.map(muted.contains) ?? false), !quiet.contains(where: { $0.matches(a.meta) }) { show.append(a) }
            }
            seen.formIntersection(keys)
            UserDefaults.standard.set(Array(seen), forKey: "notifySeen")
            post(show)
            withdraw(unread: Set(arrivals.filter { !$0.meta.isRead }.map { String($0.meta.id) }))
            if unlabelled, recheck == nil {
                recheck = Task {
                    try? await Task.sleep(for: .seconds(20))
                    recheck = nil
                    check()
                }
            }
        }
    }

    private typealias Arrival = (meta: MessageMeta, snippet: String, category: String?)

    private func post(_ mail: [Arrival]) {
        // A pile, such as after a night's sleep, comes as one notification.
        if mail.count > 4 {
            let content = UNMutableNotificationContent()
            content.title = L("\(mail.count) 封新信", "\(mail.count) New Messages")
            content.body = mail.prefix(3).map { "\(Fmt.sender($0.meta))：\($0.meta.subject)" }.joined(separator: "\n")
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "pile", content: content, trigger: nil))
            return
        }
        for m in mail.reversed() {
            // Mail without a category could be a sign-in code, so it stays here too.
            guard summarized.contains(m.meta.mailbox.account), let category = m.category, category != MailCategory.notifications.id else {
                add(m.meta, body: m.snippet)
                continue
            }
            Task {
                let summary = await summary(of: m.meta)
                // Read while Claude was writing.
                if let library, await Task.detached(operation: { (try? library.message(id: m.meta.id))?.meta.isRead }).value == true { return }
                add(m.meta, body: summary ?? m.snippet)
            }
        }
    }

    private func add(_ meta: MessageMeta, body: String) {
        let content = UNMutableNotificationContent()
        content.title = Fmt.sender(meta)
        content.subtitle = meta.subject.isEmpty ? L("（無主旨）", "(No Subject)") : meta.subject
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: String(meta.id), content: content, trigger: nil))
    }

    /// Nil when the message shouldn't leave the Mac or Claude didn't answer in time; the notification then shows how the mail starts.
    private func summary(of meta: MessageMeta) async -> String? {
        guard let library else { return nil }
        if claude == nil { claude = await AgentModel.findLaunchers()[.claude] }
        guard let claude else {
            Self.log.error("summary: Claude Code not found")
            return nil
        }
        let english = AppLanguage.english, workDir = AgentModel.workDir
        return await Task.detached {
            let start = Date()
            do {
                let message = try library.message(id: meta.id)
                guard !MailSummary.isSecret(subject: message.meta.subject, body: message.bodyText) else {
                    Self.log.notice("summary: kept on this Mac")
                    return nil
                }
                let line = try MailSummary.make(message, english: english, executable: claude.executable, path: claude.path, workDir: workDir)
                Self.log.notice("summary: done in \(Date().timeIntervalSince(start), format: .fixed(precision: 1)) s")
                return line
            } catch {
                Self.log.error("summary: \(String(describing: error), privacy: .public) after \(Date().timeIntervalSince(start), format: .fixed(precision: 1)) s")
                return nil
            }
        }.value
    }

    /// Takes back notifications for mail read, archived or deleted since, here or on another device.
    private func withdraw(unread: Set<String>) {
        let center = UNUserNotificationCenter.current()
        Task {
            let stale = await center.deliveredNotifications().map(\.request.identifier).filter { Int64($0) != nil && !unread.contains($0) }
            if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
        }
    }
}

/// Keeps MailSift running with its window closed, opens clicked notifications, and starts at login out of sight.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let app = AppModel()
    /// Set by the main window; brings it back after it was closed.
    var openMain: (() -> Void)?

    /// Only the installed copy starts at login or posts under MailSift's name in the login items.
    static var installed: Bool { Bundle.main.bundlePath.hasPrefix("/Applications/") }

    func applicationWillFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Self.installed, !UserDefaults.standard.bool(forKey: "didSetUpLogin") {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: "didSetUpLogin")
        }
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.eventID == kAEOpenApplication, event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem {
            NSApp.hide(nil)
        }
        app.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard app.outbox.busy || ComposeWindow.hasUnsaved else { return .terminateNow }
        Task {
            await ComposeWindow.saveAll()
            await app.outbox.flush()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = Int64(response.notification.request.identifier)
        await MainActor.run {
            app.requestedMessage = id
            openMain?()
            NSApp.activate()
        }
    }
}
