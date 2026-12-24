import XCTest
@testable import MailCore

final class GmailTests: XCTestCase {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gmail-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func fetched(uid: Int, msgid: String, labels: String = "\"\\\\Inbox\"", flags: String = "", subject: String = "Hi") throws -> FetchedMessage {
        let header = "From: =?utf-8?B?5bCP5piO?= <Ming@Example.com>\r\nTo: a@x.com,\r\n B <b@y.com>\r\nSubject: \(subject)\r\nMessage-ID: <1@x>\r\n\r\n"
        let line = "* 7 FETCH (X-GM-THRID 99 X-GM-MSGID \(msgid) X-GM-LABELS (\(labels)) UID \(uid) RFC822.SIZE 321 MODSEQ (5) "
            + "INTERNALDATE \"24-Dec-2026 06:16:44 +0000\" FLAGS (\(flags)) BODY[HEADER.FIELDS (FROM TO CC SUBJECT)] {\(header.utf8.count)}\r\n\(header))"
        return try XCTUnwrap(FetchedMessage(Array(line.utf8)))
    }

    func testFetchResponse() throws {
        let m = try fetched(uid: 42, msgid: "1852", labels: "\"\\\\Inbox\" work \"two words\"", flags: "\\Seen \\Flagged")
        XCTAssertEqual(m.labels, ["\\Inbox", "work", "two words"])
        let r = try XCTUnwrap(GmailAccount.row(m, .all))
        XCTAssertEqual([r.uid, r.size], [42, 321])
        XCTAssertEqual([r.msgid, r.thrid, r.senderAddress, r.senderName, r.subject], ["1852", "99", "ming@example.com", "小明", "Hi"])
        XCTAssertEqual(r.recipients, ["a@x.com", "b@y.com"])
        XCTAssertEqual(r.date.timeIntervalSince1970, 1_798_093_004)
        XCTAssertTrue(r.isRead && r.isFlagged && r.inInbox && !r.isDraft)
        XCTAssertFalse(try XCTUnwrap(GmailAccount.row(m, .trash)).inInbox)
    }

    /// A message keeps its id through sync, a move and a renumbered mailbox; new mail shows once its file is here.
    func testStoreKeepsIDs() throws {
        let store = try GmailStore(root: scratch())
        func row(_ uid: Int, _ msgid: String, _ box: GmailStore.Box = .all, flags: String = "") throws -> GmailStore.Row {
            try XCTUnwrap(GmailAccount.row(fetched(uid: uid, msgid: msgid, flags: flags), box))
        }
        try store.upsert([row(1, "m1"), row(2, "m2")], account: "me@x.com", box: .all)
        XCTAssertEqual(try store.list("1").count, 0)
        let hidden = try store.hidden("me@x.com", .all)
        XCTAssertGreaterThan(try XCTUnwrap(hidden.map(\.id).min()), 1_000_000_000)
        try store.show(hidden.map(\.id))
        let first = try XCTUnwrap(hidden.first { $0.uid == 1 }).id

        let token = store.changeToken()
        try store.upsert([row(1, "m1")], account: "me@x.com", box: .all)
        XCTAssertEqual(store.changeToken(), token, "nothing changed")
        try store.upsert([row(1, "m1", flags: "\\Seen")], account: "me@x.com", box: .all)
        XCTAssertNotEqual(store.changeToken(), token)

        try store.move([first], to: .trash, inInbox: false)
        try store.prune("me@x.com", .all, keeping: [2])
        XCTAssertEqual(try store.list("box = 'trash'").map(\.id), [first])
        try store.upsert([row(9, "m1", .trash)], account: "me@x.com", box: .trash)
        XCTAssertEqual(try store.places([first])[first]?.uid, 9)
        try store.prune("me@x.com", .trash, keeping: [])
        XCTAssertEqual(try store.list("1").count, 1)
    }

    func testOutgoingMessageRoundTrip() throws {
        let dir = try scratch()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("報價 單.pdf")
        try Data([1, 2, 3, 0, 255]).write(to: file)
        var out = OutgoingMessage(from: "me@x.com")
        out.to = ["王小明 <ming@example.com>", "\"Last, First\" <f@y.com>"]
        out.bcc = ["secret@z.com"]
        out.subject = "回覆：關於一封主旨很長而且一定會超過七十五個字元上限所以要分段編碼的信 & more"
        out.body = "第一行\n.dot <b>"
        out.quoteIntro = "Ann wrote:"
        out.quoteText = "old"
        out.inReplyTo = "<1@x>"
        out.references = "<0@x> <1@x>"
        out.attachments = [file]
        let data = try out.data(name: "謝 Dora")
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("secret@z.com"))
        XCTAssertTrue(try String(decoding: out.data(name: "", draft: true), as: UTF8.self).contains("secret@z.com"))
        XCTAssertTrue(text.split(separator: "\r\n").allSatisfy { $0.utf8.count <= 100 })
        XCTAssertEqual(out.recipients, ["ming@example.com", "f@y.com", "secret@z.com"])

        let path = dir.appendingPathComponent("m.eml").path
        try data.write(to: URL(fileURLWithPath: path))
        let p = try XCTUnwrap(try AppleMailSource.parseFile(path: path))
        XCTAssertEqual(p.subject, out.subject)
        XCTAssertEqual(p.from, .init(name: "謝 Dora", address: "me@x.com"))
        XCTAssertEqual(p.to.map(\.address), ["ming@example.com", "f@y.com"])
        XCTAssertEqual(p.to.map(\.name), ["王小明", "Last, First"])
        XCTAssertTrue(p.bodyText.contains("第一行\n.dot <b>"), p.bodyText)
        XCTAssertTrue(try XCTUnwrap(p.html).contains("&lt;b&gt;"))
        XCTAssertEqual(p.attachments.map(\.filename), ["報價 單.pdf"])
        let part = try XCTUnwrap(MailAttachments.part(MIME.parse(data), number: p.attachments[0].part))
        XCTAssertEqual(Array(part.decodedBody), [1, 2, 3, 0, 255])
    }

    func testDotStuffing() {
        XCTAssertEqual(String(decoding: SMTPClient.stuffed(Data(".a\r\nb.\r\n..".utf8)), as: UTF8.self), "..a\r\nb.\r\n...\r\n")
    }

    func testReplyAllLeavesMeOut() throws {
        let raw = Data("From: Ann <ann@y.com>\r\nTo: me@x.com, Bob <bob@y.com>\r\nCc: cy@y.com, ann@y.com\r\nMessage-ID: <5@y>\r\nReferences: <4@y>\r\nSubject: RE: Plan\r\n\r\nHi".utf8)
        let meta = MessageMeta(id: 1, mailbox: .init(id: 1, account: "me@x.com", name: "All Mail", role: .allMail), date: Date(), subject: "RE: Plan",
                               senderAddress: "ann@y.com", senderName: "Ann", isRead: true, isFlagged: false)
        let m = ParsedMessage(meta: meta, to: ["me@x.com", "Bob <bob@y.com>"], cc: ["cy@y.com", "ann@y.com"], bodyText: "Hi", html: nil)
        let out = try GmailSource.draft(.replyAll, of: m, raw: raw, body: nil, intro: { a, _ in a }) { _ in URL(fileURLWithPath: "/") }
        XCTAssertEqual(out.to, ["Ann <ann@y.com>"])
        XCTAssertEqual(out.cc, ["Bob <bob@y.com>", "cy@y.com"])
        XCTAssertEqual([out.subject, out.inReplyTo, out.references], ["RE: Plan", "<5@y>", "<4@y> <5@y>"])
    }

    /// The import lists exactly what Apple Mail lists, under the same ids.
    func testImportMatchesAppleMail() throws {
        let mail = AppleMailSource()
        do { try mail.checkAccess() } catch { throw XCTSkip("Apple Mail store not readable") }
        let source = try GmailSource(root: scratch())
        let t = Date()
        try source.importAppleMail(mail)
        print("import took", Date().timeIntervalSince(t))
        let mine = try source.listMessages(), theirs = try mail.listMessages()
        XCTAssertLessThan(abs(mine.count - theirs.count), 20)  // Mail may be running
        let byID = Dictionary(uniqueKeysWithValues: theirs.map { ($0.id, $0) })
        XCTAssertLessThan(mine.filter { m in byID[m.id].map { $0.subject != m.subject || $0.date != m.date || $0.inInbox != m.inInbox } ?? true }.count, 20)
        let t2 = Date()
        _ = try source.listMessages()
        print("list took", Date().timeIntervalSince(t2), "messages", mine.count, "correspondents", try source.correspondents().count, try mail.correspondents().count)
        XCTAssertEqual(try source.accounts().count, 3)
        let threaded = try source.signals(Array(mine.prefix(200).map(\.id)))
        XCTAssertEqual(threaded.mapValues { Set($0.thread) }.filter { $0.value.count > 1 }.isEmpty, false)
    }
}
