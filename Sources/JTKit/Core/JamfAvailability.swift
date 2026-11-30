import Foundation
import os

/// One shared “Jamf is unavailable” state per connection, for the clients
/// given it with `HTTPClient.useAvailability(_:)`; a client without one
/// retries as it always did. After a 503 or a maintenance page, new reads
/// are held back: 30 seconds the first time, then 60, 120 and 180 seconds
/// while the tenant keeps answering that way. When the hold ends, one read
/// goes out as the probe; the others stay held until it has answered. Any
/// real answer, a 2xx or a 4xx, opens the gate.
public nonisolated final class JamfAvailability: Sendable {
    /// What the app shows: whether reads are held and until when.
    public struct Snapshot: Hashable, Sendable {
        public var holdUntil: Date?
        /// How many 503s in a row, which sets the next hold.
        public var outages: Int
        /// A probe is out; the rest wait for its answer.
        public var isProbing: Bool

        public var isUnavailable: Bool { holdUntil != nil }

        public init(holdUntil: Date? = nil, outages: Int = 0, isProbing: Bool = false) {
            self.holdUntil = holdUntil
            self.outages = outages
            self.isProbing = isProbing
        }
    }

    public enum Admission: Hashable, Sendable {
        case proceed
        /// Sent as the one probe after a hold; `probeEnded()` must follow, however it ends.
        case probe
        /// Not sent: the tenant is held unavailable until then.
        case held(until: Date)
    }

    /// The hold after the first 503, then after each one that follows.
    public static let holdBacks: [TimeInterval] = [30, 60, 120, 180]

    /// Everything that changes, behind one lock.
    private struct State: Sendable {
        var holdUntil: Date?
        var outages = 0
        var probing = false
        var observer: (@Sendable (Snapshot) -> Void)?

        var snapshot: Snapshot { Snapshot(holdUntil: holdUntil, outages: outages, isProbing: probing) }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var snapshot: Snapshot {
        state.withLock { $0.snapshot }
    }

    /// Called after every change, off the main actor.
    public func onChange(_ observer: @escaping @Sendable (Snapshot) -> Void) {
        state.withLock { $0.observer = observer }
    }

    /// Whether a read may go out now. During a hold nothing goes; when the
    /// hold has ended the first read becomes the probe and the rest keep
    /// waiting until the probe has answered.
    public func admit(now: Date = Date()) -> Admission {
        state.withLock { state in
            guard let holdUntil = state.holdUntil else { return .proceed }
            if now < holdUntil { return .held(until: holdUntil) }
            if state.probing { return .held(until: holdUntil.addingTimeInterval(5)) }
            state.probing = true
            return .probe
        }
    }

    /// A 503 or a maintenance page: hold new reads back, longer each time.
    public func noteUnavailable(now: Date = Date()) {
        let (snapshot, observer) = state.withLock { state -> (Snapshot, (@Sendable (Snapshot) -> Void)?) in
            state.outages += 1
            state.probing = false
            state.holdUntil = now.addingTimeInterval(Self.holdBacks[min(state.outages, Self.holdBacks.count) - 1])
            return (state.snapshot, state.observer)
        }
        observer?(snapshot)
    }

    /// The probe ended without an answer that settles anything (a dropped
    /// connection, a cancellation, a token error, repeated 429s): the next
    /// read becomes the probe instead of waiting for one that is gone.
    public func probeEnded() {
        let (changed, observer) = state.withLock { state -> (Snapshot?, (@Sendable (Snapshot) -> Void)?) in
            guard state.probing else { return (nil, nil) }
            state.probing = false
            return (state.snapshot, state.observer)
        }
        if let changed { observer?(changed) }
    }

    /// Any real answer from the tenant, good or bad: the hold ends.
    public func noteAnswered() {
        let (changed, observer) = state.withLock { state -> (Snapshot?, (@Sendable (Snapshot) -> Void)?) in
            guard state.holdUntil != nil || state.outages > 0 || state.probing else { return (nil, nil) }
            state.holdUntil = nil
            state.outages = 0
            state.probing = false
            return (Snapshot(), state.observer)
        }
        if let changed { observer?(changed) }
    }

    /// Whether a 503 is Declaration Reporting’s throttle (`ddm/report/…`
    /// answers 503 when its bulkhead limit is reached): a busy answer for
    /// that read, thrown at once, that doesn’t change the connection’s availability.
    public static func isThrottle(path: String, status: Int) -> Bool {
        guard status == 503 else { return false }
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return trimmed.lowercased().hasPrefix("ddm/report/")
    }

    /// Whether an answer is Jamf’s maintenance page or a 503: a 503, or a
    /// web page (`isWebPage`) on any server error.
    public static func isUnavailableAnswer(status: Int, contentType: String?, body: Data) -> Bool {
        if status == 503 { return true }
        guard (500..<600).contains(status) else { return false }
        return isWebPage(contentType: contentType, body: body)
    }

    /// Whether a body is a web page: by its content type, or by its first character.
    public static func isWebPage(contentType: String?, body: Data) -> Bool {
        if contentType?.lowercased().contains("text/html") == true { return true }
        let head = String(decoding: body.prefix(64), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return head.hasPrefix("<")
    }
}

/// A read held back while Jamf is unavailable (`JamfAvailability`): nothing was sent.
public nonisolated struct JamfUnavailable: LocalizedError, Hashable, Sendable {
    public let until: Date

    public init(until: Date) { self.until = until }

    public var errorDescription: String? {
        "Jamf is temporarily unavailable. The next try is at \(until.formatted(date: .omitted, time: .shortened))."
    }
}
