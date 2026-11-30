import Foundation
import JammerCore
import Testing
@testable import JammerSuno

/// The person's browser: opens the page, approves (or declines) at the stand-in, and follows the redirect to the
/// loopback receiver for real (a request to 127.0.0.1, which the test network guard lets through).
func browser(declines: Bool = false, mangleState: Bool = false) -> @Sendable (URL) async -> Void {
    { page in
        guard var back = declines ? FakeSuno.decline(page) : FakeSuno.approve(page) else { return }
        if mangleState, var c = URLComponents(url: back, resolvingAgainstBaseURL: false) {
            c.queryItems = c.queryItems?.map { $0.name == "state" ? URLQueryItem(name: "state", value: "someone-else") : $0 }
            back = c.url!
        }
        _ = try? await LocalSession.shared.data(from: back)
    }
}

final class Saved: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [SunoCredential?] = []
    func add(_ c: SunoCredential?) { lock.withLock { all.append(c) } }
    var list: [SunoCredential?] { lock.withLock { all } }
}

extension StandInSuno {
@Suite("Suno: the sign-in and the MCP client (a stand-in Suno, no network)", .serialized)
struct SunoClientTests {
    let oauth = SunoOAuth(resource: FakeSuno.mcp, session: FakeSuno.session)

    @Test("Signing in: the metadata found from the 401, a loopback registration, PKCE S256, and tokens for the MCP server")
    func signIn() async throws {
        FakeSuno.reset()
        let c = try await oauth.signIn(page: "Jämmer is signed in to Suno.", open: browser())
        #expect(c.accessToken.hasPrefix("at-") && c.refreshToken?.hasPrefix("rt-") == true)
        #expect(c.resource == "https://suno.test/mcp" && c.tokenEndpoint.absoluteString == "https://auth.suno.test/api/v2/external/oauth/token/")
        #expect(c.expires != nil && c.scope?.contains("credits:spend") == true)
        let asked = FakeSuno.asked
        let register = try #require(asked.first { $0.url.path().hasSuffix("/register/") })
        let reg = try SunoJSON.parse(register.body)
        let redirect = try #require(reg["redirect_uris"]?.array?.first?.string)
        #expect(redirect.hasPrefix("http://127.0.0.1:") && redirect.hasSuffix("/oauth/suno"))
        #expect(reg["token_endpoint_auth_method"]?.string == "none" && reg["scope"]?.string == FakeSuno.scopes.joined(separator: " "))
        let token = try #require(asked.first { $0.url.path().hasSuffix("/token/") })
        let form = String(decoding: token.body, as: UTF8.self)
        #expect(form.contains("grant_type=authorization_code") && form.contains("code_verifier=") && form.contains("resource=https%3A%2F%2Fsuno.test%2Fmcp"))
        #expect(token.headers["content-type"] == "application/x-www-form-urlencoded")
        #expect(!asked.contains { $0.headers["authorization"] != nil && !$0.url.path().hasSuffix("/mcp") }, "no token goes anywhere but the MCP server")
    }

    @Test("The authorization page's address: S256, state, resource and the scopes, with no plus left to mean a space")
    func authorizationPage() {
        let server = SunoAuthServer(issuer: FakeSuno.issuer, authorizationEndpoint: URL(string: "https://auth.suno.test/a/?x=1")!,
                                    tokenEndpoint: URL(string: "https://auth.suno.test/t/")!, registrationEndpoint: nil)
        let p = oauth.begin(server: server, clientID: "dcr-1", redirect: URL(string: "http://127.0.0.1:5000/oauth/suno")!, scopes: ["a:b", "c"])
        let q = Dictionary(URLComponents(url: p.url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        #expect(q["x"] == "1" && q["response_type"] == "code" && q["client_id"] == "dcr-1" && q["code_challenge_method"] == "S256")
        #expect(q["code_challenge"] == SunoOAuth.challenge(p.verifier) && q["state"] == p.state && q["resource"] == "https://suno.test/mcp" && q["scope"] == "a:b c")
        #expect(p.verifier.count == 43 && !p.url.absoluteString.contains("+"))
        // RFC 7636 appendix B's example.
        #expect(SunoOAuth.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test("Without the 401's hint the well-known address is tried; no S256 is refused; a declined or foreign answer signs nobody in")
    func refusals() async throws {
        FakeSuno.reset { $0.headerHint = false }
        let (server, scopes) = try await oauth.discover()
        #expect(server.issuer == FakeSuno.issuer && scopes.count == 8)
        FakeSuno.reset { $0.offerS256 = false }
        await #expect(throws: SunoError.noPKCE) { try await oauth.discover() }
        FakeSuno.reset()
        await #expect(throws: SunoError.declined("access_denied: The user said no")) { try await oauth.signIn(page: "ok", open: browser(declines: true)) }
        await #expect(throws: SunoError.stateMismatch) { try await oauth.signIn(page: "ok", open: browser(mangleState: true)) }
        // Suno's registration refuses what isn't a loopback address (as the real one refused com.brattoo.jammer:/…).
        let (s, _) = try await oauth.discover()
        await #expect(throws: SunoError.http(400, "One or more redirect_uris are invalid")) {
            try await oauth.register(s, redirect: URL(string: "com.brattoo.jammer:/oauth/suno")!, scopes: [])
        }
    }

    @Test("The well-known addresses, as Suno's own are built")
    func wellKnown() {
        #expect(SunoOAuth.wellKnown("oauth-protected-resource", for: URL(string: "https://api.suno.com/mcp")!).map(\.absoluteString)
                == ["https://api.suno.com/.well-known/oauth-protected-resource/mcp", "https://api.suno.com/.well-known/oauth-protected-resource"])
        #expect(SunoOAuth.authServerMetadata(for: URL(string: "https://studio-api-prod.suno.com/api/v2/external/oauth")!).map(\.absoluteString) == [
            "https://studio-api-prod.suno.com/.well-known/oauth-authorization-server/api/v2/external/oauth",
            "https://studio-api-prod.suno.com/.well-known/openid-configuration/api/v2/external/oauth",
            "https://studio-api-prod.suno.com/api/v2/external/oauth/.well-known/openid-configuration",
            "https://studio-api-prod.suno.com/api/v2/external/oauth/.well-known/oauth-authorization-server",
        ])
        let p = SunoOAuth.authParameters(#"Bearer resource_metadata="https://api.suno.com/.well-known/oauth-protected-resource/mcp", scope="a b", error=invalid_token"#)
        #expect(p == ["resource_metadata": "https://api.suno.com/.well-known/oauth-protected-resource/mcp", "scope": "a b", "error": "invalid_token"])
    }

    @Test("A token that has run out is refreshed once for many askers; a rotated refresh token is saved; a refused one signs out")
    func refresh() async throws {
        FakeSuno.reset { $0.expiresIn = 30 }   // inside the minute's margin: stale at once
        let first = try await oauth.signIn(page: "ok", open: browser())
        let saved = Saved()
        let account = SunoAccount(oauth: oauth, credential: first, saved: { saved.add($0) })
        async let a = account.bearer(), b = account.bearer(), c = account.bearer()
        let tokens = try await [a, b, c]
        #expect(Set(tokens).count == 1 && tokens[0] != first.accessToken)
        #expect(FakeSuno.asked.filter { String(decoding: $0.body, as: UTF8.self).contains("grant_type=refresh_token") }.count == 1)
        #expect(saved.list.count == 1 && saved.list[0]?.refreshToken != first.refreshToken)
        // Someone else used the refresh token (or Suno ended the sign-in): signed out, and the Keychain is told.
        let now = try #require(await account.credential)
        FakeSuno.with { $0.refresh = [] }
        await #expect(throws: SunoError.signedOut) { try await account.bearer() }
        #expect(await account.credential == nil && saved.list.last! == nil)
        await #expect(throws: SunoError.notSignedIn) { try await account.bearer() }
        #expect(SunoCredential.decoded(now.encoded) == now)
    }

    @Test("MCP: a session from initialize, the version on every request, every page of tools, and a call answered as an SSE stream")
    func mcp() async throws {
        // Pro: sounds yes, MIDI no (its refusal is the one read below).
        FakeSuno.reset { $0.plan = "Pro Plan" }
        let account = SunoAccount(oauth: oauth, credential: try await oauth.signIn(page: "ok", open: browser()), saved: { _ in })
        let client = await account.client(endpoint: FakeSuno.mcp, session: FakeSuno.session, clientVersion: "0.5.1")
        let tools = try await client.tools()
        #expect(tools.map(\.name) == ["account-usage", "sounds-create"])
        #expect(tools[1].inputSchema["required"] == ["description"] && tools[1].annotations?["readOnlyHint"] == false)
        #expect(await client.serverInfo?["name"]?.string == "suno")
        let r = try await client.call("sounds-create", ["description": "soft rain on a tin roof"])
        #expect(!r.isError && r.json?["clip_ids"] == ["clip-a", "clip-b"] && r.texts.count == 2)
        let posts = FakeSuno.asked.filter { $0.url.path() == "/mcp" && $0.method == "POST" }
        let initialize = try #require(posts.first)
        #expect(try SunoJSON.parse(initialize.body)["params"]?["clientInfo"]?["title"]?.string == "Jämmer")
        #expect(initialize.headers["mcp-session-id"] == nil && initialize.headers["mcp-protocol-version"] == nil)
        for p in posts.dropFirst() { #expect(p.headers["mcp-session-id"] == "session-1" && p.headers["mcp-protocol-version"] == "2025-06-18") }
        // A tool's own refusal comes back as the tool said it, not as a protocol error.
        let midi = try await client.call("audio-midi", ["id": "clip-a"])
        #expect(midi.isError && midi.json?["reason"]?.string == "plan_required")
        await #expect(throws: SunoError.rpc(-32602, "Unknown tool: nothing")) { try await client.call("nothing") }
    }

    @Test("MCP: a 401 refreshes the token and asks again; a lost session is started again; plain JSON answers too")
    func mcpRecovers() async throws {
        FakeSuno.reset { $0.sseCalls = false }
        let saved = Saved()
        let account = SunoAccount(oauth: oauth, credential: try await oauth.signIn(page: "ok", open: browser()), saved: { saved.add($0) })
        let client = await account.client(endpoint: FakeSuno.mcp, session: FakeSuno.session, clientVersion: "0.5.1")
        _ = try await client.tools()
        FakeSuno.revokeAccess()
        let r = try await client.call("sounds-create", ["description": "rain"])
        #expect(r.json?["id"]?.string == "clip-a" && saved.list.count == 1, "refreshed once, and saved")
        FakeSuno.dropSessions()
        let again = try await client.call("sounds-create", ["description": "rain"])
        #expect(again.json?["id"]?.string == "clip-a")
        #expect(FakeSuno.with { $0.sessionCount } == 2)
        await client.close()
        #expect(FakeSuno.asked.last?.method == "DELETE" && FakeSuno.asked.last?.headers["mcp-session-id"] == "session-2")
        // Signed out at Suno altogether: the MCP request says so.
        FakeSuno.with { $0.access = []; $0.refresh = [] }
        await #expect(throws: SunoError.signedOut) { try await client.tools() }
    }

    @Test("The loopback receiver: other paths get 404 and it keeps waiting; stopping it ends the wait")
    func loopback() async throws {
        let r = try await LoopbackReceiver.start(path: "/oauth/suno", page: "Done <here> & now")
        #expect(r.redirect.absoluteString == "http://127.0.0.1:\(r.port)/oauth/suno" && r.port > 0)
        let (_, miss) = try await LocalSession.shared.data(from: URL(string: "http://127.0.0.1:\(r.port)/favicon.ico")!)
        #expect((miss as? HTTPURLResponse)?.statusCode == 404)
        async let got = r.callback()
        let (page, hit) = try await LocalSession.shared.data(from: URL(string: "http://127.0.0.1:\(r.port)/oauth/suno?code=c&state=s")!)
        #expect((hit as? HTTPURLResponse)?.statusCode == 200 && String(decoding: page, as: UTF8.self).contains("Done &lt;here&gt; &amp; now"))
        #expect(try await got.query() == "code=c&state=s")
        r.stop()
        let other = try await LoopbackReceiver.start(path: "/oauth/suno", page: "x")
        let wait = Task { try await other.callback() }
        other.stop()
        await #expect(throws: CancellationError.self) { try await wait.value }
    }

    @Test("Server-sent events: CRLF and LF, comments, several data lines, and an event cut off at the end")
    func sse() {
        var p = SSEParser()
        var out: [String] = []
        for b in Array(": hi\r\n\r\nevent: message\r\ndata: one\r\ndata:two\r\n\r\ndata: three\n\ndata: last".utf8) { out += p.feed(b) }
        out += p.finish()
        #expect(out == ["one\ntwo", "three", "last"])
    }
}
}
