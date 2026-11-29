import Foundation
import Network

/// The address a sign-in comes back to: one HTTP listener on 127.0.0.1 with a port the system picks
/// (RFC 8252 §7.3), open only while a sign-in waits. It answers its own path once, with `page` as the
/// text the browser shows, and hands the full address (with `code` and `state`) to `callback()`.
/// Anything else (a favicon, a stray request) gets 404 and changes nothing.
public final class LoopbackReceiver: @unchecked Sendable {
    public let port: UInt16
    public let path: String
    public var redirect: URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    private let listener: NWListener
    private let page: String
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var waiting: CheckedContinuation<URL, Error>?
    private var arrived: Result<URL, Error>?

    private init(listener: NWListener, port: UInt16, path: String, page: String, queue: DispatchQueue) {
        self.listener = listener; self.port = port; self.path = path; self.page = page; self.queue = queue
    }

    public static func start(path: String, page: String) async throws -> LoopbackReceiver {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params)
        let queue = DispatchQueue(label: "com.brattoo.jammer.suno.loopback")
        let port: UInt16 = try await withCheckedThrowingContinuation { c in
            let once = OnceBox(c)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.resume(with: listener.port.map { .success($0.rawValue) } ?? .failure(SunoError.badAnswer("no port")))
                case .failed(let e): once.resume(with: .failure(e))
                case .cancelled: once.resume(with: .failure(CancellationError()))
                default: break
                }
            }
            listener.newConnectionHandler = { $0.cancel() }   // replaced below, once the receiver exists
            listener.start(queue: queue)
        }
        let r = LoopbackReceiver(listener: listener, port: port, path: path, page: page, queue: queue)
        listener.newConnectionHandler = { [weak r] conn in r?.serve(conn) }
        return r
    }

    /// The address the browser came back to. Throws `CancellationError` when the task is cancelled or `stop()` is called.
    public func callback() async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                lock.lock()
                if let a = arrived { lock.unlock(); c.resume(with: a); return }
                waiting = c
                lock.unlock()
            }
        } onCancel: { self.deliver(.failure(CancellationError())) }
    }

    public func stop() {
        listener.cancel()
        deliver(.failure(CancellationError()))
    }

    private func deliver(_ r: Result<URL, Error>) {
        lock.lock()
        guard arrived == nil else { lock.unlock(); return }
        arrived = r
        let w = waiting; waiting = nil
        lock.unlock()
        w?.resume(with: r)
    }

    private func serve(_ conn: NWConnection) {
        conn.start(queue: queue)
        read(conn, Data())
    }

    private func read(_ conn: NWConnection, _ got: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { conn.cancel(); return }
            var all = got
            if let data { all.append(data) }
            if let end = all.range(of: Data("\r\n\r\n".utf8)) {
                self.answer(conn, head: String(decoding: all[..<end.lowerBound], as: UTF8.self))
            } else if done || error != nil || all.count > 65_536 {
                conn.cancel()
            } else {
                self.read(conn, all)
            }
        }
    }

    private func answer(_ conn: NWConnection, head: String) {
        let parts = (head.split(separator: "\r\n").first ?? "").split(separator: " ")
        let target = parts.count >= 2 ? String(parts[1]) : ""
        let ours = parts.first == "GET" && (target == path || target.hasPrefix(path + "?"))
        let body = ours ? Self.html(page) : "Not found"
        let status = ours ? "200 OK" : "404 Not Found"
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n\(body)"
        conn.send(content: Data(response.utf8), completion: .contentProcessed { _ in conn.cancel() })
        if ours, let url = URL(string: "http://127.0.0.1:\(port)\(target)") { deliver(.success(url)) }
    }

    static func html(_ text: String) -> String {
        let t = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        return "<!doctype html><html><head><meta charset=\"utf-8\"><title>Jämmer</title><meta name=\"color-scheme\" content=\"light dark\"></head>"
            + "<body style=\"font: 15px -apple-system, sans-serif; margin: 3em\"><p>\(t)</p></body></html>"
    }
}

/// Resumes a continuation once, whatever calls it later.
final class OnceBox<T: Sendable>: @unchecked Sendable {
    private var c: CheckedContinuation<T, Error>?
    private let lock = NSLock()
    init(_ c: CheckedContinuation<T, Error>) { self.c = c }
    func resume(with r: Result<T, Error>) {
        lock.lock(); let x = c; c = nil; lock.unlock()
        x?.resume(with: r)
    }
}
