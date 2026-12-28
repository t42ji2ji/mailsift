import SQLite3
import XCTest
@testable import MailCore

final class StoreTests: XCTestCase {
    func testTrigramFTSHandlesChinese() throws {
        print("sqlite", String(cString: sqlite3_libversion()))
        let store = try IndexStore(url: temporaryDatabaseURL())
        try store.upsert([
            .make(1, subject: "本期信用卡帳單", body: "您的繳款金額為 NT$1,234"),
            .make(2, subject: "Cloud invoice", body: "Your invoice is ready"),
        ])
        XCTAssertEqual(try store.keywordSearch(["信用卡"].map { [$0] }, filter: .init(), limit: 10), [1])
        XCTAssertEqual(try store.keywordSearch(["INVOICE"].map { [$0] }, filter: .init(), limit: 10), [2])
        XCTAssertEqual(try store.keywordSearch(["信用卡", "invoice"].map { [$0] }, filter: .init(), limit: 10).sorted(), [1, 2])
        XCTAssertEqual(try store.keywordSearch(["帳單"].map { [$0] }, filter: .init(), limit: 10), [1])
        XCTAssertEqual(try store.keywordSearch(["50%"].map { [$0] }, filter: .init(), limit: 10), [], "LIKE wildcards are escaped")
    }

    func testFullTextSearchNeedsTheWholeTerm() throws {
        let store = try IndexStore(url: temporaryDatabaseURL())
        try store.upsert([
            .make(1, subject: "本期信用卡帳單", body: ""),
            .make(2, subject: "信用卡 與 用卡帳", body: "both trigrams, not the term"),
        ])
        XCTAssertEqual(try store.keywordSearch(["信用卡帳"].map { [$0] }, filter: .init(), limit: 10), [1])
    }

    func testFullTextSearchPutsSubjectHitsFirstThenNewest() throws {
        let store = try IndexStore(url: temporaryDatabaseURL())
        try store.upsert([
            .make(1, subject: "Your invoice", body: ""),
            .make(2, subject: "Hello", body: "the invoice is attached"),
            .make(3, subject: "Hi", body: "another invoice"),
        ])
        XCTAssertEqual(try store.keywordSearch(["invoice"].map { [$0] }, filter: .init(), limit: 10), [1, 3, 2])
    }

    func testRareTermsOutweighCommonOnes() throws {
        let store = try IndexStore(url: temporaryDatabaseURL())
        try store.upsert([
            .make(1, subject: "Statement for March", body: "AWS invoice for your account"),
            .make(2, subject: "Tips for you", body: "for for for"),
            .make(3, subject: "Plans for the week", body: "nothing else"),
            .make(4, subject: "Notes for later", body: "more"),
        ])
        XCTAssertEqual(try store.keywordSearch(["for", "AWS"].map { [$0] }, filter: .init(), limit: 10).first, 1,
                       "the only mail with the rare word wins although newer mail has the common one in its subject")
    }

    func testTranslationsCountAsTheWordAndPartialMatchesFallBehind() throws {
        let store = try IndexStore(url: temporaryDatabaseURL())
        try store.upsert([
            .make(1, subject: "Your receipt from Anthropic", body: "Claude Pro $20.00"),
            .make(2, subject: "You signed in to Claude", body: "Google account"),
            .make(3, subject: "Claude tips", body: "more"),
        ])
        XCTAssertEqual(try store.keywordSearch(SearchTerms.groups("claude 帳單"), filter: .init(), limit: 10).first, 1,
                       "the receipt holds both words; newer mail with Claude in the subject holds only one")
    }

    func testUpgradeKeywordIndexFromPositions() throws {
        let url = temporaryDatabaseURL()
        let store = try IndexStore(url: url)
        try store.upsert([.make(1, subject: "本期信用卡帳單", body: "")])
        let old = try SQLiteConnection(url: url)
        try old.execute("""
            DROP TABLE messages_fts;
            CREATE VIRTUAL TABLE messages_fts USING fts5(
                subject, sender_name, sender_address, body, content='messages', content_rowid='id', tokenize='trigram');
            INSERT INTO messages_fts(messages_fts) VALUES('rebuild');
            """)
        XCTAssertEqual(try store.keywordSearch(["信用卡帳"].map { [$0] }, filter: .init(), limit: 10), [1], "works before the upgrade")
        try store.upgradeKeywordIndex()
        var sql = ""
        try old.query("SELECT sql FROM sqlite_master WHERE name = 'messages_fts'") { sql = $0.text(0) }
        XCTAssertTrue(sql.contains("detail=none"))
        XCTAssertEqual(try store.keywordSearch(["信用卡帳"].map { [$0] }, filter: .init(), limit: 10), [1])
        try store.upsert([.make(2, subject: "Cloud invoice", body: "")])
        XCTAssertEqual(try store.keywordSearch(["invoice"].map { [$0] }, filter: .init(), limit: 10), [2], "triggers still feed it")
    }

    func testDeleteRemovesText() throws {
        let store = try IndexStore(url: temporaryDatabaseURL())
        try store.upsert([.make(1, subject: "delete me please"), .make(2, subject: "keep me please")])
        try store.delete([1])
        XCTAssertEqual(try store.keywordSearch(["please"].map { [$0] }, filter: .init(), limit: 10), [2])
        XCTAssertEqual(try store.allIDs(), [2])
    }

    func testNewslettersRankBelowOtherMail() throws {
        let store = try IndexStore(url: temporaryDatabaseURL())
        try store.upsert([
            .make(1, subject: "Your receipt", body: "Claude Pro, monthly", sender: "billing@ai.example"),
            .make(2, subject: "Claude tips", body: "how we cut our 帳單", sender: "weekly@news.example"),
        ])
        try store.setCategories([1: "transactions", 2: "newsletter"], replacingAll: true)
        XCTAssertEqual(try store.keywordSearch(SearchTerms.groups("claude 帳單"), filter: .init(), limit: 10), [1, 2])
    }

    func testVectorsOfEarlierVersionsAreDropped() throws {
        let url = temporaryDatabaseURL()
        let store = try IndexStore(url: url)
        try store.upsert([.make(1, subject: "kept")])
        try SQLiteConnection(url: url).execute("CREATE TABLE vectors(seq INTEGER PRIMARY KEY, id INTEGER, vec BLOB)")
        try store.setSetting("embedText", "2")
        XCTAssertTrue(try store.dropVectors())
        XCTAssertFalse(try store.dropVectors(), "once")
        XCTAssertNil(try store.setting("embedText"))
        XCTAssertEqual(try store.allIDs(), [1])
    }

    func testUpsertReplacesText() throws {
        let store = try IndexStore(url: temporaryDatabaseURL())
        try store.upsert([.make(1, subject: "old subject")])
        try store.upsert([.make(1, subject: "new subject")])
        XCTAssertEqual(try store.keywordSearch(["old"].map { [$0] }, filter: .init(), limit: 10), [])
        XCTAssertEqual(try store.keywordSearch(["new"].map { [$0] }, filter: .init(), limit: 10), [1])
    }

    func testSenderStatsGroupCaseInsensitively() throws {
        let store = try IndexStore(url: temporaryDatabaseURL())
        try store.upsert([
            .make(1, subject: "a", sender: "Bob@x.com"), .make(2, subject: "b", sender: "bob@x.com"),
            .make(3, subject: "c", sender: "amy@y.com"), .make(4, subject: "d", sender: "bob@x.com", account: "work@z.com"),
        ])
        let all = try store.senderStats(account: nil, limit: 10)
        XCTAssertEqual(all.count, 3, "same address in two accounts stays separate")
        XCTAssertEqual(all[0].count, 2)
        XCTAssertEqual(all[0].latest, Date(timeIntervalSince1970: 1_700_000_000 + 2 * 60))
        XCTAssertEqual(try store.senderStats(account: "work@z.com", limit: 10).map(\.count), [1])
        XCTAssertEqual(try store.metas(fromSender: "BOB@X.COM", account: "me@example.com").map(\.id), [2, 1])
    }

    func testAccountsFilterBrowseAndSearch() throws {
        let store = try IndexStore(url: temporaryDatabaseURL())
        try store.upsert([
            .make(1, subject: "home invoice"), .make(2, subject: "work invoice", account: "work@z.com"),
            .make(3, subject: "more work", account: "work@z.com"),
        ])
        XCTAssertEqual(try store.accountList(), ["work@z.com", "me@example.com"])
        let work = try store.recent(.inbox, limit: 10, accounts: ["work@z.com"]).map(\.meta.id)
        XCTAssertEqual(Set(work), [2, 3])
        XCTAssertEqual(try store.recent(.inbox, limit: 10).count, 3)
        XCTAssertEqual(try store.keywordSearch(["invoice"].map { [$0] }, filter: .init(accounts: ["me@example.com"]), limit: 10), [1])
    }

    func testCategoriesFilterBrowseAndCount() throws {
        let store = try IndexStore(url: temporaryDatabaseURL())
        try store.upsert([
            .make(1, subject: "bill"), .make(2, subject: "bill too"), .make(3, subject: "order", account: "work@z.com"),
            .make(4, subject: "not labelled yet"),
        ])
        try store.setCategories([1: "finance", 2: "finance", 3: "shopping"], replacingAll: false)
        XCTAssertEqual(try store.categoryCounts(.inbox, accounts: nil), ["finance": 2, "shopping": 1])
        XCTAssertEqual(try store.categoryCounts(.inbox, accounts: ["work@z.com"]), ["shopping": 1])
        XCTAssertEqual(Set(try store.recent(.inbox, limit: 10, category: "finance").map(\.meta.id)), [1, 2])
        XCTAssertEqual(try store.recent(.inbox, limit: 10, category: "travel").count, 0)
        XCTAssertEqual(try store.recent(.inbox, limit: 10).count, 4)
        try store.setCategories([1: "promo"], replacingAll: true)
        XCTAssertEqual(try store.categoryCounts(.inbox, accounts: nil), ["promo": 1], "a new pass replaces the old labels")
        try store.delete([1])
        XCTAssertEqual(try store.categoryCounts(.inbox, accounts: nil), [:])
    }

    func testCategoryDefinitionsKeepOrderVisibilityAndCustoms() throws {
        let store = try IndexStore(url: temporaryDatabaseURL())
        XCTAssertEqual(MailCategory.merged(try store.categoryDefinitions()).map(\.id), MailCategory.builtIn.map(\.id))
        var promo = MailCategory.promo
        promo.hidden = true
        let school = MailCategory(name: "學校", description: "課程與作業")
        // Saved with a stale built-in name and an unknown non-custom id: the code's name wins, the stray is dropped.
        var work = MailCategory.work
        work.name = "舊名字"
        try store.setCategoryDefinitions([promo, school, work, MailCategory(id: "gone", name: "x", description: "y")])
        let merged = MailCategory.merged(try store.categoryDefinitions())
        XCTAssertEqual(Array(merged.prefix(3)).map(\.id), ["promo", school.id, "work"])
        XCTAssertEqual(merged.count, MailCategory.builtIn.count + 1)
        XCTAssertTrue(merged[0].hidden)
        XCTAssertEqual(merged[2].name, "工作")
        XCTAssertEqual(merged[1].description, "課程與作業")
        XCTAssertFalse(merged.contains { $0.id == "gone" })
        try store.setSetting("k", "1")
        try store.setSetting("k", "2")
        XCTAssertEqual(try store.setting("k"), "2")
    }
}
