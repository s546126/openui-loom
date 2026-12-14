import Foundation
import OpenUILang
import OpenUILoomCore
import XCTest

/// Verifies OpenUI Lang 1.0 conformance through `OpenUILang.Library` and `OpenUILoomCompiler`:
/// entry resolution, hoisting, markdown fence extraction, comments, expressions, built-ins,
/// multiline ternaries, `$state` declarations, and `Action([...])` plans.
final class OpenUILangConformanceTests: XCTestCase {
    private let compiler = OpenUILoomCompiler()

    func testHoistedReferencesAndExpressions() throws {
        let src = """
        $count = 3
        root = Stack([title, metric], "column", 12)
        title = Title("Order Summary", 2)
        metric = Metric("Total Items", $count > 1 ? "Multiple" : "Single")
        """
        let result = try compiler.compile(src)
        XCTAssertEqual(result.rootElement.typeName, "Stack")
        XCTAssertEqual(result.componentCount, 3)
        XCTAssertTrue(result.loomSource.contains("Order Summary"))
        XCTAssertTrue(result.loomSource.contains("Multiple"))
    }

    func testMarkdownCodeFenceAndCommentStripping() throws {
        let src = """
        Here is your generated UI:
        ```openui
        // Top-level comment
        # Hash comment
        root = Card("Fenced Card", [t1])
        t1 = Text("Extracted cleanly from markdown fence", "body")
        ```
        """
        let result = try compiler.compile(src)
        XCTAssertEqual(result.rootElement.typeName, "Card")
        XCTAssertTrue(result.loomSource.contains("Fenced Card"))
        XCTAssertTrue(result.loomSource.contains("Extracted cleanly from markdown fence"))
    }

    func testMultilineTernaryAndBuiltins() throws {
        let src = """
        $scores = [10, 20, 30]
        status = @Count($scores) >= 3
          ? "Ready"
          : "Waiting"
        root = Stack([badge])
        badge = Badge(status, "green")
        """
        let result = try compiler.compile(src)
        XCTAssertTrue(result.loomSource.contains("Ready"))
        XCTAssertTrue(result.stateSlotNames.contains("oui_s_scores"))
    }

    func testFallbackEntryWhenNoRootStatement() throws {
        let src = """
        heading = Title("Implicit Root Stack", 2)
        page = Stack([heading])
        """
        let result = try compiler.compile(src)
        XCTAssertEqual(result.rootElement.typeName, "Stack")
        XCTAssertTrue(result.loomSource.contains("Implicit Root Stack"))
    }

    func testNoRootReportsNoRootError() {
        let src = """
        $onlyState = 42
        """
        XCTAssertThrowsError(try compiler.compile(src)) { error in
            XCTAssertEqual(error as? OpenUILoomError, .noRootElement)
        }
    }
}
