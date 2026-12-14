import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum IcingaClientError: LocalizedError, Equatable {
    case invalidResponse
    case httpStatus(Int)
    case unauthorized
    /// The API user lacks a permission; Icinga's own explanation.
    case forbidden(String)
    /// Icinga refused the request with this code and explanation.
    case apiError(Int, String)
    case notIcinga
    case unknownHost(String)
    case transport(String)
    case redirect
    case empty

    public var errorDescription: String? {
        switch self {
        case .invalidResponse: "The server returned an invalid response."
        case .httpStatus(404): "The Icinga API was not found (HTTP 404). Enter the address of the Icinga 2 API, usually on port 5665."
        case .httpStatus(let code): "The server returned HTTP \(code)."
        case .unauthorized: "Authentication failed. Check the username and password of the API user."
        case .forbidden(let message): "The API user is not allowed to do this: \(message) It needs the permissions objects/query/Host, objects/query/Service and status/query."
        case .apiError(let code, let message): "Icinga reported an error (\(code)): \(message)"
        case .notIcinga: "The response was not an answer of the Icinga 2 API."
        case .unknownHost(let name): "Icinga doesn't know the host '\(name)'."
        case .transport(let message): message
        case .redirect: "The server redirected the request, which Polly does not follow so your password stays with this server. Enter the final URL instead."
        case .empty: "Icinga returned no hosts or services. This API user may not be allowed to see any."
        }
    }
}

/// Talks to the REST API of one Icinga 2 server (`<url>/v1/...`, usually port 5665): status through `/v1/status` and
/// `/v1/objects`. Read-only for now: no links to Icinga Web and no commands.
public struct IcingaClient: MonitorBackend {
    /// The API's address without `/v1`, e.g. `https://icinga.example.com:5665`.
    public var baseURL: URL
    public var username: String
    public var password: String?
    /// When set, `password` is sent as this header instead of Basic authentication.
    public var authHeader: String?
    public var session: URLSession
    /// When false, the server's certificate is accepted even if the system doesn't trust it. Icinga's API uses a
    /// certificate of its own CA by default.
    public var verifyTLS = true
    /// Records every request and response when set.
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

    public var capabilities: BackendCapabilities { BackendKind.icingaAPI.capabilities }

    enum ObjectType: String { case hosts, services }

    /// Connectivity check: the cheap `IcingaApplication` status, which also needs the permission that polling needs.
    public func testConnection() async throws {
        _ = try await applicationStatus()
    }

    public func fetchHostNames() async throws -> Set<String> {
        let (data, response) = try await send(try objectsRequest(.hosts, attributes: ["name"]))
        return Set(try Self.objects(IcingaName.self, from: data, statusCode: response.statusCode).map(\.name))
    }

    public func fetchStatus() async throws -> ServerStatus {
        // A task group as in NagiosClient: async let crashed when a server refused the connection mid-flight.
        enum Part: Sendable {
            case cib(IcingaCIB), hosts([ServiceProblem]), services([ServiceProblem]), notifications(Bool?)
        }
        var cib = IcingaCIB(), hostProblems: [ServiceProblem] = [], serviceProblems: [ServiceProblem] = []
        var notifications: Bool?
        try await withThrowingTaskGroup(of: Part.self) { group in
            group.addTask {
                let results: IcingaResults<IcingaStatusEntry<IcingaCIB>> = try await get(request(path: "status/CIB"))
                guard let cib = results.results.first?.status else { throw IcingaClientError.notIcinga }
                return .cib(cib)
            }
            group.addTask {
                let objects = try await checkables(.hosts, filter: "host.state != 0")
                return .hosts(IcingaCheckable.hostProblems(objects))
            }
            group.addTask {
                let objects = try await checkables(.services, filter: "service.state != 0")
                return .services(IcingaCheckable.serviceProblems(objects))
            }
            group.addTask { .notifications(try await applicationStatus().enableNotifications) }
            // As in NagiosClient: let every request finish before throwing.
            var firstError: (any Error)?
            while let result = await group.nextResult() {
                switch result {
                case .success(.cib(let value)): cib = value
                case .success(.hosts(let value)): hostProblems = value
                case .success(.services(let value)): serviceProblems = value
                case .success(.notifications(let value)): notifications = value
                case .failure(let error): firstError = firstError ?? error
                }
            }
            if let firstError { throw firstError }
        }
        return try Self.status(cib: cib, hostProblems: hostProblems, serviceProblems: serviceProblems,
                               notificationsEnabled: notifications, fetchedAt: Date())
    }

    /// The counts from the CIB, with down and unreachable taken from the hosts themselves (see `IcingaCIB`).
    static func status(cib: IcingaCIB, hostProblems: [ServiceProblem], serviceProblems: [ServiceProblem],
                       notificationsEnabled: Bool?, fetchedAt: Date) throws -> ServerStatus {
        let hosts = HostCounts(up: cib.hostsUp, down: hostProblems.filter { $0.hostState == .down }.count,
                               unreachable: hostProblems.filter { $0.hostState == .unreachable }.count, pending: cib.hostsPending)
        let services = ServiceCounts(ok: cib.servicesOK, warning: cib.servicesWarning, critical: cib.servicesCritical,
                                     unknown: max(0, cib.servicesUnknown - cib.servicesPending), pending: cib.servicesPending)
        // Like Nagios: nothing at all to see must not look healthy.
        if hosts.up + hosts.down + hosts.unreachable + hosts.pending + cib.hostsDown + services.ok + services.warning
            + services.critical + services.unknown + services.pending == 0 {
            throw IcingaClientError.empty
        }
        return ServerStatus(hosts: hosts, services: services, problems: hostProblems + serviceProblems, fetchedAt: fetchedAt,
                            notificationsEnabled: notificationsEnabled)
    }

    /// The host and every service on it, whatever their state.
    public func fetchHost(_ name: String) async throws -> HostDetail {
        // One after the other, not with async let (see fetchStatus).
        let hosts = try await checkables(.hosts, filter: "host.name == name", variables: ["name": name])
        let services = try await checkables(.services, filter: "service.host_name == name", variables: ["name": name])
        guard let host = hosts.first else { throw IcingaClientError.unknownHost(name) }
        return HostDetail(name: name, host: host.check(named: ""),
                          services: services.map { $0.check(named: $0.name) }.sorted { $0.name < $1.name }, fetchedAt: Date())
    }

    /// Every host and every service, whatever their state.
    public func fetchAllHosts() async throws -> [HostDetail] {
        let hosts = try await checkables(.hosts)
        let services = try await checkables(.services)
        let fetchedAt = Date()
        let byHost = Dictionary(grouping: services) { $0.hostName ?? "" }
        return hosts.map { host in
            HostDetail(name: host.name, host: host.check(named: ""),
                       services: (byHost[host.name] ?? []).map { $0.check(named: $0.name) }.sorted { $0.name < $1.name },
                       fetchedAt: fetchedAt)
        }
        .sorted { $0.name < $1.name }
    }

    // MARK: - Request plumbing

    private func applicationStatus() async throws -> IcingaApplicationStatus.App {
        let results: IcingaResults<IcingaStatusEntry<IcingaApplicationStatus>> = try await get(request(path: "status/IcingaApplication"))
        guard let app = results.results.first?.status.icingaapplication.app else { throw IcingaClientError.notIcinga }
        return app
    }

    private func checkables(_ type: ObjectType, filter: String? = nil, variables: [String: String] = [:]) async throws -> [IcingaCheckable] {
        let (data, response) = try await send(try objectsRequest(type, filter: filter, variables: variables))
        return try Self.objects(from: data, statusCode: response.statusCode)
    }

    /// The objects of an answer. An object that came back with an error instead of its attributes fails the whole
    /// answer: leaving it out could hide a problem.
    static func objects<Attrs: Decodable>(_ type: Attrs.Type = IcingaCheckable.self, from data: Data, statusCode: Int) throws -> [Attrs] {
        let results: IcingaResults<IcingaObject<Attrs>> = try decode(data: data, statusCode: statusCode)
        return try results.results.map { object in
            guard let attrs = object.attrs else {
                throw IcingaClientError.apiError(Int(object.code ?? 0), object.status ?? "No attributes for \(object.name).")
            }
            return attrs
        }
    }

    /// A query of `/v1/objects/<type>` as a POST with `X-HTTP-Method-Override: GET`, the form Icinga recommends: only
    /// in a body can values be passed as `filter_vars`, so a host name never becomes part of the filter text.
    func objectsRequest(_ type: ObjectType, attributes: [String]? = nil, filter: String? = nil,
                        variables: [String: String] = [:]) throws -> URLRequest {
        var request = request(path: "objects/\(type.rawValue)")
        request.httpMethod = "POST"
        request.setValue("GET", forHTTPHeaderField: "X-HTTP-Method-Override")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["attrs": attributes ?? IcingaCheckable.attributes(for: type)]
        if let filter { body["filter"] = filter }
        if !variables.isEmpty { body["filter_vars"] = variables }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    private func request(path: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: "v1/\(path)"), cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        SourceCredentials(username: authHeader == nil ? username : "", password: password, headerName: authHeader)
            .apply(to: &request)
        return request
    }

    private func get<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await send(request)
        return try Self.decode(data: data, statusCode: response.statusCode)
    }

    /// The only way requests leave this client: refuses redirects and records the exchange in `wireLog`.
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            #if canImport(FoundationNetworking)
            // Corelibs ignores the per-task redirect delegate; keep the configuration but use a session delegate.
            let session = URLSession(configuration: session.configuration, delegate: RedirectRefuser(), delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            #endif
            (data, response) = try await session.data(for: request, delegate: RedirectRefuser(trustsAnyCertificate: !verifyTLS))
        } catch {
            wireLog?.record(request: request, status: nil, body: nil, error: error.localizedDescription)
            throw IcingaClientError.transport(error.localizedDescription)
        }
        let http = response as? HTTPURLResponse
        wireLog?.record(request: request, status: http?.statusCode, body: data, error: nil)
        guard let http else { throw IcingaClientError.invalidResponse }
        if (300..<400).contains(http.statusCode) { throw IcingaClientError.redirect }
        return (data, http)
    }

    static func decode<T: Decodable>(data: Data, statusCode: Int) throws -> T {
        if statusCode == 401 { throw IcingaClientError.unauthorized }
        guard (200..<300).contains(statusCode) else {
            // Icinga explains its refusals in JSON; anything else (an HTML 404, a proxy's 503) is just the status.
            if let body = try? JSONDecoder().decode(IcingaErrorBody.self, from: data), let message = body.status {
                if statusCode == 403 { throw IcingaClientError.forbidden(message) }
                throw IcingaClientError.apiError(statusCode, message)
            }
            throw IcingaClientError.httpStatus(statusCode)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw IcingaClientError.notIcinga
        }
    }
}

/// Only the name of an object, for the host list.
struct IcingaName: Decodable, Sendable {
    var name: String
}
