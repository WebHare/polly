import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PollyKit

struct HostDetailTests {
    @Test func decodesASingleHost() throws {
        let json = """
            {"result":{"type_code":0},
             "data":{"host":{"name":"web1","status":4,"last_state_change":1731590000000,"last_check":1731590060000,
                             "plugin_output":"PING CRITICAL","problem_has_been_acknowledged":true,
                             "scheduled_downtime_depth":1,"state_type":1,"current_attempt":10,"max_attempts":10}}}
            """
        let envelope: StatusJSONEnvelope<HostPayload> = try NagiosClient.decode(data: Data(json.utf8), statusCode: 200)
        let check = try #require(envelope.data?.host.check(named: ""))
        #expect(check.state == .down)
        #expect(check.output == "PING CRITICAL")
        #expect(check.since == Date(timeIntervalSince1970: 1_731_590_000))
        #expect(check.acknowledged)
        #expect(check.downtimeDepth == 1)
        #expect(check.checkAttempt == CheckAttempt(hard: true, current: 10, max: 10))
    }

    @Test func servicesOfAHostIncludeHealthyOnesSortedByName() throws {
        let json = """
            {"result":{"type_code":0},
             "data":{"servicelist":{"web1":{"HTTP":{"status":16,"plugin_output":"down"},
                                            "Disk":{"status":2,"plugin_output":"fine"},
                                            "Load":{"status":1}}}}}
            """
        let envelope: StatusJSONEnvelope<ServiceListPayload> = try NagiosClient.decode(data: Data(json.utf8), statusCode: 200)
        let checks = try #require(envelope.data?.checks(of: "web1"))
        #expect(checks.map(\.name) == ["Disk", "HTTP", "Load"])
        #expect(checks.map(\.state) == [.ok, .critical, .pending])
    }

    @Test func unknownHostIsAnError() throws {
        let json = """
            {"result":{"type_code":6,"type_text":"Option Value Invalid","message":"The host 'nope' could not be found."}}
            """
        #expect(throws: NagiosClientError.queryFailed("The host 'nope' could not be found.")) {
            let _: StatusJSONEnvelope<HostPayload> = try NagiosClient.decode(data: Data(json.utf8), statusCode: 200)
        }
    }

    @Test func checkStateWords() {
        #expect(CheckState.ok.word == "OK")
        #expect(CheckState.down.word == "DOWN")
        #expect(CheckState.critical.isProblem)
        #expect(!CheckState.pending.isProblem)
        #expect(!CheckState.up.isProblem)
    }
}
