import Foundation
import os

/// A parsed piece of an IMAP response.
indirect enum IMAPValue: Equatable {
    case atom(String)
    case string([UInt8])
    case list([IMAPValue])

    var text: String {
        switch self {
        case .atom(let s): s
        case .string(let b): String(decoding: b, as: UTF8.self)
        case .list: ""
        }
    }
    var items: [IMAPValue] { if case .list(let l) = self { l } else { [] } }
}

struct IMAPParser {
    let bytes: [UInt8]
    var i = 0

    /// Every value up to the end, or to the closing parenthesis of the list being read.
    mutating func values() -> [IMAPValue] {
        var out: [IMAPValue] = []
        while i < bytes.count {
            switch bytes[i] {
            case 0x20, 0x0D, 0x0A: i += 1
            case 0x29: i += 1; return out  // )
            case 0x28: i += 1; out.append(.list(values()))  // (
            case 0x22: out.append(.string(quoted()))
            case 0x7B: out.append(.string(literal()))  // {
            default: out.append(.atom(atom()))
            }
        }
        return out
    }

    private mutating func quoted() -> [UInt8] {
        var out: [UInt8] = []
        i += 1
        while i < bytes.count, bytes[i] != 0x22 {
            if bytes[i] == 0x5C, i + 1 < bytes.count { i += 1 }  // backslash escapes the next byte
            out.append(bytes[i])
            i += 1
        }
        i += 1
        return out
    }

    private mutating func literal() -> [UInt8] {
        var n = 0
        i += 1
        while i < bytes.count, bytes[i] != 0x7D {
            n = n * 10 + Int(bytes[i]) - 48
            i += 1
        }
        i = min(i + 3, bytes.count)  // }\r\n
        let end = min(i + n, bytes.count)
        defer { i = end }
        return Array(bytes[i..<end])
    }

    /// Up to a space or parenthesis; brackets keep theirs: BODY[HEADER.FIELDS (FROM TO)].
    private mutating func atom() -> String {
        let from = i
        var depth = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x5B { depth += 1 } else if b == 0x5D { depth -= 1 }
            if depth <= 0, b == 0x20 || b == 0x28 || b == 0x29 || b == 0x0D { break }
            i += 1
        }
        if i == from { i += 1 }
        return String(decoding: bytes[from..<i], as: UTF8.self)
    }
}

/// One FETCH response.
struct FetchedMessage {
    var fields: [String: IMAPValue] = [:]

    init?(_ line: [UInt8]) {
        // * 12 FETCH (…)
        guard line.prefix(40).starts(with: [0x2A, 0x20]), String(decoding: line.prefix(40), as: UTF8.self).contains(" FETCH (") else { return nil }
        var parser = IMAPParser(bytes: line)
        guard let list = parser.values().last?.items else { return nil }
        for k in stride(from: 0, to: list.count - 1, by: 2) {
            let name = list[k].text.uppercased()
            fields[name.hasPrefix("BODY[") ? (name == "BODY[]" ? name : "HEADER") : name] = list[k + 1]
        }
    }

    var uid: Int64 { Int64(fields["UID"]?.text ?? "") ?? 0 }
    var msgid: String { fields["X-GM-MSGID"]?.text ?? "" }
    var thrid: String { fields["X-GM-THRID"]?.text ?? "" }
    var labels: [String] { fields["X-GM-LABELS"]?.items.map(\.text) ?? [] }
    var flags: [String] { fields["FLAGS"]?.items.map(\.text) ?? [] }
    var size: Int64 { Int64(fields["RFC822.SIZE"]?.text ?? "") ?? 0 }
    var date: Date? { fields["INTERNALDATE"].flatMap { Self.internalDate.date(from: $0.text.trimmingCharacters(in: .whitespaces)) } }
    var body: [UInt8]? { if case .string(let b)? = fields["BODY[]"] { b } else { nil } }
    var header: [UInt8]? { if case .string(let b)? = fields["HEADER"] { b } else { nil } }

    private static let internalDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d-MMM-yyyy HH:mm:ss Z"
        return f
    }()
}

/// The IMAP commands Gmail sync needs. Not reentrant: callers go through a `Turnstile`.
final class IMAPClient: @unchecked Sendable {
    struct Selected {
        var exists = 0
        var uidValidity: Int64 = 0
        var modseq: Int64 = 0
    }

    private let connection: LineConnection
    private var counter = 0
    private(set) var selected: String?

    init(host: String = "imap.gmail.com", port: UInt16 = 993) { connection = LineConnection(host: host, port: port) }

    func close() { connection.close() }

    func open(email: String, token: String) async throws {
        try await connection.open()
        _ = try await response()  // greeting
        let auth = Data("user=\(email)\u{1}auth=Bearer \(token)\u{1}\u{1}".utf8).base64EncodedString()
        try await run("AUTHENTICATE XOAUTH2 \(auth)")
    }

    /// A whole response: a line, with any literals in it read in full.
    private func response(timeout: Double = 60) async throws -> [UInt8] {
        var out: [UInt8] = []
        while true {
            let line = try await connection.line(timeout: timeout)
            out += line
            guard line.last == 0x7D, let open = line.lastIndex(of: 0x7B),
                  let n = Int(String(decoding: line[(open + 1)..<(line.count - 1)], as: UTF8.self)) else { return out }
            out += [0x0D, 0x0A]
            out += try await connection.bytes(n)
        }
    }

    /// Sends a command and passes its untagged responses to `each`; returns the text after OK.
    /// `continuation` answers a "+" from the server (an APPEND's content, a failed login's error).
    @discardableResult
    func run(_ command: String, continuation: (() -> Data)? = nil, each: ([UInt8]) throws -> Void = { _ in }) async throws -> String {
        counter += 1
        let tag = "a\(counter)"
        try await connection.send(line: "\(tag) \(command)")
        while true {
            let line = try await response()
            if line.first == 0x2B {  // +
                try await connection.send(continuation?() ?? Data("\r\n".utf8))
            } else if line.starts(with: Array((tag + " ").utf8)) {
                let text = String(decoding: line.dropFirst(tag.utf8.count + 1), as: UTF8.self)
                guard text.uppercased().hasPrefix("OK") else { throw NetError.server(text) }
                return text
            } else {
                try each(line)
            }
        }
    }

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Mailbox names by special use ("\\All", "\\Trash", "\\Junk", "\\Drafts"), as the server spells them.
    func specialMailboxes() async throws -> [String: String] {
        var out: [String: String] = [:]
        try await run("LIST \"\" \"*\"", each: { line in
            var parser = IMAPParser(bytes: line)
            let v = parser.values()
            guard v.count >= 5, v[1].text == "LIST" else { return }
            for use in v[2].items.map(\.text) where ["\\All", "\\Trash", "\\Junk", "\\Drafts"].contains(use) { out[use] = v[4].text }
        })
        return out
    }

    @discardableResult
    func select(_ mailbox: String) async throws -> Selected {
        var s = Selected()
        selected = nil
        try await run("SELECT \(Self.quote(mailbox)) (CONDSTORE)", each: { line in
            let text = String(decoding: line, as: UTF8.self)
            func number(_ key: String) -> Int64? {
                text.range(of: key + " ").flatMap { Int64(text[$0.upperBound...].prefix { $0.isNumber }) }
            }
            if text.hasSuffix(" EXISTS") { s.exists = Int(text.split(separator: " ")[1]) ?? 0 }
            if let n = number("UIDVALIDITY") { s.uidValidity = n }
            if let n = number("HIGHESTMODSEQ") { s.modseq = n }
        })
        selected = mailbox
        return s
    }

    func fetch(_ uids: String, _ items: String, changedSince: Int64? = nil, each: (FetchedMessage) throws -> Void) async throws {
        try await run("UID FETCH \(uids) (\(items))" + (changedSince.map { " (CHANGEDSINCE \($0))" } ?? ""), each: { line in
            if let m = FetchedMessage(line) { try each(m) }
        })
    }

    func search(_ criteria: String) async throws -> [Int64] {
        var out: [Int64] = []
        try await run("UID SEARCH \(criteria)", each: { line in
            let words = String(decoding: line, as: UTF8.self).split(separator: " ")
            if words.count > 1, words[1] == "SEARCH" { out += words.dropFirst(2).compactMap { Int64($0) } }
        })
        return out
    }

    func append(_ message: Data, to mailbox: String, flags: String) async throws {
        try await run("APPEND \(Self.quote(mailbox)) (\(flags)) {\(message.count)}", continuation: { message + Data("\r\n".utf8) })
    }

    private let idling = OSAllocatedUnfairLock<IdleEnd?>(initialState: nil)

    /// Ends the wait early.
    func endIdle() async { await idling.withLock { $0 }?.send() }

    /// Waits until the open mailbox changes, or `seconds` pass.
    func idle(for seconds: Double) async throws {
        counter += 1
        let tag = "a\(counter)"
        try await connection.send(line: "\(tag) IDLE")
        let done = IdleEnd(connection)
        idling.withLock { $0 = done }
        defer { idling.withLock { $0 = nil } }
        let timer = Task {
            try await Task.sleep(for: .seconds(seconds))
            await done.send()
        }
        defer { timer.cancel() }
        while true {
            let line = try await response(timeout: seconds + 30)
            if line.first == 0x2B { continue }
            if line.starts(with: Array((tag + " ").utf8)) { return }
            let text = String(decoding: line.prefix(60), as: UTF8.self)
            if text.hasSuffix(" EXISTS") || text.contains(" EXPUNGE") || text.contains(" FETCH ") { await done.send() }
        }
    }

    private actor IdleEnd {
        private let connection: LineConnection
        private var sent = false
        init(_ connection: LineConnection) { self.connection = connection }

        func send() async {
            guard !sent else { return }
            sent = true
            try? await connection.send(line: "DONE")
        }
    }
}
