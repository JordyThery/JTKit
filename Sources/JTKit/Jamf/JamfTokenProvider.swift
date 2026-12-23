import Foundation

extension JamfPlatform {
    /// Signs in to Jamf and keeps the token: an API client on the Platform API
    /// gateway (`/auth/token`) or Jamf Pro (`/api/oauth/token`), or a username and
    /// password on Jamf Pro (`/api/v1/auth/token`).
    ///
    /// - Renews the token 60 s before it expires.
    /// - Requests that need a token at the same time share one sign-in.
    /// - Reads the secret only when it signs in, so a new secret is used at once.
    /// - Sends the sign-in through the request recorder (category "Sign-in"); the
    ///   secret and the token are never recorded.
    /// - Follows a redirect only to HTTPS on the same host and port, in every app:
    ///   a redirected POST can carry the client secret or password along, so it
    ///   must never reach a server the user didn’t enter.
    public actor TokenProvider: BearerTokenSource {
        /// How it signs in.
        public enum Method: Sendable, Hashable {
            /// OAuth client credentials; the secret is the client secret.
            case apiClient(clientID: String)
            /// Basic authentication for a Jamf Pro token; the secret is the password.
            case usernamePassword(username: String)
        }

        public nonisolated let tokenURL: URL
        public nonisolated let method: Method
        private let secret: @Sendable () throws -> String
        private let recorder: RequestRecorder
        private let refreshMargin: TimeInterval
        private let now: @Sendable () -> Date

        private var cached: (value: String, expiresAt: Date, margin: TimeInterval)?
        private var inFlight: Task<(String, Date, TimeInterval), any Error>?

        /// How many times it signed in; for tests and diagnostics.
        public private(set) var signInCount = 0
        /// The `scope` claim of the last OAuth token answer, when there was
        /// one: the Platform API lists the integration’s Jamf Account
        /// permissions there. Nil before the first sign-in and for a user token.
        public private(set) var scope: String?

        /// - Parameters:
        ///   - tokenURL: the full address of the token endpoint. Only an
        ///     `https://` address is used: with any other, signing in throws
        ///     `HTTPError.invalidURL` and nothing is sent.
        ///   - secret: the client secret or password; its errors are passed on
        ///     unchanged (e.g. the app’s "no secret saved" error).
        ///   - recorder: sends and records the sign-in.
        public init(
            tokenURL: URL,
            method: Method,
            secret: @escaping @Sendable () throws -> String,
            recorder: RequestRecorder,
            refreshMargin: TimeInterval = 60,
            now: @escaping @Sendable () -> Date = { Date() }
        ) {
            self.tokenURL = tokenURL
            self.method = method
            self.secret = secret
            self.recorder = recorder
            self.refreshMargin = refreshMargin
            self.now = now
        }

        /// Signs in to the connection: the Platform API gateway of its region (or
        /// its host override), or its Jamf Pro server.
        ///
        /// - Throws: `HTTPError.invalidURL` when the connection isn’t a Jamf
        ///   Platform API or Jamf Pro connection with a usable address.
        public init(
            connection: Connection,
            secret: @escaping @Sendable () throws -> String,
            recorder: RequestRecorder,
            refreshMargin: TimeInterval = 60,
            now: @escaping @Sendable () -> Date = { Date() }
        ) throws {
            guard let base = connection.jamfBaseURL else {
                throw HTTPError.invalidURL(connection.unusableAddressMessage("has no valid server URL."))
            }
            let clientID = connection.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
            let username = connection.username.trimmingCharacters(in: .whitespacesAndNewlines)
            let tokenURL: URL
            let method: Method
            switch (connection.service, connection.signIn) {
            case (.jamfPlatform, .apiClient):
                (tokenURL, method) = (base.appending(path: "auth/token"), .apiClient(clientID: clientID))
            case (.jamfPro, .apiClient):
                (tokenURL, method) = (base.appending(path: "api/oauth/token"), .apiClient(clientID: clientID))
            case (.jamfPro, .usernamePassword):
                (tokenURL, method) = (base.appending(path: "api/v1/auth/token"), .usernamePassword(username: username))
            default:
                throw HTTPError.invalidURL("\(connection.service.displayName) can’t sign in with \(connection.signIn.displayName).")
            }
            self.init(tokenURL: tokenURL, method: method, secret: secret, recorder: recorder,
                      refreshMargin: refreshMargin, now: now)
        }

        public func token() async throws -> String {
            if let cached, cached.expiresAt.timeIntervalSince(now()) > cached.margin {
                return cached.value
            }
            if let inFlight {
                return try await inFlight.value.0
            }
            let task = Task { try await self.signIn() }
            inFlight = task
            defer { inFlight = nil }
            do {
                let (value, expiresAt, margin) = try await task.value
                cached = (value, expiresAt, margin)
                return value
            } catch {
                cached = nil
                throw error
            }
        }

        public func forgetToken() {
            cached = nil
        }

        /// Forgets the token only when it is still the one a 401 rejected
        /// (2.1.0), so requests in flight with an older one don’t each sign in.
        public func forgetToken(rejected: String) async {
            if cached?.value == rejected { cached = nil }
        }

        private func signIn() async throws -> (String, Date, TimeInterval) {
            // the secret or the password never goes out in clear: an address
            // that isn’t https:// is refused before the secret is even read
            guard tokenURL.scheme?.lowercased() == "https" else {
                await recorder.note("POST", tokenURL.path(),
                                    note: "Refused before sending: \(tokenURL.absoluteString) isn’t an https:// address.",
                                    category: "Blocked", isWarning: true)
                throw HTTPError.invalidURL("\(tokenURL.absoluteString) isn’t an https:// address, so nothing was sent.")
            }
            signInCount += 1
            let secret = try secret()

            var request = URLRequest(url: tokenURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            // an answer that repeats the secret (an echoed form, a proxy’s error
            // page) never shows it, also not encoded
            var secrets = [secret]
            switch method {
            case let .apiClient(clientID):
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                request.httpBody = Data(FormEncoding.encode([
                    URLQueryItem(name: "grant_type", value: "client_credentials"),
                    URLQueryItem(name: "client_id", value: clientID),
                    URLQueryItem(name: "client_secret", value: secret),
                ]).utf8)
            case let .usernamePassword(username):
                let credentials = Data("\(username):\(secret)".utf8).base64EncodedString()
                request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
                secrets.append(credentials)
            }

            let issuedAt = now()
            let data: Data
            let response: HTTPURLResponse
            do {
                (data, response) = try await recorder.send(request, category: "Sign-in", redirects: .sameHostHTTPSOnly,
                                                           knownSecrets: secrets)
            } catch let error as URLError {
                throw HTTPError.transport(method: "POST", path: tokenURL.path(), code: error.code,
                                          message: Redaction.removing(secrets, from: Redaction.text(error.localizedDescription)))
            }
            guard (200..<300).contains(response.statusCode) else {
                let text = String(data: data, encoding: .utf8)
                let cleaned = text.map { Data(Redaction.removing(secrets, from: $0).utf8) } ?? data
                let error = HTTPError.status(HTTPResponse(status: response.statusCode, headers: [:], data: cleaned),
                                             method: "POST", path: tokenURL.path(), duringSignIn: true)
                // the sign-in's contents are never recorded (they hold the secret or a
                // token), so for a refusal of the credentials, which apps show as a
                // plain sentence, the activity log gets the status and the server's
                // words here (redacted, without the secret) (1.16.0)
                if response.statusCode == 400 || response.statusCode == 401 {
                    await recorder.note("POST", tokenURL.path(), note: JamfPlatform.APIError(error).technicalDetail,
                                        category: "Sign-in", isWarning: true)
                }
                throw error
            }
            let (value, lifetime) = try Self.parse(data, now: issuedAt)
            scope = Self.scope(in: data)
            // a short-lived token is renewed halfway, not never trusted
            return (value, issuedAt.addingTimeInterval(lifetime), min(refreshMargin, lifetime / 2))
        }

        /// Both token answers: OAuth (`access_token`, `expires_in`) and Jamf Pro’s
        /// user token (`token`, `expires` as an ISO 8601 date).
        static func parse(_ data: Data, now: Date) throws -> (String, TimeInterval) {
            if let oauth = try? JSONDecoder().decode(OAuthToken.self, from: data) {
                return (oauth.accessToken, TimeInterval(oauth.expiresIn ?? 300))
            }
            do {
                let user = try JSONDecoder().decode(UserToken.self, from: data)
                let expires = user.expires.flatMap(parseDate)
                let lifetime = expires.map { $0.timeIntervalSince(now) } ?? 20 * 60
                return (user.token, max(lifetime, 60))
            } catch {
                throw HTTPError.decoding("Sign-in answer: \(error.localizedDescription)")
            }
        }

        /// The OAuth answer’s `scope`: a string, or a list of strings joined by spaces.
        public static func scope(in data: Data) -> String? {
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            if let text = object["scope"] as? String { return text }
            if let list = object["scope"] as? [String] { return list.joined(separator: " ") }
            return nil
        }

        private static func parseDate(_ text: String) -> Date? {
            for options: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]] {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = options
                if let date = formatter.date(from: text) { return date }
            }
            return nil
        }

        private struct OAuthToken: Decodable {
            let accessToken: String
            let expiresIn: Int?

            enum CodingKeys: String, CodingKey {
                case accessToken = "access_token"
                case expiresIn = "expires_in"
            }
        }

        private struct UserToken: Decodable {
            let token: String
            let expires: String?
        }
    }
}

extension Connection {
    /// Where Jamf requests go: the Platform API gateway of the region, or the
    /// host override (scheme and trailing slashes dropped), or the Jamf Pro
    /// server (`https://` added when it has no scheme, a trailing `/api`
    /// dropped). Nil for other
    /// services and unusable addresses, `http://` ones included.
    public var jamfBaseURL: URL? {
        switch service {
        case .jamfPlatform:
            var host = hostOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty else { return region.gatewayURL }
            for prefix in ["https://", "http://"] where host.lowercased().hasPrefix(prefix) {
                host.removeFirst(prefix.count)
            }
            while host.hasSuffix("/") { host.removeLast() }
            guard !host.isEmpty, !host.contains("/") else { return nil }
            var components = URLComponents()
            components.scheme = "https"
            components.host = host
            return components.url
        case .jamfPro:
            // an address saved without a scheme gets https://; http:// is refused;
            // a trailing /api (as some copy it from the API docs) is dropped, as
            // JamfWebLink and Jamf School do, so requests don’t go to /api/api/
            var address = Self.normalizedServerAddress(serverURL).trimmingCharacters(in: .whitespacesAndNewlines)
            while address.hasSuffix("/") { address.removeLast() }
            if var components = URLComponents(string: address), components.path.lowercased().hasSuffix("/api") {
                components.path.removeLast(4)
                while components.path.hasSuffix("/") { components.path.removeLast() }
                address = components.string ?? address
            }
            guard Self.isWebAddress(address) else { return nil }
            return URL(string: address)
        case .jamfSchool, .intune, .appleBusinessManager, .appleSchoolManager:
            return nil
        }
    }
}

extension Connection {
    /// Why requests can’t go to this connection: `http://` named as such,
    /// anything else as `fallback` after the connection’s name.
    func unusableAddressMessage(_ fallback: String) -> String {
        let name = "“\(ConnectionMenuText.name(of: self))”"
        if service == .jamfPro, Self.addressProblem(serverURL) == Self.httpAddressProblem {
            return "\(name) has an http:// address. \(Self.httpAddressProblem)"
        }
        return "\(name) \(fallback)"
    }
}
