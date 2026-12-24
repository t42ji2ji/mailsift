import Foundation
import XCTest
@testable import MailCore

final class AppleMailStoreTests: XCTestCase {
    func testMailboxURLAndRoles() {
        let mb = AppleMailbox(id: 1, url: "imap://8E1C8CDF-2D49-45D2-B40A-CC68BE1172B0/%5BGmail%5D/%E5%85%A8%E9%83%A8%E9%83%B5%E4%BB%B6")!
        XCTAssertEqual(mb.accountUUID, "8E1C8CDF-2D49-45D2-B40A-CC68BE1172B0")
        XCTAssertEqual(mb.path, "[Gmail]/全部郵件")
        XCTAssertEqual(mb.role, .allMail)
        let cases: [(String, MailboxRole)] = [
            ("[Gmail]/All Mail", .allMail), ("[Gmail]/所有邮件", .allMail), ("INBOX", .inbox),
            ("[Gmail]/Trash", .trash), ("[Gmail]/垃圾桶", .trash), ("[Gmail]/已删除邮件", .trash), ("Deleted Messages", .trash),
            ("[Gmail]/Spam", .spam), ("[Gmail]/垃圾郵件", .spam), ("[Gmail]/垃圾邮件", .spam), ("Junk", .spam),
            ("[Gmail]/Drafts", .drafts), ("[Gmail]/草稿", .drafts), ("Drafts", .drafts),
            ("[Gmail]/Sent Mail", .sent), ("[Gmail]/寄件備份", .sent), ("[Gmail]/已发邮件", .sent), ("Sent Messages", .sent),
            ("[Gmail]/Starred", .flagged), ("[Gmail]/已加星號", .flagged), ("[Gmail]/Important", .important),
            ("[Gmail]/重要郵件", .important), ("Archive", .archive), ("[Google Mail]/Bin", .trash),
            ("Work", .other), ("Work/Archive", .other), ("Tech週報", .other),
        ]
        for (path, role) in cases { XCTAssertEqual(MailboxRoles.role(forPath: path), role, path) }
        XCTAssertTrue(MailboxRoles.isExcluded(AppleMailbox(id: 2, url: "local://X/Outbox")!))
    }

    // MARK: Scripts

    func testMessageFilePaths() {
        // Paths seen in a real store.
        let cases: [(Int64, String)] = [(48166, "8/4/"), (119855, "9/1/1/"), (125252, "5/2/1/"), (7, "")]
        for (id, levels) in cases {
            XCTAssertEqual(AppleMailSource.messageFileCandidates(id, storeDir: "S"),
                           ["S/Data/\(levels)Messages/\(id).emlx", "S/Data/\(levels)Messages/\(id).partial.emlx"])
        }
    }

    // MARK: Real store (this machine only)

    private func realSource() throws -> AppleMailSource {
        let src = AppleMailSource()
        do { try src.checkAccess() } catch { throw XCTSkip("Apple Mail store not readable: \(error)") }
        return src
    }

    func testLocateFindsTrashedMessageOnRealStore() throws {
        let src = try realSource()
        guard let m = try src.listMailbox(.trash).first else { throw XCTSkip("Trash is empty") }
        let t0 = Date()
        let id = try src.locate(m, in: .trash)
        print("locate: \(String(format: "%.3f", Date().timeIntervalSince(t0))) s")
        XCTAssertEqual(id, m.id)
    }

    func testListMessagesOnRealStore() throws {
        let src = try realSource()
        let t0 = Date()
        let all = try src.listMessages()
        let elapsed = Date().timeIntervalSince(t0)
        var byAccount: [String: Int] = [:]
        for m in all { byAccount[m.mailbox.account, default: 0] += 1 }
        print("listMessages: \(all.count) in \(String(format: "%.2f", elapsed)) s; by account: \(byAccount.sorted { $0.key < $1.key })")
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "duplicate ids")
        XCTAssertFalse(all.contains { [.trash, .spam, .drafts].contains($0.mailbox.role) })
        XCTAssertTrue(all.allSatisfy { $0.mailbox.account.contains("@") }, "unmapped account")
        XCTAssertEqual(all.map(\.date), all.map(\.date).sorted(by: >))
        XCTAssertLessThan(elapsed, 5)

        // Inbox membership vs. Mail's own INBOX counter (mailboxes.total_count) per account.
        var inbox: [String: Int] = [:]
        for m in all where m.inInbox { inbox[m.mailbox.account, default: 0] += 1 }
        let db = try src.openIndex()
        var mailCounts: [String: Int] = [:]
        let emails = AppleAccounts.emailsByUUID(accountsDB: src.accountsDB)
        try db.query("select ROWID, url, total_count from mailboxes") { r in
            guard let mb = AppleMailbox(id: r.int(0), url: r.text(1) ?? ""), mb.role == .inbox, mb.scheme != "local" else { return }
            mailCounts[emails[mb.accountUUID] ?? mb.accountUUID, default: 0] += Int(r.int(2))
        }
        print("inbox: ours \(inbox.sorted { $0.key < $1.key }); Mail total_count \(mailCounts.sorted { $0.key < $1.key })")
        for (account, n) in inbox { XCTAssertEqual(Double(n), Double(mailCounts[account] ?? 0), accuracy: max(5, Double(n) * 0.01), account) }
    }

    func testParseSamplesOnRealStore() throws {
        let src = try realSource()
        let all = try src.listMessages()
        let sample = stride(from: 0, to: all.count, by: max(1, all.count / 300)).map { all[$0] }
        let t0 = Date()
        var empty = 0, subjectSame = 0
        for m in sample {
            let p = try src.parse(m)
            let fileSubject = try XCTUnwrap(try AppleMailSource.parseFile(path: try XCTUnwrap(src.messageFiles()[m.id]))).subject
            if AppleMailGoldenTests.collapse(fileSubject) == AppleMailGoldenTests.collapse(m.subject) { subjectSame += 1 }
            if p.bodyText.isEmpty { empty += 1; print("empty body: \(m.id)") }
        }
        let per = Date().timeIntervalSince(t0) / Double(sample.count) * 1000
        print("parse: \(sample.count) messages, \(String(format: "%.1f", per)) ms each, \(empty) empty bodies, index subject == header subject: \(subjectSame)")
        XCTAssertLessThan(Double(empty) / Double(sample.count), 0.05)
    }

    func testConcurrentParse() async throws {
        let src = try realSource()
        let sample = Array(try src.listMessages().prefix(500))
        let fresh = AppleMailSource()   // cold cache: concurrent misses must share one walk
        let bodies = try await withThrowingTaskGroup(of: (Int64, String).self) { group in
            for m in sample { group.addTask { (m.id, try fresh.parse(m).bodyText) } }
            return try await group.reduce(into: [Int64: String]()) { $0[$1.0] = $1.1 }
        }
        XCTAssertEqual(bodies.count, sample.count)
        for m in sample.prefix(50) { XCTAssertEqual(bodies[m.id], try src.parse(m).bodyText) }
    }

}
