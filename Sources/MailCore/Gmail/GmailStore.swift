import Foundation

/// MailSift's own copy of the mail: one row per message, and the message itself as a file.
/// Ids stay the same when a message moves between mailboxes, so the search index keeps its rows.
final class GmailStore: @unchecked Sendable {
    enum Box: String, CaseIterable {
        case all, spam, trash

        var specialUse: String {
            switch self {
            case .all: "\\All"
            case .spam: "\\Junk"
            case .trash: "\\Trash"
            }
        }
    }

    struct BoxState { var validity: Int64 = 0; var modseq: Int64 = 0 }

    /// Where a message sits on the server.
    struct Place { var id: Int64; var account: String; var box: Box; var uid: Int64?; var msgid: String?; var isDraft: Bool; var inInbox: Bool }

    /// What sync learned about one message.
    struct Row {
        var uid: Int64, msgid: String, thrid: String, date: Date, subject: String, senderAddress: String, senderName: String
        var recipients: [String], messageID: String, size: Int64
        var isRead: Bool, isFlagged: Bool, inInbox: Bool, isDraft: Bool, isList: Bool
    }

    let root: URL
    private let db: SQLiteConnection
    private let lock = NSLock()

    init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        db = try SQLiteConnection(url: root.appendingPathComponent("mail.sqlite"))
        try db.execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
        try db.execute("""
            CREATE TABLE IF NOT EXISTS accounts(email TEXT PRIMARY KEY, signed_in INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS boxes(
                account TEXT NOT NULL, box TEXT NOT NULL, validity INTEGER NOT NULL, modseq INTEGER NOT NULL, PRIMARY KEY(account, box));
            CREATE TABLE IF NOT EXISTS messages(
                id INTEGER PRIMARY KEY AUTOINCREMENT, account TEXT NOT NULL, box TEXT NOT NULL, uid INTEGER, msgid TEXT, thrid TEXT,
                date REAL NOT NULL, subject TEXT NOT NULL, sender_address TEXT NOT NULL, sender_name TEXT NOT NULL,
                recipients TEXT NOT NULL, message_id TEXT NOT NULL, size INTEGER NOT NULL, is_read INTEGER NOT NULL,
                is_flagged INTEGER NOT NULL, in_inbox INTEGER NOT NULL, is_draft INTEGER NOT NULL, is_list INTEGER NOT NULL,
                visible INTEGER NOT NULL);
            CREATE UNIQUE INDEX IF NOT EXISTS messages_msgid ON messages(account, msgid) WHERE msgid IS NOT NULL;
            CREATE INDEX IF NOT EXISTS messages_uid ON messages(account, box, uid);
            CREATE INDEX IF NOT EXISTS messages_thread ON messages(thrid);
            CREATE INDEX IF NOT EXISTS messages_date ON messages(date DESC);
            -- Mail brought over from Apple Mail keeps the ids it had there; new mail counts from here.
            INSERT INTO sqlite_sequence(name, seq) SELECT 'messages', 1000000000
                WHERE NOT EXISTS (SELECT 1 FROM sqlite_sequence WHERE name = 'messages');
            """)
    }

    func locked<T>(_ body: (SQLiteConnection) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(db)
    }

    /// Changes with every write, this process's or another's.
    func changeToken() -> String? {
        try? locked { db in
            var token = ""
            try db.query("SELECT total_changes()") { token = "\($0.int(0))" }
            try db.query("PRAGMA data_version") { token += ".\($0.int(0))" }
            return token
        }
    }

    // MARK: Files

    func file(_ id: Int64) -> URL { root.appendingPathComponent("messages/\(id / 1000)/\(id).eml") }

    func hasFile(_ id: Int64) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }

    func save(_ bytes: some DataProtocol, id: Int64) throws {
        let url = file(id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes).write(to: url, options: .atomic)
    }

    // MARK: Accounts

    func accounts() throws -> [(email: String, signedIn: Bool)] {
        try locked { db in
            var out: [(String, Bool)] = []
            try db.query("SELECT email, signed_in FROM accounts ORDER BY email") { out.append(($0.text(0), $0.int(1) != 0)) }
            return out
        }
    }

    func setAccount(_ email: String, signedIn: Bool) throws {
        try locked {
            try $0.query("INSERT INTO accounts(email, signed_in) VALUES (?, ?) ON CONFLICT(email) DO UPDATE SET signed_in = excluded.signed_in",
                         [.text(email), .int(signedIn ? 1 : 0)])
        }
    }

    /// Forgets the account and its mail on this Mac; nothing changes at Gmail.
    func removeAccount(_ email: String) throws {
        let ids: [Int64] = try locked { db in
            var ids: [Int64] = []
            try db.query("SELECT id FROM messages WHERE account = ?", [.text(email)]) { ids.append($0.int(0)) }
            try db.transaction {
                for table in ["messages", "boxes"] { try db.query("DELETE FROM \(table) WHERE account = ?", [.text(email)]) }
                try db.query("DELETE FROM accounts WHERE email = ?", [.text(email)])
            }
            return ids
        }
        for id in ids { try? FileManager.default.removeItem(at: file(id)) }
    }

    func state(_ account: String, _ box: Box) throws -> BoxState {
        try locked { db in
            var s = BoxState()
            try db.query("SELECT validity, modseq FROM boxes WHERE account = ? AND box = ?", [.text(account), .text(box.rawValue)]) {
                s = BoxState(validity: $0.int(0), modseq: $0.int(1))
            }
            return s
        }
    }

    func setState(_ account: String, _ box: Box, _ s: BoxState) throws {
        try locked {
            try $0.query("INSERT OR REPLACE INTO boxes(account, box, validity, modseq) VALUES (?, ?, ?, ?)",
                         [.text(account), .text(box.rawValue), .int(s.validity), .int(s.modseq)])
        }
    }

    // MARK: Sync

    /// The server renumbered the mailbox: rows are found again by Gmail's message id.
    func forgetUIDs(_ account: String, _ box: Box) throws {
        try locked { try $0.query("UPDATE messages SET uid = NULL WHERE account = ? AND box = ? AND msgid IS NOT NULL", [.text(account), .text(box.rawValue)]) }
    }

    /// Writes what the server says. New messages stay hidden until their file is here (`show`).
    func upsert(_ rows: [Row], account: String, box: Box) throws {
        try locked { db in
            try db.transaction {
                let byID = try db.prepare("SELECT id, thrid, is_read, is_flagged, in_inbox, is_draft, box, uid FROM messages WHERE account = ? AND msgid = ?")
                // Brought over from Apple Mail: no Gmail id yet, but the same number in the same mailbox.
                let byUID = try db.prepare("SELECT id FROM messages WHERE account = ? AND box = ? AND uid = ? AND msgid IS NULL AND abs(date - ?) < 3")
                let update = try db.prepare("""
                    UPDATE messages SET box=?, uid=?, msgid=?, thrid=?, recipients=?, message_id=?, size=?, is_read=?, is_flagged=?,
                        in_inbox=?, is_draft=?, is_list=? WHERE id=?
                    """)
                let insert = try db.prepare("""
                    INSERT INTO messages(box, uid, msgid, thrid, recipients, message_id, size, is_read, is_flagged, in_inbox, is_draft,
                        is_list, account, date, subject, sender_address, sender_name, visible)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,0)
                    """)
                for r in rows {
                    let values: [SQLValue] = [
                        .text(box.rawValue), .int(r.uid), .text(r.msgid), .text(r.thrid), .text(r.recipients.joined(separator: " ")),
                        .text(r.messageID), .int(r.size), .int(r.isRead ? 1 : 0), .int(r.isFlagged ? 1 : 0), .int(r.inInbox ? 1 : 0),
                        .int(r.isDraft ? 1 : 0), .int(r.isList ? 1 : 0),
                    ]
                    var id: Int64?
                    try byID.bind([.text(account), .text(r.msgid)])
                    if try byID.step() {
                        id = byID.int(0)
                        // Same as stored, such as our own action coming back: nothing to write, so nothing reloads.
                        if byID.text(1) == r.thrid, byID.int(2) == (r.isRead ? 1 : 0), byID.int(3) == (r.isFlagged ? 1 : 0),
                           byID.int(4) == (r.inInbox ? 1 : 0), byID.int(5) == (r.isDraft ? 1 : 0), byID.text(6) == box.rawValue,
                           byID.int(7) == r.uid { continue }
                    } else {
                        try byUID.bind([.text(account), .text(box.rawValue), .int(r.uid), .double(r.date.timeIntervalSince1970)])
                        if try byUID.step() { id = byUID.int(0) }
                    }
                    if let id {
                        try update.run(values + [.int(id)])
                    } else {
                        try insert.run(values + [.text(account), .double(r.date.timeIntervalSince1970), .text(r.subject),
                                                 .text(r.senderAddress), .text(r.senderName)])
                    }
                }
            }
        }
    }

    /// Messages still without their file, newest first.
    func hidden(_ account: String, _ box: Box) throws -> [(id: Int64, uid: Int64, size: Int64)] {
        try locked { db in
            var out: [(Int64, Int64, Int64)] = []
            try db.query("SELECT id, uid, size FROM messages WHERE account = ? AND box = ? AND visible = 0 AND uid IS NOT NULL ORDER BY date DESC",
                         [.text(account), .text(box.rawValue)]) { out.append(($0.int(0), $0.int(1), $0.int(2))) }
            return out
        }
    }

    func show(_ ids: [Int64]) throws {
        try locked { db in
            try db.transaction { for id in ids { try db.query("UPDATE messages SET visible = 1 WHERE id = ?", [.int(id)]) } }
        }
    }

    func count(_ account: String, _ box: Box) throws -> Int {
        try locked { db in
            var n = 0
            try db.query("SELECT count(*) FROM messages WHERE account = ? AND box = ? AND uid IS NOT NULL", [.text(account), .text(box.rawValue)]) { n = Int($0.int(0)) }
            return n
        }
    }

    /// Drops the messages that are no longer in the mailbox.
    func prune(_ account: String, _ box: Box, keeping uids: Set<Int64>) throws {
        let gone: [Int64] = try locked { db in
            var gone: [Int64] = []
            try db.query("SELECT id, uid FROM messages WHERE account = ? AND box = ? AND uid IS NOT NULL", [.text(account), .text(box.rawValue)]) {
                if !uids.contains($0.int(1)) { gone.append($0.int(0)) }
            }
            return gone
        }
        try delete(gone)
    }

    func delete(_ ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try locked { db in
            try db.transaction { for id in ids { try db.query("DELETE FROM messages WHERE id = ?", [.int(id)]) } }
        }
        for id in ids { try? FileManager.default.removeItem(at: file(id)) }
    }

    // MARK: Local changes after an action

    func setFlags(_ ids: [Int64], isRead: Bool? = nil, isFlagged: Bool? = nil, inInbox: Bool? = nil) throws {
        func value(_ b: Bool?) -> SQLValue { b.map { .int($0 ? 1 : 0) } ?? .null }
        try locked { db in
            try db.transaction {
                for id in ids {
                    try db.query("UPDATE messages SET is_read=coalesce(?, is_read), is_flagged=coalesce(?, is_flagged), in_inbox=coalesce(?, in_inbox) WHERE id=?",
                                 [value(isRead), value(isFlagged), value(inInbox), .int(id)])
                }
            }
        }
    }

    /// Its number in the new mailbox isn't known until the next sync.
    func move(_ ids: [Int64], to box: Box, inInbox: Bool) throws {
        try locked { db in
            try db.transaction {
                for id in ids {
                    try db.query("UPDATE messages SET box=?, uid=NULL, in_inbox=? WHERE id=?", [.text(box.rawValue), .int(inInbox ? 1 : 0), .int(id)])
                }
            }
        }
    }

    // MARK: Reading

    func list(_ condition: String) throws -> [MessageMeta] {
        try locked { db in
            var out: [MessageMeta] = []
            try db.query("""
                SELECT id, account, box, date, subject, sender_address, sender_name, is_read, is_flagged, in_inbox, is_draft
                FROM messages WHERE visible = 1 AND \(condition) ORDER BY date DESC, id DESC
                """) { r in
                let box = Box(rawValue: r.text(2)) ?? .all
                let ref: (Int64, String, MailboxRole) = switch box {
                case .spam: (2, "Spam", .spam)
                case .trash: (3, "Trash", .trash)
                case .all: r.int(10) != 0 ? (4, "Drafts", .drafts) : (1, "All Mail", .allMail)
                }
                out.append(MessageMeta(
                    id: r.int(0), mailbox: MailboxRef(id: ref.0, account: r.text(1), name: ref.1, role: ref.2),
                    date: Date(timeIntervalSince1970: r.double(3)), subject: r.text(4), senderAddress: r.text(5), senderName: r.text(6),
                    isRead: r.int(7) != 0, isFlagged: r.int(8) != 0, inInbox: r.int(9) != 0))
            }
            return out
        }
    }

    func places(_ ids: [Int64]) throws -> [Int64: Place] {
        try locked { db in
            var out: [Int64: Place] = [:]
            for id in ids {
                try db.query("SELECT account, box, uid, msgid, is_draft, in_inbox FROM messages WHERE id = ?", [.int(id)]) {
                    out[id] = Place(id: id, account: $0.text(0), box: Box(rawValue: $0.text(1)) ?? .all, uid: $0.isNull(2) ? nil : $0.int(2),
                                    msgid: $0.isNull(3) ? nil : $0.text(3), isDraft: $0.int(4) != 0, inInbox: $0.int(5) != 0)
                }
            }
            return out
        }
    }

    func signals(_ ids: [Int64]) throws -> [Int64: SourceSignals] {
        try locked { db in
            var out: [Int64: SourceSignals] = [:]
            for id in ids {
                var account = "", thread = "", isList = false, found = false
                try db.query("SELECT account, coalesce(thrid, ''), is_list FROM messages WHERE id = ?", [.int(id)]) {
                    account = $0.text(0); thread = $0.text(1); isList = $0.int(2) != 0; found = true
                }
                guard found else { continue }
                var members: [Int64] = []
                if !thread.isEmpty {
                    try db.query("SELECT id FROM messages WHERE thrid = ? AND account = ? AND box = 'all' AND is_draft = 0 AND visible = 1",
                                 [.text(thread), .text(account)]) { members.append($0.int(0)) }
                }
                out[id] = SourceSignals(isList: isList, thread: members.isEmpty ? [id] : members)
            }
            return out
        }
    }

    /// Everyone the accounts have written to.
    func correspondents() throws -> Set<String> {
        try locked { db in
            var out = Set<String>()
            try db.query("SELECT recipients FROM messages WHERE sender_address = account AND recipients <> '' AND is_draft = 0") {
                for a in $0.text(0).split(separator: " ") { out.insert(String(a)) }
            }
            try db.query("SELECT email FROM accounts") { out.remove($0.text(0)) }
            return out
        }
    }

    /// The name the account's sent mail carries.
    func ownName(_ account: String) -> String {
        (try? locked { db in
            var name = ""
            try db.query("SELECT sender_name FROM messages WHERE account = ? AND sender_address = account AND sender_name <> '' ORDER BY date DESC LIMIT 1",
                         [.text(account)]) { name = $0.text(0) }
            return name
        }) ?? ""
    }
}
