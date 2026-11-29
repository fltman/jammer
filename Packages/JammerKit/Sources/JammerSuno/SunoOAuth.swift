import CryptoKit
import Foundation
import JammerCore

/// What went wrong talking to Suno, in words a window can show as they are.
public enum SunoError: Error, LocalizedError, Equatable, Sendable {
    /// No sign-in is saved.
    case notSignedIn
    /// Suno refused the saved sign-in (its refresh token): the person signs in again.
    case signedOut
    /// The person, or Suno, said no at the sign-in page: `error` and its description, as Suno sent them.
    case declined(String)
    /// The answer at the loopback address wasn't for the sign-in that was started.
    case stateMismatch
    /// Suno's sign-in server doesn't offer PKCE with S256, which a public client must have (MCP's authorization rules).
    case noPKCE
    /// An answer that wasn't what the protocol says.
    case badAnswer(String)
    /// An HTTP status other than success, with Suno's own words.
    case http(Int, String)
    /// A JSON-RPC error from the MCP server.
    case rpc(Int, String)
    /// A tool answered with `isError`: Suno's message, and its `reason` when it gave one (`quota_exhausted`, `plan_required`…).
    case tool(String, reason: String?)
    /// The server speaks no MCP version this client knows.
    case unsupportedProtocol(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: "Jämmer isn't signed in to Suno. Sign in under Jämmer › Settings › Paid Services."
        case .signedOut: "Suno ended Jämmer's sign-in. Sign in again under Jämmer › Settings › Paid Services."
        case .declined(let m): "The Suno sign-in was declined: \(m)"
        case .stateMismatch: "The answer from the sign-in page wasn't for this sign-in. Try again."
        case .noPKCE: "Suno's sign-in server doesn't offer the PKCE method Jämmer needs (S256)."
        case .badAnswer(let m): "Suno answered in a way Jämmer doesn't understand: \(m)"
        case .http(let s, let m): "Suno answered \(s): \(m)"
        case .rpc(let c, let m): "Suno's MCP server answered \(c): \(m)"
        case .tool(let m, _): "Suno said: \(m)"
        case .unsupportedProtocol(let v): "Suno's MCP server speaks a version Jämmer doesn't know (\(v))."
        }
    }
}

/// Where Suno's sign-in lives (RFC 8414 metadata), as found from the MCP server.
public struct SunoAuthServer: Sendable, Equatable, Codable {
    public var issuer: String
    public var authorizationEndpoint: URL
    public var tokenEndpoint: URL
    public var registrationEndpoint: URL?
}

/// One sign-in, as kept in the Keychain (slug `suno`): the client Jämmer registered, and the tokens. Never shown.
public struct SunoCredential: Sendable, Equatable, Codable {
    public var clientID: String
    public var tokenEndpoint: URL
    /// The MCP server the tokens are for (RFC 8707's `resource`).
    public var resource: String
    public var accessToken: String
    public var refreshToken: String?
    public var expires: Date?
    public var scope: String?

    public init(clientID: String, tokenEndpoint: URL, resource: String, accessToken: String, refreshToken: String?, expires: Date?, scope: String?) {
        self.clientID = clientID; self.tokenEndpoint = tokenEndpoint; self.resource = resource
        self.accessToken = accessToken; self.refreshToken = refreshToken; self.expires = expires; self.scope = scope
    }

    /// As a Keychain string.
    public var encoded: String {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; e.outputFormatting = .sortedKeys
        return String(decoding: (try? e.encode(self)) ?? Data(), as: UTF8.self)
    }
    public static func decoded(_ s: String?) -> SunoCredential? {
        guard let s, let d = s.data(using: .utf8) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(SunoCredential.self, from: d)
    }
}

/// Signing in to Suno's MCP server the way MCP's authorization rules (2025-06-18 and later) and Suno's own metadata
/// say, as read on 2026-11-29:
/// - `GET https://api.suno.com/mcp` with no token answers 401 with `WWW-Authenticate: Bearer resource_metadata=…`
///   naming `/.well-known/oauth-protected-resource/mcp` (RFC 9728), whose `authorization_servers` is
///   `https://studio-api-prod.suno.com/api/v2/external/oauth`.
/// - That server's RFC 8414 metadata offers `S256`, `authorization_code` and `refresh_token`, a public client
///   (`token_endpoint_auth_method: none`) and dynamic client registration (RFC 7591).
/// - Registration takes only loopback `http://127.0.0.1…` or `http://localhost…` redirects; a private-use scheme
///   (`com.brattoo.jammer:/…`) is refused `invalid_redirect_uri`. It keeps no `client_name`.
/// So Jämmer registers itself for each sign-in with the port its loopback receiver got, sends the person's browser to
/// the authorization page with PKCE and `resource`, and takes the code at that address (RFC 8252 §7.3).
public struct SunoOAuth: Sendable {
    public static let defaultResource = URL(string: "https://api.suno.com/mcp")!
    public var resource: URL
    public var session: URLSession
    public var now: @Sendable () -> Date

    public init(resource: URL = SunoOAuth.defaultResource, session: URLSession? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.resource = resource
        self.session = session ?? LocalSession.session(for: resource, otherwise: URLSession(configuration: LocalSession.configuration))
        self.now = now
    }

    // MARK: Finding the sign-in server

    /// The sign-in server and the scopes the MCP server asks for.
    public func discover() async throws -> (server: SunoAuthServer, scopes: [String]) {
        var candidates: [URL] = []
        var askedScopes: [String]? = nil
        var probe = URLRequest(url: resource)
        probe.timeoutInterval = 30
        if let (_, http) = try? await get(probe), http.statusCode == 401,
           let header = http.value(forHTTPHeaderField: "WWW-Authenticate") {
            let params = Self.authParameters(header)
            if let m = params["resource_metadata"], let u = URL(string: m) { candidates.append(u) }
            if let s = params["scope"] { askedScopes = s.split(separator: " ").map(String.init) }
        }
        candidates += Self.wellKnown("oauth-protected-resource", for: resource)
        var metadata: SunoJSON? = nil
        for u in candidates {
            if let (d, http) = try? await get(URLRequest(url: u)), http.statusCode == 200, let j = try? SunoJSON.parse(d), j["authorization_servers"] != nil {
                metadata = j; break
            }
        }
        guard let metadata else { throw SunoError.badAnswer("no protected resource metadata for \(resource.absoluteString)") }
        guard let issuer = metadata["authorization_servers"]?.array?.first?.string, let issuerURL = URL(string: issuer) else {
            throw SunoError.badAnswer("the resource metadata names no authorization server")
        }
        let scopes = askedScopes ?? metadata["scopes_supported"]?.array?.compactMap(\.string) ?? []
        for u in Self.authServerMetadata(for: issuerURL) {
            guard let (d, http) = try? await get(URLRequest(url: u)), http.statusCode == 200, let j = try? SunoJSON.parse(d) else { continue }
            guard j["issuer"]?.string == issuer else { throw SunoError.badAnswer("the authorization server's metadata names another issuer") }
            guard let a = j["authorization_endpoint"]?.string.flatMap(URL.init(string:)), let t = j["token_endpoint"]?.string.flatMap(URL.init(string:)) else {
                throw SunoError.badAnswer("the authorization server's metadata lacks its endpoints")
            }
            guard j["code_challenge_methods_supported"]?.array?.contains(.string("S256")) == true else { throw SunoError.noPKCE }
            return (SunoAuthServer(issuer: issuer, authorizationEndpoint: a, tokenEndpoint: t,
                                   registrationEndpoint: j["registration_endpoint"]?.string.flatMap(URL.init(string:))), scopes)
        }
        throw SunoError.badAnswer("no metadata for the authorization server \(issuer)")
    }

    /// RFC 9728 §3.1 / RFC 8414 §3.1: the well-known name goes between the host and the path.
    static func wellKnown(_ name: String, for url: URL) -> [URL] {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [] }
        let path = c.path == "/" ? "" : c.path
        c.query = nil; c.fragment = nil
        var out: [URL] = []
        c.path = "/.well-known/\(name)\(path)"; if let u = c.url { out.append(u) }
        if !path.isEmpty { c.path = "/.well-known/\(name)"; if let u = c.url { out.append(u) } }
        return out
    }

    /// The order MCP's authorization rules give: OAuth metadata, then OpenID's, each inserted, then appended.
    static func authServerMetadata(for issuer: URL) -> [URL] {
        var out = wellKnown("oauth-authorization-server", for: issuer).prefix(1) + wellKnown("openid-configuration", for: issuer).prefix(1)
        let base = issuer.absoluteString.hasSuffix("/") ? String(issuer.absoluteString.dropLast()) : issuer.absoluteString
        if !issuer.path.isEmpty, issuer.path != "/" {
            for n in ["openid-configuration", "oauth-authorization-server"] { if let u = URL(string: "\(base)/.well-known/\(n)") { out.append(u) } }
        }
        return Array(out)
    }

    /// The `key="value"` pairs of a `WWW-Authenticate: Bearer …` header.
    static func authParameters(_ header: String) -> [String: String] {
        var out: [String: String] = [:]
        let s = header.drop { $0 != " " }
        guard let pattern = try? Regex(#"([A-Za-z_]+)\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^\s,]+))"#, as: (Substring, Substring, Substring?, Substring?).self) else { return out }
        for m in s.matches(of: pattern) { out[String(m.1)] = String(m.2 ?? m.3 ?? "") }
        return out
    }

    // MARK: Registering, authorising, tokens

    /// Registers Jämmer as a public client for `redirect` (RFC 7591) and returns its `client_id`.
    public func register(_ server: SunoAuthServer, redirect: URL, scopes: [String]) async throws -> String {
        guard let endpoint = server.registrationEndpoint else { throw SunoError.badAnswer("Suno offers no client registration") }
        var r = URLRequest(url: endpoint)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        var body: [String: SunoJSON] = [
            "client_name": "Jämmer", "client_uri": "https://jammer.brattoo.com", "software_id": "com.brattoo.jammer",
            "redirect_uris": [.string(redirect.absoluteString)], "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"], "token_endpoint_auth_method": "none",
        ]
        if !scopes.isEmpty { body["scope"] = .string(scopes.joined(separator: " ")) }
        r.httpBody = try SunoJSON.object(body).data()
        let (d, http) = try await get(r)
        guard (200..<300).contains(http.statusCode) else { throw SunoError.http(http.statusCode, Self.said(d)) }
        guard let id = (try? SunoJSON.parse(d))?["client_id"]?.string, !id.isEmpty else { throw SunoError.badAnswer("the registration gave no client_id") }
        return id
    }

    /// A sign-in that has been started: the page to open, and what its answer must match.
    public struct Pending: Sendable {
        public let url: URL
        public let state: String
        let verifier: String
        let clientID: String
        let redirect: URL
        let server: SunoAuthServer
    }

    /// The authorization page's address, with a fresh PKCE verifier and state.
    public func begin(server: SunoAuthServer, clientID: String, redirect: URL, scopes: [String]) -> Pending {
        let verifier = Self.randomToken(32), state = Self.randomToken(16)
        var c = URLComponents(url: server.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        var q = c.queryItems ?? []
        q += [URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "client_id", value: clientID),
              URLQueryItem(name: "redirect_uri", value: redirect.absoluteString), URLQueryItem(name: "state", value: state),
              URLQueryItem(name: "code_challenge", value: Self.challenge(verifier)), URLQueryItem(name: "code_challenge_method", value: "S256"),
              URLQueryItem(name: "resource", value: resource.absoluteString)]
        if !scopes.isEmpty { q.append(URLQueryItem(name: "scope", value: scopes.joined(separator: " "))) }
        c.queryItems = q
        // `+` is a space in a form but a plus in a query; scopes and the challenge never have one, but say it anyway.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return Pending(url: c.url!, state: state, verifier: verifier, clientID: clientID, redirect: redirect, server: server)
    }

    /// Takes the answer the browser brought to the loopback address and exchanges its code for tokens.
    public func finish(_ p: Pending, callback: URL) async throws -> SunoCredential {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ n: String) -> String? { items.first { $0.name == n }?.value }
        if let e = item("error") { throw SunoError.declined([e, item("error_description")].compactMap { $0 }.joined(separator: ": ")) }
        guard item("state") == p.state else { throw SunoError.stateMismatch }
        if let iss = item("iss"), iss != p.server.issuer { throw SunoError.stateMismatch }   // RFC 9207
        guard let code = item("code"), !code.isEmpty else { throw SunoError.badAnswer("the sign-in page sent no code") }
        let t = try await token(p.server.tokenEndpoint, [
            "grant_type": "authorization_code", "code": code, "redirect_uri": p.redirect.absoluteString,
            "client_id": p.clientID, "code_verifier": p.verifier, "resource": resource.absoluteString,
        ], refreshing: false)
        guard let access = t["access_token"]?.string, !access.isEmpty else { throw SunoError.badAnswer("the token answer had no access_token") }
        return SunoCredential(clientID: p.clientID, tokenEndpoint: p.server.tokenEndpoint, resource: resource.absoluteString, accessToken: access,
                              refreshToken: t["refresh_token"]?.string, expires: Self.expiry(t["expires_in"], now()),
                              scope: t["scope"]?.string)
    }

    /// New tokens for a saved sign-in. A refused refresh token (`invalid_grant`) is `signedOut`.
    public func refresh(_ c: SunoCredential) async throws -> SunoCredential {
        guard let rt = c.refreshToken else { throw SunoError.signedOut }
        let t = try await token(c.tokenEndpoint, ["grant_type": "refresh_token", "refresh_token": rt, "client_id": c.clientID, "resource": c.resource], refreshing: true)
        guard let access = t["access_token"]?.string, !access.isEmpty else { throw SunoError.badAnswer("the token answer had no access_token") }
        var n = c
        n.accessToken = access
        if let r = t["refresh_token"]?.string { n.refreshToken = r }   // a rotated one replaces it; otherwise it stays
        n.expires = Self.expiry(t["expires_in"], now())
        if let s = t["scope"]?.string { n.scope = s }
        return n
    }

    /// The whole sign-in: a loopback receiver, registration for its address, the browser, and the tokens.
    /// `open` shows the page in the person's browser; the sign-in waits for its answer or the task's cancellation.
    public func signIn(page: String, open: @escaping @Sendable (URL) async -> Void) async throws -> SunoCredential {
        let receiver = try await LoopbackReceiver.start(path: "/oauth/suno", page: page)
        defer { receiver.stop() }
        let (server, scopes) = try await discover()
        let id = try await register(server, redirect: receiver.redirect, scopes: scopes)
        let pending = begin(server: server, clientID: id, redirect: receiver.redirect, scopes: scopes)
        await open(pending.url)
        return try await finish(pending, callback: try await receiver.callback())
    }

    func token(_ endpoint: URL, _ form: [String: String], refreshing: Bool) async throws -> SunoJSON {
        var r = URLRequest(url: endpoint)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = Data(Self.form(form).utf8)
        let (d, http) = try await get(r)
        let j = try? SunoJSON.parse(d)
        guard (200..<300).contains(http.statusCode) else {
            if refreshing, j?["error"]?.string == "invalid_grant" { throw SunoError.signedOut }
            throw SunoError.http(http.statusCode, Self.said(d))
        }
        guard let j else { throw SunoError.badAnswer("the token answer wasn't JSON") }
        if let type = j["token_type"]?.string, type.lowercased() != "bearer" { throw SunoError.badAnswer("token type \(type)") }
        return j
    }

    func get(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var r = r
        if r.timeoutInterval > 60 { r.timeoutInterval = 60 }
        // Through KeyedRequest: a token request carries a code or a refresh token, which must not follow a redirect elsewhere.
        let (d, response) = try await KeyedRequest.data(for: r, session: session)
        guard let http = response as? HTTPURLResponse else { throw SunoError.badAnswer("no HTTP answer") }
        return (d, http)
    }

    // MARK: Helpers

    /// Suno's words for an error: OAuth's `error_description` or `error`, `{error:{message}}`, or the text.
    static func said(_ d: Data) -> String {
        if let j = try? SunoJSON.parse(d) {
            if let m = j["error_description"]?.string { return m }
            if let m = j["error"]?["message"]?.string { return m }
            if let m = j["error"]?.string { return m }
            if let m = j["message"]?.string { return m }
        }
        return String(decoding: d.prefix(300), as: UTF8.self)
    }

    /// When a token runs out, to the whole second (so the Keychain's copy reads back as it was written).
    static func expiry(_ seconds: SunoJSON?, _ now: Date) -> Date? {
        seconds?.double.map { Date(timeIntervalSince1970: (now.timeIntervalSince1970 + $0).rounded(.down)) }
    }

    static func form(_ f: [String: String]) -> String {
        // RFC 3986's unreserved characters, in ASCII only; everything else is percent-encoded.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return f.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&")
    }

    static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// `count` random bytes as base64url (32 give PKCE's 43 characters).
    static func randomToken(_ count: Int) -> String {
        var g = SystemRandomNumberGenerator()
        return base64url(Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &g) }))
    }

    /// RFC 7636 §4.2: BASE64URL(SHA256(ASCII(verifier))).
    static func challenge(_ verifier: String) -> String { base64url(Data(SHA256.hash(data: Data(verifier.utf8)))) }
}
