import Foundation

extension JamfPlatform {
    /// One read permission to check: a list the integration should be able to read.
    public struct PermissionCheck: Sendable, Hashable, Identifiable {
        /// What it is for, e.g. "Read Blueprints".
        public var name: String
        public var path: String
        public var query: [URLQueryItem]
        /// The Jamf Account permission, e.g. `blueprints:read`.
        public var permission: String
        /// The Jamf Pro privilege for the same, when the path is a Jamf Pro one.
        public var jamfProPrivilege: String?
        /// The error codes of a 404 that only a reader with the permission
        /// gets, so the check counts as allowed; e.g. Security Cloud answers
        /// `SEARCH_DOMAIN_NOT_SET` when no search domain is set.
        public var allowedNotFoundCodes: Set<String> = []

        public var id: String { path }

        /// - Parameter query: the first page of one item by default, so the
        ///   check reads as little as possible.
        public init(
            _ name: String,
            path: String,
            query: [URLQueryItem] = [URLQueryItem(name: "page", value: "0"), URLQueryItem(name: "page-size", value: "1")],
            permission: String,
            jamfProPrivilege: String? = nil
        ) {
            self.name = name
            self.path = path
            self.query = query
            self.permission = permission
            self.jamfProPrivilege = jamfProPrivilege
        }

        public static let blueprintsRead = PermissionCheck(
            "Read Blueprints", path: "/blueprints/v1/blueprints", permission: "blueprints:read")
        public static let deviceGroupsRead = PermissionCheck(
            "Read Device Groups", path: "/device-groups/v1/device-groups", permission: "device-groups:read")

        /// What to do when the permission is missing.
        public var hint: String {
            "Add the “\(permission)” permission to the API integration in Jamf Account."
        }

        /// The same for a Jamf Pro server reached directly.
        public var jamfProHint: String? {
            jamfProPrivilege.map { "Add the “\($0)” privilege to the API role in Jamf Pro under Settings › API Roles and Clients." }
        }

        /// What to do when the permission is missing on `server`: in Jamf
        /// Account, or in Jamf Pro’s API roles (naming the privilege when
        /// the check knows it).
        public func hint(on server: JamfPlatform.Server) -> String {
            guard server == .jamfPro else { return hint }
            return jamfProHint ?? "Add the privilege for “\(name)” to the API role in Jamf Pro under Settings › API Roles and Clients."
        }

        /// What to grant for several missing checks, in one sentence: the
        /// permissions in Jamf Account, or on a Jamf Pro server the
        /// privileges, on the API role for an API client and on the user
        /// account for a username and password. Each name once; nil for none.
        public static func hint(for checks: [PermissionCheck], on server: JamfPlatform.Server,
                                signIn: SignInMethod = .apiClient) -> String? {
            guard !checks.isEmpty else { return nil }
            if server != .jamfPro {
                let names = unique(checks.map(\.permission))
                return "Add the \(quoted(names)) \(names.count == 1 ? "permission" : "permissions") to the API integration in Jamf Account."
            }
            let place = signIn == .usernamePassword
                ? "the user account in Jamf Pro under Settings › User Accounts and Groups"
                : "the API role in Jamf Pro under Settings › API Roles and Clients"
            let privileges = checks.compactMap(\.jamfProPrivilege)
            guard privileges.count == checks.count else {
                // a check without its privilege: name what each is for
                let names = unique(checks.map(\.name))
                return "Add the \(names.count == 1 ? "privilege" : "privileges") for \(quoted(names)) to \(place)."
            }
            let names = unique(privileges)
            return "Add the \(quoted(names)) \(names.count == 1 ? "privilege" : "privileges") to \(place)."
        }

        private static func unique(_ names: [String]) -> [String] {
            var seen = [String]()
            for name in names where !seen.contains(name) { seen.append(name) }
            return seen
        }

        /// “A”, “B” and “C”.
        private static func quoted(_ names: [String]) -> String {
            let parts = names.map { "“\($0)”" }
            return parts.count <= 1
                ? parts.joined()
                : parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
        }
    }

    /// What one check found.
    public enum PermissionResult: Sendable, Hashable {
        case allowed
        /// HTTP 403: the integration lacks the permission.
        case missingPermission
        /// HTTP 404: the list isn’t there (wrong path, or not in this environment).
        case notFound
        /// Another status, also a refused sign-in.
        case failed(status: Int)
        /// No answer, or the request wasn’t sent.
        case unreachable(String)
    }

    /// Signing in worked, but a read permission is missing or couldn’t be
    /// checked: what Test Connection shows. Each check gets one line: what to
    /// add, or why it couldn’t be checked.
    public struct PermissionProblem: LocalizedError, Sendable {
        public let missing: [PermissionCheck]
        public let unchecked: [(check: PermissionCheck, reason: String)]

        /// Nil when every check is allowed.
        public init?(_ results: [(check: PermissionCheck, result: PermissionResult)]) {
            var missing = [PermissionCheck]()
            var unchecked = [(check: PermissionCheck, reason: String)]()
            for (check, result) in results {
                switch result {
                case .allowed: break
                case .missingPermission: missing.append(check)
                case .notFound: unchecked.append((check, "not found (HTTP 404)"))
                case .failed(let status): unchecked.append((check, "HTTP \(status)"))
                case .unreachable(let message): unchecked.append((check, message))
                }
            }
            guard !missing.isEmpty || !unchecked.isEmpty else { return nil }
            self.missing = missing
            self.unchecked = unchecked
        }

        public var errorDescription: String? {
            missing.isEmpty
                ? "Signed in, but not every permission could be checked."
                : "Signed in, but the API integration is missing \(missing.count == 1 ? "a permission" : "permissions"): \(missing.map(\.permission).joined(separator: ", "))."
        }

        public var failureReason: String? {
            let lines = missing.map(\.hint) + unchecked.map { "\($0.check.name) couldn’t be checked: \($0.reason)" }
            return lines.joined(separator: "\n")
        }
    }
}

extension JamfPlatform.Client {
    /// Runs the checks, 4 at a time, with reads only. Results are in the order
    /// of `checks`. Only a 403 counts as a missing permission.
    public func checkPermissions(
        _ checks: [JamfPlatform.PermissionCheck],
        maxConcurrent: Int = 4
    ) async -> [(check: JamfPlatform.PermissionCheck, result: JamfPlatform.PermissionResult)] {
        var results = [JamfPlatform.PermissionResult?](repeating: nil, count: checks.count)
        await withTaskGroup(of: (Int, JamfPlatform.PermissionResult).self) { group in
            var next = 0
            func start() {
                guard next < checks.count else { return }
                let index = next
                next += 1
                group.addTask { (index, await self.result(of: checks[index])) }
            }
            for _ in 0..<max(maxConcurrent, 1) { start() }
            for await (index, result) in group {
                results[index] = result
                start()
            }
        }
        return zip(checks, results).map { ($0, $1 ?? .unreachable("Not checked.")) }
    }

    /// Runs in a task-group child: the outcome goes into a local and is
    /// returned from one place, as Swift 6.4’s optimizer can lose a value
    /// returned from both a do and a catch (swiftlang/swift#93208).
    private func result(of check: JamfPlatform.PermissionCheck) async -> JamfPlatform.PermissionResult {
        let outcome: JamfPlatform.PermissionResult
        do {
            let response = try await send(HTTPRequest(path: check.path, query: check.query))
            outcome = Self.result(status: response.status)
        } catch let error as JamfPlatform.APIError {
            if let status = error.status {
                if case .signIn = error.kind {
                    outcome = .failed(status: status)
                } else if status == 404, (error.body?.errors ?? []).contains(where: { check.allowedNotFoundCodes.contains($0.code ?? "") }) {
                    // a 404 only a reader with the permission gets
                    outcome = .allowed
                } else {
                    outcome = Self.result(status: status)
                }
            } else {
                outcome = .unreachable(error.message())
            }
        } catch {
            outcome = .unreachable(Redaction.text(error.localizedDescription))
        }
        return outcome
    }

    private static func result(status: Int) -> JamfPlatform.PermissionResult {
        switch status {
        case 200..<300: .allowed
        case 403: .missingPermission
        case 404: .notFound
        default: .failed(status: status)
        }
    }
}

extension JamfPlatform.Client {
    /// Test Connection as the Blueprint apps each wrote it: signs in, runs
    /// the read checks, and throws `PermissionProblem` when one isn’t
    /// allowed. Returns what the settings show: “Connected”, or
    /// “Connected · summary”.
    /// - Parameter summary: a short note after a passed check, e.g. the
    ///   number of Blueprints read; nil for none.
    public func testConnection(
        checks: [JamfPlatform.PermissionCheck] = [.blueprintsRead],
        summary: (@Sendable () async throws -> String?)? = nil
    ) async throws -> String {
        try await signIn()
        if let problem = JamfPlatform.PermissionProblem(await checkPermissions(checks)) { throw problem }
        guard let note = try await summary?(), !note.isEmpty else { return "Connected" }
        return "Connected · \(note)"
    }
}
