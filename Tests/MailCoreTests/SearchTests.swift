import XCTest
@testable import MailCore

final class SearchTests: XCTestCase {
    private func library() async throws -> MailLibrary {
        let source = FakeSource(messages: [
            .make(1, subject: "Cloud invoice for March", body: "Your cloud invoice total is $20.", sender: "billing@cloud.com"),
            .make(2, subject: "信用卡帳單", body: "本期帳單繳款金額 1234 元", sender: "bank@bank.tw"),
            .make(3, subject: "Lunch?", body: "Want to grab lunch tomorrow", sender: "friend@x.com",
                  account: "work@z.com"),
            .make(4, subject: "Jira task assigned", body: "A task was assigned to you in project MAIL", sender: "jira@x.com"),
        ])
        let library = try makeLibrary(source)
        try await library.sync()
        return library
    }

    func testMultiWordQueryMatchesAnyTerm() async throws {
        let hits = try await library().search("invoice lunch")
        XCTAssertEqual(Set(hits.map(\.id)), [1, 2, 3], "2 is a 帳單, which invoice also looks for")
    }

    func testShortChineseTermFallsBackToSubstring() async throws {
        let hits = try await library().search("帳單")
        XCTAssertEqual(hits.map(\.id), [2, 1], "the English invoice counts as a 帳單 too, after the one that says it")
        XCTAssertTrue(hits[0].snippet.contains("帳單"))
    }

    func testFilters() async throws {
        let lib = try await library()
        let byAccount = try await lib.search("lunch invoice", filter: .init(account: "work@z.com"))
        XCTAssertEqual(byAccount.map(\.id), [3])
        let bySender = try await lib.search("task", filter: .init(sender: "JIRA"))
        XCTAssertEqual(bySender.map(\.id), [4])
        let after = Date(timeIntervalSince1970: 1_700_000_000 + 2.5 * 60)
        let byDate = try await lib.search("invoice lunch task", filter: .init(after: after))
        XCTAssertEqual(Set(byDate.map(\.id)), [3, 4])
    }

    func testQueryTerms() {
        XCTAssertEqual(SearchTerms.of("下個月的會議邀請"), ["下個月", "會議", "邀請"])
        XCTAssertEqual(SearchTerms.of("機票訂位"), ["機票", "訂位"])
        XCTAssertEqual(SearchTerms.of("invoice for AWS"), ["invoice", "AWS"])
        XCTAssertEqual(SearchTerms.of("supabase 發票"), ["supabase", "發票"])
        XCTAssertEqual(SearchTerms.of("for"), ["for"])
        XCTAssertEqual(SearchTerms.of("的"), ["的"])
        XCTAssertEqual(SearchTerms.of("github.com  Invoice invoice"), ["github.com", "Invoice"])
        XCTAssertEqual(SearchTerms.groups("claude 帳單"),
                       [["claude"], ["帳單", "賬單", "月結單", "bill", "statement", "invoice", "receipt"]])
        XCTAssertEqual(SearchTerms.groups("Receipt"), [["Receipt", "帳單", "賬單", "月結單", "收據"]], "English looks for the Chinese words")
        XCTAssertEqual(SearchTerms.of("驗證碼"), ["驗證碼"], "split by the segmenter, joined back")
        XCTAssertEqual(SearchTerms.of("我的電子報"), ["電子報"])
    }

    func testSnippetLeavesOutLinks() {
        XCTAssertEqual(Searcher.snippet("立榮 <https://x.com/a.gif> 通知 https://y.com/b?c=1 完", terms: []), "立榮 通知 完")
    }

    func testSnippetCentersOnHit() {
        let body = String(repeating: "filler ", count: 50) + "the needle is here" + String(repeating: " tail", count: 50)
        let snippet = Searcher.snippet(body, terms: ["NEEDLE"])
        XCTAssertTrue(snippet.hasPrefix("…"))
        XCTAssertTrue(snippet.contains("needle"))
        XCTAssertEqual(Searcher.snippet("short  body\n text", terms: []), "short body text")
    }
}
