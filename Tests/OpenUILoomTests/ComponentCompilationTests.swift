import Foundation
import LoomCore
import OpenUILoomCore
import XCTest

/// Verifies that every OpenUI component category and all 3 built-in demo scripts
/// compile cleanly through `LoomCompiler.compile(..., trust: .untrusted)` with zero errors.
final class ComponentCompilationTests: XCTestCase {
    private let compiler = OpenUILoomCompiler()

    func testLayoutAndTextComponentsCompile() throws {
        let src = """
        root = Stack([
          Title("Heading", 1),
          Text("Plain text", "body", "ink"),
          TextContent("Secondary copy", "sm", "muted"),
          Caption("Footnote caption"),
          Label("Field Label"),
          Markdown("Supports **bold**, *italic*, `code` and [links](https://openui.com)"),
          Row([Badge("Live", "green"), Tag("v1.0", "purple")], 8, null, true),
          Callout("Sandbox Active", "Compiled at Loom .untrusted trust level.", "info"),
          Image("star.fill", "Favorite", 20, 20),
          Image("https://example.com/photo.jpg", "Remote Photo", 200, 100),
          Code("let x = 42", "swift"),
          Quote("Simplicity is prerequisite for reliability.", "Edsger Dijkstra"),
          Divider("Section"),
          Grid([Card("A", [Text("Cell A")]), Card("B", [Text("Cell B")])], 2, 10),
          Accordion([AccordionItem("Details", [Text("Hidden until expanded")], false)]),
          Spacer(12)
        ], "column", 10, 8)
        """
        let result = try compiler.compile(src)
        XCTAssertGreaterThanOrEqual(result.componentCount, 20)
        XCTAssertFalse(result.document.nodes.isEmpty)
        // Verify Loom primitive is Rect(), never unverified Rectangle()
        XCTAssertTrue(result.loomSource.contains("Rect()"))
        XCTAssertFalse(result.loomSource.contains("Rectangle("))
    }

    func testDataAndNativeLoomChartComponentsCompile() throws {
        let src = """
        root = Stack([
          Grid([Metric("ARR", "$1.2M", "+22%", "green"), Metric("NPS", "74", "+6", "info")], 2, 10),
          Progress(72, "Quarterly Target", 100, "accent"),
          Sparkline([12, 18, 15, 24, 29, 34], "#2481cc", "Weekly Signups"),
          LineChart("Revenue Trend", ["W1", "W2", "W3", "W4"], [
            {id: "rev", name: "Revenue", color: "#2481cc", values: [120, 145, 162, 198]},
            {id: "cost", name: "Cost", color: "#FF9500", values: [80, 84, 88, 92]}
          ], true),
          BarChart("Daily Orders", ["Mon", "Tue", "Wed"], [
            {id: "ord", name: "Orders", color: "#34C759", values: [40, 55, 63]}
          ], false),
          AreaChart("Active Users", ["Mon", "Tue", "Wed"], [
            {id: "dau", name: "DAU", color: "#AF52DE", values: [500, 620, 710]}
          ], false),
          PieChart("Traffic Mix", [
            {name: "Organic", value: 60, color: "#2481cc"},
            {name: "Referral", value: 25, color: "#34C759"},
            {name: "Direct", value: 15, color: "#FF9500"}
          ], "100%"),
          Table(["Service", "Latency"], [["Parser", "0.4ms"], ["LoomCompiler", "0.9ms"]], "Pipeline"),
          List([ListItem("Core Animation", "GPU composited", "60 fps", "Native")])
        ], "column", 12)
        """
        let result = try compiler.compile(src)
        XCTAssertTrue(result.loomSource.contains("Chart(type: .line"))
        XCTAssertTrue(result.loomSource.contains("ChartPreview("))
        XCTAssertTrue(result.loomSource.contains("ChartLegend("))
        XCTAssertTrue(result.loomSource.contains("Chart(type: .bars"))
        XCTAssertTrue(result.loomSource.contains("Chart(type: .area"))
        XCTAssertTrue(result.loomSource.contains("PieChart("))
        XCTAssertFalse(result.document.nodes.isEmpty)
    }

    func testAllThreeBuiltInDemoScriptsCompileCleanly() throws {
        for demo in OpenUILoomDemoScript.all {
            let result = try compiler.compile(demo.openUISource, title: demo.title)
            XCTAssertFalse(result.document.nodes.isEmpty, "Demo \(demo.id) produced empty document")
            XCTAssertTrue(result.sandboxStatus.isUntrusted, "Demo \(demo.id) must compile at .untrusted")
            XCTAssertGreaterThan(result.componentCount, 5, "Demo \(demo.id) should have rich components")
        }
    }
}
