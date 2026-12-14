import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum IcingaWebError: LocalizedError, Equatable {
    case invalidResponse
    case httpStatus(Int)
    case unauthorized
    /// Icinga Web refused the request with this status and explanation.
    case refused(Int, String)
    case notIcingaWeb
    case unknownHost(String)
    case transport(String)
    case redirect
    case empty

    public var errorDescription: String? {
        switch self {
        case .invalidResponse: "The server returned an invalid response."
        case .httpStatus(404): "Icinga Web's Icinga DB pages were not found (HTTP 404). Enter the address of Icinga Web, such as https://icinga.example.com/icingaweb2."
        case .httpStatus(let code): "The server returned HTTP \(code)."
        case .unauthorized: "Authentication failed. Check your Icinga Web username and password."
        case .refused(let code, let message): "Icinga Web refused the request (\(code)): \(message)"
        case .notIcingaWeb: "The response was not an answer of Icinga Web's Icinga DB module."
        case .unknownHost(let name): "Icinga doesn't know the host '\(name)', or this login may not see it."
        case .transport(let message): message
        case .redirect: "The server redirected the request, for example to Icinga Web's login page. Polly signs in with HTTP Basic authentication and doesn't follow redirects, so your password stays with this server."
        case .empty: "Icinga Web returned no hosts or services. This login may not be allowed to see any."
        }
    }
}

/// Reads Icinga 2 through Icinga Web 2 and its icingadb module (`<url>/icingadb/...`), with the user's own login, so
/// Polly shows what Icinga Web shows that user. The list pages answer JSON to `Accept: application/json`; see
/// doc/icinga-protocol.md. Commands go through the same pages as in Icinga Web's own forms (doc/09-Automation.md).
public struct IcingaWebClient: MonitorBackend {
    /// Icinga Web's address, e.g. `https://icinga.example.com/icingaweb2`.
    public var baseURL: URL
    public var username: String
    public var password: String?
    /// When set, `password` is sent as this header instead of Basic authentication.
    public var authHeader: String?
    public var session: URLSession
    public var verifyTLS = true
    public var wireLog: WireLog?

    public init(baseURL: URL, username: String, password: String?, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.session = session
    }

    public init(server: NagiosServer, password: String?, session: URLSession = .shared) {
        self.init(baseURL: server.baseURL, username: server.username, password: password, session: session)
        authHeader = server.authHeader
    }

    public var capabilities: BackendCapabilities { BackendKind.icinga.capabilities }

    /// Connectivity check: the tactical overview, which is small and needs the same permission as polling.
    public func testConnection() async throws {
        let (data, response) = try await send(request("tactical"))
        _ = try Self.tactical(from: data, statusCode: response.statusCode)
    }

    public func fetchHostNames() async throws -> Set<String> {
        // `columns` other than the page's default limits the answer to those fields.
        let (data, response) = try await send(request("hosts", columns: "host.name"))
        return Set(try Self.decode([IcingaWebName].self, from: data, statusCode: response.statusCode).map(\.name))
    }

    public func fetchStatus() async throws -> ServerStatus {
        // A task group as in NagiosClient: async let crashed when a server refused the connection mid-flight.
        enum Part: Sendable { case tactical(IcingaWebTactical), hosts([ServiceProblem]), services([ServiceProblem]) }
        var tactical = IcingaWebTactical(), hostProblems: [ServiceProblem] = [], serviceProblems: [ServiceProblem] = []
        try await withThrowingTaskGroup(of: Part.self) { group in
            group.addTask {
                let (data, response) = try await send(request("tactical"))
                return .tactical(try Self.tactical(from: data, statusCode: response.statusCode))
            }
            group.addTask { .hosts(IcingaWebObject.hostProblems(try await objects("hosts", filter: [("host.state.is_problem", "y")]))) }
            group.addTask {
                .services(IcingaWebObject.serviceProblems(try await objects("services", filter: [("service.state.is_problem", "y")])))
            }
            // As in NagiosClient: let every request finish before throwing.
            var firstError: (any Error)?
            while let result = await group.nextResult() {
                switch result {
                case .success(.tactical(let value)): tactical = value
                case .success(.hosts(let value)): hostProblems = value
                case .success(.services(let value)): serviceProblems = value
                case .failure(let error): firstError = firstError ?? error
                }
            }
            if let firstError { throw firstError }
        }
        return try Self.status(tactical: tactical, hostProblems: hostProblems, serviceProblems: serviceProblems, fetchedAt: Date())
    }

    /// The counts from the tactical overview. It doesn't tell down from unreachable, so those come from the hosts.
    static func status(tactical: IcingaWebTactical, hostProblems: [ServiceProblem], serviceProblems: [ServiceProblem],
                       fetchedAt: Date) throws -> ServerStatus {
        let hosts = HostCounts(up: tactical.hostsUp, down: hostProblems.filter { $0.hostState == .down }.count,
                               unreachable: hostProblems.filter { $0.hostState == .unreachable }.count,
                               pending: tactical.hostsPending)
        let services = ServiceCounts(ok: tactical.servicesOK, warning: tactical.servicesWarning, critical: tactical.servicesCritical,
                                     unknown: tactical.servicesUnknown, pending: tactical.servicesPending)
        // Like Nagios: nothing at all to see must not look healthy.
        if hosts.up + hosts.down + hosts.unreachable + hosts.pending + tactical.hostsDown + services.ok + services.warning
            + services.critical + services.unknown + services.pending == 0 {
            throw IcingaWebError.empty
        }
        return ServerStatus(hosts: hosts, services: services, problems: hostProblems + serviceProblems, fetchedAt: fetchedAt)
    }

    /// The host and every service on it, whatever their state.
    public func fetchHost(_ name: String) async throws -> HostDetail {
        // One after the other, not with async let (see fetchStatus).
        let hosts = try await objects("hosts", filter: [("host.name", name)])
        let services = try await objects("services", filter: [("host.name", name)])
        guard let host = hosts.first else { throw IcingaWebError.unknownHost(name) }
        return HostDetail(name: name, host: host.check(named: ""),
                          services: services.map { $0.check(named: $0.name) }.sorted { $0.name < $1.name }, fetchedAt: Date())
    }

    /// Every host and every service, whatever their state.
    public func fetchAllHosts() async throws -> [HostDetail] {
        let hosts = try await objects("hosts")
        let services = try await objects("services")
        let fetchedAt = Date()
        let byHost = Dictionary(grouping: services) { $0.hostName ?? "" }
        return hosts.map { host in
            HostDetail(name: host.name, host: host.check(named: ""),
                       services: (byHost[host.name] ?? []).map { $0.check(named: $0.name) }.sorted { $0.name < $1.name },
                       fetchedAt: fetchedAt)
        }
        .sorted { $0.name < $1.name }
    }

    // MARK: - Links and commands

    /// The check's page in Icinga Web: the service, or the host for a host problem or a host row.
    public func checkURL(for problem: ServiceProblem) throws -> URL {
        let (route, filter) = Self.target(problem)
        var components = URLComponents(url: baseURL.appending(path: "icingadb/\(route)"), resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = Self.query(filter)
        guard let url = components?.url else { throw BackendError("Could not build the Icinga Web URL for this check.") }
        return url
    }

    /// Nothing is fetched: Icinga Web needs no form token for API requests, and the defaults are Polly's own.
    public func prepareCommand(_ kind: CommandKind, for problem: ServiceProblem) async throws -> any PreparedCommand {
        try await prepareCommand(kind, for: [problem])
    }

    public func prepareCommand(_ kind: CommandKind, for problems: [ServiceProblem]) async throws -> any PreparedCommand {
        guard !problems.isEmpty else { throw BackendError("There is nothing to send the command for.") }
        let now = Date()
        var options: CommandOptions = [.authorIsLogin]
        if kind == .downtime {
            options.insert(.hostScope)
            if problems.contains(where: \.canAcknowledge) { options.insert(.alsoAcknowledge) }
        }
        let defaults = CommandInput(author: username, start: IcingaWebTime.local(now), end: IcingaWebTime.local(now.addingTimeInterval(3600)),
                                    notify: false, alsoAcknowledge: options.contains(.alsoAcknowledge))
        return IcingaWebCommand(kind: kind, problems: problems, defaults: defaults, options: options, client: self)
    }

    /// check-now: the check runs at once, forced. Sent once, never retried.
    public func recheck(_ problem: ServiceProblem) async throws {
        try await submit("check-now", for: problem, fields: [])
    }

    /// The detail route and its filter for a problem: a service, or the host itself.
    static func target(_ problem: ServiceProblem) -> (route: String, filter: [(String, String)]) {
        problem.isHostCheck ? ("host", [("name", problem.host)]) : ("service", [("name", problem.service), ("host.name", problem.host)])
    }

    /// `POST <url>/icingadb/host|service/<action>?name=...`, with `fields` as multipart form data.
    func commandRequest(_ action: String, for problem: ServiceProblem, fields: [(String, String)]) throws -> URLRequest {
        let (route, filter) = Self.target(problem)
        var request = try request("\(route)/\(action)", filter: filter)
        request.httpMethod = "POST"
        let boundary = "polly-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = ""
        for (name, value) in fields {
            body += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
        }
        body += "--\(boundary)--\r\n"
        request.httpBody = Data(body.utf8)
        return request
    }

    /// Sends one command once and checks Icinga Web's confirmation.
    func submit(_ action: String, for problem: ServiceProblem, fields: [(String, String)]) async throws {
        let (data, response) = try await send(try commandRequest(action, for: problem, fields: fields))
        try Self.validateCommand(data: data, statusCode: response.statusCode)
    }

    /// HTTP 200 isn't success on its own: when Icinga itself refuses the command, Icinga Web still answers 200 and
    /// "success", with an error item instead of a success item (CommandForm.php).
    static func validateCommand(data: Data, statusCode: Int) throws {
        if statusCode == 401 { throw IcingaWebError.unauthorized }
        struct Item: Decodable { var type: String?; var message: String? }
        if statusCode == 422 {
            struct Fail: Decodable { var data: [String: [String]] }
            if let fail = try? JSONDecoder().decode(Fail.self, from: data) {
                let messages = fail.data.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }
                    .map { "\($0.key): \($0.value.joined(separator: " "))" }
                throw BackendError("Icinga Web refused the form: \(messages.joined(separator: "; "))")
            }
        }
        guard statusCode == 200 else {
            if let body = try? JSONDecoder().decode(IcingaWebErrorBody.self, from: data), let message = body.message {
                throw IcingaWebError.refused(statusCode, message)
            }
            throw IcingaWebError.httpStatus(statusCode)
        }
        struct Answer: Decodable { var status: String; var data: [Item]? }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data), answer.status == "success" else {
            throw BackendError("Icinga Web did not confirm the command.")
        }
        if let error = answer.data?.first(where: { $0.type == "error" }) {
            throw BackendError("Icinga refused the command: \(error.message ?? "no reason given")")
        }
        guard answer.data?.contains(where: { $0.type == "success" }) == true else {
            throw BackendError("Icinga Web did not confirm the command.")
        }
    }

    // MARK: - Request plumbing

    private func objects(_ route: String, filter: [(String, String)] = []) async throws -> [IcingaWebObject] {
        let (data, response) = try await send(request(route, filter: filter))
        return try Self.objects(from: data, statusCode: response.statusCode)
    }

    /// `<url>/icingadb/<route>?<filter>`. Every query parameter that Icinga Web doesn't use itself is a filter, so
    /// nothing else is added; the values are encoded strictly, as `&`, `|` and parentheses mean something in a filter.
    func request(_ route: String, filter: [(String, String)] = [], columns: String? = nil) throws -> URLRequest {
        var components = URLComponents(url: baseURL.appending(path: "icingadb/\(route)"), resolvingAgainstBaseURL: false)
        let parameters = filter + (columns.map { [("columns", $0)] } ?? [])
        if !parameters.isEmpty { components?.percentEncodedQuery = Self.query(parameters) }
        guard let url = components?.url else { throw BackendError("Could not build the Icinga Web URL for this server.") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        // Exactly this value: Icinga Web compares the whole header to decide on JSON.
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        SourceCredentials(username: authHeader == nil ? username : "", password: password, headerName: authHeader)
            .apply(to: &request)
        return request
    }

    private static func query(_ parameters: [(String, String)]) -> String {
        parameters.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }

    private static func encode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// The only way requests leave this client: refuses redirects and records the exchange in `wireLog`.
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            #if canImport(FoundationNetworking)
            let session = URLSession(configuration: session.configuration, delegate: RedirectRefuser(), delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            #endif
            (data, response) = try await session.data(for: request, delegate: RedirectRefuser(trustsAnyCertificate: !verifyTLS))
        } catch {
            wireLog?.record(request: request, status: nil, body: nil, error: error.localizedDescription)
            throw IcingaWebError.transport(error.localizedDescription)
        }
        let http = response as? HTTPURLResponse
        wireLog?.record(request: request, status: http?.statusCode, body: data, error: nil)
        guard let http else { throw IcingaWebError.invalidResponse }
        if (300..<400).contains(http.statusCode) { throw IcingaWebError.redirect }
        return (data, http)
    }

    static func objects(from data: Data, statusCode: Int) throws -> [IcingaWebObject] {
        try decode([IcingaWebObject].self, from: data, statusCode: statusCode)
    }

    static func tactical(from data: Data, statusCode: Int) throws -> IcingaWebTactical {
        let rows = try decode([IcingaWebTactical].self, from: data, statusCode: statusCode)
        // Two rows of a UNION: the host half and the service half, each with the other's columns null.
        guard rows.contains(where: { $0.type == "host_state" }), rows.contains(where: { $0.type == "service_state" }) else {
            throw IcingaWebError.notIcingaWeb
        }
        return rows.reduce(IcingaWebTactical()) { $0.adding($1) }
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data, statusCode: Int) throws -> T {
        if statusCode == 401 { throw IcingaWebError.unauthorized }
        guard statusCode == 200 else {
            if let body = try? JSONDecoder().decode(IcingaWebErrorBody.self, from: data), let message = body.message {
                throw IcingaWebError.refused(statusCode, message)
            }
            throw IcingaWebError.httpStatus(statusCode)
        }
        // Icinga Web sends 200 before it reads the rows, so a failure halfway shows only as a body that isn't JSON.
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw IcingaWebError.notIcingaWeb
        }
    }
}

/// `{"status": "error", "message": "..."}`, what Icinga Web answers an API request it refuses.
struct IcingaWebErrorBody: Decodable {
    var status: String?
    var message: String?
}

struct IcingaWebName: Decodable, Sendable {
    var name: String
}

/// A number Icinga Web sends as a JSON number, or as a string where it comes from an SQL `SUM()`.
private struct LooseInt: Decodable {
    var value: Int?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { value = nil }
        else if let int = try? c.decode(Int.self) { value = int }
        else if let double = try? c.decode(Double.self) { value = Int(double) }
        else if let text = try? c.decode(String.self) { value = Int(text) }
        else { value = nil }
    }
}

/// A flag: true/false, or "y"/"n" for a column Icinga Web doesn't convert.
private struct LooseBool: Decodable {
    var value: Bool?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { value = nil }
        else if let bool = try? c.decode(Bool.self) { value = bool }
        else if let text = try? c.decode(String.self) { value = text == "y" || text == "1" }
        else if let int = try? c.decode(Int.self) { value = int != 0 }
        else { value = nil }
    }
}

private extension KeyedDecodingContainer {
    func int(_ key: Key) -> Int? { (try? decodeIfPresent(LooseInt.self, forKey: key))??.value }
    func bool(_ key: Key) -> Bool? { (try? decodeIfPresent(LooseBool.self, forKey: key))??.value }
    func string(_ key: Key) -> String? { (try? decodeIfPresent(String.self, forKey: key)) ?? nil }

    /// `2026-12-14T09:31:05.123+00:00`, with or without the milliseconds.
    func date(_ key: Key) -> Date? {
        guard let text = string(key) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

/// `icingadb/tactical`, summed over its rows.
struct IcingaWebTactical: Decodable, Sendable {
    var type: String?
    var hostsUp = 0, hostsDown = 0, hostsPending = 0
    var servicesOK = 0, servicesWarning = 0, servicesCritical = 0, servicesUnknown = 0, servicesPending = 0

    init() {}

    private struct Key: CodingKey {
        var stringValue: String
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func n(_ name: String) -> Int { c.int(Key(name)) ?? 0 }
        type = c.string(Key("type"))
        hostsUp = n("hosts_up")
        hostsDown = n("hosts_down_handled") + n("hosts_down_unhandled")
        hostsPending = n("hosts_pending")
        servicesOK = n("services_ok")
        servicesWarning = n("services_warning_handled") + n("services_warning_unhandled")
        servicesCritical = n("services_critical_handled") + n("services_critical_unhandled")
        servicesUnknown = n("services_unknown_handled") + n("services_unknown_unhandled")
        servicesPending = n("services_pending")
    }

    func adding(_ other: IcingaWebTactical) -> IcingaWebTactical {
        var sum = self
        sum.hostsUp += other.hostsUp
        sum.hostsDown += other.hostsDown
        sum.hostsPending += other.hostsPending
        sum.servicesOK += other.servicesOK
        sum.servicesWarning += other.servicesWarning
        sum.servicesCritical += other.servicesCritical
        sum.servicesUnknown += other.servicesUnknown
        sum.servicesPending += other.servicesPending
        return sum
    }
}

/// A host or a service row of `icingadb/hosts` or `icingadb/services`, with its nested `state` (and for a service its
/// `host`).
struct IcingaWebObject: Decodable, Sendable {
    /// The object's name (not its display name): what links and filters use.
    var name: String
    /// The service's host; nil for a host.
    var hostName: String?
    var maxAttempts: Int?
    /// 0 UP / 1 DOWN for a host, 0..3 for a service, 99 for a check that never ran.
    var softState: Int?
    var hard: Bool?
    var attempt: Int?
    var output: String
    var longOutput: String
    var reachable: Bool
    var acknowledged: Bool
    var inDowntime: Bool
    var lastUpdate: Date?
    var lastStateChange: Date?
    var nextCheck: Date?

    private enum Keys: String, CodingKey { case name, host, state, max_check_attempts }
    private enum StateKeys: String, CodingKey {
        case soft_state, state_type, check_attempt, output, long_output, is_reachable, is_acknowledged, in_downtime
        case last_update, last_state_change, next_check
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        name = try c.decode(String.self, forKey: .name)
        hostName = (try? c.decodeIfPresent(IcingaWebName.self, forKey: .host))??.name
        maxAttempts = c.int(.max_check_attempts)
        let s = try c.nestedContainer(keyedBy: StateKeys.self, forKey: .state)
        softState = s.int(.soft_state)
        hard = s.string(.state_type).map { $0 == "hard" }
        attempt = s.int(.check_attempt)
        output = (s.string(.output) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        longOutput = (s.string(.long_output) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        reachable = s.bool(.is_reachable) ?? true
        acknowledged = s.bool(.is_acknowledged) ?? false
        inDowntime = s.bool(.in_downtime) ?? false
        lastUpdate = s.date(.last_update)
        lastStateChange = s.date(.last_state_change)
        nextCheck = s.date(.next_check)
    }

    var isPending: Bool { softState == nil || softState == 99 }

    var checkAttempt: CheckAttempt? {
        guard let hard, let attempt, let maxAttempts else { return nil }
        return CheckAttempt(hard: hard, current: attempt, max: maxAttempts)
    }

    var hostState: CheckState {
        if isPending { return .pending }
        if softState == 0 { return .up }
        return reachable ? .down : .unreachable
    }

    var serviceState: CheckState {
        if isPending { return .pending }
        return switch softState {
        case 0: .ok
        case 1: .warning
        case 2: .critical
        default: .unknown
        }
    }

    /// Icinga DB knows whether a check is in downtime, not in how many; Polly only needs whether.
    private var downtimeDepth: Int { inDowntime ? 1 : 0 }

    func check(named name: String) -> CheckDetail {
        CheckDetail(name: name, state: name.isEmpty ? hostState : serviceState, output: output, longOutput: longOutput,
                    since: lastStateChange, lastCheck: lastUpdate, nextCheck: nextCheck, acknowledged: acknowledged,
                    downtimeDepth: downtimeDepth, checkAttempt: checkAttempt)
    }

    /// The services that are not OK, worst first, like Nagios.
    static func serviceProblems(_ services: [IcingaWebObject]) -> [ServiceProblem] {
        services.compactMap { service -> ServiceProblem? in
            let severity: Severity? = switch service.serviceState {
            case .warning: .warning
            case .critical: .critical
            case .unknown: .unknown
            default: nil
            }
            guard let severity else { return nil }
            return ServiceProblem(host: service.hostName ?? "", service: service.name, severity: severity,
                                  since: service.lastStateChange, output: service.output, longOutput: service.longOutput,
                                  lastCheck: service.lastUpdate, acknowledged: service.acknowledged,
                                  downtimeDepth: service.downtimeDepth, checkAttempt: service.checkAttempt,
                                  nextCheck: service.nextCheck)
        }
        .sorted { ($0.severity, $1.host, $1.service) > ($1.severity, $0.host, $0.service) }
    }

    /// The hosts that are down or unreachable, by name.
    static func hostProblems(_ hosts: [IcingaWebObject]) -> [ServiceProblem] {
        hosts.compactMap { host -> ServiceProblem? in
            let state: HostState? = switch host.hostState {
            case .down: .down
            case .unreachable: .unreachable
            default: nil
            }
            guard let state else { return nil }
            return .host(host.name, state, since: host.lastStateChange, output: host.output, longOutput: host.longOutput,
                         lastCheck: host.lastUpdate, acknowledged: host.acknowledged, downtimeDepth: host.downtimeDepth,
                         checkAttempt: host.checkAttempt, nextCheck: host.nextCheck)
        }
        .sorted { $0.host < $1.host }
    }
}

/// Icinga Web's `Y-m-d\TH:i:s`, read in the time zone of the user's Icinga Web preference. Polly can't see that
/// preference, so the prefilled times are this device's local time; the presets are wall-clock arithmetic on the text.
enum IcingaWebTime {
    static let example = "2026-12-14T10:15:00"

    private static func formatter(_ zone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }

    static func local(_ date: Date) -> String { formatter(.current).string(from: date) }

    /// The text as a wall-clock time, without a time zone (in UTC, like `DowntimePreset.end(after:)`).
    static func wallClock(_ text: String) -> Date? { formatter(TimeZone(secondsFromGMT: 0)!).date(from: text) }

    static func wallClockText(_ date: Date) -> String { formatter(TimeZone(secondsFromGMT: 0)!).string(from: date) }
}

private struct IcingaWebCommand: PreparedCommand {
    let kind: CommandKind
    let problems: [ServiceProblem]
    let defaults: CommandInput
    let options: CommandOptions
    let client: IcingaWebClient

    func end(for preset: DowntimePreset, from start: String) -> String? {
        guard kind == .downtime, let start = IcingaWebTime.wallClock(start) else { return nil }
        return IcingaWebTime.wallClockText(preset.end(after: start))
    }

    private struct Step {
        var action: String
        var problem: ServiceProblem
        var fields: [(String, String)]
        var label: String
    }

    /// The requests `input` asks for, in order: the downtimes (a host once, with its services when asked), then the
    /// acknowledgements that come with them.
    private func steps(_ input: CommandInput) throws -> [Step] {
        let comment = input.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !comment.isEmpty else { throw BackendError("Enter a comment.") }
        let named = problems.count > 1
        func name(_ problem: ServiceProblem) -> String {
            named ? " for \(problem.host)\(problem.isHostCheck ? "" : "/\(problem.service)")" : ""
        }
        func acknowledgement(_ problem: ServiceProblem, notify: Bool) -> Step {
            Step(action: "acknowledge", problem: problem,
                 fields: [("comment", comment), ("notify", notify ? "y" : "n"), ("sticky", "n"), ("persistent", "n"), ("expire", "n")],
                 label: "acknowledgement\(name(problem))")
        }
        switch kind {
        case .acknowledge:
            return problems.map { acknowledgement($0, notify: input.notify) }
        case .downtime:
            guard let start = IcingaWebTime.wallClock(input.start), let end = IcingaWebTime.wallClock(input.end) else {
                throw BackendError("Enter the start and end as \(IcingaWebTime.example).")
            }
            guard end > start else { throw BackendError("The end must be after the start.") }
            let window = [("comment", comment), ("start", input.start), ("end", input.end), ("flexible", "n"), ("child_options", "0")]
            var steps: [Step]
            if input.scope == .hostAndServices {
                steps = problems.uniqued(by: \.host).map { problem in
                    let host = ServiceProblem(host: problem.host, service: "", severity: .ok)
                    return Step(action: "schedule-downtime", problem: host, fields: window + [("all_services", "y")],
                                label: "downtime\(named ? " for \(problem.host) and its services" : "")")
                }
            } else {
                var seen = Set<String>()
                steps = problems.filter { seen.insert($0.isHostCheck ? $0.host : $0.id).inserted }.map { problem in
                    Step(action: "schedule-downtime", problem: problem,
                         fields: window + (problem.isHostCheck ? [("all_services", "n")] : []), label: "downtime\(name(problem))")
                }
            }
            if input.alsoAcknowledge {
                guard options.contains(.alsoAcknowledge) else { throw BackendError("There is nothing to acknowledge.") }
                // The acknowledgement that comes with a downtime doesn't notify: the downtime is the news.
                steps += problems.filter(\.canAcknowledge).map { acknowledgement($0, notify: false) }
            }
            return steps
        }
    }

    func validate(_ input: CommandInput) throws {
        _ = try steps(input)
    }

    /// Sends each request once, in order, and stops at the first one Icinga Web doesn't confirm.
    func submit(_ input: CommandInput) async throws {
        let steps = try steps(input)
        for (index, step) in steps.enumerated() {
            do {
                try await client.submit(step.action, for: step.problem, fields: step.fields)
            } catch where steps.count > 1 && index > 0 {
                throw CommandSequenceError(accepted: steps[..<index].map(\.label), failed: step.label,
                                           notSent: steps[(index + 1)...].map(\.label), reason: error.localizedDescription)
            }
        }
    }
}
