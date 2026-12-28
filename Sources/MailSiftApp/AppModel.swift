import AppKit
import Foundation
import MailCore
import Network
import Observation
import os

/// App-wide state: Gmail accounts, library and background sync. Views only read this.
@MainActor @Observable
final class AppModel {
    enum Readiness {
        case checking
        /// Bringing over what Apple Mail already downloaded; first launch only.
        case importing
        case needsSignIn
        case failed(String)
        case ready
    }

    private(set) var readiness: Readiness = .checking
    private(set) var status = IndexStatus(phase: .idle, totalMessages: 0, keywordIndexed: 0)
    private(set) var library: MailLibrary?
    private(set) var source: GmailSource?
    /// Each Gmail account's connection.
    private(set) var accountStates: [String: GmailState] = [:]
    /// The account being signed in to in the browser; empty for a new one.
    private(set) var signingIn: String?
    private(set) var signInError: String?
    /// Set when a notification is clicked; the main view opens the message.
    var requestedMessage: Int64?
    let outbox = Outbox()
    let notifier = NewMailNotifier()

    let databaseURL = MailLibrary.defaultDatabaseURL()
    /// Bumped after every index run, so lists can reload.
    private(set) var indexRevision = 0
    @ObservationIgnored private var indexing = false
    /// Mail changed while an index run was going; run again when it ends.
    @ObservationIgnored private var changedWhileIndexing = false
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    @ObservationIgnored private let network = NWPathMonitor()
    /// Keeps App Nap from stretching the sync's timers while the window is closed.
    @ObservationIgnored private var activity: NSObjectProtocol?

    func start() {
        guard source == nil else { return }
        do {
            let source = try GmailSource()
            self.source = source
            guard source.isEmpty else { return open(source) }
            readiness = .importing
            Task {
                // Without Apple Mail, or without access to its data, there is nothing to bring over.
                await Task.detached { try? source.importAppleMail() }.value
                if source.isEmpty { readiness = .needsSignIn } else { open(source) }
            }
        } catch {
            readiness = .failed(error.localizedDescription)
        }
    }

    private func open(_ source: GmailSource) {
        guard library == nil else { return }
        do {
            let lib = try MailLibrary(source: source, databaseURL: databaseURL)
            library = lib
            ActionService.serve(lib)
            status = lib.status()
            readiness = .ready
            runIndex(lib)
            source.start(onChange: { Task { @MainActor in self.mailChanged(lib) } },
                         onState: { email, state in Task { @MainActor in self.accountStates[email] = state } })
            followSystem(source)
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Following new mail")
            Task.detached(priority: .background) { try? source.copyAppleMailFiles() }
            notifier.start(lib)
        } catch {
            readiness = .failed(error.localizedDescription)
        }
    }

    /// Connections don't survive sleep or a network change; reconnecting at once beats waiting for them to time out.
    private func followSystem(_ source: GmailSource) {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in source.refresh() }
        // The first report is the network as it is now.
        let first = OSAllocatedUnfairLock(initialState: true)
        network.pathUpdateHandler = { path in
            let isFirst = first.withLock { value in defer { value = false }; return value }
            if !isFirst, path.status == .satisfied { source.refresh() }
        }
        network.start(queue: .main)
    }

    // MARK: Accounts

    /// Opens Google's sign-in page; `email` is the account to sign in to again, nil a new one.
    func signIn(_ email: String? = nil) {
        guard let source else { return }
        signInTask?.cancel()
        signingIn = email ?? ""
        signInError = nil
        signInTask = Task {
            do {
                let page = L("已登入，可以回到 MailSift 了。", "Signed in. You can go back to MailSift.")
                try await source.signIn(hint: email, page: page) { url in DispatchQueue.main.async { NSWorkspace.shared.open(url) } }
                signingIn = nil
                if library == nil { open(source) }
                NSApp.activate()
            } catch {
                guard !Task.isCancelled else { return }
                signingIn = nil
                signInError = if case NetError.noMailPermission = error {
                    L("沒有拿到 Gmail 權限。再登入一次，在 Google 的頁面勾選 Gmail 那一項。", "MailSift wasn’t allowed to read this Gmail. Sign in again and tick the Gmail box on Google’s page.")
                } else { error.localizedDescription }
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signingIn = nil
    }

    /// Takes the account and its mail off this Mac.
    func remove(_ email: String) {
        guard let source, let library else { return }
        accountStates[email] = nil
        Task {
            await Task.detached { try? source.remove(email) }.value
            runIndex(library, force: true)
        }
    }

    // MARK: Writing

    func compose(_ kind: ComposeKind, id: Int64, body: String? = nil) async throws {
        guard let source else { return }
        let message = try await source.draft(kind, id: id, body: body) { sender, date in
            let when = Fmt.date.string(from: date)
            return kind == .forward ? L("---------- 轉寄的郵件 ----------\n寄件者：\(sender)\n日期：\(when)", "---------- Forwarded message ----------\nFrom: \(sender)\nDate: \(when)")
                : L("\(sender) 在 \(when) 寫道：", "On \(when), \(sender) wrote:")
        }
        ComposeWindow.open(message, app: self)
    }

    func newMessage() {
        guard let from = source?.senders().first else { signIn(); return }
        let last = UserDefaults.standard.string(forKey: "lastSender")
        ComposeWindow.open(OutgoingMessage(from: last.flatMap { source!.senders().contains($0) ? $0 : nil } ?? from), app: self)
    }

    func openDraft(_ id: Int64) async throws {
        guard let source else { return }
        ComposeWindow.open(try await source.openDraft(id), app: self)
    }

    // MARK: Index

    /// Cancels the running sync and starts over (it resumes where it stopped).
    func resync() {
        guard let lib = library else { return }
        runIndex(lib, force: true)
    }

    /// Reconnects to Gmail and syncs now.
    func refreshNow() {
        source?.refresh()
        resync()
    }

    private func mailChanged(_ lib: MailLibrary) {
        if !indexing { runIndex(lib) } else { changedWhileIndexing = true }
    }

    /// Called after actions that change the index outside sync (trash).
    func refreshStatus() {
        if let library { status = library.status() }
    }

    /// `MailLibrary` refuses overlapping index runs, so the previous run is cancelled and awaited first.
    private func runIndex(_ lib: MailLibrary, force: Bool = false) {
        let previous = indexTask
        previous?.cancel()
        let report: MailLibrary.Progress = { s in
            Task { @MainActor in self.status = s }
        }
        // Below the user's own actions: opening mail and marking it read come first.
        indexTask = Task(priority: .utility) {
            await previous?.value
            indexing = true
            // Nothing changed: the lists stay as they are.
            var changed = true
            defer {
                indexing = false
                if changed { indexRevision += 1 }
                notifier.check()
                if changedWhileIndexing {
                    changedWhileIndexing = false
                    Task { runIndex(lib) }
                }
            }
            do {
                changed = try await lib.sync(force: force, progress: report)
            } catch {
                // Status already carries the failure or cancellation.
            }
            status = lib.status()
        }
    }
}
