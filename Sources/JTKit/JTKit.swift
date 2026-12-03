import Foundation

/// JTKit: shared code for Jordy Thery’s Mac admin apps.
///
/// See ROADMAP.md for the plan.
public enum JTKit {
    /// Version of this package. Keep in sync with the git tag.
    public static let version = "1.15.1"

    /// The User-Agent of every request JTKit makes unless the request sets
    /// its own, in the form Jamf’s application header guidelines ask for:
    /// "<product_name>/<product_version> <comment>". The product is the
    /// app’s bundle name, percent-encoded (a User-Agent product can’t
    /// contain spaces), and its version; the comment names JTKit and its
    /// version, e.g. "Serial%20Number%20Reader/1.7.2 JTKit/1.15.0".
    static let userAgent: String = userAgent(info: Bundle.main.infoDictionary ?? [:])

    static func userAgent(info: [String: Any], processName: String = ProcessInfo.processInfo.processName) -> String {
        let bundleName = (info["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = bundleName.isEmpty ? processName : bundleName
        let version = (info["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "\(productToken(name.isEmpty ? "JTKit" : name))/\(productToken(version.isEmpty ? "0" : version)) JTKit/\(JTKit.version)"
    }

    /// The text as an HTTP token (RFC 9110): letters, digits and
    /// !#$&'*+-.^_`|~ stay, everything else (spaces, slashes, a percent
    /// sign, letters outside ASCII) is percent-encoded as UTF-8.
    static func productToken(_ text: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$&'*+-.^_`|~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}

extension URLRequest {
    /// The request with JTKit’s User-Agent, unless it already has one.
    nonisolated func withDefaultUserAgent() -> URLRequest {
        guard value(forHTTPHeaderField: "User-Agent") == nil else { return self }
        var request = self
        request.setValue(JTKit.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }
}
