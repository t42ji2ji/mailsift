import Foundation

/// The mail backend: signs in to Gmail itself, keeps the mail on this Mac and follows changes as they happen.
public final class GmailSource: MailSource, @unchecked Sendable {
    public let name = "Gmail"
    let store: GmailStore
    private let cachesRoot: URL
    private let lock = NSLock()
    private var running: [String: GmailAccount] = [:]
    private var states: [String: GmailState] = [:]
    private var onChange: @Sendable () -> Void = {}
    private var onState: @Sendable (String, GmailState) -> Void = { _, _ in }

    /// `root` holds the mail; by default ~/Library/Application Support/MailSift/Mail.
    public init(root: URL? = nil, cachesRoot: URL? = nil) throws {
        store = try GmailStore(root: root ?? MailLibrary.defaultDatabaseURL().deletingLastPathComponent().appendingPathComponent("Mail"))
        self.cachesRoot = cachesRoot ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MailSift/attachments", isDirectory: true)
    }

    // MARK: Accounts

    /// Follows every signed-in account. `onChange` runs when mail changed, `onState` when a connection did.
    public func start(onChange: @escaping @Sendable () -> Void, onState: @escaping @Sendable (String, GmailState) -> Void) {
        lock.lock()
        self.onChange = onChange
        self.onState = onState
        lock.unlock()
        for a in (try? store.accounts()) ?? [] {
            if a.signedIn { follow(a.email) } else { onState(a.email, .signedOut) }
        }
    }

    private func account(_ email: String) -> GmailAccount {
        lock.lock()
        defer { lock.unlock() }
        if let a = running[email] { return a }
        let change = onChange, state = onState
        let a = GmailAccount(email: email, store: store, onChange: change) { state(email, $0) }
        running[email] = a
        return a
    }

    private func follow(_ email: String) { account(email).start() }

    private func unfollow(_ email: String) {
        lock.lock()
        let old = running.removeValue(forKey: email)
        lock.unlock()
        old?.stop()
    }

    /// Signs in through the browser; `hint` is the account expected.
    @discardableResult
    public func signIn(hint: String? = nil, page: String, open: @Sendable (URL) -> Void) async throws -> String {
        let email = try await GoogleAuth.signIn(hint: hint, page: page, open: open)
        await AccessTokens.shared.forget(email)
        try store.setAccount(email, signedIn: true)
        unfollow(email)
        follow(email)
        return email
    }

    /// Signs out and removes the account's mail from this Mac.
    public func remove(_ email: String) throws {
        unfollow(email)
        Keychain.delete(email)
        try store.removeAccount(email)
    }

    /// Reconnects and syncs now: asked for, after sleep, or on a new network.
    public func refresh() {
        lock.lock(); let all = Array(running.values); lock.unlock()
        for a in all { a.kick() }
    }

    private func signedIn(_ email: String) throws -> GmailAccount {
        guard try store.accounts().contains(where: { $0.email == email && $0.signedIn }) else { throw NetError.signedOut(email) }
        return account(email)
    }

    // MARK: MailSource

    public func checkAccess() throws {}
    public func listMessages() throws -> [MessageMeta] { try store.list("box = 'all' AND is_draft = 0") }

    public func listMailbox(_ role: MailboxRole) throws -> [MessageMeta] {
        switch role {
        case .trash: try store.list("box = 'trash'")
        case .spam: try store.list("box = 'spam'")
        case .drafts: try store.list("box = 'all' AND is_draft = 1")
        default: []
        }
    }

    /// A message keeps its id wherever it moves.
    public func locate(_ meta: MessageMeta, in role: MailboxRole) throws -> Int64? {
        try store.places([meta.id])[meta.id].flatMap { $0.box.rawValue == role.rawValue ? meta.id : nil }
    }

    public func accounts() throws -> [String] { try store.accounts().map(\.email) }
    public func changeToken() -> String? { store.changeToken() }
    public func correspondents() throws -> Set<String> { try store.correspondents() }
    public func signals(_ ids: [Int64]) throws -> [Int64: SourceSignals] { try store.signals(ids) }

    public func parse(_ meta: MessageMeta) throws -> ParsedMessage {
        guard let p = try AppleMailSource.parseFile(path: store.file(meta.id).path) else { throw MailSourceError.messageFileMissing(meta.id) }
        return ParsedMessage(meta: meta, to: p.to.map(AppleMailSource.format), cc: p.cc.map(AppleMailSource.format), bodyText: p.bodyText,
                             html: p.html, attachments: p.attachments, unsubscribe: p.unsubscribe)
    }

    public func isDownloaded(_ id: Int64) -> Bool { store.hasFile(id) }

    public func download(_ id: Int64) async throws {
        guard !store.hasFile(id) else { return }
        guard let place = try store.places([id])[id] else { throw MailSourceError.messageFileMissing(id) }
        try await signedIn(place.account).fetchFile(place)
    }

    public func attachmentFile(_ meta: MessageMeta, _ attachment: Attachment) throws -> URL {
        let dir = cachesRoot.appendingPathComponent("\(meta.id)/\(attachment.part)", isDirectory: true)
        let target = dir.appendingPathComponent(MailAttachments.sanitize(attachment.filename))
        if FileManager.default.fileExists(atPath: target.path) { return target }
        guard let data = FileManager.default.contents(atPath: store.file(meta.id).path) else { throw MailSourceError.messageFileMissing(meta.id) }
        guard let part = MailAttachments.part(MIME.parse(data), number: attachment.part) else { throw MailSourceError.other("Attachment not found.") }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(part.decodedBody).write(to: target, options: .atomic)
        return target
    }

    public func downloadAttachment(_ meta: MessageMeta, _ attachment: Attachment) async throws -> URL {
        try await download(meta.id)
        return try attachmentFile(meta, attachment)
    }

    public func perform(_ action: MailAction, on ids: [Int64]) async throws -> ActionReport {
        let places = try store.places(ids)
        var failed: [Int64: String] = [:]
        for id in ids where places[id] == nil { failed[id] = "Message not found." }
        for (email, group) in Dictionary(grouping: places.values, by: \.account) {
            do {
                failed.merge(try await signedIn(email).perform(action, group)) { $1 }
            } catch {
                for p in group { failed[p.id] = error.localizedDescription }
            }
        }
        return ActionReport(action: action, succeeded: ids.filter { failed[$0] == nil }, failed: failed)
    }

    // MARK: Writing

    /// Accounts that can send.
    public func senders() -> [String] { ((try? store.accounts()) ?? []).filter(\.signedIn).map(\.email) }

    /// A reply or forward of `id`, ready to edit.
    public func draft(_ kind: ComposeKind, id: Int64, body: String?, intro: (_ from: String, _ date: Date) -> String) async throws -> OutgoingMessage {
        try await download(id)
        guard let meta = try store.list("id = \(id)").first else { throw MailSourceError.messageFileMissing(id) }
        return try Self.draft(kind, of: parse(meta), raw: Data(contentsOf: store.file(id)), body: body, intro: intro) { try self.attachmentFile(meta, $0) }
    }

    static func draft(_ kind: ComposeKind, of m: ParsedMessage, raw: Data, body: String?, intro: (String, Date) -> String,
                      file: (Attachment) throws -> URL) throws -> OutgoingMessage {
        let root = MIME.parse(raw)
        let me = m.meta.mailbox.account
        var out = OutgoingMessage(from: me)
        let sender = m.meta.senderName.isEmpty ? m.meta.senderAddress : "\(m.meta.senderName) <\(m.meta.senderAddress)>"
        let prefix = kind == .forward ? "Fwd: " : "Re: "
        let subject = m.meta.subject
        out.subject = subject.range(of: kind == .forward ? #"^(fwd?|轉寄)\s*[:：]"# : #"^(re|回覆)\s*[:：]"#, options: [.regularExpression, .caseInsensitive]) != nil
            ? subject : prefix + subject
        out.body = body ?? ""
        out.quoteText = m.bodyText
        out.quoteHTML = m.html
        out.quoteIntro = intro(sender, m.meta.date)
        let messageID = (root.header("message-id") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .forward {
            for a in m.attachments where !a.isInline { out.attachments.append(try file(a)) }
            return out
        }
        out.inReplyTo = messageID
        out.references = [(root.header("references") ?? root.header("in-reply-to") ?? ""), messageID].filter { !$0.isEmpty }.joined(separator: " ")
        // Replying to one's own message goes to whom it was sent.
        let replyTo = MIME.parseAddresses(root.header("reply-to") ?? "").map(AppleMailSource.format)
        out.to = m.meta.senderAddress == me ? m.to : (replyTo.isEmpty ? [sender] : replyTo)
        if kind == .replyAll {
            func address(_ s: String) -> String { MIME.parseAddresses(s).first?.address.lowercased() ?? s }
            var seen = Set(out.to.map(address) + [me])
            out.cc = ((m.meta.senderAddress == me ? [] : m.to) + m.cc).filter { seen.insert(address($0)).inserted }
        }
        return out
    }

    /// A saved draft, opened to go on writing.
    public func openDraft(_ id: Int64) async throws -> OutgoingMessage {
        try await download(id)
        guard let meta = try store.list("id = \(id)").first else { throw MailSourceError.messageFileMissing(id) }
        let m = try parse(meta)
        let root = MIME.parse(try Data(contentsOf: store.file(id)))
        var out = OutgoingMessage(from: meta.mailbox.account)
        out.to = m.to
        out.cc = m.cc
        out.bcc = MIME.parseAddresses(root.header("bcc") ?? "").map(AppleMailSource.format)
        out.subject = meta.subject
        out.body = m.bodyText
        out.inReplyTo = root.header("in-reply-to") ?? ""
        out.references = root.header("references") ?? ""
        out.attachments = try m.attachments.filter { !$0.isInline }.map { try attachmentFile(meta, $0) }
        out.draftID = id
        return out
    }

    public func send(_ message: OutgoingMessage) async throws {
        let account = try signedIn(message.from)
        try await account.send(message.data(name: store.ownName(message.from)), to: message.recipients)
        // Sent is sent: a draft left behind is no reason to report a failure.
        try? await discardDraft(message)
    }

    public func saveDraft(_ message: OutgoingMessage) async throws {
        try await signedIn(message.from).saveDraft(message.data(name: store.ownName(message.from), draft: true))
        try? await discardDraft(message)
    }

    private func discardDraft(_ message: OutgoingMessage) async throws {
        guard let id = message.draftID, let place = try store.places([id])[id] else { return }
        try await signedIn(place.account).deleteDraft(place)
    }
}
