import Foundation

/// Parses what the user typed or pasted into the "URL" field of the add-server form.
///
/// `https://alice:s3cret@monitor.example.com/nagios/` becomes
/// base URL `https://monitor.example.com`, username `alice`, password `s3cret`.
public struct ParsedServerURL: Equatable, Sendable {
    /// URL with credentials and fragment removed. For a monitoring system also its query and any
    /// `/nagios...` suffix.
    public var baseURL: URL
    public var username: String?
    public var password: String?
}

public enum ServerURLParser {
    /// `keepPath` keeps the path and query, for a URL that is itself the thing to check. `allowFile` also takes a
    /// `file://` URL, for a feed file.
    public static func parse(_ input: String, keepPath: Bool = false, allowFile: Bool = false) -> ParsedServerURL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if allowFile, text.lowercased().hasPrefix("file://") {
            guard let url = URL(string: text), url.isFileURL, !url.path(percentEncoded: false).isEmpty,
                  url.path(percentEncoded: false) != "/" else { return nil }
            return ParsedServerURL(baseURL: url, username: nil, password: nil)
        }
        if !text.contains("://") {
            text = "https://" + text
        }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty
        else { return nil }

        // `user` / `password` return percent-decoded values.
        let username = components.user.flatMap { $0.isEmpty ? nil : $0 }
        let password = components.password.flatMap { $0.isEmpty ? nil : $0 }

        components.scheme = scheme
        components.user = nil
        components.password = nil
        components.fragment = nil
        if !keepPath {
            components.query = nil
            components.path = stripNagiosSuffix(components.path)
        }

        guard let baseURL = components.url else { return nil }
        return ParsedServerURL(baseURL: baseURL, username: username, password: password)
    }

    /// What the URL field means for `kind`: the base URL of a monitoring system, the URL to check, or a feed.
    public static func parse(_ input: String, kind: BackendKind) -> ParsedServerURL? {
        if kind == .icinga { return parseIcingaWeb(input) }
        guard kind == .icingaAPI else {
            return parse(input, keepPath: !kind.urlIsMonitoringSystem, allowFile: kind == .feed)
        }
        // Icinga's API has a port of its own (5665): without one typed, that is meant, as Icinga Web on the usual port
        // has no API. A pasted API or Icinga Web link is cut back at /v1 or /icingaweb2.
        guard let parsed = parse(input), var components = URLComponents(url: parsed.baseURL, resolvingAgainstBaseURL: false)
        else { return nil }
        var segments = components.path.split(separator: "/", omittingEmptySubsequences: true)
        if let idx = segments.firstIndex(where: { $0 == "v1" || $0 == "icingaweb2" }) { segments = Array(segments[..<idx]) }
        components.path = segments.isEmpty ? "" : "/" + segments.joined(separator: "/")
        if components.port == nil, !hasExplicitPort(input) { components.port = 5665 }
        guard let url = components.url else { return nil }
        return ParsedServerURL(baseURL: url, username: parsed.username, password: parsed.password)
    }

    /// Icinga Web: the address up to and including `/icingaweb2`, or, for Icinga Web at the root of its host, up to
    /// the first of its own pages (`/icingadb`, `/dashboard`, ...). A pasted link to any page then just works.
    private static func parseIcingaWeb(_ input: String) -> ParsedServerURL? {
        guard let parsed = parse(input), var components = URLComponents(url: parsed.baseURL, resolvingAgainstBaseURL: false)
        else { return nil }
        var segments = components.path.split(separator: "/", omittingEmptySubsequences: true)
        if let idx = segments.firstIndex(of: "icingaweb2") {
            segments = Array(segments[...idx])
        } else if let idx = segments.firstIndex(where: { ["icingadb", "dashboard", "monitoring", "authentication"].contains($0) }) {
            segments = Array(segments[..<idx])
        }
        components.path = segments.isEmpty ? "" : "/" + segments.joined(separator: "/")
        guard let url = components.url else { return nil }
        return ParsedServerURL(baseURL: url, username: parsed.username, password: parsed.password)
    }

    /// Whether the authority in `input` has a port, also the scheme's default one (`https://x:443`), which
    /// URLComponents keeps but this makes explicit.
    private static func hasExplicitPort(_ input: String) -> Bool {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        let authority = text.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        let hostPort = authority.split(separator: "@").last ?? authority[...]
        return hostPort.range(of: #":\d+$"#, options: .regularExpression) != nil
    }

    /// Users will often paste a link to the Nagios UI itself (`/nagios/`, `/nagios/cgi-bin/status.cgi`, ...).
    /// We append `/nagios/cgi-bin/statusjson.cgi` ourselves, so cut the path at `/nagios`.
    static func stripNagiosSuffix(_ path: String) -> String {
        var segments = path.split(separator: "/", omittingEmptySubsequences: true)
        if let idx = segments.firstIndex(of: "nagios") {
            segments = Array(segments[..<idx])
        }
        return segments.isEmpty ? "" : "/" + segments.joined(separator: "/")
    }
}
