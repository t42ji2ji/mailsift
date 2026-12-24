import Foundation
import UniformTypeIdentifiers

/// A message being written: new, a reply or a forward.
public struct OutgoingMessage: Sendable, Equatable {
    public var from: String
    public var to: [String] = []
    public var cc: [String] = []
    public var bcc: [String] = []
    public var subject = ""
    public var body = ""
    /// The original under a reply or forward: the line introducing it, its text and its HTML.
    public var quoteIntro = ""
    public var quoteText = ""
    public var quoteHTML: String?
    public var inReplyTo = ""
    public var references = ""
    public var attachments: [URL] = []
    /// The saved draft this was opened from; it goes once the message is sent or saved again.
    public var draftID: Int64?

    public init(from: String) { self.from = from }

    /// Bare addresses of everyone it goes to.
    public var recipients: [String] {
        (to + cc + bcc).flatMap { MIME.parseAddresses($0) }.map(\.address).filter { $0.contains("@") }
    }

    /// RFC 5322 bytes. Bcc is left out unless `draft`: recipients would see it.
    func data(name: String, draft: Bool = false, date: Date = Date()) throws -> Data {
        var head: [String] = []
        let sender = name.isEmpty ? from : "\(Self.encodeName(name)) <\(from)>"
        head.append("From: \(sender)")
        for (field, list) in [("To", to), ("Cc", cc)] + (draft ? [("Bcc", bcc)] : []) {
            let addresses = list.flatMap { MIME.parseAddresses($0) }
            guard !addresses.isEmpty else { continue }
            head.append("\(field): " + addresses.map { $0.name.isEmpty || $0.name == $0.address ? $0.address : "\(Self.encodeName($0.name)) <\($0.address)>" }
                .joined(separator: ",\r\n "))
        }
        head.append("Subject: \(Self.encode(Self.oneLine(subject)))")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        head.append("Date: \(f.string(from: date))")
        head.append("Message-ID: <\(UUID().uuidString)@\(from.split(separator: "@").last ?? "mailsift")>")
        if !inReplyTo.isEmpty { head.append("In-Reply-To: \(Self.oneLine(inReplyTo))") }
        if !references.isEmpty { head.append("References: " + references.split(whereSeparator: \.isWhitespace).joined(separator: "\r\n ")) }
        head.append("MIME-Version: 1.0")

        let alternative = Self.multipart("alternative", [
            Self.part("text/plain; charset=utf-8", Data(plain.utf8)), Self.part("text/html; charset=utf-8", Data(html.utf8)),
        ])
        guard !attachments.isEmpty else { return Data((head.joined(separator: "\r\n") + "\r\n").utf8) + alternative }
        let files = try attachments.map { url -> Data in
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let name = Self.encodeFilename(url.lastPathComponent)
            return try Self.part("\(type)", Data(contentsOf: url), "Content-Disposition: attachment; \(name)\r\n")
        }
        return Data((head.joined(separator: "\r\n") + "\r\n").utf8) + Self.multipart("mixed", [alternative] + files)
    }

    private var plain: String {
        guard !quoteText.isEmpty || !quoteIntro.isEmpty else { return body }
        return body + "\n\n" + quoteIntro + "\n" + quoteText.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
    }

    private var html: String {
        let mine = "<div>\(Self.escape(body).replacingOccurrences(of: "\n", with: "<br>"))</div>"
        guard !quoteText.isEmpty || !quoteIntro.isEmpty else { return mine }
        let original = quoteHTML ?? Self.escape(quoteText).replacingOccurrences(of: "\n", with: "<br>")
        return mine + "<br><div class=\"gmail_quote\"><div>\(Self.escape(quoteIntro).replacingOccurrences(of: "\n", with: "<br>"))</div>"
            + "<blockquote class=\"gmail_quote\" style=\"margin:0 0 0 .8ex;border-left:1px solid #ccc;padding-left:1ex\">\(original)</blockquote></div>"
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func part(_ type: String, _ content: Data, _ extra: String = "") -> Data {
        Data("Content-Type: \(type)\r\n\(extra)Content-Transfer-Encoding: base64\r\n\r\n".utf8)
            + content.base64EncodedData(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]) + Data("\r\n".utf8)
    }

    /// A header line for the content type, then the parts; goes straight after the other headers.
    private static func multipart(_ kind: String, _ parts: [Data]) -> Data {
        let boundary = "mailsift-\(UUID().uuidString)"
        var out = Data("Content-Type: multipart/\(kind); boundary=\"\(boundary)\"\r\n\r\n".utf8)
        for p in parts { out += Data("--\(boundary)\r\n".utf8) + p }
        return out + Data("--\(boundary)--\r\n".utf8)
    }

    private static func oneLine(_ s: String) -> String { s.split(whereSeparator: \.isNewline).joined(separator: " ") }

    /// RFC 2047, in words short enough for the 75-character limit.
    static func encode(_ s: String) -> String {
        guard !s.allSatisfy({ $0.isASCII }) || s.contains("=?") else { return s }
        var words: [String] = [], current = ""
        for c in s {
            if current.utf8.count + String(c).utf8.count > 42 { words.append(current); current = "" }
            current.append(c)
        }
        words.append(current)
        return words.map { "=?utf-8?B?\(Data($0.utf8).base64EncodedString())?=" }.joined(separator: "\r\n ")
    }

    private static func encodeName(_ s: String) -> String {
        let s = oneLine(s)
        return s.allSatisfy(\.isASCII) ? "\"" + s.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "") + "\"" : encode(s)
    }

    private static func encodeFilename(_ s: String) -> String {
        let s = oneLine(s).replacingOccurrences(of: "\"", with: "")
        if s.allSatisfy(\.isASCII) { return "filename=\"\(s)\"" }
        let safe = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)..<Unicode.Scalar(128))).union(CharacterSet(charactersIn: "-._"))
        return "filename*=utf-8''" + s.addingPercentEncoding(withAllowedCharacters: safe)!
    }
}

/// Sends one message through smtp.gmail.com; Gmail files it under Sent.
enum SMTPClient {
    static func send(_ message: Data, from: String, to recipients: [String], token: String) async throws {
        let c = LineConnection(host: "smtp.gmail.com", port: 465)
        defer { c.close() }
        try await c.open()
        try await reply(c, 220)
        try await say(c, "EHLO mailsift.local", 250)
        let auth = Data("user=\(from)\u{1}auth=Bearer \(token)\u{1}\u{1}".utf8).base64EncodedString()
        try await say(c, "AUTH XOAUTH2 \(auth)", 235)
        try await say(c, "MAIL FROM:<\(from)>", 250)
        for r in Set(recipients) { try await say(c, "RCPT TO:<\(r)>", 250) }
        try await say(c, "DATA", 354)
        try await c.send(stuffed(message))
        // Past this point the message may have gone out, so nothing here is retried.
        try await say(c, ".", 250)
        try? await c.send(line: "QUIT")
    }

    /// A line starting with a dot gets another one, since a lone dot ends the message.
    static func stuffed(_ message: Data) -> Data {
        var out = Data(capacity: message.count + 16), lineStart = true
        for b in message {
            if lineStart, b == 0x2E { out.append(0x2E) }
            out.append(b)
            lineStart = b == 0x0A
        }
        if !lineStart { out.append(contentsOf: [0x0D, 0x0A]) }
        return out
    }

    private static func say(_ c: LineConnection, _ line: String, _ expected: Int) async throws {
        try await c.send(line: line)
        try await reply(c, expected)
    }

    private static func reply(_ c: LineConnection, _ expected: Int) async throws {
        while true {
            let line = String(decoding: try await c.line(timeout: 120), as: UTF8.self)
            if line.count > 3, line[line.index(line.startIndex, offsetBy: 3)] == "-" { continue }  // more lines follow
            if line.hasPrefix("334") { try await c.send(line: ""); continue }  // a refused login explains itself, then answers
            guard line.hasPrefix(String(expected)) else { throw NetError.server(line) }
            return
        }
    }
}
