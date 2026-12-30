import LocalAuthentication
import Security
import XCTest
import HerdyCore
@testable import HerdyApp

final class AssistantWorkflowTests: XCTestCase {
    @MainActor
    func testCredentialSaveConfirmsOnceAndMigratesToDataProtectionKeychain() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let settingsFile = root.appendingPathComponent("assistant.json")
        let legacy = Data("old-key".utf8) as CFData
        var hasLegacy = true
        var protectedKey: CFData?
        let makeStore = {
            AssistantSettingsStore(
                file: settingsFile,
                useDataProtection: true,
                updateKeychain: { query, attributes in
                    XCTAssertEqual((query as NSDictionary)[kSecUseDataProtectionKeychain] as? Bool, true)
                    guard protectedKey != nil else { return errSecItemNotFound }
                    protectedKey = ((attributes as NSDictionary)[kSecValueData] as? Data).map { $0 as CFData }
                    return errSecSuccess
                },
                addKeychain: { item, _ in
                    XCTAssertEqual((item as NSDictionary)[kSecAttrAccessible] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
                    XCTAssertNil((item as NSDictionary)[kSecAttrAccessControl])
                    protectedKey = ((item as NSDictionary)[kSecValueData] as? Data).map { $0 as CFData }
                    return errSecSuccess
                },
                deleteKeychain: { query in
                    if (query as NSDictionary)[kSecUseDataProtectionKeychain] as? Bool == true {
                        protectedKey = nil
                    } else {
                        hasLegacy = false
                    }
                    return errSecSuccess
                },
                readKeychain: { query, item in
                    let protected = (query as NSDictionary)[kSecUseDataProtectionKeychain] as? Bool == true
                    guard let key = protected ? protectedKey : (hasLegacy ? legacy : nil) else { return errSecItemNotFound }
                    item?.pointee = key
                    return errSecSuccess
                }
            )
        }
        var confirmations = 0
        var cancel = true
        let assistant = AssistantViewModel(store: makeStore()) {
            confirmations += 1
            if cancel { throw CancellationError() }
        }
        var profile = assistant.profile
        profile.model = "mock"
        do {
            try await assistant.save(profile, for: .openAI, key: "new-key")
            XCTFail("A canceled confirmation must stop the save")
        } catch is CancellationError {}
        XCTAssertNil(protectedKey)
        XCTAssertTrue(hasLegacy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: settingsFile.path))

        cancel = false
        try await assistant.save(profile, for: .openAI, key: "new-key")
        XCTAssertFalse(hasLegacy)
        let endpoint = try AssistantEndpoint(profile.baseURL)
        // A fresh store uses the saved credential without evaluating the save policy.
        let reopenedStore = makeStore()
        XCTAssertEqual(try reopenedStore.key(for: .openAI, endpoint: endpoint), "new-key")
        profile.model = "another-model"
        try await assistant.save(profile, for: .openAI, key: "")
        XCTAssertEqual(confirmations, 2)
    }

    @MainActor
    func testFirstUseMigratesLegacyKeyAcrossRelaunches() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var protected: Data?
        var legacyReads = 0
        var deletions = 0
        func launch() -> AssistantSettingsStore {
            AssistantSettingsStore(file: file, useDataProtection: true,
                addKeychain: { query, _ in
                    let item = query as NSDictionary
                    XCTAssertEqual(item[kSecUseDataProtectionKeychain] as? Bool, true)
                    protected = item[kSecValueData] as? Data
                    return errSecSuccess
                },
                deleteKeychain: { query in
                    XCTAssertNil((query as NSDictionary)[kSecUseDataProtectionKeychain])
                    XCTAssertEqual(protected, Data("fixture".utf8))
                    deletions += 1
                    return errSecSuccess
                },
                readKeychain: { query, item in
                    if (query as NSDictionary)[kSecUseDataProtectionKeychain] as? Bool == true {
                        guard let protected else { return errSecItemNotFound }
                        item?.pointee = protected as CFData
                    } else {
                        legacyReads += 1
                        item?.pointee = Data("fixture".utf8) as CFData
                    }
                    return errSecSuccess
                })
        }
        let endpoint = try AssistantEndpoint("https://example.com/v1")
        for _ in 0..<3 {
            XCTAssertEqual(try launch().key(for: .openAI, endpoint: endpoint), "fixture")
        }
        XCTAssertEqual(legacyReads, 1)
        XCTAssertEqual(deletions, 1)
    }

    @MainActor
    func testFlowchartRoutesRendersAndRevisesTheOpenVersion() async throws {
        let server = try AssistantMockServer()
        defer { server.stop() }
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let assistant = AssistantViewModel(paths: HerdyPaths(rootDir: root))
        try await configure(assistant, baseURL: server.baseURL + "/flowchart")
        try await assistant.saveDecisionProfile(.init(connection: .chatGateway, model: "mock-jev"), key: "")

        XCTAssertTrue(assistant.send("Create a flowchart for checkout", context: nil, siteName: nil, logs: nil))
        try await waitUntil { !assistant.isWorking }
        let original = try XCTUnwrap(assistant.turns.last)
        let diagram = try XCTUnwrap(original.flowchart, original.error ?? "")
        XCTAssertEqual(diagram.resolvedNodeKinds, ["start": .process, "check": .decision])
        XCTAssertEqual(diagram.edges.last?.label, "Retry")
        XCTAssertNil(assistant.openCanvasID)

        XCTAssertTrue(assistant.send("Gambarkan proses pembayaran second", context: nil, siteName: nil, logs: nil))
        try await waitUntil { !assistant.isWorking }
        XCTAssertEqual(assistant.turns.last?.flowchart?.title, "Second flowchart")

        var fullscreenWasRequested = false
        let rendering = try AssistantFlowchartView.makeRendering(
            for: diagram,
            openCanvas: { assistant.showCanvas(for: original.id) },
            openFullscreen: { fullscreenWasRequested = true }
        )
        let surface = try XCTUnwrap(rendering.processor.surfaceGroupModel["flowchart"])
        let column = try XCTUnwrap(surface.rootNode?.child(for: "child"))
        XCTAssertTrue(column.children(for: "children").contains { $0.type == "FlowchartPreview" })
        let actions = try XCTUnwrap(column.children(for: "children").first { $0.id == "actions" })
        let fullscreenButton = try XCTUnwrap(actions.children(for: "children").first { $0.id == "open_fullscreen" })
        let fullscreen = try XCTUnwrap(fullscreenButton.action(for: "action", userActivation: true))
        fullscreen()
        try await waitUntil { fullscreenWasRequested }
        XCTAssertNil(assistant.openCanvasID)

        let button = try XCTUnwrap(actions.children(for: "children").first { $0.id == "open_canvas" })
        let open = try XCTUnwrap(button.action(for: "action", userActivation: true))
        open()
        try await waitUntil { assistant.openCanvasID == original.id }

        XCTAssertTrue(assistant.send("Add a failure branch", context: nil, siteName: nil, logs: nil))
        try await waitUntil { !assistant.isWorking }
        let revision = try XCTUnwrap(assistant.turns.last)
        XCTAssertEqual(revision.flowchart?.title, "Revision of Checkout flowchart")
        XCTAssertEqual(assistant.openCanvasID, revision.id)
        XCTAssertEqual(assistant.turns.first?.flowchart, diagram)

        XCTAssertTrue(assistant.send("Add an invalid branch", context: nil, siteName: nil, logs: nil))
        try await waitUntil { !assistant.isWorking }
        XCTAssertEqual(assistant.turns.last?.error, AssistantError.invalidFlowchart.localizedDescription)
        XCTAssertEqual(assistant.openCanvasID, revision.id)

        XCTAssertTrue(assistant.send("Gambarkan proses offline", context: nil, siteName: nil, logs: nil))
        try await waitUntil { !assistant.isWorking }
        XCTAssertEqual(assistant.turns.last?.answer, "JSON reply")
        XCTAssertEqual(assistant.openCanvasID, revision.id)

        assistant.newChat()
        XCTAssertNil(assistant.openCanvasID)
    }

    @MainActor
    func testLoginKeychainOnlyPromptsOnManualRequestAndReusesApprovalAfterRestart() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var silentReads = 0
        var interactiveReads = 0
        func launch() -> AssistantViewModel {
            let store = AssistantSettingsStore(
                file: root.appendingPathComponent("assistant.json"), useDataProtection: false,
                readKeychain: { query, item in
                    if let context = (query as NSDictionary)[kSecUseAuthenticationContext] as? LAContext {
                        XCTAssertTrue(context.interactionNotAllowed)
                        silentReads += 1
                        if interactiveReads == 0 { return errSecInteractionNotAllowed }
                    } else {
                        interactiveReads += 1
                    }
                    item?.pointee = Data("fixture".utf8) as CFData
                    return errSecSuccess
                })
            return AssistantViewModel(store: store)
        }
        let assistant = launch()
        try await configure(assistant, baseURL: "https://example.com/v1")
        XCTAssertNil(try assistant.automaticQuickConfigClient())
        XCTAssertEqual(silentReads, 0)
        XCTAssertEqual(interactiveReads, 0)
        _ = try assistant.configuredClient()
        XCTAssertNotNil(try assistant.automaticQuickConfigClient())
        _ = try assistant.configuredClient()
        XCTAssertEqual(silentReads, 1)
        _ = try launch().configuredClient()
        XCTAssertEqual(silentReads, 2)
        XCTAssertEqual(interactiveReads, 1)
    }

    @MainActor
    func testDeniedLoginKeychainRequestIsNotRetried() throws {
        var reads = 0
        let store = AssistantSettingsStore(file: URL(fileURLWithPath: "/tmp/fixture.json"),
            useDataProtection: false, readKeychain: { _, _ in
                reads += 1
                return reads == 1 ? errSecInteractionNotAllowed : errSecUserCanceled
            })
        XCTAssertThrowsError(try store.key(account: "fixture"))
        XCTAssertEqual(reads, 2)
    }

    @MainActor
    func testQuickConfigClientDoesNotReopenPendingKeychainPrompt() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var reads = 0
        weak var pendingAssistant: AssistantViewModel?
        let store = AssistantSettingsStore(
            file: root.appendingPathComponent("assistant.json"), useDataProtection: false,
            readKeychain: { _, item in
                reads += 1
                if reads == 1 {
                    XCTAssertNil(try? pendingAssistant?.configuredClient())
                }
                item?.pointee = Data("fixture-key".utf8) as CFData
                return errSecSuccess
            })
        let assistant = AssistantViewModel(store: store)
        pendingAssistant = assistant
        try await configure(assistant, baseURL: "https://example.com/v1")
        _ = try assistant.configuredClient()
        _ = try assistant.configuredClient()
        XCTAssertEqual(reads, 1)
    }

    @MainActor
    func testConsecutiveMessagesReuseAuthorizedKeychainCredential() async throws {
        let server = try AssistantMockServer()
        defer { server.stop() }
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var keychainReads = 0
        let store = AssistantSettingsStore(file: root.appendingPathComponent("assistant.json"), readKeychain: { _, item in
            keychainReads += 1
            item?.pointee = Data("fixture-key".utf8) as CFData
            return errSecSuccess
        })
        let assistant = AssistantViewModel(store: store)
        try await configure(assistant, baseURL: server.baseURL + "/saved-credential")

        for message in ["First question", "Follow-up question"] {
            XCTAssertTrue(assistant.send(message, context: nil, siteName: nil, logs: nil))
            try await waitUntil { !assistant.isWorking }
            XCTAssertEqual(assistant.turns.last?.answer, "JSON reply")
            XCTAssertNil(assistant.turns.last?.error)
        }
        XCTAssertEqual(keychainReads, 1, "Each Keychain read can prompt for a password")
    }

    @MainActor
    func testVarlockToolSharesOnlyIssueCodesAndNeverRerunsProjectCLI() async throws {
        let server = try AssistantMockServer()
        defer { server.stop() }
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = HerdyPaths(rootDir: root.appendingPathComponent("herdy"))
        let project = root.appendingPathComponent("project")
        let cli = project.appendingPathComponent("node_modules/.bin/varlock")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        echo ran >> invocations
        echo '{"config":{"DEMO_PORT":{"value":"SENTINEL"},"SENTINEL_KEY":{}},"errors":{"configItems":{"DEMO_PORT":"SENTINEL Unable to coerce string to number","SENTINEL=secret":"raw"}}}'
        exit 1
        """
        try Data(script.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        try Data("DEMO_PORT=SENTINEL".utf8).write(to: project.appendingPathComponent(".env.schema"))
        try Data(#"{"scripts":{"dev":"node server.js"}}"#.utf8).write(to: project.appendingPathComponent("package.json"))
        try Data("health_route = \"\"\n".utf8).write(to: project.appendingPathComponent("herdy.toml"))
        let store = ConfigStore(paths: paths)
        _ = try store.link(name: "demo", path: project.path)
        _ = try store.setSiteOverride(siteName: "demo") { $0.varlockEnabled = true }
        let app = AppViewModel(engine: try HerdyEngine(paths: paths))
        defer { app.shutdown() }
        let site = try XCTUnwrap(app.sites.first)
        let assistant = app.assistant
        try await configure(assistant, baseURL: server.baseURL + "/varlock")
        app.openAssistant(for: site)
        assistant.diagnoseSelectedSite(using: app.diagnoseAssistantSite)
        try await waitUntil { !assistant.isWorking }
        XCTAssertEqual(assistant.turns.last?.diagnosis?.result.varlock?.issues.first?.reason, .number)
        XCTAssertTrue(assistant.send("Check environment", context: app.assistantContext(for: site),
                                     siteName: site.name, logs: nil, readSite: app.readAssistantSite))
        try await waitUntil { !assistant.isWorking }
        XCTAssertNil(assistant.turns.last?.error)
        XCTAssertEqual(assistant.turns.last?.summary, "Health checks disabled")
        XCTAssertEqual(try String(contentsOf: project.appendingPathComponent("invocations"), encoding: .utf8), "ran\n")
    }

    @MainActor
    func testDiagnosisUsesCompactContextAndRoutesA2UIButtonToSiteDetails() async throws {
        let server = try AssistantMockServer()
        defer { server.stop() }
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = HerdyPaths(rootDir: root.appendingPathComponent("herdy"))
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("<!doctype html>".utf8).write(to: project.appendingPathComponent("index.html"))
        try Data("health_route = \"\"\n".utf8).write(to: project.appendingPathComponent("herdy.toml"))
        _ = try ConfigStore(paths: paths).link(name: "demo", path: project.path)
        let app = AppViewModel(engine: try HerdyEngine(paths: paths))
        defer { app.shutdown() }
        let site = try XCTUnwrap(app.sites.first)
        let assistant = app.assistant
        app.openAssistant(for: site)

        // Manual diagnosis works before a model or credentials are configured.
        assistant.diagnoseSelectedSite(using: app.diagnoseAssistantSite)
        try await waitUntil { !assistant.isWorking }
        XCTAssertEqual(assistant.turns.last?.diagnosis?.result.health, .unavailable)
        XCTAssertTrue(assistant.turns.last?.history.isEmpty == true)

        try await configure(assistant, baseURL: server.baseURL + "/diagnosis")
        XCTAssertTrue(assistant.send("Why is this site down?", context: app.assistantContext(for: site),
                                     siteName: site.name, logs: nil, readSite: app.readAssistantSite))
        try await waitUntil { !assistant.isWorking }
        let diagnosis = try XCTUnwrap(assistant.turns.last?.diagnosis)
        XCTAssertEqual(diagnosis.result.process, .unmanaged)
        XCTAssertEqual(assistant.turns.last?.summary, "Health checks disabled")
        XCTAssertNil(assistant.turns.last?.error)

        let processor = try AssistantDiagnosisView.makeProcessor(for: diagnosis.result) {
            app.openAssistantDiagnosis(diagnosis.target)
        }
        let surface = try XCTUnwrap(processor.surfaceGroupModel["site_diagnosis"])
        let column = try XCTUnwrap(surface.rootNode?.child(for: "child"))
        let button = try XCTUnwrap(column.children(for: "children").first { $0.id == "site_details" })
        let action = try XCTUnwrap(button.action(for: "action", userActivation: true))
        action()
        try await waitUntil { app.selectedTab == .sites }
        XCTAssertEqual(app.selectedSiteID, site.id)
    }

    @MainActor
    func testConnectionUsesUnsavedProfileWithoutChangingSettingsOrChat() async throws {
        let server = try AssistantMockServer()
        defer { server.stop() }
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let assistant = AssistantViewModel(paths: HerdyPaths(rootDir: root))
        try await configure(assistant, baseURL: server.baseURL + "/json")
        XCTAssertTrue(assistant.send("Existing conversation", context: nil, siteName: nil, logs: nil))
        try await waitUntil { !assistant.isWorking }
        let savedProfile = assistant.profile
        let turnIDs = assistant.turns.map(\.id)
        let settingsFile = root.appendingPathComponent("assistant.json")
        let savedSettings = try Data(contentsOf: settingsFile)

        for provider in AssistantProvider.allCases {
            var draft = AssistantProfile(provider: provider)
            draft.baseURL = server.baseURL + "/connection-test/"
            draft.model = " draft-\(provider.rawValue) "
            draft.streaming = false
            try await assistant.testConnection(draft, for: provider, key: " draft-key ")
            do {
                try await assistant.testConnection(draft, for: provider, key: "invalid-key")
                XCTFail("Expected the provider to reject the test key")
            } catch let error as AssistantError {
                XCTAssertEqual(error, .httpStatus(401))
            }
        }

        XCTAssertEqual(assistant.settings.activeProvider, .openAI)
        XCTAssertEqual(assistant.profile, savedProfile)
        XCTAssertEqual(assistant.turns.map(\.id), turnIDs)
        XCTAssertEqual(try Data(contentsOf: settingsFile), savedSettings)
        XCTAssertFalse(try assistant.hasKey(for: .openAI, baseURL: server.baseURL + "/connection-test"))
        XCTAssertFalse(try assistant.hasKey(for: .anthropic, baseURL: server.baseURL + "/connection-test"))
    }

    @MainActor
    func testConfirmedActionsUseTheExistingSiteLifecycleExactlyOnce() async throws {
        let server = try AssistantMockServer()
        defer { server.stop() }
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = HerdyPaths(rootDir: root.appendingPathComponent("state"))
        let project = root.appendingPathComponent("demo")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data(#"{"scripts":{"dev":"vite"},"devDependencies":{"vite":"*"} }"#.utf8)
            .write(to: project.appendingPathComponent("package.json"))
        try Data("command = \"exec /bin/sleep 60\"\nhealth_route = \"\"\nport = 0\n".utf8)
            .write(to: project.appendingPathComponent("herdy.toml"))
        let configuration = ConfigStore(paths: paths)
        _ = try configuration.link(name: "demo", path: project.path)
        let engine = try HerdyEngine(paths: paths)
        let app = AppViewModel(engine: engine)
        defer { app.shutdown() }
        let site = try XCTUnwrap(app.sites.first)
        let assistant = app.assistant
        try await configure(assistant, baseURL: server.baseURL + "/actions")
        app.openAssistant(for: site)
        XCTAssertEqual(app.selectedTab, .assistant)
        XCTAssertEqual(assistant.site, AssistantSite(site))

        func propose(_ action: AssistantSiteAction) async throws -> AssistantViewModel.Confirmation {
            XCTAssertTrue(assistant.send("propose \(action.rawValue)", context: app.assistantContext(for: site), siteName: site.name, logs: nil))
            try await waitUntil { assistant.confirmation != nil }
            return try XCTUnwrap(assistant.confirmation)
        }

        let declined = try await propose(.start)
        assistant.resolve(declined, approved: false) { _, _ in
            XCTFail("A declined action reached the Herdy executor")
            return AssistantActionResult("Unexpected")
        }
        try await waitUntil { !assistant.isWorking }
        XCTAssertEqual(engine.supervisor.state(for: site.id), .stopped)
        XCTAssertEqual(assistant.turns.last?.outcome?.message, "You declined the action.")

        var executions: [AssistantSiteAction] = []
        for action: AssistantSiteAction in [.start, .restart, .refreshHealth, .stop] {
            let confirm = try await propose(action)
            XCTAssertEqual(confirm.proposal.action, action)
            XCTAssertEqual(confirm.site, AssistantSite(site))
            let priorState = engine.supervisor.state(for: site.id)
            for _ in 0..<2 {
                assistant.resolve(confirm, approved: true) { action, target in
                    executions.append(action)
                    return await app.performAssistantAction(action, on: target)
                }
            }
            try await waitUntil { !assistant.isWorking }
            let outcome = try XCTUnwrap(assistant.turns.last?.outcome)
            XCTAssertFalse(outcome.isError, outcome.message)
            XCTAssertTrue(assistant.turns.last?.summary.hasPrefix("Observed:") == true)
            let state = engine.supervisor.state(for: site.id)
            switch action {
            case .start, .restart:
                XCTAssertTrue(state.isRunning)
                XCTAssertNotEqual(state, priorState)
            case .refreshHealth:
                XCTAssertEqual(outcome.message, "Health checks disabled")
                XCTAssertEqual(state, priorState)
            case .stop:
                XCTAssertEqual(state, .stopped)
            }
        }
        XCTAssertEqual(executions, [.start, .restart, .refreshHealth, .stop])

        let stale = try await propose(.start)
        assistant.selectSite(nil)
        assistant.resolve(stale, approved: true) { _, _ in
            XCTFail("A confirmation from a different session reached the Herdy executor")
            return AssistantActionResult("Unexpected")
        }
        XCTAssertNil(assistant.confirmation)
        XCTAssertEqual(engine.supervisor.state(for: site.id), .stopped)

        app.openAssistant(for: site)
        try await configure(assistant, baseURL: server.baseURL + "/summary-error")
        let failingSummary = try await propose(.start)
        assistant.resolve(failingSummary, approved: true) { action, target in
            executions.append(action)
            return await app.performAssistantAction(action, on: target)
        }
        try await waitUntil { !assistant.isWorking }
        XCTAssertEqual(executions, [.start, .restart, .refreshHealth, .stop, .start])
        XCTAssertTrue(engine.supervisor.state(for: site.id).isRunning)
        XCTAssertEqual(assistant.turns.last?.outcome?.isError, false)
        XCTAssertEqual(assistant.turns.last?.error, "Provider returned HTTP 503.")

        let removed = try await propose(.stop)
        _ = try configuration.unlink(name: site.name)
        engine.refresh()
        assistant.resolve(removed, approved: true) { action, target in
            await app.performAssistantAction(action, on: target)
        }
        try await waitUntil { !assistant.isWorking }
        XCTAssertEqual(assistant.turns.last?.outcome?.message, "The selected site is no longer available.")
        XCTAssertTrue(engine.supervisor.state(for: site.id).isRunning)
    }

    @MainActor
    func testLogTurnsStayLocalAndSessionTracksProviderEndpointAndSite() async throws {
        let server = try AssistantMockServer()
        defer { server.stop() }
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let assistant = AssistantViewModel(paths: HerdyPaths(rootDir: root))
        let site = DetectedSite(id: "demo", name: "demo", domain: "demo.test", path: "/demo",
                                runtime: .staticSite, documentRoot: "/demo")
        assistant.selectSite(AssistantSite(site))
        try await configure(assistant, baseURL: server.baseURL + "/privacy")
        XCTAssertTrue(assistant.send("SENTINEL prompt", context: "Demo", siteName: "demo", logs: "SENTINEL log"))
        try await waitUntil { !assistant.isWorking }
        XCTAssertTrue(assistant.turns.last?.answer.contains("SENTINEL log") == true)
        XCTAssertTrue(assistant.send("Next question", context: "Demo", siteName: "demo", logs: nil))
        try await waitUntil { !assistant.isWorking }
        XCTAssertEqual(assistant.turns.last?.answer, "JSON reply")
        XCTAssertNil(assistant.turns.last?.error)

        assistant.selectSite(nil)
        XCTAssertTrue(assistant.turns.isEmpty)
        assistant.selectSite(AssistantSite(site))
        XCTAssertEqual(assistant.turns.count, 2)

        try await configure(assistant, baseURL: server.baseURL + "/json")
        XCTAssertTrue(assistant.turns.isEmpty)
        try await configure(assistant, baseURL: server.baseURL + "/privacy")
        XCTAssertEqual(assistant.turns.count, 2)
        try assistant.useProvider(.anthropic)
        XCTAssertTrue(assistant.turns.isEmpty)
        try assistant.useProvider(.openAI)
        XCTAssertEqual(assistant.turns.count, 2)

        let relaunched = AssistantViewModel(paths: HerdyPaths(rootDir: root))
        relaunched.selectSite(AssistantSite(site))
        XCTAssertTrue(relaunched.turns.isEmpty)
        XCTAssertEqual(relaunched.profile.baseURL, server.baseURL + "/privacy")
        assistant.newChat()
        XCTAssertTrue(assistant.turns.isEmpty)
    }

    @MainActor
    private func configure(_ assistant: AssistantViewModel, baseURL: String) async throws {
        var profile = AssistantProfile(provider: .openAI)
        profile.baseURL = baseURL
        profile.model = "mock"
        profile.streaming = false
        try await assistant.save(profile, for: .openAI, key: "")
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        if !condition() {
            throw NSError(domain: "AssistantWorkflowTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for Assistant state"])
        }
    }

    private func testDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
