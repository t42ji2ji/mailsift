import CryptoKit
import Foundation
import os
import Security

/// Sign in with Google for a desktop app: the browser asks, Google sends the answer to a port on this Mac.
public enum GoogleAuth {
    private static let log = Logger(subsystem: "app.dorara.mailsift", category: "google")

    struct Client: Decodable {
        var client_id: String
        var client_secret: String
    }

    /// The OAuth client bundled at build time (Resources/google-client.json, kept out of the repository).
    static let client: Client? = {
        guard let url = Bundle.main.url(forResource: "google-client", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Client.self, from: data)
    }()

    public static var isConfigured: Bool { client != nil }

    struct Tokens: Decodable {
        var access_token: String
        var expires_in: Double
        var refresh_token: String?
        var id_token: String?
        var scope: String?

        /// Google's page lets each permission be left unticked.
        var allowsMail: Bool { scope?.contains("https://mail.google.com/") ?? true }
    }

    /// Opens Google's sign-in page with `open` and returns the address that signed in, its login kept in the Keychain.
    /// `hint` preselects an account. `page` is shown in the browser at the end.
    public static func signIn(hint: String?, page: String, open: @Sendable (URL) -> Void) async throws -> String {
        guard let client else { throw NetError.server("This build has no Google client.") }
        let verifier = random(), state = random()
        let challenge = base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let receiver = try RedirectReceiver()
        let redirect = "http://127.0.0.1:\(receiver.port)"
        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        url.queryItems = [
            .init(name: "client_id", value: client.client_id), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: "openid email https://mail.google.com/"),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state), .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: hint == nil ? "consent select_account" : "consent"),
        ] + (hint.map { [.init(name: "login_hint", value: $0)] } ?? [])
        open(url.url!)
        let answer = try await receiver.wait(page: page)
        guard answer["state"] == state, let code = answer["code"] else {
            throw NetError.server(answer["error"] ?? "Sign-in was cancelled.")
        }
        let tokens = try await request([
            "client_id": client.client_id, "client_secret": client.client_secret, "code": code,
            "code_verifier": verifier, "grant_type": "authorization_code", "redirect_uri": redirect,
        ])
        guard tokens.allowsMail else { throw NetError.noMailPermission }
        guard let refresh = tokens.refresh_token, let email = tokens.id_token.flatMap(address) else {
            throw NetError.server("Google sent no login.")
        }
        try Keychain.set(refresh, for: email)
        return email
    }

    /// The email in an ID token, which came straight from Google over TLS.
    static func address(_ idToken: String) -> String? {
        let parts = idToken.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var s = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        let claims = Data(base64Encoded: s).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return (claims?["email"] as? String)?.lowercased()
    }

    static func refresh(_ email: String) async throws -> Tokens {
        guard let client, let refresh = Keychain.get(email) else {
            log.error("no saved login")
            throw NetError.signedOut(email)
        }
        let tokens = try await request(["client_id": client.client_id, "client_secret": client.client_secret,
                                        "refresh_token": refresh, "grant_type": "refresh_token"], email: email)
        guard tokens.allowsMail else {
            log.error("login without mail permission, granted: \(tokens.scope ?? "", privacy: .public)")
            throw NetError.signedOut(email)
        }
        return tokens
    }

    private static func request(_ form: [String: String], email: String = "") async throws -> Tokens {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        r.httpBody = Data(form.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: safe)!)" }.joined(separator: "&").utf8)
        let (data, response) = try await URLSession.shared.data(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let why = answer?["error"] as? String ?? "token request failed"
            log.error("Google refused: \(why, privacy: .public), \(answer?["error_description"] as? String ?? "", privacy: .public)")
            throw why == "invalid_grant" && !email.isEmpty ? NetError.signedOut(email) : NetError.server(why)
        }
        return try JSONDecoder().decode(Tokens.self, from: data)
    }

    private static func random() -> String { base64url(Data((0..<32).map { _ in UInt8.random(in: 0...255) })) }

    private static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Access tokens last an hour; one is kept per account until shortly before it runs out.
actor AccessTokens {
    static let shared = AccessTokens()
    private var cached: [String: (token: String, until: Date)] = [:]

    func token(_ email: String) async throws -> String {
        if let c = cached[email], c.until > Date() { return c.token }
        let t = try await GoogleAuth.refresh(email)
        cached[email] = (t.access_token, Date().addingTimeInterval(t.expires_in - 300))
        return t.access_token
    }

    func forget(_ email: String) { cached[email] = nil }
}

/// Google logins (refresh tokens) in the login keychain.
enum Keychain {
    private static func query(_ email: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "MailSift Google", kSecAttrAccount: email]
    }

    static func set(_ secret: String, for email: String) throws {
        SecItemDelete(query(email) as CFDictionary)
        let status = SecItemAdd(query(email).merging([kSecValueData: Data(secret.utf8)]) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw NetError.server("Keychain error \(status)") }
    }

    static func get(_ email: String) -> String? {
        var out: CFTypeRef?
        let q = query(email).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    static func delete(_ email: String) { SecItemDelete(query(email) as CFDictionary) }
}

/// Listens on 127.0.0.1 for the one request the browser makes when sign-in ends.
private final class RedirectReceiver: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        self.fd = fd
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { a in
                bind(fd, a, size) == 0 && listen(fd, 4) == 0 && getsockname(fd, a, &size) == 0
            }
        }
        port = UInt16(bigEndian: addr.sin_port)
        guard fd >= 0, ok else { throw NetError.server("No local port for sign-in.") }
    }

    deinit { close(fd) }

    /// The redirect's query. Gives up after ten minutes, or when the task is cancelled.
    func wait(page: String) async throws -> [String: String] {
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline {
            try Task.checkCancellation()
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 0) > 0 else { try await Task.sleep(for: .milliseconds(200)); continue }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { continue }
            defer { close(client) }
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var buffer = [UInt8](repeating: 0, count: 16384)
            let n = read(client, &buffer, buffer.count)
            let target = String(decoding: buffer[..<max(n, 0)], as: UTF8.self).split(separator: " ").dropFirst().first ?? ""
            let items = URLComponents(string: String(target))?.queryItems ?? []
            let answer = Dictionary(items.map { ($0.name, $0.value ?? "") }) { $1 }
            let body = "<!doctype html><meta charset=utf-8><title>MailSift</title><body style='font:17px -apple-system;display:grid;place-items:center;height:90vh'>\(page)"
            let reply = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
            reply.withUnsafeBytes { _ = write(client, $0.baseAddress, $0.count) }
            if answer["code"] != nil || answer["error"] != nil { return answer }  // not the favicon
        }
        throw NetError.server("Sign-in timed out.")
    }
}
