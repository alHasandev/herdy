import Foundation
import PDFKit
import SwiftUI
import XCTest
@testable import HerdyApp
@testable import HerdyCore

final class FeatureGraphWorkflowTests: XCTestCase {
    func testProviderRequestsContainOnlyTheReviewedEvidenceAndNoTools() throws {
        let (root, evidence) = try sampleEvidence()
        defer { try? FileManager.default.removeItem(at: root) }
        try #"{"dependencies":{"react":"PRIVATE_VERSION"}}"#.write(
            to: root.appendingPathComponent("package.json"), atomically: true, encoding: .utf8
        )
        let stack = FeatureGraphTechnology.select(from: SiteStackDetector.scan(path: root.path), context: [], evidence: [evidence])
        for provider in AssistantProvider.allCases {
            var profile = AssistantProfile(provider: provider)
            profile.baseURL = "http://localhost:9999/v1"
            profile.model = "mock"
            let client = try AssistantClient(provider: provider, profile: profile, apiKey: nil)
            XCTAssertThrowsError(try client.featureGraphRequest(context: [], evidence: []))
            let prepared = try client.featureGraphRequest(context: [], evidence: [evidence], technologyStack: stack)
            XCTAssertEqual(prepared.request.value(forHTTPHeaderField: "User-Agent"), "Herdy-Feature-Graph/1.0")
            let data = try XCTUnwrap(prepared.request.httpBody)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNil(body["tools"])
            let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
            XCTAssertEqual(messages.filter { $0["role"] == "user" }.count, 1)
            let input = try XCTUnwrap(messages.last?["content"])
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
            let snippets = try XCTUnwrap(payload["evidence"] as? [[String: Any]])
            XCTAssertEqual(snippets.count, 1)
            XCTAssertEqual(snippets.first?["code"] as? String, evidence.excerpt)
            XCTAssertFalse(input.contains("REMOVED"))
            XCTAssertFalse(input.contains(evidence.reference.fingerprint))
            XCTAssertFalse(input.contains("PRIVATE_VERSION"))
            XCTAssertFalse(input.contains("package.json"))
            let technologies = try XCTUnwrap(payload["technologyStack"] as? [[String: String]])
            XCTAssertTrue(technologies.contains(["name": "React", "category": "Frameworks"]))
            let withoutStack = try client.featureGraphRequest(context: [], evidence: [evidence])
            let omittedBody = try XCTUnwrap(withoutStack.request.httpBody)
            XCTAssertFalse(String(decoding: omittedBody, as: UTF8.self).contains("PRIVATE_VERSION"))
            let omittedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: omittedBody) as? [String: Any])
            let omittedMessages = try XCTUnwrap(omittedJSON["messages"] as? [[String: String]])
            let omittedInput = try XCTUnwrap(omittedMessages.last?["content"])
            XCTAssertFalse(omittedInput.contains("technologyStack"))
            XCTAssertEqual(prepared.references, ["e1": evidence.reference])
        }
    }

    @MainActor
    func testBothProvidersGenerateDiagramAndAllFormatsExport() async throws {
        let (root, evidence) = try sampleEvidence()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try AssistantMockServer()
        defer { server.stop() }
        for provider in AssistantProvider.allCases {
            var profile = AssistantProfile(provider: provider)
            profile.baseURL = server.baseURL + "/feature/v1"
            profile.model = "mock"
            let client = try AssistantClient(provider: provider, profile: profile, apiKey: nil)
            let branch = try await client.featureGraph(path: [], context: [], evidence: [evidence])
            XCTAssertEqual(branch.diagram.nodes.map { $0.title.text(.english) }, ["Checkout", "Notify"])
            XCTAssertEqual(branch.diagram.nodes.map { $0.title.text(.indonesian) }, ["Pembayaran", "Beri tahu"])
            XCTAssertTrue(branch.diagram.edges.first?.inferred == true)
            XCTAssertEqual(branch.references, ["e1": evidence.reference])
            let markdown = try FeatureGraphCanvas.export(branch, format: .markdown, colorScheme: .light, stale: true)
            XCTAssertTrue(String(decoding: markdown, as: UTF8.self).contains("[Inference]"))
            XCTAssertTrue(String(decoding: markdown, as: UTF8.self).contains("Source changed"))
            let indonesian = try FeatureGraphCanvas.export(branch, language: .indonesian,
                                                            format: .markdown, colorScheme: .light, stale: true)
            XCTAssertTrue(String(decoding: indonesian, as: UTF8.self).contains("[Dugaan]"))
            XCTAssertTrue(String(decoding: indonesian, as: UTF8.self).contains("Kode sumber berubah"))
            let png = try FeatureGraphCanvas.export(branch, language: .indonesian, format: .png, colorScheme: .light, stale: false)
            XCTAssertNotNil(NSImage(data: png))
            let pdf = try FeatureGraphCanvas.export(branch, format: .pdf, colorScheme: .dark, stale: false)
            let document = try XCTUnwrap(PDFDocument(data: pdf))
            XCTAssertEqual(document.pageCount, 1)
            XCTAssertTrue(document.string?.contains("Inference") == true)
            let indonesianPDF = try FeatureGraphCanvas.export(branch, language: .indonesian,
                                                               format: .pdf, colorScheme: .light, stale: false)
            XCTAssertTrue(PDFDocument(data: indonesianPDF)?.string?.contains("Dugaan") == true)

            let context = branch.diagram.nodes.prefix(1).map(FeatureGraphContext.init)
            let flow = try await client.featureGraph(path: ["checkout"], context: context, evidence: [evidence])
            XCTAssertEqual(flow.flowchartNodeKinds["checkout"], .decision)
            let flowMarkdown = try FeatureGraphCanvas.export(flow, format: .markdown, colorScheme: .light, stale: false)
            XCTAssertTrue(String(decoding: flowMarkdown, as: UTF8.self).contains(#"step_1{"Checkout"}"#))
            let flowPNG = try FeatureGraphCanvas.export(flow, format: .png, colorScheme: .light, stale: false)
            XCTAssertNotNil(NSImage(data: flowPNG))
        }
    }

    @MainActor
    func testIndexedSiteDrillsDownAndPreservesSavedTreeAfterFailedRegeneration() async throws {
        guard ProcessInfo.processInfo.environment["HERDY_TEST_GITNEXUS"] == "1" else {
            throw XCTSkip("Enable with HERDY_TEST_GITNEXUS=1 and GitNexus installed.")
        }
        let (root, _) = try sampleEvidence()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = root.appendingPathComponent("repo", isDirectory: true)
        let siteURL = repository.appendingPathComponent("apps/web", isDirectory: true)
        try FileManager.default.createDirectory(at: siteURL, withIntermediateDirectories: true)
        let source = siteURL.appendingPathComponent("controller.ts")
        try """
        function notify() { return "queued"; }
        export function checkout() { return notify(); }
        """.write(to: source, atomically: true, encoding: .utf8)
        try #"export function checkoutOther() { return "outside"; }"#.write(
            to: repository.appendingPathComponent("other.ts"), atomically: true, encoding: .utf8
        )
        try git(["init", "-q"], in: repository)
        try git(["add", "."], in: repository)
        try git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.test", "commit", "-qm", "fixture"], in: repository)
        let index = CodeGraphIndex(registryHome: root.appendingPathComponent("registry", isDirectory: true))
        try await index.refresh(in: repository)
        let paths = HerdyPaths(rootDir: root)
        let site = DetectedSite(id: "web", name: "Web", domain: "web.test", path: siteURL.path,
                                runtime: .staticSite, documentRoot: siteURL.path)
        let server = try AssistantMockServer()
        defer { server.stop() }
        let assistant = AssistantViewModel(paths: paths)
        var profile = AssistantProfile(provider: .openAI)
        profile.baseURL = server.baseURL + "/feature"
        profile.model = "mock"
        try await assistant.save(profile, for: .openAI, key: "")
        let model = FeatureGraphModel(site: site, index: index, assistant: assistant, paths: paths)
        model.load()
        model.prepareCurrent()
        try await waitForActivity(model)
        XCTAssertNotNil(model.review)
        model.review = nil
        XCTAssertNil(model.branch)

        for branch in [[], ["notify"], ["notify", "checkout"], ["notify", "checkout", "checkout"]] {
            if branch.isEmpty {
                model.prepareCurrent()
            } else {
                model.navigate(to: branch)
            }
            try await waitForActivity(model)
            let review = try XCTUnwrap(model.review, model.error ?? "")
            XCTAssertTrue(review.evidence.allSatisfy { $0.reference.symbol.path.hasPrefix("apps/web/") })
            if !review.evidence.contains(where: { $0.excerpt.contains("function checkout()") }) {
                let matches = try await model.search("checkout", reviewID: review.id)
                let checkout = try XCTUnwrap(matches?.symbols.first)
                XCTAssertNil(model.add(checkout, reviewID: review.id))
            }
            model.generate(reviewID: review.id)
            try await waitForActivity(model)
            XCTAssertEqual(model.branch?.path, branch, model.error ?? "")
        }

        let original = try XCTUnwrap(model.tree)
        let relaunched = FeatureGraphModel(site: site, index: index, assistant: assistant, paths: paths)
        relaunched.load()
        XCTAssertEqual(relaunched.tree, original)
        relaunched.navigate(to: ["notify", "checkout", "checkout"])
        XCTAssertEqual(relaunched.path.count, 3)
        XCTAssertNil(relaunched.review)
        try FileManager.default.removeItem(at: source)
        relaunched.checkReferences()
        XCTAssertTrue(relaunched.stale)
        try "export function checkout() { return 1; }".write(to: source, atomically: true, encoding: .utf8)
        relaunched.navigate(to: [])

        profile.model = "unavailable"
        try await assistant.save(profile, for: .openAI, key: "")
        relaunched.prepareCurrent()
        try await waitForActivity(relaunched)
        relaunched.generate(reviewID: try XCTUnwrap(relaunched.review).id)
        try await waitForActivity(relaunched)
        XCTAssertNotNil(relaunched.error)
        XCTAssertEqual(relaunched.tree, original)

        profile.model = "mock"
        try await assistant.save(profile, for: .openAI, key: "")
        let graphFolder = root.appendingPathComponent("feature-graphs", isDirectory: true)
        let backup = root.appendingPathComponent("graph-backup", isDirectory: true)
        try FileManager.default.moveItem(at: graphFolder, to: backup)
        try "block writes".write(to: graphFolder, atomically: true, encoding: .utf8)
        relaunched.prepareCurrent()
        try await waitForActivity(relaunched)
        relaunched.generate(reviewID: try XCTUnwrap(relaunched.review).id)
        try await waitForActivity(relaunched)
        XCTAssertNotNil(relaunched.error)
        XCTAssertEqual(relaunched.tree, original)
        try FileManager.default.removeItem(at: graphFolder)
        try FileManager.default.moveItem(at: backup, to: graphFolder)
        let restored = FeatureGraphModel(site: site, index: index, assistant: assistant, paths: paths)
        restored.load()
        XCTAssertEqual(restored.tree, original)
    }

    @MainActor
    private func waitForActivity(_ model: FeatureGraphModel) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while model.activity != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(model.activity)
    }

    private func git(_ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + arguments
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    private func sampleEvidence() throws -> (URL, FeatureGraphEvidence) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "// REMOVED\nfunction checkout() {}\n".write(to: root.appendingPathComponent("checkout.ts"), atomically: true, encoding: .utf8)
        let symbol = CodeGraphSymbol(id: "checkout", name: "checkout", path: "checkout.ts", kind: "Function", line: 2)
        let evidence = try XCTUnwrap(FeatureGraphEvidence(symbol: symbol, site: root, worktree: root))
        return (root, evidence)
    }
}
