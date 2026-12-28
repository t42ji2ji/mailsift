import XCTest
@testable import MailCore

final class CategoryTests: XCTestCase {
    func testRules() {
        let cases: [(String, String, MailCategory?)] = [
            ("noreply@bank.example", "行動銀行登入通知", .notifications),
            ("noreply@shop.example", "Your verification code is 123456", .notifications),
            ("noreply@tm.openai.com", "New sign-in to your OpenAI account", .notifications),
            ("no-reply@github.com", "[GitHub] Please verify your device", .notifications),
            ("billing@cloud.example", "Your receipt from Cloud #2901", .transactions),
            ("noreply@shop.example", "您的包裹已送達門市", .transactions),
            ("noreply@exchange.example", "永續合約止盈止損委託已觸發", .transactions),
            ("noreply@bank.example", "刷卡消費享 95 折優惠", .promo),
            ("hello@shop.example", "Black Friday: 60% off", .promo),
            ("writer@substack.com", "How payments work", .newsletter),
            ("editor@news.example", "The Model Isn't For Sale", .newsletter),
            ("notifications@github.com", "[me/repo] Fix payment form (PR #3)", .dev),
            ("ci@tool.example", "Build failed for web", .dev),
            ("someone@corp.example", "邀請：週會 - 2026年10月13日", .work),
            ("hello@app.example", "We made you something", nil),
        ]
        for (sender, subject, category) in cases {
            XCTAssertEqual(CategoryRules.category(sender: sender, subject: subject)?.id, category?.id, subject)
        }
    }

    func testCustomWords() throws {
        XCTAssertEqual(CategoryRules.words("school.edu, 期中考、midterm exam,\n"), ["school.edu", "期中考", "midterm exam"])
        XCTAssertNil(CategoryRules.pattern([]))
        let pattern = try XCTUnwrap(CategoryRules.pattern(["exam", "期中考", "c++"]))
        XCTAssertTrue(pattern.matches("Exam on Monday"))
        XCTAssertTrue(pattern.matches("下週期中考範圍"))
        XCTAssertTrue(pattern.matches("Learn C++ today"))
        XCTAssertFalse(pattern.matches("someone@example.com"), "a Latin word stands on its own")
    }

    private func labels(_ library: MailLibrary) -> [String: Set<Int64>] {
        var out: [String: Set<Int64>] = [:]
        for c in library.categories() + [.other] {
            let ids = Set(library.recent(.inbox, category: c.id).map(\.id))
            if !ids.isEmpty { out[c.id] = ids }
        }
        return out
    }

    func testSyncLabelsByRulePeopleAndSender() async throws {
        let source = FakeSource(messages: [
            .make(1, subject: "Your order #1", sender: "hi@shop.example"), .make(2, subject: "Your order #2", sender: "hi@shop.example"),
            .make(3, subject: "Your order #3", sender: "hi@shop.example"), .make(4, subject: "A note", sender: "Hi@shop.example"),
            .make(5, subject: "A note", sender: "list@club.example"), .make(6, subject: "A note", sender: "x@else.example"),
            .make(7, subject: "Lunch?", sender: "friend@example.com", account: "me@gmail.com"),
            .make(8, subject: "Lunch?", sender: "boss@example.com"), .make(10, subject: "Re: my question", sender: "list@club.example"),
        ])
        source.lists = [5, 10]
        let library = try makeLibrary(source)
        try await library.sync()
        XCTAssertEqual(labels(library), ["transactions": [1, 2, 3, 4], "newsletter": [5], "other": [6, 10], "work": [7, 8]],
                       "4 follows its sender; 7 and 8 come from the domain of the account me@example.com; an answer is no newsletter")
        source.add(.make(9, subject: "Another note", sender: "hi@shop.example"))
        try await library.sync()
        XCTAssertEqual(labels(library)["transactions"], [1, 2, 3, 4, 9], "new mail is labelled as it arrives")
    }

    func testCorrespondentsArePeople() async throws {
        let library = try makeLibrary(FakeSource(messages: [
            .make(1, subject: "50% off?", sender: "friend@example.com", account: "me@gmail.com"),
            .make(2, subject: "Re: lunch", sender: "me@gmail.com", account: "me@gmail.com"),
            .make(3, subject: "邀請：會議", sender: "friend@example.com", account: "me@gmail.com"),
        ]))
        try await library.sync()
        XCTAssertEqual(labels(library), ["people": [1, 2], "work": [3]])
    }

    func testCustomCategoryWinsAndRelabels() async throws {
        let library = try makeLibrary(FakeSource(messages: [
            .make(1, subject: "Your receipt", sender: "billing@school.example"), .make(2, subject: "Your receipt", sender: "billing@shop.example"),
        ]))
        try await library.sync()
        XCTAssertEqual(labels(library), ["transactions": [1, 2]])
        let school = MailCategory(name: "學校", description: "school.example")
        try library.saveCategories(library.categories() + [school])
        try await library.sync(force: true)
        XCTAssertEqual(labels(library), [school.id: [1], "transactions": [2]])
        try library.saveCategories(library.categories().filter { $0.id != school.id })
        try await library.sync(force: true)
        XCTAssertEqual(labels(library), ["transactions": [1, 2]])
    }
}
