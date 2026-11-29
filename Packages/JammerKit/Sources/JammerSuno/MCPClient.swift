import Foundation
import JammerCore

/// A tool as the MCP server lists it (`tools/list`).
public struct MCPTool: Sendable, Equatable {
    public var name: String
    public var title: String?
    public var description: String?
    public var inputSchema: SunoJSON
    public var annotations: SunoJSON?
}

/// What a tool call answered: its content blocks, and the JSON in them.
public struct MCPToolResult: Sendable, Equatable {
    public var content: [SunoJSON]
    public var structured: SunoJSON?
    public var isError: Bool

    /// The text blocks, in order.
    public var texts: [String] { content.compactMap { $0["type"]?.string == "text" ? $0["text"]?.string : nil } }
    /// The answer as JSON: `structuredContent` when the server sent it, else the first text block that parses.
    /// (Suno's tools answer with the JSON as text, then a sentence for the assistant, as seen 2026-11-29.)
    public var json: SunoJSON? {
        if let structured { return structured }
        for t in texts { if let j = try? SunoJSON.parse(Data(t.utf8)), j.object != nil { return j } }
        return nil
    }
}

/// An MCP client over Streamable HTTP (MCP 2025-06-18 and later): JSON-RPC posted to one endpoint, answered with JSON
/// or an SSE stream; `Mcp-Session-Id` kept from `initialize`; `MCP-Protocol-Version` on every later request.
/// The bearer token comes from `token`, which is told the token a 401 rejected so it can refresh it once.
/// A 404 for a session it had starts a new session, once per request. Every request goes through KeyedRequest, so the
/// token never follows a redirect to another origin. Nothing here knows Suno's tools.
public actor MCPClient {
    public static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]

    public let endpoint: URL
    let session: URLSession
    let token: @Sendable (_ rejected: String?) async throws -> String
    let clientVersion: String

    private var sessionID: String?
    private var negotiated: String?
    private var starting: Task<Void, Error>?
    private var nextID = 1
    public private(set) var serverInfo: SunoJSON?

    public init(endpoint: URL, session: URLSession? = nil, clientVersion: String,
                token: @escaping @Sendable (_ rejected: String?) async throws -> String) {
        self.endpoint = endpoint
        self.session = session ?? LocalSession.session(for: endpoint, otherwise: URLSession(configuration: LocalSession.configuration))
        self.clientVersion = clientVersion
        self.token = token
    }

    /// Every tool the server lists, following `nextCursor`.
    public func tools() async throws -> [MCPTool] {
        var out: [MCPTool] = [], cursor: String? = nil
        repeat {
            let r = try await request("tools/list", cursor.map { ["cursor": .string($0)] } ?? [:])
            for t in r["tools"]?.array ?? [] {
                guard let name = t["name"]?.string else { continue }
                out.append(MCPTool(name: name, title: t["title"]?.string, description: t["description"]?.string,
                                   inputSchema: t["inputSchema"] ?? .object([:]), annotations: t["annotations"]))
            }
            cursor = r["nextCursor"]?.string
        } while cursor != nil && out.count < 10_000
        return out
    }

    /// Calls a tool. A tool's own error comes back with `isError`; a protocol error throws.
    public func call(_ name: String, _ arguments: [String: SunoJSON] = [:]) async throws -> MCPToolResult {
        let r = try await request("tools/call", ["name": .string(name), "arguments": .object(arguments)])
        return MCPToolResult(content: r["content"]?.array ?? [], structured: r["structuredContent"], isError: r["isError"]?.bool ?? false)
    }

    /// Ends the session at the server (a DELETE, as the transport allows); the next request starts a new one.
    public func close() async {
        guard let id = sessionID else { return }
        sessionID = nil; negotiated = nil
        var r = URLRequest(url: endpoint)
        r.httpMethod = "DELETE"
        r.setValue(id, forHTTPHeaderField: "Mcp-Session-Id")
        if let t = try? await token(nil) { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        _ = try? await KeyedRequest.data(for: r, session: session)
    }

    // MARK: The session

    func request(_ method: String, _ params: [String: SunoJSON]) async throws -> SunoJSON {
        try await ready()
        do { return try await send(method, params) }
        catch MCPRestart.sessionGone {
            sessionID = nil; negotiated = nil
            try await ready()
            return try await send(method, params)
        }
    }

    private func ready() async throws {
        if negotiated != nil { return }
        if let starting { return try await starting.value }
        let t = Task { try await self.initialize() }
        starting = t
        defer { starting = nil }
        try await t.value
    }

    private func initialize() async throws {
        let r = try await send("initialize", [
            "protocolVersion": .string(Self.protocolVersions[0]), "capabilities": .object([:]),
            "clientInfo": ["name": "Jammer", "title": "Jämmer", "version": .string(clientVersion)],
        ])
        let v = r["protocolVersion"]?.string ?? ""
        guard Self.protocolVersions.contains(v) else { throw SunoError.unsupportedProtocol(v) }
        negotiated = v
        serverInfo = r["serverInfo"]
        _ = try await post(["jsonrpc": "2.0", "method": "notifications/initialized"], id: nil)
    }

    enum MCPRestart: Error { case sessionGone }

    private func send(_ method: String, _ params: [String: SunoJSON]) async throws -> SunoJSON {
        let id = nextID
        nextID += 1
        let message: SunoJSON = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": .object(params)]
        guard let answer = try await post(message, id: id) else { throw SunoError.badAnswer("no answer to \(method)") }
        if let e = answer["error"] {
            throw SunoError.rpc(e["code"]?.int ?? 0, e["message"]?.string ?? "error")
        }
        guard let result = answer["result"] else { throw SunoError.badAnswer("\(method) answered with no result") }
        return result
    }

    /// Posts one message; for a request, returns the response with its id (from JSON or from the SSE stream).
    private func post(_ message: SunoJSON, id: Int?) async throws -> SunoJSON? {
        var rejected: String? = nil
        for attempt in 0..<2 {
            let bearer = try await token(rejected)
            var r = URLRequest(url: endpoint)
            r.httpMethod = "POST"
            r.timeoutInterval = 180   // Suno's waiting tools answer within about 50 s; a cold start can take longer
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            r.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
            if let negotiated { r.setValue(negotiated, forHTTPHeaderField: "MCP-Protocol-Version") }
            if let sessionID { r.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
            r.httpBody = try message.data()
            let (bytes, response) = try await KeyedRequest.bytes(for: r, session: session)
            guard let http = response as? HTTPURLResponse else { throw SunoError.badAnswer("no HTTP answer") }
            if http.statusCode == 401 {
                if attempt == 0 { rejected = bearer; continue }
                throw SunoError.signedOut
            }
            if http.statusCode == 404, sessionID != nil, message["method"]?.string != "initialize" { throw MCPRestart.sessionGone }
            guard (200..<300).contains(http.statusCode) else {
                throw SunoError.http(http.statusCode, SunoOAuth.said(try await Self.collect(bytes, limit: 4_096)))
            }
            if message["method"]?.string == "initialize", let s = http.value(forHTTPHeaderField: "Mcp-Session-Id"), !s.isEmpty { sessionID = s }
            guard let id else { return nil }
            let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if type.hasPrefix("text/event-stream") {
                var parser = SSEParser()
                for try await byte in bytes {
                    for data in parser.feed(byte) {
                        guard let j = try? SunoJSON.parse(Data(data.utf8)) else { continue }
                        if j["id"]?.int == id, j["result"] != nil || j["error"] != nil { return j }
                    }
                }
                for data in parser.finish() {
                    if let j = try? SunoJSON.parse(Data(data.utf8)), j["id"]?.int == id { return j }
                }
                throw SunoError.badAnswer("the stream ended with no answer")
            }
            let d = try await Self.collect(bytes, limit: 64 << 20)
            let j = try SunoJSON.parse(d)
            if let list = j.array { return list.first { $0["id"]?.int == id } }
            return j
        }
        throw SunoError.signedOut
    }

    static func collect(_ bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var d = Data()
        for try await b in bytes {
            d.append(b)
            if d.count >= limit { break }
        }
        return d
    }
}

/// Server-sent events (the WHATWG rules MCP's transport uses): `data:` lines joined by newlines, an event
/// ending at a blank line; `event:`, `id:`, `retry:` and comments are read past.
struct SSEParser {
    private var line: [UInt8] = []
    private var data: [String] = []
    private var lastWasCR = false

    /// The data of every event this byte completed.
    mutating func feed(_ b: UInt8) -> [String] {
        if b == 0x0A, lastWasCR { lastWasCR = false; return [] }   // the LF of a CRLF
        lastWasCR = b == 0x0D
        guard b == 0x0A || b == 0x0D else { line.append(b); return [] }
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            guard !data.isEmpty else { return [] }
            let e = data.joined(separator: "\n"); data = []
            return [e]
        }
        let s = String(decoding: line, as: UTF8.self)
        if s.hasPrefix("data:") {
            var v = s.dropFirst(5)
            if v.first == " " { v = v.dropFirst() }
            data.append(String(v))
        }
        return []
    }

    /// A last event the stream ended in the middle of.
    mutating func finish() -> [String] {
        var out = feed(0x0A)
        out += feed(0x0A)
        return out
    }
}
