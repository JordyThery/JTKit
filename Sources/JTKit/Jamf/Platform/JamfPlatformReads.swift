import Foundation

extension JamfPlatform {
    /// The Jamf Account permissions of the read-only calls, as the Platform
    /// API names them.
    public enum Permission {
        public static let blueprintsRead = "blueprints:read"
        public static let devicesRead = "devices:read"
        public static let deviceGroupsRead = "device-groups:read"
        public static let declarationsRead = "declarations:read"
        public static let categoriesRead = "categories:read"
        public static let selfServiceRead = "self-service:read"
        /// What listing categories (`GET pro/v1/categories`) needs over the
        /// Platform API: both, or the gateway answers 403 (Jamf Pro 11.34.1,
        /// 2.2.0). A direct Jamf Pro connection needs only Read Categories.
        public static let categoriesListReads = [categoriesRead, selfServiceRead]
    }
}

extension JamfPlatform.PermissionCheck {
    public static let devicesRead = JamfPlatform.PermissionCheck(
        "Read Devices", path: "/devices/v1/devices", permission: JamfPlatform.Permission.devicesRead)
}

extension JamfPlatform.Client {
    /// As `send(_:privileges:)`; when the Platform API refuses the request,
    /// the error names `permissions` (the gateway asks for its own
    /// permissions, not Jamf Pro privileges).
    func send(_ request: HTTPRequest, privileges: [JamfPro.Privilege], permissions: [String]) async throws -> HTTPResponse {
        try await naming(permissions: permissions) { try await send(request, privileges: privileges) }
    }

    /// Runs `body`; when the Platform API refuses one of its requests, the
    /// error names `permissions`, the Jamf Account permissions it needs
    /// (2.2.0). For requests sent with any of the client’s calls, e.g. a list
    /// read with `allPages`. Errors from a direct Jamf Pro connection, and
    /// every error with empty `permissions`, are passed on unchanged.
    public func naming<Value: Sendable>(permissions: [String], _ body: () async throws -> Value) async throws -> Value {
        // task-group children call this: the answer goes into a local and is returned from one place, as
        // Swift 6.4’s optimizer can lose a value returned from inside a do/catch (swiftlang/swift#93208)
        let value: Value
        do {
            value = try await body()
        } catch var error as JamfPlatform.APIError where error.server == .platformAPI && !permissions.isEmpty {
            error.permissions = permissions
            throw error
        }
        return value
    }

    /// A GET read as lossless JSON, naming `privileges` and `permissions`
    /// when refused. Recorded with its answer: only for reads whose answer
    /// holds no secret.
    func readJSON(_ path: String, query: [URLQueryItem] = [], privileges: [JamfPro.Privilege],
                  permissions: [String]) async throws -> LosslessJSON {
        let response = try await send(HTTPRequest(path: path, query: query, recordsBodies: true),
                                      privileges: privileges, permissions: permissions)
        do {
            return try LosslessJSON(data: response.data)
        } catch {
            throw failure(JamfPlatform.APIError(.invalidResponse("\(path) isn’t valid JSON: \(error.localizedDescription)")))
        }
    }

    /// Every page of a list read with `readJSON`, from page 0.
    ///
    /// - Parameter sizeName: the page size’s parameter: `page-size` on Jamf
    ///   Pro’s lists, `size` on Declaration Reporting’s.
    func readAllPages<Item: Sendable>(
        _ path: String,
        query: [URLQueryItem] = [],
        pageSize: Int = 100,
        sizeName: String = "page-size",
        maxPages: Int = 1_000,
        privileges: [JamfPro.Privilege],
        permissions: [String],
        item: @escaping @Sendable (LosslessJSON) -> Item?
    ) async throws -> [Item] {
        try await JamfPlatform.allPages(of: path, pageSize: pageSize, maxPages: maxPages) { page in
            let paging = [URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: sizeName, value: String(pageSize))]
            let json = try await self.readJSON(path, query: paging + query, privileges: privileges, permissions: permissions)
            return try JamfPlatform.Page(json: json, item: item)
        }
    }
}

extension LosslessJSON {
    /// A string, or a number or boolean as text; nil for anything else or an
    /// empty string.
    var text: String? {
        switch self {
        case .string(let value): value.isEmpty ? nil : value
        case .number(let number): number.literal
        case .bool(let flag): flag ? "true" : "false"
        default: nil
        }
    }

    var int: Int? {
        switch self {
        case .number(let number): number.intValue ?? Double(number.literal).flatMap { $0.isFinite ? Int(exactly: $0.rounded(.towardZero)) : nil }
        case .string(let value): Int(value)
        default: nil
        }
    }

    var bool: Bool? {
        switch self {
        case .bool(let flag): flag
        case .string(let value): value == "true" ? true : value == "false" ? false : nil
        default: nil
        }
    }
}
