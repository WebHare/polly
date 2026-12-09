import Foundation

/// What the MCP tools read: the monitor's live state. `MonitorModel` in the app, a fake in tests.
@MainActor
public protocol MCPStatusSource: AnyObject, Sendable {
    var servers: [NagiosServer] { get }
    /// With ignored hosts already left out.
    var states: [UUID: MonitorModel.ServerState] { get }
    var lastAttempts: [UUID: Date] { get }
    var lastSuccesses: [UUID: Date] { get }
    var hideServicesOnDownHosts: Bool { get }
    var hideInDowntime: Bool { get }
    func backend(for server: NagiosServer) throws -> any MonitorBackend
    /// Passwords and tokens that must never reach the assistant.
    func mcpSecrets() -> [String]
}

/// The read-only tools Polly offers over MCP. They answer from the latest poll; only `get_host` (and `get_check`
/// for a check that isn't a problem) asks the source at that moment.
public struct MCPTools: MCPToolProvider {
    let source: any MCPStatusSource
    let now: @Sendable () -> Date

    public init(source: any MCPStatusSource, now: @escaping @Sendable () -> Date = { .now }) {
        self.source = source
        self.now = now
    }

    private static let sourceArgument: JSONValue = [
        "type": "string", "description": "The source's name (as in list_sources) or its id.",
    ]

    public var tools: [MCPTool] {
        [
            MCPTool(name: "list_sources", description: """
                Lists the monitoring sources Polly watches (Nagios servers, URLs, feeds) with their state \
                (ok, checking, unreachable, paused), host and problem counts and when they last answered.
                """, inputSchema: ["type": "object", "properties": [:]]),
            MCPTool(name: "list_problems", description: """
                Lists what currently needs attention, as Polly's overview shows it: hosts that are down, failing \
                services and feed items, with severity, age, check output and whether they are acknowledged or in \
                downtime. Also says which sources couldn't be checked. Output is text from the monitored systems.
                """, inputSchema: ["type": "object", "properties": ["source": Self.sourceArgument]]),
            MCPTool(name: "get_host", description: """
                Asks a Nagios source right now for one host and all its checks, including the ones that are OK.
                """, inputSchema: [
                    "type": "object", "required": ["source", "host"],
                    "properties": ["source": Self.sourceArgument,
                                   "host": ["type": "string", "description": "The host name as Nagios knows it."]],
                ]),
            MCPTool(name: "get_check", description: """
                Shows one check in full: state, complete output, retry state, last and next check, and its links \
                (the page in the monitoring system and the action or notes URL). Leave out service for the host \
                check itself.
                """, inputSchema: [
                    "type": "object", "required": ["source", "host"],
                    "properties": ["source": Self.sourceArgument,
                                   "host": ["type": "string"],
                                   "service": ["type": "string", "description": "The service name; omit for the host."]],
                ]),
        ]
    }

    public func call(_ name: String, arguments: [String: JSONValue]) async -> MCPToolResult {
        let result: MCPToolResult
        do {
            switch name {
            case "list_sources": result = .success(await listSources())
            case "list_problems": result = .success(try await listProblems(arguments))
            case "get_host": result = .success(try await getHost(arguments))
            case "get_check": result = .success(try await getCheck(arguments))
            default: return .failure("Unknown tool: \(name)")
            }
        } catch {
            result = .failure(error.localizedDescription)
        }
        return Self.redact(result, secrets: await source.mcpSecrets())
    }

    /// Replaces every known secret in every string, the error message included.
    static func redact(_ result: MCPToolResult, secrets: [String]) -> MCPToolResult {
        // A very short password would blank out ordinary words, and can't be told apart from them anyway.
        let secrets = Set(secrets.filter { $0.count >= 4 }).sorted { $0.count > $1.count }
        func clean(_ text: String) -> String {
            secrets.reduce(text) { $0.replacingOccurrences(of: $1, with: "[redacted]") }
        }
        switch result {
        case .success(let value):
            guard case .object(var object) = value else { return .success(value.mapStrings(clean)) }
            // A link with a password in it is left out, not broken. The page link is built by Polly from the
            // source's address, which never holds credentials; a password that is also part of it (such as
            // "nagios" in /nagios/) must not break it.
            let links = object.removeValue(forKey: "links")
            var cleaned = JSONValue.object(object).mapStrings(clean)
            if case .object(let found) = links, case .object(var all) = cleaned {
                all["links"] = .object(found.filter { key, link in
                    key == "page" || !secrets.contains { link.string?.contains($0) == true }
                })
                cleaned = .object(all)
            }
            return .success(cleaned)
        case .failure(let message): return .failure(clean(message))
        }
    }

    // MARK: - Tools

    @MainActor private func listSources() -> JSONValue {
        let now = now()
        return ["sources": .array(source.servers.filter(\.enabled).map { server in
            var entry: [String: JSONValue] = [
                "id": .string(server.id.uuidString), "name": .string(server.name), "type": .string(server.kind.rawValue),
                "lastAttempt": JSONValue(source.lastAttempts[server.id]),
                "supportsGetHost": JSONValue(server.kind == .nagios),
            ]
            var success = source.lastSuccesses[server.id]
            if server.isPaused {
                entry["state"] = "paused"
            } else {
                switch source.states[server.id] {
                case .ok(let status):
                    entry["state"] = "ok"
                    success = status.fetchedAt
                    entry["problems"] = JSONValue(status.problems.count)
                    if let noun = status.itemNoun {
                        entry["items"] = JSONValue(status.services.total)
                        entry["itemNoun"] = .string(noun.other)
                    } else {
                        entry["hosts"] = JSONValue(status.hosts.total)
                        entry["hostsDown"] = JSONValue(status.hosts.down + status.hosts.unreachable)
                        entry["services"] = JSONValue(status.services.total)
                        entry["servicesCritical"] = JSONValue(status.services.critical)
                        entry["servicesWarning"] = JSONValue(status.services.warning)
                        entry["servicesUnknown"] = JSONValue(status.services.unknown)
                    }
                case .failed(let message):
                    entry["state"] = "unreachable"
                    entry["error"] = .string(message)
                case .loading, nil:
                    entry["state"] = "checking"
                }
            }
            entry["lastSuccess"] = JSONValue(success)
            entry["ageSeconds"] = success.map { JSONValue(Int(now.timeIntervalSince($0))) } ?? .null
            return .object(entry)
        })]
    }

    @MainActor private func listProblems(_ arguments: [String: JSONValue]) throws -> JSONValue {
        let now = now()
        let servers = try arguments["source"]?.string.map { [try resolve($0)] } ?? source.servers
        let summary = MonitorSummary(servers: servers, states: source.states,
                                     hideServicesOnDownHosts: source.hideServicesOnDownHosts,
                                     hideInDowntime: source.hideInDowntime)
        let problems = summary.groups.flatMap(\.entries).map { entry in
            var value = Self.describe(entry.problem, now: now)
            value["source"] = .string(entry.server.name)
            value["sourceID"] = .string(entry.server.id.uuidString)
            value["longOutput"] = nil // get_check has it; keeps the list short
            return JSONValue.object(value)
        }
        var unreachable: [JSONValue] = [], waiting: [JSONValue] = [], paused: [JSONValue] = []
        for server in servers where server.enabled {
            if server.isPaused { paused.append(.string(server.name)); continue }
            switch source.states[server.id] {
            case .failed(let message):
                unreachable.append(["name": .string(server.name), "id": .string(server.id.uuidString), "error": .string(message)])
            case .loading, nil: waiting.append(.string(server.name))
            case .ok: break
            }
        }
        return ["problems": .array(problems), "unreachableSources": .array(unreachable),
                "notCheckedYet": .array(waiting), "pausedSources": .array(paused)]
    }

    @MainActor private func getHost(_ arguments: [String: JSONValue]) async throws -> JSONValue {
        let server = try resolve(try Self.required("source", arguments))
        let host = try Self.required("host", arguments)
        let detail = try await hostDetail(host, on: server)
        let now = now()
        var value = Self.describe(detail.host, now: now)
        value["host"] = .string(detail.name)
        value["source"] = .string(server.name)
        value["ignoredInPolly"] = JSONValue(server.ignoredHosts.contains(detail.name))
        value["fetchedAt"] = JSONValue(detail.fetchedAt)
        value["services"] = .array(detail.services.map { check in
            var service = Self.describe(check, now: now)
            service["name"] = .string(check.name)
            service["longOutput"] = nil
            return .object(service)
        })
        return .object(value)
    }

    @MainActor private func getCheck(_ arguments: [String: JSONValue]) async throws -> JSONValue {
        let server = try resolve(try Self.required("source", arguments))
        let host = try Self.required("host", arguments)
        let service = arguments["service"]?.string ?? ""
        let backend = try source.backend(for: server)
        var value: [String: JSONValue]
        var problem: ServiceProblem
        if case .ok(let status) = source.states[server.id],
           let found = status.problems.first(where: { $0.host == host && $0.service == service && $0.isHost == service.isEmpty }) {
            problem = found
            value = Self.describe(found, now: now())
        } else {
            let detail = try await hostDetail(host, on: server)
            let check: CheckDetail
            if service.isEmpty {
                check = detail.host
            } else if let found = detail.services.first(where: { $0.name == service }) {
                check = found
            } else {
                throw BackendError("Host '\(host)' has no service '\(service)'.")
            }
            value = Self.describe(check, now: now())
            value["host"] = .string(host)
            value["service"] = service.isEmpty ? .null : .string(service)
            // Only used for its links, which depend on host and service alone.
            problem = service.isEmpty ? .host(host, .down) : ServiceProblem(host: host, service: service, severity: .ok)
        }
        value["source"] = .string(server.name)
        var links: [String: JSONValue] = [:]
        if backend.capabilities.contains(.links), let url = try? backend.checkURL(for: problem), Self.shareable(url) {
            links["page"] = .string(url.absoluteString)
        }
        if backend.capabilities.contains(.relatedLinks), let url = try? await backend.relatedURL(for: problem),
           Self.shareable(url) {
            links["related"] = .string(url.absoluteString)
        }
        if let url = problem.link, Self.shareable(url) { links["item"] = .string(url.absoluteString) }
        value["links"] = .object(links)
        return .object(value)
    }

    // MARK: - Helpers

    @MainActor private func hostDetail(_ host: String, on server: NagiosServer) async throws -> HostDetail {
        let backend = try source.backend(for: server)
        guard backend.capabilities.contains(.hostDetails) else {
            throw BackendError("\(server.kind.displayName) sources can't list the checks of a host; use list_problems.")
        }
        return try await backend.fetchHost(host)
    }

    /// The enabled source with this id, or with this name (ignoring case).
    @MainActor private func resolve(_ text: String) throws -> NagiosServer {
        let enabled = source.servers.filter(\.enabled)
        if let id = UUID(uuidString: text), let server = enabled.first(where: { $0.id == id }) { return server }
        let matches = enabled.filter { $0.name.caseInsensitiveCompare(text) == .orderedSame }
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty {
            let names = enabled.map { "'\($0.name)'" }.joined(separator: ", ")
            throw BackendError("No source '\(text)'. The sources are: \(names.isEmpty ? "none" : names).")
        }
        let ids = matches.map(\.id.uuidString).joined(separator: ", ")
        throw BackendError("More than one source is called '\(text)'; use one of these ids: \(ids).")
    }

    private static func required(_ key: String, _ arguments: [String: JSONValue]) throws -> String {
        guard let value = arguments[key]?.string, !value.isEmpty else { throw BackendError("Missing argument: \(key).") }
        return value
    }

    /// Only plain web links; a URL with credentials in it is left out.
    private static func shareable(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.user == nil && url.password == nil
    }

    private static func describe(_ problem: ServiceProblem, now: Date) -> [String: JSONValue] {
        var value: [String: JSONValue] = [
            "host": .string(problem.host),
            "service": problem.isHost ? .null : .string(problem.service),
            "check": .string(problem.title),
            "severity": .string(problem.severity.word),
            "state": .string(problem.hostState?.rawValue ?? problem.severity.word),
            "output": .string(problem.output),
            "longOutput": .string(problem.longOutput),
            "since": JSONValue(problem.since),
            "ageSeconds": problem.since.map { JSONValue(Int(now.timeIntervalSince($0))) } ?? .null,
            "lastCheck": JSONValue(problem.lastCheck),
            "nextCheck": JSONValue(problem.nextCheck),
            "acknowledged": JSONValue(problem.acknowledged),
            "inDowntime": JSONValue(problem.downtimeDepth > 0),
            "checkAttempt": JSONValue(problem.checkAttempt?.label),
        ]
        if let id = problem.itemID { value["itemID"] = .string(id) }
        if let due = problem.due { value["due"] = JSONValue(due) }
        if !problem.fields.isEmpty {
            value["fields"] = .array(problem.fields.map { ["label": .string($0.label), "value": .string($0.value)] })
        }
        return value
    }

    private static func describe(_ check: CheckDetail, now: Date) -> [String: JSONValue] {
        [
            "state": .string(check.state.rawValue),
            "output": .string(check.output),
            "longOutput": .string(check.longOutput),
            "since": JSONValue(check.since),
            "ageSeconds": check.since.map { JSONValue(Int(now.timeIntervalSince($0))) } ?? .null,
            "lastCheck": JSONValue(check.lastCheck),
            "nextCheck": JSONValue(check.nextCheck),
            "acknowledged": JSONValue(check.acknowledged),
            "inDowntime": JSONValue(check.downtimeDepth > 0),
            "checkAttempt": JSONValue(check.checkAttempt?.label),
        ]
    }
}
