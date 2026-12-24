import Foundation
import Network

public enum NetError: Error, LocalizedError {
    case closed
    case server(String)
    case signedOut(String)
    case noMailPermission

    public var errorDescription: String? {
        switch self {
        case .closed: "The connection to Gmail closed."
        case .server(let why): "Gmail: \(why)"
        case .signedOut(let email): "\(email) needs to sign in again."
        case .noMailPermission: "MailSift wasn’t allowed to read this Gmail. Sign in again and tick the Gmail box on Google’s page."
        }
    }
}

/// A TLS connection read by line and by byte count, for IMAP and SMTP. Used by one task at a time.
final class LineConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "MailSift.LineConnection", qos: .utility)
    private var buffer: [UInt8] = []
    private var start = 0

    init(host: String, port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 60
        tcp.connectionTimeout = 20
        connection = NWConnection(host: .init(host), port: .init(rawValue: port)!, using: NWParameters(tls: .init(), tcp: tcp))
    }

    deinit { connection.cancel() }

    func open() async throws {
        let once = Once()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { c.resume() }
                // Waiting means no route right now; the caller tries again later.
                case .waiting(let e), .failed(let e): once.run { c.resume(throwing: e) }
                case .cancelled: once.run { c.resume(throwing: NetError.closed) }
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    func close() { connection.cancel() }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { e in
                if let e { c.resume(throwing: e) } else { c.resume() }
            })
        }
    }

    func send(line: String) async throws { try await send(Data((line + "\r\n").utf8)) }

    /// Reads more bytes; a peer silent for `timeout` seconds has its connection closed.
    private func fill(_ timeout: Double) async throws {
        let watchdog = DispatchWorkItem { [connection] in connection.cancel() }
        queue.asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer { watchdog.cancel() }
        let data: Data = try await withCheckedThrowingContinuation { c in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { data, _, _, error in
                if let data, !data.isEmpty { c.resume(returning: data) } else { c.resume(throwing: error ?? NetError.closed) }
            }
        }
        if start > 1 << 20 || start == buffer.count {
            buffer.removeFirst(start)
            start = 0
        }
        buffer.append(contentsOf: data)
    }

    /// One line without its CRLF.
    func line(timeout: Double = 60) async throws -> [UInt8] {
        var from = start
        while true {
            if let end = buffer[from...].firstIndex(of: 0x0A) {
                let stop = end > start && buffer[end - 1] == 0x0D ? end - 1 : end
                defer { start = end + 1 }
                return Array(buffer[start..<stop])
            }
            let scanned = buffer.count - start
            try await fill(timeout)
            from = start + scanned
        }
    }

    func bytes(_ count: Int) async throws -> [UInt8] {
        while buffer.count - start < count { try await fill(60) }
        defer { start += count }
        return Array(buffer[start..<start + count])
    }
}

/// Runs its first block only: a connection reports several states, a continuation resumes once.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}

/// Lets one task at a time through, in order: an IMAP connection carries one command at a time.
actor Turnstile {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if busy { await withCheckedContinuation { waiting.append($0) } } else { busy = true }
    }

    func leave() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }
}
