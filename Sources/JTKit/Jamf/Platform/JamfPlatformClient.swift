import Foundation
import os

extension JamfPlatform {
    /// Talks to the Jamf Platform API for one connection, on JTKit’s
    /// `HTTPClient`: signs in with `JamfPlatform.TokenProvider`, adds the scope header,
    /// checks each request against the app’s allow-list, retries by JTKit’s
    /// rules and writes every attempt, wait and refusal to the activity log.
    ///
    /// Errors come back as `JamfPlatform.APIError`. Follows a redirect only to
    /// HTTPS on the same host and port, as the sign-in does.
    ///
    /// Also talks to a Jamf Pro server directly (`server: .jamfPro`), for
    /// tenants without Platform API access; the same gateway-form paths are
    /// then mapped onto Jamf Pro’s.
    public struct Client: Sendable {
        /// Which header says what the requests are about.
        public enum Scope: Sendable, Hashable {
            /// `X-Environment-Id`; must be a UUID, in either case (sent lowercased).
            case environment(String)
            /// `X-Tenant-Id`, for Jamf Deployer’s older integrations.
            case legacyTenant(String)
            /// No scope header: the integration’s own organization, e.g. its
            /// list of environments, or a Jamf Pro server reached directly.
            case organization
        }

        public let baseURL: URL
        public let scope: Scope
        public let server: JamfPlatform.Server
        /// How the client signs in; decides the wording of Jamf Pro’s
        /// sign-in and privilege hints.
        public let signIn: SignInMethod
        /// Which permissions the app knows are missing, given the ones a
        /// request needs; put on every error the client throws
        /// (`APIError.confirmedMissing`). Nil: none known.
        public var confirmedMissing: (@Sendable ([String]) -> [String])?
        let http: HTTPClient
        /// The recorder under the client, for the few requests that don’t go
        /// through it (e.g. images on another host).
        public var recorder: RequestRecorder { http.recorder }
        /// A demo network’s session (2.0.0): its writes are answered inside
        /// the app, so they aren’t refused under tests.
        var isDemoSession: Bool { DemoBoundary.isDemoSession(http.recorder.session) }
        private let tokens: any BearerTokenSource
        private let hints: @Sendable (JamfPlatform.APIError) -> [String]
        /// Tests only: told the path, method and privileges of every request,
        /// so the privilege table can be checked against Jamf Pro’s API
        /// description.
        var observePrivileges: (@Sendable (_ path: String, _ method: String, _ privileges: [JamfPro.Privilege]) -> Void)?

        /// A client for a saved connection.
        ///
        /// - Parameters:
        ///   - connection: a Jamf Platform API connection (region or host
        ///     override, Environment ID and client ID), or a Jamf Pro
        ///     connection, reached directly with no scope header.
        ///   - secret: the client secret, read when signing in; its errors are
        ///     passed on unchanged (e.g. the app’s "no secret saved").
        ///   - scope: the connection’s Environment ID by default.
        ///   - permits: the app’s allow-list, checked before anything is sent.
        ///   - hints: the app’s own hints for an error, shown before the
        ///     standard ones (e.g. what its allow-list allows).
        ///   - headers: sent with every request, e.g. a header of the app’s own.
        ///   - maxConcurrent: at most this many requests at a time (e.g. 5 to
        ///     Jamf Pro, 25 to the Platform API); the others wait in order. Nil:
        ///     no limit, as before 1.9.0.
        ///   - rateLimit: at most so many requests in a rolling window (e.g.
        ///     100 a second to the Platform API). Nil: no limit.
        ///   - sleep, random, now: injectable for tests.
        /// - Throws: `JamfPlatform.APIError` `.invalidEnvironmentID` when the
        ///   Environment ID isn’t a UUID, `.invalidResponse` when the
        ///   connection has no usable address.
        public init(
            connection: Connection,
            secret: @escaping @Sendable () throws -> String,
            recorder: RequestRecorder,
            scope: Scope? = nil,
            permits: @escaping @Sendable (HTTPRequest) -> Bool = { _ in true },
            hints: @escaping @Sendable (JamfPlatform.APIError) -> [String] = { _ in [] },
            headers: [String: String] = [:],
            writeSpacing: Duration = .zero,
            maxConcurrent: Int? = nil,
            rateLimit: RateLimit? = nil,
            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
            random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) },
            now: @escaping @Sendable () -> Date = { Date() }
        ) throws {
            let server: JamfPlatform.Server = connection.service == .jamfPro ? .jamfPro : .platformAPI
            guard [.jamfPlatform, .jamfPro].contains(connection.service), let baseURL = connection.jamfBaseURL else {
                throw JamfPlatform.APIError(.invalidResponse(connection.unusableAddressMessage("isn’t a Jamf Platform API or Jamf Pro connection with a valid address.")))
            }
            let tokens: JamfPlatform.TokenProvider
            do {
                tokens = try JamfPlatform.TokenProvider(connection: connection, secret: secret, recorder: recorder, now: now)
            } catch let error as HTTPError {
                throw JamfPlatform.APIError(error)
            }
            try self.init(baseURL: baseURL,
                          scope: scope ?? (server == .jamfPro ? .organization : .environment(connection.environmentID)),
                          server: server, signIn: connection.signIn,
                          tokens: tokens, recorder: recorder, permits: permits, hints: hints,
                          headers: headers, writeSpacing: writeSpacing, maxConcurrent: maxConcurrent,
                          rateLimit: rateLimit, sleep: sleep, random: random, now: now)
        }

        /// A client with its own token source, e.g. for tests or credentials
        /// that aren’t saved as a connection.
        ///
        /// Only an `https://` base address is used: with any other, every
        /// request is refused before it’s sent (`HTTPError.invalidURL`), so
        /// the token never goes out in clear.
        ///
        /// - Parameters:
        ///   - server: `.jamfPro` for a Jamf Pro server reached directly;
        ///     give it `.organization` scope.
        ///   - maxConcurrent, rateLimit: the app’s request limits, as in
        ///     `init(connection:…)`; nil: none.
        public init(
            baseURL: URL,
            scope: Scope,
            server: JamfPlatform.Server = .platformAPI,
            signIn: SignInMethod = .apiClient,
            tokens: any BearerTokenSource,
            recorder: RequestRecorder,
            permits: @escaping @Sendable (HTTPRequest) -> Bool = { _ in true },
            hints: @escaping @Sendable (JamfPlatform.APIError) -> [String] = { _ in [] },
            headers extraHeaders: [String: String] = [:],
            writeSpacing: Duration = .zero,
            maxConcurrent: Int? = nil,
            rateLimit: RateLimit? = nil,
            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
            random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) },
            now: @escaping @Sendable () -> Date = { Date() }
        ) throws {
            var headers = extraHeaders
            switch scope {
            case .environment(let id):
                let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
                guard UUID(uuidString: trimmed) != nil else { throw JamfPlatform.APIError(.invalidEnvironmentID(trimmed)) }
                // the Platform API’s pattern is lowercase hex; the editor accepts either
                headers["X-Environment-Id"] = trimmed.lowercased()
            case .legacyTenant(let id):
                headers["X-Tenant-Id"] = id.trimmingCharacters(in: .whitespacesAndNewlines)
            case .organization:
                break
            }
            self.baseURL = baseURL
            self.scope = scope
            self.server = server
            self.signIn = signIn
            self.tokens = tokens
            self.hints = hints
            http = HTTPClient(baseURL: baseURL, tokens: tokens, recorder: recorder, headers: headers,
                              permits: permits, pathMapping: server == .jamfPro ? .jamfProDirect : .none,
                              redirects: .sameHostHTTPSOnly, writeSpacing: writeSpacing,
                              maxConcurrent: maxConcurrent, rateLimit: rateLimit,
                              requiresHTTPS: true, sleep: sleep, random: random, now: now)
        }

        /// Sends a request. Returns a 2xx answer (or what `HTTPClient`
        /// returns as it is, e.g. the 404 of a delete an earlier attempt
        /// already did); an error status is thrown.
        ///
        /// - Parameter privilege: the Jamf Pro privilege the request needs,
        ///   named in the hint when Jamf Pro refuses it.
        /// - Throws: `JamfPlatform.APIError`, `CancellationError`, or the secret’s own error.
        public func send(_ request: HTTPRequest, privilege: JamfPro.Privilege? = nil) async throws -> HTTPResponse {
            try await send(request, privileges: privilege.map { [$0] } ?? [])
        }

        /// As `send(_:privilege:)`, for a request that needs several
        /// privileges, all named when Jamf Pro refuses it.
        public func send(_ request: HTTPRequest, privileges: [JamfPro.Privilege]) async throws -> HTTPResponse {
            observePrivileges?(request.path, request.method, privileges)
            // task-group children call this: the answer goes into a local and is returned from one place, as
            // Swift 6.4’s optimizer can lose a value returned from inside a do/catch (swiftlang/swift#93208)
            let response: HTTPResponse
            do {
                response = try await sendFallingBack(request)
            } catch let error as HTTPError {
                var error = JamfPlatform.APIError(error)
                error.privileges = privileges
                throw failure(error)
            }
            return response
        }

        /// The mobile device list (`v2/mobile-devices/detail`, through the
        /// gateway or straight to Jamf Pro) with `exception-handling=LENIENT`:
        /// one device Jamf Pro can’t process gives null sections instead of a
        /// 500 for the whole page. Opt-in per request, because a null section
        /// then reads as missing: JTKit’s lookups match on the hardware
        /// section’s serial number, so they keep the strict default. Any other
        /// request, or one that already sets `exception-handling`, is returned
        /// as it is.
        public static func lenientMobileDeviceList(_ request: HTTPRequest) -> HTTPRequest {
            let path = request.path.hasPrefix("/") ? String(request.path.dropFirst()) : request.path
            guard request.method.uppercased() == "GET", ["pro/v2/mobile-devices/detail", "api/v2/mobile-devices/detail"].contains(path),
                  !request.query.contains(where: { $0.name == "exception-handling" }) else { return request }
            var lenient = request
            lenient.query.append(URLQueryItem(name: "exception-handling", value: "LENIENT"))
            return lenient
        }

        /// Sends the request; a computer request to `v4` goes to the `v1`
        /// paths on a Jamf Pro older than 11.30.0 (see `ComputersAPIVersion`).
        /// The app’s allow-list decides on the request the app made (the
        /// `v4` one), not on the `v1` form JTKit sends.
        private func sendFallingBack(_ request: HTTPRequest) async throws -> HTTPResponse {
            guard let older = ComputersAPIVersion.v1(of: request), await usesV1Paths() else { return try await http.send(request) }
            return try await http.send(older, permittedAs: .appRequest(request))
        }

        /// Whether this server is a Jamf Pro older than 11.30.0, asked once
        /// per server (`v1/jamf-pro-version`, no privilege needed, JTKit’s
        /// own read: the app’s allow-list doesn’t decide it) and remembered;
        /// requests at the same time share one probe. Only for a Jamf Pro
        /// server reached directly: the Platform API gateway fronts Jamf
        /// Cloud, which is current. When the version can’t be asked (no
        /// answer, an error status, not retried), the `v4` paths are used and
        /// it is asked again after a minute; an answer without a readable
        /// version is remembered as `v4`.
        private func usesV1Paths() async -> Bool {
            guard server == .jamfPro else { return false }
            return await ComputersAPIVersion.shared.version(for: baseURL.absoluteString) { await self.probeVersion() } == .v1
        }

        /// One probe; nil when the version couldn’t be asked.
        private func probeVersion() async -> ComputersAPIVersion.Version? {
            let response: HTTPResponse
            do {
                response = try await http.send(HTTPRequest(path: "pro/v1/jamf-pro-version", serverErrorIsAnAnswer: true),
                                               permittedAs: .jtkitRead)
            } catch {
                return nil
            }
            guard (200..<300).contains(response.status) else { return nil }
            guard let version = try? JSONDecoder().decode(JamfPro.Version.self, from: response.data).version else {
                // it answered, without a version it can read: the current paths
                return .v4
            }
            let older = ComputersAPIVersion.isOlderThanV4(version)
            if older {
                await http.recorder.note("GET", "pro/v1/jamf-pro-version",
                                         note: "Jamf Pro \(version) is older than 11.30.0, so computer requests to it use the v1 paths.",
                                         category: "API", isWarning: true)
            }
            return older ? .v1 : .v4
        }

        /// A GET, read as lossless JSON.
        public func json(_ path: String, query: [URLQueryItem] = [], privilege: JamfPro.Privilege? = nil) async throws -> LosslessJSON {
            try await json(path, query: query, privileges: privilege.map { [$0] } ?? [])
        }

        /// A GET that needs several privileges, read as lossless JSON.
        public func json(_ path: String, query: [URLQueryItem] = [], privileges: [JamfPro.Privilege]) async throws -> LosslessJSON {
            let response = try await send(HTTPRequest(path: path, query: query), privileges: privileges)
            do {
                return try LosslessJSON(data: response.data)
            } catch {
                throw failure(JamfPlatform.APIError(.invalidResponse("\(path) isn’t valid JSON: \(error.localizedDescription)")))
            }
        }

        /// A GET, decoded.
        public func get<T: Decodable>(_ type: T.Type, _ path: String, query: [URLQueryItem] = [],
                                      privilege: JamfPro.Privilege? = nil) async throws -> T {
            let response = try await send(HTTPRequest(path: path, query: query), privilege: privilege)
            do {
                return try JSONDecoder().decode(type, from: response.data)
            } catch {
                throw failure(JamfPlatform.APIError(.invalidResponse("\(path) couldn’t be read: \(error.localizedDescription)")))
            }
        }

        /// Signs in again now, ignoring a saved token, e.g. for Test Connection.
        public func signIn() async throws {
            await tokens.forgetToken()
            do {
                _ = try await tokens.token()
            } catch let error as HTTPError {
                throw failure(JamfPlatform.APIError(error))
            }
        }

        /// An error with the client’s server and the app’s hints added, as
        /// the client throws it.
        public func failure(_ error: JamfPlatform.APIError) -> JamfPlatform.APIError {
            var annotated = error
            annotated.server = server
            annotated.signIn = signIn
            annotated.confirmedMissing = confirmedMissing
            annotated.appHints += hints(error).filter { !annotated.appHints.contains($0) }
            return annotated
        }

        /// Forgets the token, so the next request signs in with what is saved now.
        public func forgetToken() async {
            await tokens.forgetToken()
        }
    }
}

/// Which computer paths a Jamf Pro server takes, learned once per server
/// (its address) for as long as the app runs: `v4/computers-inventory…`
/// exists from Jamf Pro 11.30.0; an older server gets the `v1` paths. Decided
/// by the server’s version, never by a 404 (which also means "no such
/// computer"). Remove once Jamf removes the `v1` computer paths.
nonisolated final class ComputersAPIVersion: Sendable {
    enum Version { case v1, v4 }

    static let shared = ComputersAPIVersion()

    private struct State {
        var known: [String: Version] = [:]
        var probes: [String: Task<Version?, Never>] = [:]
        var failedAt: [String: Date] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    /// How long a probe that got no answer isn’t repeated.
    static let retryAfterFailure: TimeInterval = 60

    func known(for server: String) -> Version? {
        state.withLock { $0.known[server] }
    }

    func set(_ version: Version, for server: String) {
        state.withLock { $0.known[server] = version }
    }

    /// The server’s paths: known, or from one probe shared by every request
    /// waiting for it. A probe without an answer gives `v4` and isn’t
    /// repeated for `retryAfterFailure`.
    func version(for server: String, now: Date = Date(), probe: @escaping @Sendable () async -> Version?) async -> Version {
        let task: Task<Version?, Never>? = state.withLock { state in
            if state.known[server] != nil { return nil }
            if let failed = state.failedAt[server], now.timeIntervalSince(failed) < Self.retryAfterFailure { return nil }
            if let running = state.probes[server] { return running }
            let started = Task { await probe() }
            state.probes[server] = started
            return started
        }
        guard let task else { return known(for: server) ?? .v4 }
        let result = await task.value
        state.withLock { state in
            state.probes[server] = nil
            if let result {
                state.known[server] = result
                state.failedAt[server] = nil
            } else {
                state.failedAt[server] = now
            }
        }
        return result ?? .v4
    }

    /// Tests only.
    func forget(_ server: String) {
        state.withLock { state in
            state.known[server] = nil
            state.failedAt[server] = nil
        }
    }

    /// The first Jamf Pro with the `v4` computer paths.
    static let firstV4 = [11, 30, 0]

    /// "11.29.2-t1792501724838" is older than 11.30.0; a version that can’t
    /// be read isn’t (the `v4` paths are used).
    static func isOlderThanV4(_ version: String) -> Bool {
        let numbers = version.prefix { $0.isNumber || $0 == "." }.split(separator: ".").compactMap { Int($0) }
        guard numbers.count >= 2 else { return false }
        let padded = (numbers + [0, 0, 0]).prefix(3)
        return padded.lexicographicallyPrecedes(firstV4)
    }

    private static let v4Records = "pro/v4/computers-inventory"

    /// The same request on the `v1` paths; nil when it isn’t a `v4` computer
    /// request. Records `v1/computers-inventory…`, edits
    /// `v1/computers-inventory-detail/{id}`, and the actions
    /// `v1/computer-inventory/{id}/erase` and `…/remove-mdm-profile`
    /// (singular "computer").
    static func v1(of request: HTTPRequest) -> HTTPRequest? {
        var path = Substring(request.path)
        while path.hasPrefix("/") { path.removeFirst() }
        guard path.hasPrefix(v4Records) else { return nil }
        let rest = path.dropFirst(v4Records.count)
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
        // "/{id}/erase" → ["", id, "erase"]
        let isAction = !rest.hasPrefix("-") && parts.count == 3 && ["erase", "remove-mdm-profile"].contains(String(parts[2]))
        var older = request
        older.path = (isAction ? "pro/v1/computer-inventory" : "pro/v1/computers-inventory") + rest
        return older
    }
}
