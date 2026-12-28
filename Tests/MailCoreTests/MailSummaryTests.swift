import XCTest
@testable import MailCore

final class MailSummaryTests: XCTestCase {
    func testCodesAndSignInMailAreSecret() {
        for (subject, body) in [("Your code", "Your verification code is 123456"), ("新裝置登入", "有人在新裝置登入"), ("您好", "驗證碼：123456"),
                                ("Reset", "Click to reset your password"), ("Welcome back", "Here is your magic link"), ("ログインのお知らせ", ""),
                                ("Here’s your Dia code", "Your Dia code is 007168"), ("Your Code - 552194", ""), ("EWHKXK is your Gravatar code", ""),
                                ("Your one-time payment authentication code", ""), ("新设备登录", ""), ("[Binance] Authorize New Device 1.2.3.4", ""),
                                ("验证你的邮箱", ""), ("請進行設備授權認證", "")] {
            XCTAssertTrue(MailSummary.isSecret(subject: subject, body: body), subject)
        }
        for (subject, body) in [("信用卡帳單", "本期帳單 1234 元，請登入網路銀行查詢"), ("Payment declined", "Update your card before January 3."),
                                ("Lunch?", "Want to grab lunch tomorrow"), ("Grab your discount code here", "20% off"), ("This week in Claude Code", "New commands")] {
            XCTAssertFalse(MailSummary.isSecret(subject: subject, body: body), subject)
        }
    }

    func testReadsTheAnswer() throws {
        XCTAssertEqual(try MailSummary.line(from: Data(#"{"is_error":false,"result":"  1月3日前\n更新付款方式 "}"#.utf8)), "1月3日前 更新付款方式")
        XCTAssertThrowsError(try MailSummary.line(from: Data(#"{"is_error":true,"result":"Invalid API key"}"#.utf8)))
        XCTAssertThrowsError(try MailSummary.line(from: Data(#"{"is_error":false,"result":" "}"#.utf8)))
        XCTAssertThrowsError(try MailSummary.line(from: Data("not json".utf8)))
    }

    func testRunsTheCommandAndGivesUpInTime() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func script(_ name: String, _ body: String) throws -> String {
            let url = dir.appendingPathComponent(name)
            try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url.path
        }
        let mail = ParsedMessage.make(1, subject: "Lunch?", body: String(repeating: "x", count: 100_000), sender: "friend@x.com")
        func make(_ exe: String, timeout: Double = 10) throws -> String {
            try MailSummary.make(mail, english: false, executable: exe, path: "/usr/bin:/bin", workDir: dir, timeout: timeout)
        }
        XCTAssertEqual(try make(script("ok", "cat >/dev/null; echo '{\"is_error\":false,\"result\":\"明天吃午餐\"}'")), "明天吃午餐")
        XCTAssertThrowsError(try make(script("quits", "exit 1"))) { XCTAssertEqual($0 as? MailSummary.Failure, .failed("exit 1")) }
        let start = Date()
        XCTAssertThrowsError(try make(script("hangs", "exec sleep 30"), timeout: 1)) { XCTAssertEqual($0 as? MailSummary.Failure, .timedOut) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}
