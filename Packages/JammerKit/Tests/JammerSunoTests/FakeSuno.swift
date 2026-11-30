import CryptoKit
import Foundation
import Testing
@testable import JammerSuno

/// Every suite that uses the stand-in, one after another: it has one state for the process.
@Suite("Suno against a stand-in", .serialized)
enum StandInSuno {}

/// Stands in for Suno's MCP server and its sign-in server, in the shapes they had when read on 2026-11-29
/// (the metadata, the registration's refusal of a private-use redirect, the tools' answers as JSON text).
/// Nothing leaves the test; no token is real.
final class FakeSuno: URLProtocol, @unchecked Sendable {
    static let mcp = URL(string: "https://suno.test/mcp")!
    static let issuer = "https://auth.suno.test/api/v2/external/oauth"
    static let scopes = ["api:v0", "credits:spend", "download", "library:read", "library:search", "library:write", "offline_access", "profile:read"]

    struct Asked: Sendable { var method: String; var url: URL; var headers: [String: String]; var body: Data }

    struct State {
        var asked: [Asked] = []
        var clients: [String: String] = [:]                 // client_id → redirect
        var codes: [String: (client: String, redirect: String, challenge: String, resource: String)] = [:]
        var access: Set<String> = []
        var refresh: Set<String> = []
        var issued = 0
        var sessions: Set<String> = []
        var sessionCount = 0
        // Knobs a test turns.
        var headerHint = true                              // 401 names resource_metadata
        var offerS256 = true
        var sseCalls = true
        var expiresIn: Double = 3600
        // The account and what was made, for the tools in FakeSunoTools.swift.
        var plan = "Premier Plan"
        var credits = 9_780
        var downloads = 45
        var clips: [String: SunoJSON] = [:]
        var waits: [String: Int] = [:]
        var downloaded: Set<String> = []
        var failNext: String? = nil                         // the next creation's second clip fails
        var processingFirst = false                        // audio-download answers processing once per clip
        var rateLimited = 0                                // this many audio-download calls are refused rate_limited
        var processed: Set<String> = []
        var remade: [SunoJSON] = []                        // what extensions and covers were asked
        var toolPages: [[SunoJSON]] = [
            [["name": "account-usage", "description": "Get account usage", "inputSchema": ["type": "object", "properties": [:]]]],
            [["name": "sounds-create", "description": "Generate a sound", "inputSchema": ["type": "object", "required": ["description"]],
              "annotations": ["readOnlyHint": false]]],
        ]
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()
    static func reset(_ change: (inout State) -> Void = { _ in }) { lock.withLock { state = State(); change(&state) } }
    static func with<T>(_ f: (inout State) -> T) -> T { lock.withLock { f(&state) } }
    static var asked: [Asked] { with { $0.asked } }

    static var session: URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeSuno.self]
        return URLSession(configuration: c)
    }

    /// What the person's browser does at the authorization page when they approve: the redirect with a code.
    /// Checks what the page would: the client, its redirect, PKCE S256 and the resource.
    static func approve(_ page: URL) -> URL? {
        let q = Dictionary((URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        return with { s -> URL? in
            guard q["response_type"] == "code", let client = q["client_id"], let redirect = q["redirect_uri"], s.clients[client] == redirect,
                  q["code_challenge_method"] == "S256", let challenge = q["code_challenge"], challenge.count == 43,
                  let resource = q["resource"], let state = q["state"] else { return nil }
            s.issued += 1
            let code = "code-\(s.issued)"
            s.codes[code] = (client, redirect, challenge, resource)
            var c = URLComponents(string: redirect)!
            c.queryItems = [URLQueryItem(name: "code", value: code), URLQueryItem(name: "state", value: state), URLQueryItem(name: "iss", value: issuer)]
            return c.url
        }
    }

    /// The person's browser declining.
    static func decline(_ page: URL) -> URL {
        let q = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var c = URLComponents(string: q.first { $0.name == "redirect_uri" }!.value!)!
        c.queryItems = [URLQueryItem(name: "error", value: "access_denied"), URLQueryItem(name: "error_description", value: "The user said no"),
                        URLQueryItem(name: "state", value: q.first { $0.name == "state" }?.value)]
        return c.url!
    }

    /// Makes every access token stop working (as when Suno expires one early).
    static func revokeAccess() { with { $0.access = [] } }
    /// Ends every MCP session (as when the server restarts).
    static func dropSessions() { with { $0.sessions = [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 1 << 16)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
        }
        let url = request.url!
        var headers: [String: String] = [:]
        for (k, v) in request.allHTTPHeaderFields ?? [:] { headers[k.lowercased()] = v }
        let method = request.httpMethod ?? "GET"
        let (status, data, out) = Self.with { s -> (Int, Data, [String: String]) in
            s.asked.append(Asked(method: method, url: url, headers: headers, body: body))
            return Self.answer(&s, method: method, url: url, headers: headers, body: body)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: out)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    static func json(_ j: SunoJSON, _ status: Int = 200, _ h: [String: String] = [:]) -> (Int, Data, [String: String]) {
        (status, try! j.data(), h.merging(["Content-Type": "application/json; charset=utf-8"]) { a, _ in a })
    }

    static func answer(_ s: inout State, method: String, url: URL, headers: [String: String], body: Data) -> (Int, Data, [String: String]) {
        switch (method, url.host() ?? "", url.path()) {
        case ("GET", "suno.test", "/.well-known/oauth-protected-resource/mcp"):
            return json(["authorization_servers": [.string(issuer)], "bearer_methods_supported": ["header"], "resource": "https://suno.test/mcp",
                         "scopes_supported": .array(scopes.map { .string($0) })])
        case ("GET", "auth.suno.test", "/.well-known/oauth-authorization-server/api/v2/external/oauth"):
            return json(["issuer": .string(issuer), "authorization_endpoint": "https://auth.suno.test/api/v2/external/oauth/authorize/",
                         "token_endpoint": "https://auth.suno.test/api/v2/external/oauth/token/",
                         "registration_endpoint": "https://auth.suno.test/api/v2/external/oauth/register/",
                         "code_challenge_methods_supported": s.offerS256 ? ["S256"] : ["plain"],
                         "grant_types_supported": ["authorization_code", "refresh_token"],
                         "token_endpoint_auth_methods_supported": ["none", "client_secret_basic", "client_secret_post"]])
        case ("POST", "auth.suno.test", "/api/v2/external/oauth/register/"):
            guard let j = try? SunoJSON.parse(body), let r = j["redirect_uris"]?.array?.first?.string,
                  r.hasPrefix("http://127.0.0.1") || r.hasPrefix("http://localhost"), j["token_endpoint_auth_method"]?.string == "none" else {
                return json(["error": "invalid_redirect_uri", "error_description": "One or more redirect_uris are invalid"], 400)
            }
            s.issued += 1
            let id = "dcr-\(s.issued)"
            s.clients[id] = r
            return json(["client_id": .string(id), "client_name": "", "redirect_uris": [.string(r)], "token_endpoint_auth_method": "none"], 201)
        case ("POST", "auth.suno.test", "/api/v2/external/oauth/token/"):
            return token(&s, form: String(decoding: body, as: UTF8.self))
        case ("GET", "files.suno.test", _):
            return file(&s, url: url, headers: headers)
        case (_, "suno.test", "/mcp"):
            return mcp(&s, method: method, headers: headers, body: body)
        default:
            return (404, Data("404 page not found".utf8), ["Content-Type": "text/plain"])
        }
    }

    static func token(_ s: inout State, form: String) -> (Int, Data, [String: String]) {
        var f: [String: String] = [:]
        for pair in form.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? "" }
            if kv.count == 2 { f[kv[0]] = kv[1] }
        }
        func issue() -> (Int, Data, [String: String]) {
            s.issued += 1
            let a = "at-\(s.issued)", r = "rt-\(s.issued)"
            s.access.insert(a); s.refresh.insert(r)
            return json(["access_token": .string(a), "token_type": "Bearer", "expires_in": .number(s.expiresIn), "refresh_token": .string(r), "scope": .string(scopes.joined(separator: " "))])
        }
        switch f["grant_type"] {
        case "authorization_code":
            guard let code = f["code"], let c = s.codes.removeValue(forKey: code), c.client == f["client_id"], c.redirect == f["redirect_uri"],
                  c.resource == f["resource"], let v = f["code_verifier"], SunoOAuth.challenge(v) == c.challenge else {
                return json(["error": "invalid_grant", "error_description": "The code, its verifier or its redirect don't match"], 400)
            }
            return issue()
        case "refresh_token":
            guard let r = f["refresh_token"], s.refresh.remove(r) != nil, f["client_id"] != nil else {
                return json(["error": "invalid_grant", "error_description": "Refresh token is invalid"], 400)
            }
            return issue()
        default:
            return json(["error": "unsupported_grant_type"], 400)
        }
    }

    static func mcp(_ s: inout State, method: String, headers: [String: String], body: Data) -> (Int, Data, [String: String]) {
        let auth = headers["authorization"] ?? ""
        guard auth.hasPrefix("Bearer "), s.access.contains(String(auth.dropFirst(7))) else {
            var h = ["Content-Type": "application/json; charset=utf-8"]
            if s.headerHint { h["WWW-Authenticate"] = "Bearer resource_metadata=\"https://suno.test/.well-known/oauth-protected-resource/mcp\"" }
            return (401, Data(#"{"error":"sign in to Suno to use this server"}"#.utf8), h)
        }
        if method == "DELETE" { if let id = headers["mcp-session-id"] { s.sessions.remove(id) }; return (204, Data(), [:]) }
        guard method == "POST", (headers["accept"] ?? "").contains("application/json"), (headers["accept"] ?? "").contains("text/event-stream"),
              let j = try? SunoJSON.parse(body), j["jsonrpc"]?.string == "2.0", let m = j["method"]?.string else {
            return json(["jsonrpc": "2.0", "error": ["code": -32600, "message": "Invalid Request"]], 400)
        }
        let id = j["id"] ?? .null
        if m == "initialize" {
            s.sessionCount += 1
            let sid = "session-\(s.sessionCount)"
            s.sessions.insert(sid)
            return json(["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": "2025-06-18", "capabilities": ["tools": ["listChanged": false]],
                                                                 "serverInfo": ["name": "suno", "version": "test"]]], 200, ["Mcp-Session-Id": sid])
        }
        guard let sid = headers["mcp-session-id"], s.sessions.contains(sid) else { return json(["jsonrpc": "2.0", "id": id, "error": ["code": -32001, "message": "Session not found"]], 404) }
        guard headers["mcp-protocol-version"] == "2025-06-18" else { return json(["jsonrpc": "2.0", "id": id, "error": ["code": -32600, "message": "bad version"]], 400) }
        switch m {
        case "notifications/initialized":
            return (202, Data(), [:])
        case "tools/list":
            let page = j["params"]?["cursor"]?.string.flatMap { Int($0.dropFirst(5)) } ?? 0
            var result: [String: SunoJSON] = ["tools": .array(s.toolPages[page])]
            if page + 1 < s.toolPages.count { result["nextCursor"] = .string("page-\(page + 1)") }
            return json(["jsonrpc": "2.0", "id": id, "result": .object(result)])
        case "tools/call":
            let name = j["params"]?["name"]?.string ?? ""
            let result: SunoJSON
            switch name {
            case "audio-midi":
                result = ["content": [["type": "text", "text": #"{"error":"MIDI needs Studio","code":"feature_not_on_plan","reason":"plan_required"}"#]], "isError": true]
            default:
                guard let r = tool(&s, name, j["params"]?["arguments"] ?? [:]) else {
                    return json(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": .string("Unknown tool: \(name)")]])
                }
                result = r
            }
            let answer: SunoJSON = ["jsonrpc": "2.0", "id": id, "result": result]
            guard s.sseCalls else { return json(answer) }
            // An SSE stream: a progress notification first (CRLF lines, a comment), then the answer split over two data lines.
            let text = String(decoding: try! answer.data(), as: UTF8.self)
            let cut = text.range(of: "\"result\":")!.upperBound   // between tokens, where a newline is only whitespace
            let stream = ": keep-alive\r\n\r\nevent: message\r\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\",\"params\":{\"progressToken\":1,\"progress\":0.5}}\r\n\r\n"
                + "event: message\ndata: \(text[..<cut])\ndata: \(text[cut...])\n\n"
            return (200, Data(stream.utf8), ["Content-Type": "text/event-stream", "Cache-Control": "no-cache"])
        default:
            return json(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]])
        }
    }
}
