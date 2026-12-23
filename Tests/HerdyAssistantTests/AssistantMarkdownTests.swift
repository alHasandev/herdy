import XCTest
import SwiftUI
@testable import HerdyApp

final class AssistantMarkdownTests: XCTestCase {
    @MainActor
    func testMarkdownBlocks() throws {
        let blocks = AssistantMarkdown.parse("# Hi\n\n- **one**\n- two\n\n> quote\n\n|a|b|\n|-|-|\n|1|2|")
        XCTAssertEqual(blocks.first?.heading, 1)
        XCTAssertEqual(blocks.compactMap(\.marker), ["•", "•"])
        XCTAssertTrue(blocks.contains(where: \.quoted))
        XCTAssertEqual(blocks.last?.rows.count, 2)
        XCTAssertTrue(blocks.contains { $0.text.inlinePresentationIntent == .stronglyEmphasized })
    }

    @MainActor
    func testCodePayload() {
        let code = "  let x = \"🌱 **raw**\"\n\n  print(x)\n"
        let blocks = AssistantMarkdown.parse("Intro\n\n```swift\n\(code)```\n\n```\nabc\n```")
        XCTAssertEqual(blocks.compactMap(\.code), [code, "abc\n"])
        XCTAssertEqual(blocks.compactMap(\.language), ["swift"])
        let highlighted = CodeHighlight.render(code, language: "swift")
        XCTAssertEqual(String(highlighted.characters), code)
        XCTAssertTrue(highlighted.runs.contains { $0.foregroundColor == .purple })
        XCTAssertTrue(highlighted.runs.contains { $0.foregroundColor == .red })
    }
}
