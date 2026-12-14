import Foundation

// What the Icinga 2 REST API answers (lib/remote/*handler.cpp), and how it becomes Polly's own types. Icinga sends every
// number as a JSON double (2.0) and every time as seconds since the epoch, with 0 or -1 for "never".

/// Every successful answer: `{"results": [...]}`.
struct IcingaResults<Result: Decodable>: Decodable {
    var results: [Result]
}

/// An error answer: `{"error": 403, "status": "No permission to access this resource."}`.
struct IcingaErrorBody: Decodable {
    var error: Double
    var status: String?
}

/// One object from `/v1/objects/<type>`. An attribute that the type doesn't have replaces `attrs` with `code` 400 and
/// a `status` ("Invalid field specified: host_name"), for that object only.
struct IcingaObject<Attrs: Decodable>: Decodable {
    var name: String
    var attrs: Attrs?
    var code: Double?
    var status: String?
}

/// One component from `/v1/status/<component>`.
struct IcingaStatusEntry<Status: Decodable>: Decodable {
    var name: String
    var status: Status
}

/// `/v1/status/CIB` (lib/icinga/cib.cpp). Up and down only count reachable hosts, and a host that never ran counts as
/// down as well as pending, so down and unreachable are taken from the hosts that are down instead. A service that
/// never ran has state UNKNOWN, so `num_services_unknown` includes `num_services_pending`.
struct IcingaCIB: Decodable, Equatable, Sendable {
    var hostsUp = 0, hostsDown = 0, hostsPending = 0
    var servicesOK = 0, servicesWarning = 0, servicesCritical = 0, servicesUnknown = 0, servicesPending = 0

    init() {}

    private enum CodingKeys: String, CodingKey {
        case hostsUp = "num_hosts_up", hostsDown = "num_hosts_down", hostsPending = "num_hosts_pending"
        case servicesOK = "num_services_ok", servicesWarning = "num_services_warning"
        case servicesCritical = "num_services_critical", servicesUnknown = "num_services_unknown"
        case servicesPending = "num_services_pending"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func count(_ key: CodingKeys) throws -> Int { Int(try c.decodeIfPresent(Double.self, forKey: key) ?? 0) }
        hostsUp = try count(.hostsUp)
        hostsDown = try count(.hostsDown)
        hostsPending = try count(.hostsPending)
        servicesOK = try count(.servicesOK)
        servicesWarning = try count(.servicesWarning)
        servicesCritical = try count(.servicesCritical)
        servicesUnknown = try count(.servicesUnknown)
        servicesPending = try count(.servicesPending)
    }
}

/// `/v1/status/IcingaApplication`: `{"icingaapplication": {"app": {"enable_notifications": true, ...}}}`.
struct IcingaApplicationStatus: Decodable, Sendable {
    struct App: Decodable, Sendable {
        var enableNotifications: Bool?

        private enum CodingKeys: String, CodingKey {
            case enableNotifications = "enable_notifications"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // A bool, or 1.0/0.0 like every other number.
            enableNotifications = (try? c.decodeIfPresent(Bool.self, forKey: .enableNotifications))
                ?? (try? c.decodeIfPresent(Double.self, forKey: .enableNotifications)).flatMap { $0.map { $0 != 0 } }
        }
    }

    struct Wrapper: Decodable, Sendable {
        var app: App
    }

    var icingaapplication: Wrapper
}

/// The attributes Polly reads of a host or a service.
struct IcingaCheckable: Decodable, Sendable {
    /// The attributes to ask for, so an answer only carries what is read here. Only a service has a `host_name`.
    static func attributes(for type: IcingaClient.ObjectType) -> [String] {
        ["name"] + (type == .services ? ["host_name"] : [])
            + ["state", "state_type", "last_reachable", "last_state_change", "last_check", "next_check", "check_attempt",
               "max_check_attempts", "acknowledgement", "downtime_depth", "last_check_result"]
    }

    struct CheckResult: Decodable, Sendable {
        var output: String?
    }

    /// The host's name, or the service's own name (without the host).
    var name: String
    /// The service's host; nil for a host.
    var hostName: String?
    var state: Int
    var hard: Bool?
    var reachable: Bool
    var lastStateChange: Date?
    var lastCheck: Date?
    var nextCheck: Date?
    var attempt: Int?
    var maxAttempts: Int?
    var acknowledged: Bool
    var downtimeDepth: Int
    /// Nil for a check that never ran yet (pending), which Icinga still reports with a state.
    var lastCheckResult: CheckResult?

    private enum CodingKeys: String, CodingKey {
        case name, hostName = "host_name", state, stateType = "state_type", reachable = "last_reachable"
        case lastStateChange = "last_state_change", lastCheck = "last_check", nextCheck = "next_check"
        case attempt = "check_attempt", maxAttempts = "max_check_attempts", acknowledgement, downtimeDepth = "downtime_depth"
        case lastCheckResult = "last_check_result"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys) throws -> Double? { try c.decodeIfPresent(Double.self, forKey: key) }
        func date(_ key: CodingKeys) throws -> Date? {
            guard let seconds = try number(key), seconds > 0 else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }
        name = try c.decode(String.self, forKey: .name)
        hostName = try c.decodeIfPresent(String.self, forKey: .hostName)
        state = Int(try c.decode(Double.self, forKey: .state))
        hard = try number(.stateType).map { $0 == 1 }
        reachable = try c.decodeIfPresent(Bool.self, forKey: .reachable) ?? true
        lastStateChange = try date(.lastStateChange)
        lastCheck = try date(.lastCheck)
        nextCheck = try date(.nextCheck)
        attempt = try number(.attempt).map { Int($0) }
        maxAttempts = try number(.maxAttempts).map { Int($0) }
        acknowledged = (try number(.acknowledgement) ?? 0) != 0
        downtimeDepth = Int(try number(.downtimeDepth) ?? 0)
        lastCheckResult = try c.decodeIfPresent(CheckResult.self, forKey: .lastCheckResult)
    }

    var isPending: Bool { lastCheckResult == nil }

    /// The first line of the output, and the lines after it.
    var output: (short: String, long: String) {
        let text = (lastCheckResult?.output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let newline = text.firstIndex(of: "\n") else { return (text, "") }
        return (String(text[..<newline]).trimmingCharacters(in: .whitespaces),
                String(text[text.index(after: newline)...]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var checkAttempt: CheckAttempt? {
        guard let hard, let attempt, let maxAttempts else { return nil }
        return CheckAttempt(hard: hard, current: attempt, max: maxAttempts)
    }

    /// A host's own state: 0 UP, 1 DOWN. Icinga has no UNREACHABLE state; a host that is down because its parent is
    /// down has `last_reachable` false.
    var hostState: CheckState {
        if isPending { return .pending }
        if state == 0 { return .up }
        return reachable ? .down : .unreachable
    }

    /// A service's state: 0 OK, 1 WARNING, 2 CRITICAL, 3 UNKNOWN.
    var serviceState: CheckState {
        if isPending { return .pending }
        return switch state {
        case 0: .ok
        case 1: .warning
        case 2: .critical
        default: .unknown
        }
    }

    /// This object as a check of any state; `name` is empty for the host check.
    func check(named name: String) -> CheckDetail {
        let (short, long) = output
        return CheckDetail(name: name, state: name.isEmpty ? hostState : serviceState, output: short, longOutput: long,
                           since: lastStateChange, lastCheck: lastCheck, nextCheck: nextCheck, acknowledged: acknowledged,
                           downtimeDepth: downtimeDepth, checkAttempt: checkAttempt)
    }

    /// The services that are not OK, worst first, like Nagios.
    static func serviceProblems(_ services: [IcingaCheckable]) -> [ServiceProblem] {
        services.compactMap { service -> ServiceProblem? in
            let severity: Severity? = switch service.serviceState {
            case .warning: .warning
            case .critical: .critical
            case .unknown: .unknown
            default: nil
            }
            guard let severity else { return nil }
            let (short, long) = service.output
            return ServiceProblem(host: service.hostName ?? "", service: service.name, severity: severity,
                                  since: service.lastStateChange, output: short, longOutput: long, lastCheck: service.lastCheck,
                                  acknowledged: service.acknowledged, downtimeDepth: service.downtimeDepth,
                                  checkAttempt: service.checkAttempt, nextCheck: service.nextCheck)
        }
        .sorted { ($0.severity, $1.host, $1.service) > ($1.severity, $0.host, $0.service) }
    }

    /// The hosts that are down or unreachable, by name.
    static func hostProblems(_ hosts: [IcingaCheckable]) -> [ServiceProblem] {
        hosts.compactMap { host -> ServiceProblem? in
            let state: HostState? = switch host.hostState {
            case .down: .down
            case .unreachable: .unreachable
            default: nil
            }
            guard let state else { return nil }
            let (short, long) = host.output
            return .host(host.name, state, since: host.lastStateChange, output: short, longOutput: long, lastCheck: host.lastCheck,
                         acknowledged: host.acknowledged, downtimeDepth: host.downtimeDepth, checkAttempt: host.checkAttempt,
                         nextCheck: host.nextCheck)
        }
        .sorted { $0.host < $1.host }
    }
}
