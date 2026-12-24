import Foundation

/// Brings over what Apple Mail already has of the Gmail accounts, under the same ids, so the search index and its
/// vectors carry over and sign-in only fetches what is new.
extension GmailSource {
    public var isEmpty: Bool { ((try? store.accounts()) ?? []).isEmpty }

    /// Adds Apple Mail's Gmail accounts, signed out. Does nothing when Apple Mail can't be read.
    public func importAppleMail(_ mail: AppleMailSource = AppleMailSource()) throws {
        let db = try mail.openIndex()
        let gmail = Set(try mail.mailboxes(db).values.filter(\.isGmailSystem).map(\.id))
        var extra: [Int64: (uid: Int64, size: Int64, isList: Bool, thread: Int64)] = [:]
        try db.query("select ROWID, remote_id, size, coalesce(list_id_hash, 0), conversation_id, mailbox from messages where deleted = 0") {
            if gmail.contains($0.int(5)) { extra[$0.int(0)] = ($0.int(1), $0.int(2), $0.int(3) != 0, $0.int(4)) }
        }
        var recipients: [Int64: [String]] = [:]
        try db.query("select r.message, lower(a.address) from recipients r join addresses a on a.ROWID = r.address") {
            if let a = $0.text(1) { recipients[$0.int(0), default: []].append(a) }
        }
        let metas = try mail.listMessages() + mail.listMailbox(.trash) + mail.listMailbox(.spam)
        try store.locked { out in
            try out.transaction {
                let insert = try out.prepare("""
                    INSERT OR IGNORE INTO messages(id, account, box, uid, thrid, date, subject, sender_address, sender_name, recipients,
                        message_id, size, is_read, is_flagged, in_inbox, is_draft, is_list, visible) VALUES (?,?,?,?,?,?,?,?,?,?,'',?,?,?,?,0,?,1)
                    """)
                for m in metas {
                    guard let e = extra[m.id], m.mailbox.account.contains("@") else { continue }
                    let box: GmailStore.Box = m.mailbox.role == .trash ? .trash : m.mailbox.role == .spam ? .spam : .all
                    try insert.run([
                        .int(m.id), .text(m.mailbox.account.lowercased()), .text(box.rawValue), .int(e.uid), .text("mail-\(e.thread)"),
                        .double(m.date.timeIntervalSince1970), .text(m.subject), .text(m.senderAddress), .text(m.senderName),
                        .text((recipients[m.id] ?? []).joined(separator: " ")), .int(e.size), .int(m.isRead ? 1 : 0),
                        .int(m.isFlagged ? 1 : 0), .int(m.inInbox ? 1 : 0), .int(e.isList ? 1 : 0),
                    ])
                }
                try out.query("INSERT OR IGNORE INTO accounts(email, signed_in) SELECT DISTINCT account, 0 FROM messages")
            }
        }
    }

    /// Copies the messages Apple Mail has in full, so old mail opens without a download. Goes on where it stopped.
    public func copyAppleMailFiles(_ mail: AppleMailSource = AppleMailSource()) throws {
        var ids: [Int64] = []
        try store.locked { try $0.query("SELECT id FROM messages WHERE id < 1000000000 ORDER BY date DESC") { ids.append($0.int(0)) } }
        ids.removeAll { store.hasFile($0) }
        guard !ids.isEmpty else { return }
        let files = try mail.messageFiles()
        for id in ids {
            try Task.checkCancellation()
            guard let path = files[id], !path.hasSuffix(".partial.emlx"), let data = FileManager.default.contents(atPath: path) else { continue }
            try store.save(Data(Emlx.messageBytes(data)), id: id)
        }
    }
}
