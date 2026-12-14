import Foundation
import Observation
import Testing
@testable import PollyKit

@MainActor
struct ServerFormTests {
    private let custom = NagiosServer(name: "Production", baseURL: URL(string: "https://mon.example.com/ops")!,
                                      username: "alice", enabled: false, kind: .nagios, notifications: true)
    private let hostNamed = NagiosServer(name: "www.example.com", baseURL: URL(string: "https://www.example.com/health")!,
                                         username: "", kind: .url)

    @Test func editFormIsPrefilledAndKeepsTheServerIdentity() throws {
        let model = ServerFormModel(editing: custom, password: "pw")
        #expect(model.isEditing)
        #expect(model.kind == .nagios)
        #expect(model.urlText == "https://mon.example.com/ops")
        #expect(model.name == "Production")
        #expect(model.username == "alice")
        #expect(model.password == "pw")
        #expect(model.checkState == .idle)

        model.name = "Prod"
        let saved = try #require(model.makeServer())
        #expect(saved.id == custom.id)
        #expect(saved.name == "Prod")
        #expect(saved.enabled == false)
        #expect(saved.notifications == true)
    }

    @Test func aNameThatIsJustTheHostIsLeftEmptySoItFollowsTheURL() throws {
        let model = ServerFormModel(editing: hostNamed, password: nil)
        #expect(model.name == "")
        #expect(model.urlText == "https://www.example.com/health")
        model.urlText = "https://shop.example.com/health"
        #expect(try #require(model.makeServer()).name == "shop.example.com")
    }

    @Test func duplicateFormMakesANewServerWithTheSameSettings() throws {
        let model = ServerFormModel(duplicating: custom, password: "pw")
        #expect(!model.isEditing)
        #expect(model.name == "Production copy")
        #expect(model.password == "pw")
        let copy = try #require(model.makeServer())
        #expect(copy.id != custom.id)
        #expect(copy.baseURL == custom.baseURL)
        #expect(copy.username == "alice")
        #expect(copy.kind == .nagios)
        #expect(copy.enabled)
        #expect(copy.notifications)

        #expect(ServerFormModel(duplicating: hostNamed, password: nil).name == "")
    }

    @Test func editingOnlyTestsTheConnectionWhenTheConnectionChanged() {
        let model = ServerFormModel(editing: custom, password: "pw")
        #expect(!model.needsConnectionTest)
        model.name = "Renamed"
        #expect(!model.needsConnectionTest)
        model.password = "other"
        #expect(model.needsConnectionTest)
        model.password = "pw"
        model.urlText = "https://mon2.example.com"
        #expect(model.needsConnectionTest)

        #expect(ServerFormModel().needsConnectionTest)
        #expect(ServerFormModel(duplicating: custom, password: "pw").needsConnectionTest)
    }

    @Test func aCustomHeaderReplacesTheUsername() throws {
        let model = ServerFormModel(kind: .feed)
        model.urlText = "https://portal.example.com/polly/feed?list=mine"
        #expect(model.parsedURL?.absoluteString == "https://portal.example.com/polly/feed?list=mine")
        model.username = "alice"
        model.authentication = .header
        #expect(!model.canSubmit)
        model.headerName = " X API "
        #expect(model.headerNameProblem != nil)
        #expect(!model.canSubmit)
        model.headerName = " X-API-Key "
        #expect(model.headerNameProblem == nil)
        model.password = "k3y"
        let server = try #require(model.makeServer())
        #expect(server.authHeader == "X-API-Key")
        #expect(server.username == "")
        #expect(server.kind == .feed)

        model.authentication = .basic
        #expect(try #require(model.makeServer()).authHeader == nil)
        #expect(try #require(model.makeServer()).username == "alice")
    }

    @Test func editingAHeaderSourceKeepsTheHeader() {
        let source = NagiosServer(name: "Tickets", baseURL: URL(string: "https://portal.example.com/feed")!, username: "",
                                  kind: .feed, authHeader: "Authorization")
        let model = ServerFormModel(editing: source, password: "Bearer t")
        #expect(model.authentication == .header)
        #expect(model.headerName == "Authorization")
        #expect(model.password == "Bearer t")
        #expect(!model.needsConnectionTest)
        model.headerName = "X-API-Key"
        #expect(model.needsConnectionTest)
    }

    @Test func pastedCredentialsSwitchBackToUsernameAndPassword() {
        let model = ServerFormModel(kind: .feed)
        model.authentication = .header
        model.urlText = "https://alice:pw@portal.example.com/feed"
        #expect(model.authentication == .basic)
        #expect(model.username == "alice")
    }

    @Test func updateSavesInPlaceAndForgetsTheOldStatusWhenTheURLChanged() throws {
        let store = try ServerStore(fileURL: nil, credentials: InMemoryCredentialStore())
        let other = NagiosServer(name: "Other", baseURL: URL(string: "https://other.example.com")!, username: "")
        try store.add(custom, password: "pw")
        try store.add(other, password: nil)
        let monitor = MonitorModel(store: store, session: StubProtocol.session())

        let form = try monitor.editForm(for: custom)
        #expect(form.password == "pw")
        form.name = "Renamed"
        form.password = "new"
        try monitor.update(try #require(form.makeServer()), password: form.password)
        #expect(monitor.servers.map(\.name) == ["Renamed", "Other"])
        #expect(try store.password(for: custom.id) == "new")

        let duplicate = try monitor.duplicateForm(for: other)
        #expect(duplicate.urlText == "https://other.example.com")
    }
}

@MainActor
struct ServerFormObservationTests {
    /// The form's buttons follow `canSubmit`; pasting a whole URL at once must notify them too.
    @Test(arguments: ["https://nagios.example.com", "https://alice:pw@nagios.example.com/nagios/"])
    func pastingAURLNotifiesObservers(pasted: String) {
        let model = ServerFormModel()
        final class Flag: @unchecked Sendable { var value = false }
        let changed = Flag()
        withObservationTracking { _ = model.canSubmit } onChange: { changed.value = true }
        model.urlText = pasted
        #expect(changed.value)
        #expect(model.canSubmit)
    }
}

@MainActor
struct ServerFormFieldTests {
    /// A text field ignores a value rewritten while it is setting it, so the field binding keeps the pasted
    /// text for this update and strips the credentials on the next turn of the main actor.
    @Test func theURLFieldStripsPastedCredentialsOnTheNextTurn() async throws {
        let model = ServerFormModel()
        model.urlFieldText = "https://alice:pw@nagios.example.com/nagios/"
        #expect(model.urlFieldText == "https://alice:pw@nagios.example.com/nagios/")
        #expect(model.canSubmit)
        for _ in 0..<10 where model.urlText.contains("@") { await Task.yield() }
        #expect(model.urlText == "https://nagios.example.com")
        #expect(model.username == "alice")
        #expect(model.password == "pw")
    }

    @Test func typingOnAfterAPasteWinsOverTheDelayedRewrite() async {
        let model = ServerFormModel()
        model.urlFieldText = "https://alice:pw@nagios.example.com"
        model.urlFieldText = "https://bob@other.example.com"
        for _ in 0..<10 { await Task.yield() }
        #expect(model.urlText == "https://other.example.com")
        #expect(model.username == "bob")
    }
}

/// Icinga is one entry in the Type control, with a choice of how to connect: Icinga Web with the user's own login,
/// or the REST API with an API user.
@MainActor struct IcingaConnectionChoiceTests {
    @Test func bothIcingaKindsAreOneTypeChoice() {
        #expect(BackendKind.typeChoices == [.nagios, .icinga, .url, .feed])
        #expect(BackendKind.icingaAPI.typeChoice == .icinga)
        #expect(BackendKind.icinga.typeChoice == .icinga)
        #expect(BackendKind.nagios.typeChoice == .nagios)
        #expect(BackendKind.icinga.connectionChoices == [.icinga, .icingaAPI])
        #expect(BackendKind.icingaAPI.connectionChoices == [.icinga, .icingaAPI])
        #expect(BackendKind.nagios.connectionChoices.isEmpty)
        #expect(BackendKind.icinga.displayName == "Icinga" && BackendKind.icingaAPI.displayName == "Icinga")
    }

    @Test func choosingIcingaStartsWithTheWebLogin() {
        let model = ServerFormModel(kind: .nagios)
        model.typeChoice = .icinga
        #expect(model.kind == .icinga)
        model.kind = .icingaAPI
        // Choosing the type it already has keeps the connection.
        model.typeChoice = .icinga
        #expect(model.kind == .icingaAPI)
        model.typeChoice = .url
        #expect(model.kind == .url)
    }

    @Test func icingaWebURLsKeepTheIcingaWebPath() {
        func parse(_ text: String) -> String? { ServerURLParser.parse(text, kind: .icinga)?.baseURL.absoluteString }
        #expect(parse("https://icinga.example.com/icingaweb2/icingadb/services?service.state.is_problem=y#x")
                == "https://icinga.example.com/icingaweb2")
        #expect(parse("https://icinga.example.com/icingaweb2/dashboard") == "https://icinga.example.com/icingaweb2")
        // Icinga Web served at the root of its host.
        #expect(parse("https://icinga.example.com/icingadb/hosts") == "https://icinga.example.com")
        #expect(parse("https://icinga.example.com/icingaweb2/") == "https://icinga.example.com/icingaweb2")
        // No port is added: Icinga Web is a normal website.
        #expect(parse("icinga.example.com/icingaweb2") == "https://icinga.example.com/icingaweb2")
        #expect(ServerURLParser.parse("https://arnold:pw@icinga.example.com/icingaweb2", kind: .icinga)?.username == "arnold")
    }
}
