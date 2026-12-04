import Foundation
import XCTest
@testable import HerdyCore

final class FeatureGraphTests: XCTestCase {
    func testTechnologyStackNarrowsToTheBranchAndSharesOnlyNamesAndCategories() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try #"{"require":{"laravel/framework":"PRIVATE_VERSION"}}"#.write(
            to: root.appendingPathComponent("composer.json"), atomically: true, encoding: .utf8
        )
        try #"{"dependencies":{"react":"^19","ioredis":"^5","vitest":"^3"}}"#.write(
            to: root.appendingPathComponent("package.json"), atomically: true, encoding: .utf8
        )
        try #"function checkout() { return Illuminate\Payment::submit(); }"#.write(
            to: root.appendingPathComponent("checkout.php"), atomically: true, encoding: .utf8
        )
        let scan = SiteStackDetector.scan(path: root.path)
        let evidence = try XCTUnwrap(FeatureGraphEvidence(symbol: symbol("checkout.php"), site: root, worktree: root))
        let overview = FeatureGraphTechnology.select(from: scan, context: [], evidence: [evidence])
        XCTAssertEqual(Set(overview.map(\.name)), ["Laravel", "React", "Redis client", "PHP"])
        let context = try FeatureGraphDiagram.decodeModelResponse(diagramJSON).nodes.prefix(1).map(FeatureGraphContext.init)
        let branch = FeatureGraphTechnology.select(from: scan, context: context, evidence: [evidence])
        XCTAssertEqual(branch.map(\.name), ["Laravel", "PHP"])
        XCTAssertTrue(FeatureGraphTechnology.select(from: scan, context: context, evidence: []).isEmpty)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(branch)) as? [[String: String]])
        XCTAssertEqual(payload, [["name": "Laravel", "category": "Frameworks"], ["name": "PHP", "category": "Languages"]])
    }

    func testEvidenceStaysInsideSiteAndTracksSourceChanges() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let site = root.appendingPathComponent("apps/web", isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        let file = site.appendingPathComponent("checkout.ts")
        let sibling = root.appendingPathComponent("apps/shared.ts")
        try "const outside = true;".write(to: sibling, atomically: true, encoding: .utf8)
        try "// before\nfunction checkout() { return 42; }\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: site.appendingPathComponent("shared.ts"), withDestinationURL: sibling)

        let scope = try CodeGraphQuery.featureScope(site: site, root: root)
        let query = try CodeGraphQuery.search("checkout flow", limit: 20, scope: scope)
        XCTAssertTrue(query.contains(#"n.filePath STARTS WITH "apps/web/""#))
        XCTAssertLessThan(try XCTUnwrap(query.range(of: scope)).lowerBound,
                          try XCTUnwrap(query.range(of: "LIMIT 20")).lowerBound)
        XCTAssertNil(FeatureGraphEvidence(symbol: symbol("apps/shared.ts"), site: site, worktree: root))
        XCTAssertNil(FeatureGraphEvidence(symbol: symbol("apps/web/shared.ts"), site: site, worktree: root))
        let evidence = try XCTUnwrap(FeatureGraphEvidence(symbol: symbol("apps/web/checkout.ts", line: 2), site: site, worktree: root))
        XCTAssertTrue(evidence.excerpt.hasPrefix("function checkout()"))
        XCTAssertFalse(evidence.excerpt.contains("// before"))
        XCTAssertTrue(evidence.reference.isCurrent(in: site, worktree: root))
        try "function checkout() {}".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertFalse(evidence.reference.isCurrent(in: site, worktree: root))
        try FileManager.default.removeItem(at: file)
        XCTAssertFalse(evidence.reference.isCurrent(in: site, worktree: root))
    }

    func testRejectsUnknownCitationsAndBrokenLinksAndExportsInferences() throws {
        let valid = try FeatureGraphDiagram.decodeModelResponse(diagramJSON)
        XCTAssertNoThrow(try valid.validated(referenceIDs: ["e1"]))
        XCTAssertThrowsError(try valid.validated(referenceIDs: ["e2"]))
        XCTAssertThrowsError(try FeatureGraphDiagram.decodeModelResponse("{"))
        let broken = try FeatureGraphDiagram.decodeModelResponse(diagramJSON.replacingOccurrences(of: #""to":"b""#, with: #""to":"missing""#))
        XCTAssertThrowsError(try broken.validated(referenceIDs: ["e1"]))
        let export = valid.mermaidMarkdown()
        XCTAssertTrue(export.contains("step_2[\"Verify #34;receipt#34; [Inference]\"]"))
        XCTAssertTrue(export.contains("step_1 -.->|\"success · Inference\"| step_2"))
        let indonesian = valid.mermaidMarkdown(language: .indonesian)
        XCTAssertTrue(indonesian.contains("step_2[\"Periksa kuitansi [Dugaan]\"]"))
        XCTAssertTrue(indonesian.contains("step_1 -.->|\"berhasil · Dugaan\"| step_2"))
    }

    func testLegacyTextRemainsReadableAndNewResponsesRequireBothLanguages() throws {
        let legacyJSON = #"""
        {"title":"Pengesahan","limitation":"","nodes":[
          {"id":"validate","title":"Periksa PDF","summary":"","inferred":false,"references":["e1"]}
        ],"edges":[]}
        """#
        let legacy = try JSONDecoder().decode(FeatureGraphDiagram.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(legacy.isBilingual)
        XCTAssertNoThrow(try legacy.validated(referenceIDs: ["e1"]))
        XCTAssertEqual(legacy.title.text(.english), "Pengesahan")
        XCTAssertEqual(legacy.title.text(.indonesian), "Pengesahan")
        let restored = try JSONDecoder().decode(FeatureGraphDiagram.self, from: JSONEncoder().encode(legacy))
        XCTAssertEqual(restored, legacy)
        XCTAssertThrowsError(try FeatureGraphDiagram.decodeModelResponse(legacyJSON))
        let missing = diagramJSON.replacingOccurrences(of: #","id":"Pembayaran""#, with: "")
        XCTAssertThrowsError(try FeatureGraphDiagram.decodeModelResponse(missing))
        let mixed = diagramJSON.replacingOccurrences(of: #"{"en":"Charge","id":"Tagih"}"#, with: #""Charge""#)
        XCTAssertThrowsError(try FeatureGraphDiagram.decodeModelResponse(mixed).validated(referenceIDs: ["e1"]))
        let untranslated = diagramJSON.replacingOccurrences(of: #""id":"berhasil""#, with: #""id":"""#)
        XCTAssertThrowsError(try FeatureGraphDiagram.decodeModelResponse(untranslated).validated(referenceIDs: ["e1"]))
    }

    func testFlowchartSymbolsAreScopedToBranchesAndLegacyDecisionsUseOutcomeLabels() throws {
        let json = #"""
        {"title":"Checkout","limitation":"","nodes":[
          {"id":"condition","title":"Check payment","summary":"","inferred":false,"references":["e1"]},
          {"id":"parallel","title":"Run follow-ups","summary":"","inferred":false,"references":["e1"]},
          {"id":"receipt","title":"Receipt","summary":"","kind":"document","inferred":false,"references":["e1"]},
          {"id":"done","title":"Done","summary":"","inferred":false,"references":["e1"]}
        ],"edges":[
          {"from":"condition","to":"parallel","label":"Yes","inferred":false,"references":["e1"]},
          {"from":"condition","to":"done","label":"No","inferred":false,"references":["e1"]},
          {"from":"parallel","to":"receipt","label":"Print","inferred":false,"references":["e1"]},
          {"from":"parallel","to":"done","label":"Log","inferred":false,"references":["e1"]}
        ]}
        """#
        let diagram = try JSONDecoder().decode(FeatureGraphDiagram.self, from: Data(json.utf8))
        let references = ["e1": FeatureGraphReference(symbol: symbol("checkout.ts"), lastLine: 3, fingerprint: "test")]
        let siteMap = try FeatureGraphBranch(path: [], diagram: diagram, references: references).validated()
        XCTAssertTrue(siteMap.flowchartNodeKinds.isEmpty)
        XCTAssertTrue(siteMap.mermaidMarkdown().contains(#"step_1["Check payment"]"#))
        let branch = try FeatureGraphBranch(path: ["checkout"], diagram: diagram, references: references).validated()
        let reopened = try JSONDecoder().decode(FeatureGraphBranch.self, from: JSONEncoder().encode(branch)).validated()
        XCTAssertEqual(reopened.flowchartNodeKinds, [
            "condition": .decision, "parallel": .process, "receipt": .document, "done": .terminator
        ])
        let markdown = reopened.mermaidMarkdown()
        XCTAssertTrue(markdown.contains(#"step_1{"Check payment"}"#))
        XCTAssertTrue(markdown.contains(#"step_2["Run follow-ups"]"#))
        XCTAssertTrue(markdown.contains(#"step_3@{ shape: doc, label: "Receipt" }"#))
        XCTAssertTrue(markdown.contains(#"step_4(["Done"])"#))
    }

    func testTreeRoundTripsFourLevelsAndRegeneratesOnlyTheSelectedBranch() throws {
        let diagram = try FeatureGraphDiagram.decodeModelResponse(diagramJSON)
        let reference = FeatureGraphReference(symbol: symbol("checkout.ts"), lastLine: 3, fingerprint: "test")
        let references = ["e1": reference]
        var tree = FeatureGraphTree(worktreePath: "/checkout")
        for path in [[], ["a"], ["b"], ["a", "b"], ["a", "b", "a"]] {
            tree.replace(FeatureGraphBranch(path: path, diagram: diagram, references: references))
        }
        let original = try JSONDecoder().decode(FeatureGraphTree.self, from: JSONEncoder().encode(tree)).validated()
        XCTAssertEqual(original, tree)
        XCTAssertTrue(tree.hasDescendants(of: ["a"]))
        XCTAssertNotNil(tree.branch(at: ["a", "b", "a"]))
        tree.replace(FeatureGraphBranch(path: ["a"], diagram: diagram, references: references))
        XCTAssertFalse(tree.hasDescendants(of: ["a"]))
        XCTAssertNotNil(tree.branch(at: ["b"]))
        XCTAssertNotNil(original.branch(at: ["a", "b", "a"]))
    }

    private let diagramJSON = #"""
    {"title":{"en":"Checkout","id":"Pembayaran"},"limitation":{"en":"","id":""},"nodes":[
      {"id":"a","title":{"en":"Charge","id":"Tagih"},"summary":{"en":"Start payment","id":"Mulai pembayaran"},"inferred":false,"references":["e1"]},
      {"id":"b","title":{"en":"Verify \"receipt\"","id":"Periksa kuitansi"},"summary":{"en":"","id":""},"inferred":true,"references":[]}
    ],"edges":[{"from":"a","to":"b","label":{"en":"success","id":"berhasil"},"inferred":true,"references":[]}]}
    """#

    private func symbol(_ path: String, line: Int = 1) -> CodeGraphSymbol {
        CodeGraphSymbol(id: "checkout", name: "checkout", path: path, kind: "Function", line: line)
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.resolvingSymlinksInPath()
    }
}
