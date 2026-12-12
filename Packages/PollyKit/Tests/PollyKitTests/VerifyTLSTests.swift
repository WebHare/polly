import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PollyKit

/// "Verify TLS certificate": on by default; off trusts whatever certificate that one source presents.
struct VerifyTLSTests {
    private func source(verify: Bool = true, kind: BackendKind = .nagios) -> NagiosServer {
        var server = NagiosServer(name: "Lab", baseURL: URL(string: "https://nagios.lab.example")!, username: "admin",
                                  kind: kind)
        server.verifyTLS = verify
        return server
    }

    @Test func verifiesByDefault() {
        #expect(NagiosServer(name: "x", baseURL: URL(string: "https://x")!, username: "").verifyTLS)
    }

    @Test func roundTripsInTheSettingsFile() throws {
        let settings = PollySettings(servers: [.init(server: source(verify: false))])
        let yaml = SettingsFile.render(settings)
        #expect(yaml.contains("    verifyTLS: false\n"))
        #expect(try SettingsFile.parse(yaml) == settings)
        // The default isn't written, so existing files stay as they are.
        #expect(!SettingsFile.render(PollySettings(servers: [.init(server: source())])).contains("verifyTLS"))
        #expect(try SettingsFile.parse("sources:\n  - url: https://x\n").servers[0].server.verifyTLS)
    }

    @Test func isSharedThroughICloud() throws {
        let list = [SyncedSource(source(verify: false)), SyncedSource(source())]
        let yaml = SyncedSource.render(list)
        #expect(yaml.components(separatedBy: "verifyTLS: false\n").count == 2)
        #expect(try SyncedSource.parse(yaml) == list)
        #expect(!SyncedSource(source(verify: false)).applied(to: source()).verifyTLS)
    }

    @MainActor @Test func theFormSetsItAndChangingItNeedsAConnectionTest() {
        let form = ServerFormModel()
        #expect(form.verifyTLS)
        form.urlText = "https://nagios.lab.example"
        form.verifyTLS = false
        #expect(form.makeServer()?.verifyTLS == false)
        let editing = ServerFormModel(editing: source(verify: false), password: nil)
        #expect(!editing.verifyTLS)
        #expect(!editing.needsConnectionTest)
        editing.verifyTLS = true
        #expect(editing.needsConnectionTest)
        #expect(!ServerFormModel(duplicating: source(verify: false), password: nil).verifyTLS)
    }

    @Test func everyBackendGetsTheSetting() throws {
        #expect(try (source(verify: false).makeBackend(password: nil) as? NagiosClient)?.verifyTLS == false)
        #expect(try (source(verify: false, kind: .feed).makeBackend(password: nil) as? FeedClient)?.verifyTLS == false)
        #expect(try (source(kind: .feed).makeBackend(password: nil) as? FeedClient)?.verifyTLS == true)
        #if canImport(Security)
        #expect(try (source(verify: false, kind: .url).makeBackend(password: nil) as? URLMonitor)?.verifyTLS == false)
        #endif
    }
}
