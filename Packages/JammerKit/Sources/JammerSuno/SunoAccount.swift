import Foundation

/// The saved sign-in and the tokens it gives: one per app. It refreshes a token that has run out (or that the server
/// refused) once, however many requests ask at the same time, and saves what it gets through `saved` (the app's
/// Keychain, slug `suno`). A refused refresh token signs it out, and `saved(nil)` takes the sign-in away.
public actor SunoAccount {
    public private(set) var credential: SunoCredential?
    let oauth: SunoOAuth
    let saved: @Sendable (SunoCredential?) -> Void
    private var refreshing: Task<SunoCredential, Error>?

    public init(oauth: SunoOAuth = SunoOAuth(), credential: SunoCredential?, saved: @escaping @Sendable (SunoCredential?) -> Void) {
        self.oauth = oauth; self.credential = credential; self.saved = saved
    }

    public var isSignedIn: Bool { credential != nil }

    /// After a sign-in (or nil to sign out): kept and saved.
    public func set(_ c: SunoCredential?) {
        refreshing?.cancel(); refreshing = nil
        credential = c
        saved(c)
    }

    /// A token to send. `rejected` is one a server just refused with 401; it is refreshed unless it was already.
    public func bearer(rejected: String? = nil) async throws -> String {
        guard let c = credential else { throw SunoError.notSignedIn }
        let stale = c.expires.map { $0 <= oauth.now().addingTimeInterval(60) } ?? false
        if !stale, rejected == nil || rejected != c.accessToken { return c.accessToken }
        return try await refreshed().accessToken
    }

    private func refreshed() async throws -> SunoCredential {
        if let refreshing { return try await refreshing.value }
        guard let c = credential else { throw SunoError.notSignedIn }
        let oauth = self.oauth
        let t = Task { try await oauth.refresh(c) }
        refreshing = t
        do {
            let n = try await t.value
            refreshing = nil
            guard credential?.clientID == c.clientID else { throw SunoError.notSignedIn }   // signed out or in again meanwhile
            credential = n
            saved(n)
            return n
        } catch let e as SunoError where e == .signedOut {
            refreshing = nil
            if credential == c { credential = nil; saved(nil) }
            throw e
        } catch {
            refreshing = nil
            throw error
        }
    }

    /// An MCP client whose tokens come from this account.
    public func client(endpoint: URL = SunoOAuth.defaultResource, session: URLSession? = nil, clientVersion: String) -> MCPClient {
        MCPClient(endpoint: endpoint, session: session, clientVersion: clientVersion) { [weak self] rejected in
            guard let self else { throw SunoError.notSignedIn }
            return try await self.bearer(rejected: rejected)
        }
    }
}
