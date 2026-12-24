import Foundation
import os

/// Keeps one Gmail account in step: a connection that waits for changes and fetches them, and a second one for the
/// user's own actions, so those never queue behind a download.
final class GmailAccount: @unchecked Sendable {
    let email: String
    private let store: GmailStore
    private let onChange: @Sendable () -> Void
    private let onState: @Sendable (GmailState) -> Void
    private let lock = NSLock()
    private var loop: Task<Void, Never>?
    private var listening: IMAPClient?
    private var kicked = false
    /// Mail was moved from here: its new number in its new mailbox is still to be fetched.
    private var acted = false
    private var names: [String: String] = [:]

    private static let log = Logger(subsystem: "app.dorara.mailsift", category: "gmail")
    private let turnstile = Turnstile()
    private var acting: (client: IMAPClient, used: Date)?

    private static let metaItems = "UID X-GM-MSGID X-GM-THRID X-GM-LABELS FLAGS INTERNALDATE RFC822.SIZE BODY.PEEK[HEADER.FIELDS (FROM TO CC SUBJECT MESSAGE-ID LIST-ID LIST-UNSUBSCRIBE)]"

    init(email: String, store: GmailStore, onChange: @escaping @Sendable () -> Void, onState: @escaping @Sendable (GmailState) -> Void) {
        self.email = email
        self.store = store
        self.onChange = onChange
        self.onState = onState
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func start() {
        locked {
            guard loop == nil else { return }
            loop = Task(priority: .utility) { await self.run() }
        }
    }

    func stop() {
        locked {
            loop?.cancel()
            loop = nil
            listening?.close()
            acting?.client.close()
            acting = nil
        }
    }

    /// Syncs now: drops the waiting connection (dead after sleep or a network change) and connects again.
    func kick() {
        locked {
            kicked = true
            listening?.close()
        }
    }

    private func connect() async throws -> IMAPClient {
        for attempt in 0..<2 {
            let client = IMAPClient()
            do {
                try await client.open(email: email, token: AccessTokens.shared.token(email))
                return client
            } catch NetError.server(let why) {
                client.close()
                await AccessTokens.shared.forget(email)  // an expired token; once more with a new one
                if attempt == 1 { throw NetError.server(why) }
            }
        }
        throw NetError.closed
    }

    // MARK: Following changes

    private func run() async {
        var wait = 2.0
        while !Task.isCancelled {
            do {
                onState(.connecting)
                let client = try await connect()
                locked { listening = client; kicked = false }
                defer { client.close() }
                try await loadNames(client)
                try await sync(client)
                onState(.live)
                wait = 2
                var inbox: Int64 = -1
                while !Task.isCancelled {
                    // Anything that arrived between the sync and here shows as a new change number.
                    let now = try await client.select("INBOX").modseq
                    if now == inbox, !locked({ acted }) { try await client.idle(for: 240) }
                    locked { acted = false }
                    inbox = now
                    try await sync(client)
                }
            } catch NetError.signedOut {
                Self.log.error("signed out")
                try? store.setAccount(email, signedIn: false)
                onState(.signedOut)
                locked { loop = nil }
                return
            } catch {
                if Task.isCancelled { return }
                if !locked({ kicked }) {
                    Self.log.error("sync stopped: \(error.localizedDescription, privacy: .public)")
                    onState(.offline(error.localizedDescription))
                }
            }
            var slept = 0.0
            while slept < wait, !Task.isCancelled, !locked({ kicked }) {
                try? await Task.sleep(for: .milliseconds(500))
                slept += 0.5
            }
            wait = locked { kicked } ? 2 : min(wait * 2, 60)
            locked { kicked = false }
        }
    }

    private func loadNames(_ client: IMAPClient) async throws {
        guard locked({ names.isEmpty }) else { return }
        let found = try await client.specialMailboxes()
        guard found["\\All"] != nil else { throw NetError.server("All Mail is hidden from IMAP. Turn on “Show in IMAP” for All Mail in Gmail’s label settings.") }
        locked { names = found }
    }

    private func name(_ box: GmailStore.Box) -> String? { locked { names[box.specialUse] } }

    private func sync(_ client: IMAPClient) async throws {
        for box in GmailStore.Box.allCases {
            guard let name = name(box) else { continue }
            try await fetchChanges(client, box, name)
        }
        // Last: a message that moved has been found in its new mailbox by now and isn't taken for deleted.
        for box in GmailStore.Box.allCases {
            guard let name = name(box) else { continue }
            let exists = try await client.select(name).exists
            guard try store.count(email, box) != exists else { continue }
            try store.prune(email, box, keeping: Set(try await client.search("ALL")))
            onChange()
        }
    }

    private func fetchChanges(_ client: IMAPClient, _ box: GmailStore.Box, _ name: String) async throws {
        let selected = try await client.select(name)
        var state = try store.state(email, box)
        if state.validity != selected.uidValidity {
            if state.validity != 0 { try store.forgetUIDs(email, box) }
            state = .init(validity: selected.uidValidity, modseq: 0)
        }
        if state.modseq == 0 {
            let uids = try await client.search("ALL").sorted(by: >)
            for start in stride(from: 0, to: uids.count, by: 500) {
                try Task.checkCancellation()
                let chunk = uids[start..<min(start + 500, uids.count)]
                if box == .all { onState(.syncing(done: start, total: uids.count)) }
                try await fetchRows(client, box, chunk.map(String.init).joined(separator: ","), since: nil)
            }
        } else if selected.modseq > state.modseq {
            try await fetchRows(client, box, "1:*", since: state.modseq)
        } else {
            return
        }
        state.modseq = selected.modseq
        try store.setState(email, box, state)
    }

    private func fetchRows(_ client: IMAPClient, _ box: GmailStore.Box, _ uids: String, since: Int64?) async throws {
        var rows: [GmailStore.Row] = []
        try await client.fetch(uids, Self.metaItems, changedSince: since) { if let r = Self.row($0, box) { rows.append(r) } }
        guard !rows.isEmpty else { return }
        try store.upsert(rows, account: email, box: box)
        try await fetchFiles(client, box)
        onChange()
    }

    /// The hidden messages' files, in batches of a few megabytes, newest first.
    private func fetchFiles(_ client: IMAPClient, _ box: GmailStore.Box) async throws {
        var rest = try store.hidden(email, box)[...]
        while !rest.isEmpty {
            try Task.checkCancellation()
            var batch: [Int64: Int64] = [:], size: Int64 = 0
            while let next = rest.first, batch.count < 40, batch.isEmpty || size + next.size < 8 << 20 {
                batch[next.uid] = next.id
                size += next.size
                rest.removeFirst()
            }
            var saved: [Int64] = []
            try await client.fetch(batch.keys.map(String.init).joined(separator: ","), "UID BODY.PEEK[]") {
                guard let id = batch[$0.uid], let body = $0.body else { return }
                try store.save(body, id: id)
                saved.append(id)
            }
            try store.show(saved)
        }
    }

    static func row(_ m: FetchedMessage, _ box: GmailStore.Box) -> GmailStore.Row? {
        guard m.uid > 0, !m.msgid.isEmpty else { return nil }
        let headers = Dictionary(MIME.parseHeaders((m.header ?? []).filter { $0 != 0x0D }[...]).map { ($0.name.lowercased(), $0.value) }) { a, _ in a }
        let from = MIME.parseAddresses(headers["from"] ?? "").first
        let recipients = (MIME.parseAddresses(headers["to"] ?? "") + MIME.parseAddresses(headers["cc"] ?? "")).map { $0.address.lowercased() }
        let subject = MailText.normalize(MIME.decodeHeader(headers["subject"] ?? "")).split(separator: "\n").joined(separator: " ")
        return .init(uid: m.uid, msgid: m.msgid, thrid: m.thrid, date: m.date ?? Date(), subject: subject,
                     senderAddress: (from?.address ?? "").lowercased(), senderName: from?.name ?? "", recipients: recipients,
                     messageID: (headers["message-id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines), size: m.size,
                     isRead: m.flags.contains("\\Seen"), isFlagged: m.flags.contains("\\Flagged"),
                     inInbox: box == .all && m.labels.contains("\\Inbox"),
                     isDraft: m.flags.contains("\\Draft") || m.labels.contains("\\Draft"),
                     isList: headers["list-id"] != nil || headers["list-unsubscribe"] != nil)
    }

    // MARK: Actions

    /// Runs `body` on the actions connection, once more on a new one if the old one had died.
    private func act<T>(_ body: (IMAPClient) async throws -> T) async throws -> T {
        await turnstile.enter()
        do {
            let result = try await attempt(body)
            await turnstile.leave()
            return result
        } catch {
            await turnstile.leave()
            throw error
        }
    }

    private func attempt<T>(_ body: (IMAPClient) async throws -> T) async throws -> T {
        if let a = locked({ acting }), Date().timeIntervalSince(a.used) < 240 {
            do {
                let result = try await body(a.client)
                locked { acting?.used = Date() }
                return result
            } catch let e as NetError {
                if case .server = e { throw e }
            } catch {}
        }
        locked { acting?.client.close(); acting = nil }
        let client = try await connect()
        try await loadNames(client)
        locked { acting = (client, Date()) }
        return try await body(client)
    }

    /// The message's number in its mailbox, asked for when it has moved since the last sync.
    private func uid(_ p: GmailStore.Place, _ client: IMAPClient) async throws -> Int64? {
        if let uid = p.uid { return uid }
        guard let msgid = p.msgid else { return nil }
        return try await client.search("X-GM-MSGID \(msgid)").first
    }

    func perform(_ action: MailAction, _ places: [GmailStore.Place]) async throws -> [Int64: String] {
        var failed: [Int64: String] = [:]
        for (box, group) in Dictionary(grouping: places, by: \.box) {
            // Nothing to do where the message already is where it should go.
            var todo = group
            switch action {
            case .trash: if box == .trash { continue }
            case .junk: if box == .spam { continue }
            case .restore: if box == .all { continue }
            case .archive: if box != .all { continue }; todo = group.filter(\.inInbox)
            case .deletePermanently:
                if box != .trash { for p in group { failed[p.id] = "Only mail in Trash can be deleted permanently." }; continue }
            case .markRead, .markUnread, .flag, .unflag: break
            }
            for start in stride(from: 0, to: todo.count, by: 200) {
                let chunk = Array(todo[start..<min(start + 200, todo.count)])
                do {
                    let done = try await act { client -> [Int64] in
                        guard let from = self.name(box) else { throw NetError.server("Mailbox not found.") }
                        try await client.select(from)
                        var ids: [Int64] = [], uids: [String] = []
                        for p in chunk {
                            if let uid = try await self.uid(p, client) { ids.append(p.id); uids.append(String(uid)) }
                        }
                        guard !uids.isEmpty else { return [] }
                        let set = uids.joined(separator: ",")
                        func move(_ to: String?) async throws {
                            guard let to else { throw NetError.server("Mailbox not found.") }
                            try await client.run("UID MOVE \(set) \(IMAPClient.quote(to))")
                        }
                        switch action {
                        case .markRead: try await client.run("UID STORE \(set) +FLAGS.SILENT (\\Seen)")
                        case .markUnread: try await client.run("UID STORE \(set) -FLAGS.SILENT (\\Seen)")
                        case .flag: try await client.run("UID STORE \(set) +FLAGS.SILENT (\\Flagged)")
                        case .unflag: try await client.run("UID STORE \(set) -FLAGS.SILENT (\\Flagged)")
                        case .archive: try await client.run("UID STORE \(set) -X-GM-LABELS.SILENT (\\Inbox)")
                        case .trash: try await move(self.name(.trash))
                        case .junk: try await move(self.name(.spam))
                        case .restore: try await move("INBOX")
                        case .deletePermanently:
                            try await client.run("UID STORE \(set) +FLAGS.SILENT (\\Deleted)")
                            try await client.run("UID EXPUNGE \(set)")
                        }
                        return ids
                    }
                    switch action {
                    case .markRead: try store.setFlags(done, isRead: true)
                    case .markUnread: try store.setFlags(done, isRead: false)
                    case .flag: try store.setFlags(done, isFlagged: true)
                    case .unflag: try store.setFlags(done, isFlagged: false)
                    case .archive: try store.setFlags(done, inInbox: false)
                    case .trash: try store.move(done, to: .trash, inInbox: false)
                    case .junk: try store.move(done, to: .spam, inInbox: false)
                    case .restore: try store.move(done, to: .all, inInbox: true)
                    case .deletePermanently: try store.delete(done)
                    }
                    for p in chunk where !done.contains(p.id) { failed[p.id] = "Message not found at Gmail." }
                } catch {
                    for p in chunk { failed[p.id] = error.localizedDescription }
                }
            }
        }
        // The lists follow what is stored now; the sync then fetches the moved messages' new places.
        onChange()
        locked { acted = true }
        await locked { listening }?.endIdle()
        return failed
    }

    /// Downloads one message that isn't on this Mac yet.
    func fetchFile(_ p: GmailStore.Place) async throws {
        try await act { client in
            guard let from = self.name(p.box) else { throw NetError.server("Mailbox not found.") }
            try await client.select(from)
            guard let uid = try await self.uid(p, client) else { throw NetError.server("Message not found at Gmail.") }
            try await client.fetch(String(uid), "UID BODY.PEEK[]") { if let body = $0.body { try self.store.save(body, id: p.id) } }
        }
        guard store.hasFile(p.id) else { throw NetError.server("Message not found at Gmail.") }
    }

    func saveDraft(_ message: Data) async throws {
        try await act { client in
            guard let drafts = self.locked({ self.names["\\Drafts"] }) else { throw NetError.server("Drafts is hidden from IMAP.") }
            try await client.append(message, to: drafts, flags: "\\Draft \\Seen")
        }
        locked { acted = true }
        await locked { listening }?.endIdle()
    }

    /// Removes a draft that was sent or replaced by a newer version.
    func deleteDraft(_ p: GmailStore.Place) async throws {
        guard p.isDraft, let msgid = p.msgid else { return }
        try await act { client in
            guard let drafts = self.locked({ self.names["\\Drafts"] }) else { return }
            try await client.select(drafts)
            guard let uid = try await client.search("X-GM-MSGID \(msgid)").first else { return }
            try await client.run("UID STORE \(uid) +FLAGS.SILENT (\\Deleted)")
            try await client.run("UID EXPUNGE \(uid)")
        }
        try store.delete([p.id])
    }

    func send(_ message: Data, to recipients: [String]) async throws {
        try await SMTPClient.send(message, from: email, to: recipients, token: AccessTokens.shared.token(email))
    }
}

public enum GmailState: Sendable, Equatable {
    case signedOut
    case connecting
    case syncing(done: Int, total: Int)
    case live
    case offline(String)
}
