import Foundation

/// Sends one request, times it, redacts it and adds an entry to the activity
/// log. No retries: that is `HTTPClient`'s job, on top of this. Apps’ own
/// clients (Intune, Apple, Jamf School, GitHub) send through this until JTKit
/// has their calls; only the line that sends the request changes.
///
/// What an entry records, the same in every app:
/// - method, full address (secret query parameters redacted), status,
///   duration, attempt, and the request and response headers, redacted;
/// - JTKit’s User-Agent ("App%20Name/1.0 JTKit/1.15.0", `JTKit.userAgent`) unless the
///   request sets its own;
/// - request bodies never, and response bodies only for errors (status 400
///   and up), unless the request is marked safe (`recordsBodies`). Bodies
///   can carry secrets that no key list finds, e.g. a Wi-Fi password inside
///   a configuration profile. A recorded error answer also gets the free-text
///   cleaning the on-screen message gets (`Redaction.text`), so a secret
///   inside the server’s message (`client_secret=…`, `Bearer …`) is hidden too;
/// - for sensitive calls (`SensitiveRequests`), only method, path, status and
///   duration;
/// - secrets the sender knows exactly (`knownSecrets`: the token it sent,
///   the signed sign-in request) are removed wherever they appear, also
///   where no pattern would find them, e.g. a token repeated in an error;
/// - bodies over 256 KB aren’t recorded; recorded text is cut at 20,000
///   characters.
public nonisolated struct RequestRecorder: Sendable {
    static let maximumRecordedBodySize = 256 * 1024
    static let maximumTextLength = 20_000

    public let session: URLSession
    let log: ActivityLog?
    /// The entry’s source tag, e.g. "API".
    public var category: String
    /// The service, e.g. "Jamf Platform API".
    public var service: String?
    /// The connection’s name.
    public var connection: String?
    /// Where waits before a retry are shown while they last, for the app’s
    /// status; nil: only in the activity log.
    public var waits: RequestWaits?
    /// Requests whose bodies (both, also of a success) may be recorded, as
    /// if each were marked `recordsBodies`: for an app whose requests go
    /// through JTKit’s own calls, e.g. AppSettings2Blueprint’s Blueprint
    /// reads and writes. Gets the method and the path as the client builds
    /// it (`blueprints/v1/blueprints/…`). Only for requests the app knows
    /// carry nothing secret. Never applies to sign-ins or to the sensitive
    /// calls (`SensitiveRequests`), whose contents are never recorded.
    public var recordsBodies: (@Sendable (_ method: String, _ path: String) -> Bool)?

    /// - Parameters:
    ///   - session: what sends the requests: the app’s own session, or a
    ///     demo source’s (`DemoSource.session`). No default, so demo mode’s
    ///     clients can’t end up on the real network by accident.
    ///   - log: where entries go; nil records nothing (previews).
    ///   - waits: shows waits before a retry while they last (see `RequestWaits`).
    ///   - recordsBodies: requests whose bodies may be recorded (see the property).
    public init(
        session: URLSession,
        log: ActivityLog?,
        category: String = "API",
        service: String? = nil,
        connection: String? = nil,
        waits: RequestWaits? = nil,
        recordsBodies: (@Sendable (_ method: String, _ path: String) -> Bool)? = nil
    ) {
        self.session = session
        self.log = log
        self.category = category
        self.service = service
        self.connection = connection
        self.waits = waits
        self.recordsBodies = recordsBodies
    }

    /// Sends the request and records it.
    ///
    /// - Parameters:
    ///   - category: this entry’s source tag, e.g. "Sign-in"; the recorder’s by default.
    ///   - attempt, maxAttempts: shown as "Attempt 2 of 4".
    ///   - recordsBodies: record both bodies, also of a success. Only for
    ///     requests the app knows carry nothing secret.
    ///   - recordedJSON: trims a JSON body before it is redacted and recorded
    ///     (see `HTTPRequest.recordedJSON`); what is returned is unchanged.
    ///   - redirects: what to do when the server redirects.
    ///   - recordsOnlyFailures: add an entry only when the request fails (an
    ///     error, or status 400 and up), e.g. for the many blocks of one
    ///     upload that the app sums up in one entry of its own.
    ///   - withholdsContents: record it as a sensitive call (see
    ///     `HTTPRequest.withholdsContents`).
    ///   - knownSecrets: exact values never to record, wherever they appear
    ///     (values under 8 characters are ignored).
    /// - Throws: `CancellationError` when canceled, otherwise the session’s error.
    public func send(
        _ request: URLRequest,
        category: String? = nil,
        attempt: Int = 1,
        of maxAttempts: Int = 1,
        recordsBodies: Bool = false,
        recordedJSON: RecordedJSONFilter? = nil,
        redirects: RedirectRule = .follow,
        recordsOnlyFailures: Bool = false,
        withholdsContents: Bool = false,
        knownSecrets: [String] = []
    ) async throws -> (Data, HTTPURLResponse) {
        let request = request.withDefaultUserAgent()
        let date = Date()
        let started = ContinuousClock.now
        let delegate = redirects == .follow ? nil : RedirectDelegate(rule: redirects)
        let context = Context(request: request, category: category ?? self.category, date: date,
                              attempt: attempt, maxAttempts: maxAttempts, recordsBodies: recordsBodies,
                              recordedJSON: recordedJSON, recordsOnlyFailures: recordsOnlyFailures,
                              withholdsContents: withholdsContents, knownSecrets: knownSecrets)
        if let refusal = DemoBoundary.refusal(of: request, session: session) {
            await record(context, duration: 0, error: refusal)
            throw refusal
        }
        let data: Data
        let response: URLResponse
        let dispatch = RequestDispatch.current
        dispatch?.began(request)
        do {
            // under the live-check switch: the gateway, never the app’s own session
            (data, response) = try await LiveLaunch.route(session).data(for: request, delegate: delegate)
            dispatch?.ended(request)
        } catch {
            // a cancellation leaves the request in flight: it may have arrived
            if !Self.isCancellation(error) { dispatch?.ended(request) }
            if Self.isCancellation(error) {
                await record(context, duration: started.elapsedSeconds, cancelled: true)
                throw CancellationError()
            }
            await record(context, duration: started.elapsedSeconds, error: error)
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            let error = URLError(.badServerResponse)
            await record(context, duration: started.elapsedSeconds, error: error)
            throw error
        }
        await record(context, duration: started.elapsedSeconds, response: http, data: data)
        return (data, http)
    }

    /// Downloads the answer to a temporary file, as `URLSession.download`
    /// does, and records the request. The downloaded contents are never
    /// recorded; an error answer (status 400 and up) is, as with `send`.
    /// The caller moves or deletes the file.
    /// - Throws: `CancellationError` when canceled, otherwise the session’s error.
    public func download(
        _ request: URLRequest,
        category: String? = nil,
        attempt: Int = 1,
        of maxAttempts: Int = 1,
        redirects: RedirectRule = .follow
    ) async throws -> (URL, HTTPURLResponse) {
        let request = request.withDefaultUserAgent()
        let date = Date()
        let started = ContinuousClock.now
        let delegate = redirects == .follow ? nil : RedirectDelegate(rule: redirects)
        let context = Context(request: request, category: category ?? self.category, date: date,
                              attempt: attempt, maxAttempts: maxAttempts, recordsBodies: false,
                              recordedJSON: nil, recordsOnlyFailures: false, isDownload: true)
        if let refusal = DemoBoundary.refusal(of: request, session: session) {
            await record(context, duration: 0, error: refusal)
            throw refusal
        }
        let file: URL
        let response: URLResponse
        do {
            (file, response) = try await LiveLaunch.route(session).download(for: request, delegate: delegate)
        } catch {
            if Self.isCancellation(error) {
                await record(context, duration: started.elapsedSeconds, cancelled: true)
                throw CancellationError()
            }
            await record(context, duration: started.elapsedSeconds, error: error)
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: file)
            let error = URLError(.badServerResponse)
            await record(context, duration: started.elapsedSeconds, error: error)
            throw error
        }
        // Only an error answer is read back, to be recorded like any other.
        let errorAnswer = http.statusCode >= 400 ? (try? Data(contentsOf: file)) ?? Data() : Data()
        await record(context, duration: started.elapsedSeconds, response: http, data: errorAnswer)
        return (file, http)
    }

    /// Adds an entry that isn’t a request, e.g. a wait before a retry, a
    /// refused request or the summary of an upload, with this recorder’s
    /// service and connection.
    public func note(
        _ operation: String,
        _ detail: String,
        note: String,
        category: String? = nil,
        duration: TimeInterval? = nil,
        isWarning: Bool = false,
        failed: Bool = false
    ) async {
        guard let log else { return }
        let entry = ActivityLogEntry(
            category: category ?? self.category, operation: operation, detail: detail, duration: duration, note: note,
            failedWithoutStatus: failed, isWarning: isWarning, service: service, connection: connection,
            identifiers: IdentifierMasker.identifiers(inPath: detail) + IdentifierMasker.identifiers(inText: note)
        )
        await log.append(entry)
    }

    static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    // MARK: - Recording

    private struct Context {
        let request: URLRequest
        let category: String
        let date: Date
        let attempt: Int
        let maxAttempts: Int
        let recordsBodies: Bool
        let recordedJSON: RecordedJSONFilter?
        var recordsOnlyFailures = false
        var isDownload = false
        var withholdsContents = false
        var knownSecrets: [String] = []
    }

    private func record(
        _ context: Context,
        duration: TimeInterval,
        response: HTTPURLResponse? = nil,
        data: Data = Data(),
        error: (any Error)? = nil,
        cancelled: Bool = false
    ) async {
        guard let log else { return }
        if context.recordsOnlyFailures {
            let failed = error != nil || (response?.statusCode ?? 0) >= 400
            guard failed, !cancelled else { return }
        }
        let entry = Self.entry(context: context, duration: duration, response: response, data: data,
                               error: error, cancelled: cancelled, service: service, connection: connection)
        await log.append(Self.removing(context.knownSecrets, from: entry))
    }

    private static func entry(
        context: Context,
        duration: TimeInterval,
        response: HTTPURLResponse?,
        data: Data,
        error: (any Error)?,
        cancelled: Bool,
        service: String?,
        connection: String?
    ) -> ActivityLogEntry {
        let request = context.request
        let method = request.httpMethod ?? "GET"
        let url = request.url
        let sensitive = context.withholdsContents
            || (url.map { SensitiveRequests.isSensitive(path: $0.path(percentEncoded: true)) } ?? false)
        let redactedURL = url.map(Redaction.url) ?? ""
        let path = url?.path(percentEncoded: true) ?? ""
        let query = url?.query(percentEncoded: true).map { "?" + Redaction.formFields($0) } ?? ""

        let status = response?.statusCode
        let errorText = error.map { Redaction.text($0.localizedDescription) }
        var note: String?
        if cancelled {
            note = "Canceled"
        } else if let errorText {
            note = errorText
        } else if let status, status >= 400 {
            note = HTTPURLResponse.localizedString(forStatusCode: status).capitalized
        }

        if sensitive {
            var bare = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            bare?.percentEncodedQuery = nil
            return ActivityLogEntry(
                category: context.category, operation: method, detail: path, status: status,
                duration: duration, note: note, failedWithoutStatus: error != nil,
                service: service, connection: connection,
                request: ActivityRequestDetails(url: bare?.string ?? "", attempt: context.attempt,
                                                maxAttempts: context.maxAttempts, error: errorText,
                                                contentsWithheld: true),
                identifiers: IdentifierMasker.identifiers(inPath: path),
                date: context.date
            )
        }

        var identifiers = IdentifierMasker.identifiers(inPath: path + query)
        var bodyNotes = [String]()

        var requestBody: String?
        if let original = request.httpBody, !original.isEmpty {
            if context.recordsBodies, let body = trimmed(original, by: context.recordedJSON) {
                let recorded = recordedBody(body, contentType: request.value(forHTTPHeaderField: "Content-Type"), name: "request")
                requestBody = recorded.text
                if let note = recorded.note { bodyNotes.append(note) }
                if recorded.text != nil { identifiers += IdentifierMasker.identifiers(inBody: body) }
            } else {
                bodyNotes.append(context.recordsBodies ? "Request body not recorded: not JSON." : "Request body not recorded.")
            }
        }

        var responseBody: String?
        var responseHeaders = [HTTPHeader]()
        if let response {
            let headers = response.allHeaderFields.reduce(into: [String: String]()) { result, pair in
                if let key = pair.key as? String { result[key] = "\(pair.value)" }
            }
            responseHeaders = Redaction.headers(headers)
            if context.isDownload && response.statusCode < 400 {
                bodyNotes.append("Downloaded file not recorded.")
            } else if !data.isEmpty {
                if context.recordsBodies || response.statusCode >= 400,
                   let body = trimmed(data, by: context.recordedJSON) {
                    let recorded = recordedBody(body, contentType: response.value(forHTTPHeaderField: "Content-Type"), name: "response",
                                                cleansFreeText: response.statusCode >= 400)
                    responseBody = recorded.text
                    if let note = recorded.note { bodyNotes.append(note) }
                    if recorded.text != nil { identifiers += IdentifierMasker.identifiers(inBody: body) }
                } else {
                    bodyNotes.append(context.recordsBodies || response.statusCode >= 400
                                     ? "Response body not recorded: not JSON." : "Response body not recorded.")
                }
            }
        }

        return ActivityLogEntry(
            category: context.category, operation: method, detail: path + query, status: status,
            duration: duration, note: note, failedWithoutStatus: error != nil,
            service: service, connection: connection,
            request: ActivityRequestDetails(
                url: redactedURL, attempt: context.attempt, maxAttempts: context.maxAttempts,
                requestHeaders: Redaction.headers(request.allHTTPHeaderFields ?? [:]),
                requestBody: requestBody, responseHeaders: responseHeaders, responseBody: responseBody,
                error: errorText, bodyNote: bodyNotes.isEmpty ? nil : bodyNotes.joined(separator: " ")
            ),
            identifiers: IdentifierMasker.unique(identifiers + IdentifierMasker.identifiers(inText: errorText ?? "")),
            date: context.date
        )
    }

    /// The entry with each known secret replaced by the placeholder in every
    /// text it holds.
    static func removing(_ secrets: [String], from entry: ActivityLogEntry) -> ActivityLogEntry {
        let secrets = Redaction.usableKnownSecrets(secrets)
        guard !secrets.isEmpty else { return entry }
        func clean(_ text: String) -> String { Redaction.removing(secrets, from: text) }
        func clean(_ headers: [HTTPHeader]) -> [HTTPHeader] {
            headers.map { HTTPHeader(name: $0.name, value: clean($0.value)) }
        }
        var entry = entry
        entry.detail = clean(entry.detail)
        entry.note = entry.note.map(clean)
        if var request = entry.request {
            request.url = clean(request.url)
            request.requestHeaders = clean(request.requestHeaders)
            request.responseHeaders = clean(request.responseHeaders)
            request.requestBody = request.requestBody.map(clean)
            request.responseBody = request.responseBody.map(clean)
            request.error = request.error.map(clean)
            request.bodyNote = request.bodyNote.map(clean)
            entry.request = request
        }
        return entry
    }

    /// The body as the app’s filter leaves it, for recording only. Without
    /// a filter, or over the recording limit (not recorded anyway), the body
    /// is left as it is. With a filter, a body that isn’t JSON can’t be
    /// trimmed, so it isn’t recorded at all (nil).
    static func trimmed(_ data: Data, by filter: RecordedJSONFilter?) -> Data? {
        guard let filter, data.count <= maximumRecordedBodySize else { return data }
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let shaped = try? JSONSerialization.data(withJSONObject: filter(object), options: [.fragmentsAllowed])
        else { return nil }
        return shaped
    }

    /// - Parameter cleansFreeText: also clean the text as a whole
    ///   (`Redaction.text`), not only by key, as for the on-screen message.
    static func recordedBody(_ data: Data, contentType: String?, name: String,
                             cleansFreeText: Bool = false) -> (text: String?, note: String?) {
        guard data.count <= maximumRecordedBodySize else {
            let size = Int64(data.count).formatted(.byteCount(style: .file))
            return (nil, "Not recorded: the \(name) body is \(size).")
        }
        guard var text = Redaction.body(data, contentType: contentType) else { return (nil, nil) }
        if cleansFreeText { text = Redaction.text(text) }
        return (truncated(text), nil)
    }

    static func truncated(_ text: String) -> String {
        guard text.count > maximumTextLength else { return text }
        return String(text.prefix(maximumTextLength)) + "\n… truncated"
    }
}

/// Trims parsed JSON before it is recorded: gets a dictionary, array or
/// value as `JSONSerialization` reads it, and returns what may be recorded.
public typealias RecordedJSONFilter = @Sendable (Any) -> Any

/// Requests whose contents are never recorded, in every app: they carry a
/// device secret (Checkpoint’s unlock token, erase PIN, FileVault recovery
/// key, lock PIN, Recovery Lock password and LAPS password). Matched on the
/// path, for Jamf Pro directly (`/api/…`) and through the Platform API
/// gateway (`/pro/…`), and on Microsoft Graph (`/v1.0/…`, `/beta/…`): an app
/// upload’s commit (the app’s encryption key), FileVault and BitLocker
/// recovery keys, LAPS passwords. And Apple’s sign-in for Apple Business and
/// Apple School Manager (the signed request, the token).
public nonisolated enum SensitiveRequests {
    // NSRegularExpression: Sendable and safe to share between threads, so
    // the list needs neither a lock nor `nonisolated(unsafe)`.
    private static let patterns: [NSRegularExpression] = [
        #"(?i)/(?:api|pro)/v\d+/mobile-devices/[^/]+/detail/?$"#,
        // (older Jamf Pro’s v1 erase is under `computer-inventory`, singular)
        #"(?i)/(?:api|pro)/v\d+/computers?-inventory/[^/]+/(?:erase|filevault|view-device-lock-pin|view-recovery-lock-password)/?$"#,
        // every computer’s FileVault key at once
        #"(?i)/(?:api|pro)/v\d+/computers-inventory/filevault/?$"#,
        // a LAPS password, its history (earlier passwords and who viewed
        // them) and its audit, which carries each password with its views
        #"(?i)/(?:api|pro)/v\d+/local-admin-password/.+/(?:password|history|audit)/?$"#,
        // MDM commands: a lock or wipe PIN, an unlock token
        #"(?i)/(?:api|pro)/v\d+/mdm/commands/?$"#,
        #"(?i)/(?:api|pro)/v\d+/mobile-devices/[^/]+/erase/?$"#,
        // the GSX connection holds its token and keystore password, the SSO
        // certificate its keystore, the SMTP server’s settings its credentials
        #"(?i)/(?:api|pro)/v\d+/gsx-connection/?$"#,
        #"(?i)/(?:api|pro)/v\d+/sso/cert/?$"#,
        #"(?i)/(?:api|pro)/v\d+/smtp-server/?$"#,
        // Security Cloud names UEM Connect credentials, activation profile
        // codes and gateway contacts; Remote Assist names admins and their
        // comments; Jamf Protect’s history names people and their notes
        #"(?i)/securitycloud/"#,
        #"(?i)/(?:api|pro)/v\d+/jamf-remote-assist/"#,
        #"(?i)/(?:api|pro)/v\d+/jamf-protect/history/?$"#,
        // the Platform API’s sign-in, which carries the client secret
        #"(?i)^(?:https?://[^/]+)?/auth/token/?$"#,
        // Classic commands can carry a passcode
        #"(?i)/(?:JSSResource|proclassic)/(?:computercommands|mobiledevicecommands)/"#,
        // a policy’s scripts carry parameters that can hold secrets; a
        // configuration profile’s payloads can hold passwords and certificates
        #"(?i)/(?:JSSResource|proclassic)/policies/"#,
        #"(?i)/(?:JSSResource|proclassic)/(?:osx|mobiledevice)configurationprofiles/"#,
        // Microsoft Graph: an app upload’s commit carries the app’s
        // encryption key; FileVault and BitLocker recovery keys; LAPS passwords
        #"(?i)/(?:v1\.0|beta)/deviceAppManagement/mobileApps/[^/]+/(?:[^/]+/)?contentVersions/[^/]+/files/[^/]+/commit/?$"#,
        #"(?i)/(?:v1\.0|beta)/deviceManagement/managedDevices/[^/]+/getFileVaultKey/?$"#,
        #"(?i)/(?:v1\.0|beta)/informationProtection/bitlocker/recoveryKeys/[^/]+/?$"#,
        #"(?i)/(?:v1\.0|beta)/(?:directory/)?deviceLocalCredentials/[^/]+/?$"#,
        // Apple Business and Apple School Manager’s sign-in: the request
        // carries the signed client assertion, the answer the token
        #"(?i)^/auth/oauth2/v2/token/?$"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    public static func isSensitive(path: String) -> Bool {
        let range = NSRange(path.startIndex..., in: path)
        return patterns.contains { $0.firstMatch(in: path, range: range) != nil }
    }
}

/// What a client does when the server redirects.
public nonisolated enum RedirectRule: Sendable, Hashable {
    /// Follow every redirect (URLSession’s default).
    case follow
    /// Follow only to HTTPS on the same host and port, so credentials never
    /// go elsewhere (Jamf Deployer).
    case sameHostHTTPSOnly
    /// Never follow; the redirect itself comes back as the answer (JamfMigrator).
    case refuse

    public func allows(from original: URL?, to target: URL?) -> Bool {
        switch self {
        case .follow:
            return true
        case .refuse:
            return false
        case .sameHostHTTPSOnly:
            guard let original, let target, target.scheme?.lowercased() == "https",
                  let from = original.host()?.lowercased(), from == target.host()?.lowercased() else { return false }
            // no port is HTTPS’s own, so https://host and https://host:443 are the same
            return (original.port ?? 443) == (target.port ?? 443)
        }
    }
}

/// Asks before every redirect of one request whether to follow it.
final class RedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let allows: @Sendable (_ original: URL?, _ target: URL?) -> Bool

    init(rule: RedirectRule) {
        allows = { rule.allows(from: $0, to: $1) }
    }

    init(allows: @escaping @Sendable (_ original: URL?, _ target: URL?) -> Bool) {
        self.allows = allows
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        allows(task.originalRequest?.url, request.url) ? request : nil
    }
}

extension ContinuousClock.Instant {
    nonisolated var elapsedSeconds: TimeInterval {
        let elapsed = ContinuousClock.now - self
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }
}

/// Whether a write left the Mac (1.17.0): what a sender needs to know when a
/// request ends without an answer. Set as a task-local around the sending
/// code; the recorder notes each request `matches` accepts when it is handed
/// to the session, and when it ends with an answer or an error other than a
/// cancellation. A request canceled in flight stays `inFlight`: the server
/// may have received it.
nonisolated final class RequestDispatch: @unchecked Sendable {
    @TaskLocal static var current: RequestDispatch?

    private let lock = NSLock()
    private let matches: @Sendable (URLRequest) -> Bool
    private var startedCount = 0
    private var openCount = 0

    init(matching matches: @escaping @Sendable (URLRequest) -> Bool) {
        self.matches = matches
    }

    /// A matching request was handed to the session at least once.
    var started: Bool { lock.withLock { startedCount > 0 } }
    /// A matching request was handed to the session and never ended with an
    /// answer or an error (canceled in flight).
    var inFlight: Bool { lock.withLock { openCount > 0 } }

    func began(_ request: URLRequest) {
        guard matches(request) else { return }
        lock.withLock { startedCount += 1; openCount += 1 }
    }

    func ended(_ request: URLRequest) {
        guard matches(request) else { return }
        lock.withLock { openCount = max(0, openCount - 1) }
    }

    /// Starts afresh, for the next group of a command.
    func reset() { lock.withLock { startedCount = 0; openCount = 0 } }

    /// Connection failures that mean the request never reached the server
    /// (Apple Business’s rule since 1.17.0, shared by every product in 2.1.0).
    /// Also a secure connection that was never set up (a refused or untrusted
    /// certificate, a failed handshake) or a request the system refused to
    /// send: nothing went to the server.
    static let notReachedCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
        .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
        .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
        .clientCertificateRejected, .clientCertificateRequired,
        .appTransportSecurityRequiresSecureConnection, .badURL, .unsupportedURL,
    ]

    /// Why a write that was started may still have been carried out (2.1.0):
    /// "HTTP 504" for a 5xx answer, or the connection error’s text when the
    /// connection ended without an answer for another reason than never
    /// reaching the server (a timeout, a dropped connection). Nil when no
    /// matching request was started, or the error says it wasn’t done (a 4xx,
    /// a refusal before sending, a server that couldn’t be reached).
    func unconfirmedDetail(after error: any Error) -> String? {
        guard started else { return nil }
        return Self.unconfirmedDetail(of: error)
    }

    static func unconfirmedDetail(of error: any Error) -> String? {
        let status: Int?
        let transport: (path: String, code: URLError.Code, message: String)?
        switch error {
        case let error as JamfPlatform.APIError:
            switch error.kind {
            case let .status(code, _, _, _, _): (status, transport) = (code, nil)
            case let .transport(_, path, code, message): (status, transport) = (nil, (path, code, message))
            default: return nil
            }
        case let error as JamfSchool.APIError:
            switch error.kind {
            case let .status(code, _, _, _, _): (status, transport) = (code, nil)
            case let .transport(_, path, code, message): (status, transport) = (nil, (path, code, message))
            default: return nil
            }
        case let error as Graph.APIError:
            switch error.kind {
            case let .status(code, _, _, _, _): (status, transport) = (code, nil)
            case let .transport(_, path, code, message): (status, transport) = (nil, (path, code, message))
            default: return nil
            }
        case let error as HTTPError:
            switch error {
            case let .status(response, _, _, duringSignIn) where !duringSignIn: (status, transport) = (response.status, nil)
            case let .transport(_, path, code, message): (status, transport) = (nil, (path, code, message))
            default: return nil
            }
        case let error as URLError:
            (status, transport) = (nil, (error.failingURL?.path ?? "", error.code, error.localizedDescription))
        default:
            return nil
        }
        if let status { return (500..<600).contains(status) ? "HTTP \(status)" : nil }
        guard let transport, !notReachedCodes.contains(transport.code), transport.code != .cancelled else { return nil }
        // the sign-in after a 401 found no answer: the command’s own request
        // was refused, and the next one was never sent
        if transport.path.split(separator: "?").first?.lowercased().hasSuffix("token") == true { return nil }
        return transport.message.isEmpty ? "no answer" : transport.message
    }
}
