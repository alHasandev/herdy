import Foundation
import LocalAuthentication
import Security
import XCTest
@testable import HerdyCore
@testable import HerdyApp

final class DecisionModelSettingsTests: XCTestCase {
    @MainActor
    func testSettingsCheckBothCredentialsWithoutReadingSecretsOrPrompting() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let profile = DecisionModelProfile(connection: .jev, model: "jev-latest")
        var queries: [String] = []
        let store = AssistantSettingsStore(file: file, useDataProtection: true, readKeychain: { query, _ in
            let attributes = query as NSDictionary
            let account = attributes[kSecAttrAccount] as? String ?? ""
            queries.append(account)
            XCTAssertNil(attributes[kSecReturnData])
            XCTAssertEqual(attributes[kSecReturnAttributes] as? Bool, true)
            XCTAssertEqual((attributes[kSecUseAuthenticationContext] as? LAContext)?.interactionNotAllowed, true)
            if account.contains("decision/jev"), attributes[kSecUseDataProtectionKeychain] as? Bool == true {
                return errSecItemNotFound
            }
            return errSecSuccess
        })
        let assistant = AssistantViewModel(store: store)
        XCTAssertTrue(try assistant.hasKey(for: .openAI, baseURL: assistant.profile.baseURL))
        XCTAssertTrue(try assistant.hasDecisionKey(profile))
        XCTAssertEqual(queries.count, 3)
        XCTAssertTrue(queries.first?.contains("\nopenAI\n") == true)
        XCTAssertTrue(queries.dropFirst().allSatisfy { $0.contains("\ndecision/jev\n") })
    }

    func testSavedChatSettingsDecodeWithoutDecisionProfile() throws {
        let prior = AssistantSettings()
        let data = try JSONEncoder().encode(prior)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(json["decision"])
        XCTAssertNil(try JSONDecoder().decode(AssistantSettings.self, from: data).decision)
    }

    @MainActor
    func testDecisionProfilePersistsIndependentlyOfChatProfile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = HerdyPaths(rootDir: root)
        let assistant = AssistantViewModel(paths: paths)
        var chat = assistant.profile
        chat.baseURL = "http://localhost:20128/v1"
        chat.model = "chat-model"
        try await assistant.save(chat, for: .openAI, key: "")

        let decision = DecisionModelProfile(connection: .chatGateway, model: " openrouter/typesafe/jev-1.14 ")
        try await assistant.saveDecisionProfile(decision, key: "")

        let reopened = AssistantViewModel(paths: paths)
        XCTAssertEqual(reopened.profile, chat)
        XCTAssertEqual(reopened.settings.decision?.connection, .chatGateway)
        XCTAssertEqual(reopened.settings.decision?.model, "openrouter/typesafe/jev-1.14")

        try await reopened.saveDecisionProfile(DecisionModelProfile(), key: "")
        XCTAssertEqual(AssistantViewModel(paths: paths).settings.decision?.connection, .off)
    }

    @MainActor
    func testUnsavedDecisionConnectionReusesSavedChatGateway() async throws {
        let server = try AssistantMockServer()
        defer { server.stop() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let assistant = AssistantViewModel(paths: HerdyPaths(rootDir: root))
        var chat = assistant.profile
        chat.baseURL = server.baseURL + "/decision-test/v1"
        chat.model = "chat-model"
        try await assistant.save(chat, for: .openAI, key: "")

        for model in ["openrouter/typesafe/jev-1.14", "cf/@cf/cloudflare/clef-flash"] {
            let draft = DecisionModelProfile(connection: .chatGateway, model: model)
            try await assistant.testDecisionConnection(draft, key: "")
        }
        XCTAssertNil(assistant.settings.decision)
        XCTAssertEqual(assistant.profile, chat)
    }

    func testGatewayModelIDsAndBaseURLVariants() throws {
        let options = ["red": "The color red", "blue": "The color blue"]
        for model in ["openrouter/typesafe/jev-1.14", "cf/@cf/cloudflare/clef-flash"] {
            for suffix in ["", "/v1", "/v1/systemone/"] {
                let client = try DecisionModelClient(
                    systemOneBaseURL: "https://router.example/gateway" + suffix,
                    model: model,
                    apiKey: "fixture-key"
                )
                let request = try client.makeRequest(state: "A red apple.", instructions: "Choose the color.", options: options)
                XCTAssertEqual(request.url?.absoluteString, "https://router.example/gateway/v1/systemone")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
                XCTAssertEqual(body["model"] as? String, model)
                let questions = try XCTUnwrap(body["questions"] as? [String: [String: Any]])
                XCTAssertEqual(questions["selection"]?["type"] as? String, "choice")
                XCTAssertEqual(questions["selection"]?["criteria"] as? [String: String], options)
            }
        }
    }

    func testCloudflareRequestUsesAccountAndShortModelSelector() throws {
        let account = String(repeating: "a", count: 32)
        let client = try DecisionModelClient(
            cloudflareAccountID: account, model: "@cf/cloudflare/clef-flash", apiKey: "fixture-token"
        )
        let request = try client.makeRequest(state: "A red apple.", instructions: "Choose the color.", options: ["red": "Red", "blue": "Blue"])
        XCTAssertEqual(request.url?.path, "/client/v4/accounts/\(account)/ai/run/@cf/cloudflare/clef-flash")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "clef-flash")
    }

    func testDecodesOnlyValidChoicesFromBothResponseEnvelopes() throws {
        let options = ["red": "Red", "blue": "Blue"]
        let valid = #"{"answers":{"selection":{"choice":"red","probabilities":{"red":0.9,"blue":0.1}}}}"#
        let wrapped = #"{"success":true,"result":\#(valid)}"#
        for payload in [valid, wrapped] {
            let choice = try DecisionModelClient.decodeChoice(Data(payload.utf8), options: options)
            XCTAssertEqual(choice.choice, "red")
            XCTAssertEqual(choice.probabilities, ["red": 0.9, "blue": 0.1])
        }
        let unknown = valid.replacingOccurrences(of: "\"choice\":\"red\"", with: "\"choice\":\"green\"")
        XCTAssertThrowsError(try DecisionModelClient.decodeChoice(Data(unknown.utf8), options: options))
        XCTAssertThrowsError(try DecisionModelClient.decodeChoice(Data(#"{"choices":[]}"#.utf8), options: options))
    }
}
