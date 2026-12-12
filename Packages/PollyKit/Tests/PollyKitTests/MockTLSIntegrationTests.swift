/* node mock/nagios-mock.mjs --no-rotate --port 8443 --tls &
   POLLY_MOCK_TLS_URL=https://localhost:8443 swift test --package-path Packages/PollyKit --filter MockTLSIntegrationTests */
#if canImport(Security)
import Foundation
import Testing
@testable import PollyKit

/// Runs the clients against `mock/nagios-mock.mjs --tls`, which presents a self-signed certificate.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["POLLY_MOCK_TLS_URL"] != nil))
struct MockTLSIntegrationTests {
    private let base = URL(string: ProcessInfo.processInfo.environment["POLLY_MOCK_TLS_URL"] ?? "https://localhost:8443")!

    private func backend(_ kind: BackendKind, verify: Bool) throws -> any MonitorBackend {
        let url = kind == .nagios ? base : base.appending(path: "polly/feed.json")
        var server = NagiosServer(name: "Self-signed", baseURL: url, username: "nagiosadmin", kind: kind)
        server.verifyTLS = verify
        return try server.makeBackend(password: "nagios", session: URLSession(configuration: .ephemeral))
    }

    @Test func aSelfSignedCertificateIsRefusedByDefault() async throws {
        await #expect(throws: (any Error).self) { try await backend(.nagios, verify: true).fetchStatus() }
        await #expect(throws: (any Error).self) { try await backend(.feed, verify: true).fetchStatus() }
    }

    @Test func withVerificationOffTheSourceIsRead() async throws {
        #expect(try await backend(.nagios, verify: false).fetchStatus().services.total > 0)
        _ = try await backend(.feed, verify: false).fetchStatus()
    }

    /// The URL check still connects, and sends the password, but the certificate is not reported as invalid.
    @Test func aURLWithVerificationOffIsNotACertificateProblem() async throws {
        let refused = try await backend(.url, verify: true).fetchStatus()
        #expect(refused.problems.contains { $0.service == URLMonitor.certificateService })
        let trusted = try await backend(.url, verify: false).fetchStatus()
        #expect(trusted.problems.isEmpty, "\(trusted.problems.map(\.output))")
    }
}
#endif
