import Foundation
import LoomCompiler
import LoomCore
import OpenUILang
import OpenUILoomCore
import XCTest

/// Verifies that all 55 OpenUI components, all 3 built-in demo scripts, block-level Markdown,
/// chart data fidelity, and nested container limits compile cleanly through
/// `LoomCompiler.compile(..., trust: .untrusted)` with zero errors.
final class ComponentCompilationTests: XCTestCase {
    private let compiler = OpenUILoomCompiler()

    func testAllSupportedComponentsCompileIndividually() throws {
        XCTAssertEqual(OpenUILoomLibrary.supportedComponentNames.count, 55)
        XCTAssertEqual(
            Set(OpenUILoomLibrary.supportedComponentNames).count,
            OpenUILoomLibrary.supportedComponentNames.count,
            "Component names must be unique"
        )
        XCTAssertEqual(
            Set(OpenUILoomLibrary.standard.componentNames),
            Set(OpenUILoomLibrary.supportedComponentNames),
            "Every supported component must be registered in the OpenUILang LibrarySpec schema"
        )

        let samples: [String: String] = [
            // Layout (13)
            "Stack": """
            root = Stack([Text("Item")], "column", 8, 4, "leading")
            """,
            "Box": """
            root = Box([Text("Boxed"), Badge("New", "green")], 16, "info")
            """,
            "Row": """
            root = Row([Text("A"), Text("B")], 8, "center", false)
            """,
            "Col": """
            root = Col([Text("A"), Text("B")], 8, "leading")
            """,
            "Column": """
            root = Column([Text("A"), Text("B")], 8, "leading")
            """,
            "Grid": """
            root = Grid([Text("A"), Text("B")], 2, 8)
            """,
            "Card": """
            root = Card("Card Title", [Text("Body")], "Subtitle", "info")
            """,
            "Tabs": """
            $tab = 0
            root = Tabs([TabItem("One", [Text("A")]), TabItem("Two", [Text("B")])], $tab)
            """,
            "TabItem": """
            root = TabItem("Tab One", [Text("Content")])
            """,
            "Accordion": """
            root = Accordion([AccordionItem("Details", [Text("Body")], true)])
            """,
            "AccordionItem": """
            root = AccordionItem("Section", [Text("Details")], true)
            """,
            "Divider": """
            root = Divider("Section")
            """,
            "Spacer": """
            root = Spacer(16)
            """,

            // Text & Display (15)
            "Text": """
            root = Text("Hello", "body", "ink", "center")
            """,
            "Photo": """
            root = Photo("https://example.com/cover.jpg", "Cover photo", 320, 180)
            """,
            "Icon": """
            root = Icon("bolt.fill", "orange", 28)
            """,
            "Link": """
            root = Link("OpenUI spec", "https://openui.com/spec")
            """,
            "TextContent": """
            root = TextContent("Copy", "sm", "muted")
            """,
            "Title": """
            root = Title("Heading", 2, "ink")
            """,
            "Caption": """
            root = Caption("Note", "secondary")
            """,
            "Label": """
            root = Label("Field", "ink")
            """,
            "Markdown": """
            root = Markdown("**Bold** and `code`")
            """,
            "Badge": """
            root = Badge("Active", "green")
            """,
            "Tag": """
            root = Tag("v1.0", "purple")
            """,
            "Callout": """
            root = Callout("Notice", "All systems nominal", "info")
            """,
            "Image": """
            root = Image("star.fill", "Star", 24, 24)
            """,
            "Code": """
            root = Code("let x = 1", "swift")
            """,
            "Quote": """
            root = Quote("Simplicity is prerequisite for reliability.", "Dijkstra")
            """,

            // Data & Charts (11)
            "Table": """
            root = Table(["Col A", "Col B"], [["1", "2"]], "Sample")
            """,
            "List": """
            root = List([ListItem("First", "Sub", "1", "New")], false)
            """,
            "ListItem": """
            root = ListItem("Item", "Subtitle", "$10", "Hot")
            """,
            "BarChart": """
            root = BarChart("Bars", ["A", "B"], [{id: "b1", name: "B1", color: "#2481cc", values: [10, 20]}], false)
            """,
            "LineChart": """
            root = LineChart("Lines", ["W1", "W2", "W3"], [{id: "l1", name: "L1", color: "#2481cc", values: [1, 2, 3]}], true)
            """,
            "AreaChart": """
            root = AreaChart("Areas", ["W1", "W2"], [{id: "a1", name: "A1", color: "#34C759", values: [5, 10]}], false)
            """,
            "PieChart": """
            root = PieChart("Pie", [{name: "A", value: 60, color: "#2481cc"}, {name: "B", value: 40, color: "#34C759"}], "100%")
            """,
            "Metric": """
            root = Metric("ARR", "$1.2M", "+22%", "green")
            """,
            "Progress": """
            root = Progress(75, "Completion", 100, "accent")
            """,
            "Sparkline": """
            root = Sparkline([10, 20, 15, 25], "#2481cc", "Trend")
            """,
            "Chart": """
            root = Chart("line", "Unified", ["W1", "W2"], [{id: "c1", name: "C1", color: "#2481cc", values: [3, 7]}])
            """,

            // Interactive Forms & Actions (16)
            "Form": """
            $email = ""
            root = Form("signup", [Input($email, "Email", "email", "email")])
            """,
            "FormControl": """
            $name = ""
            root = FormControl("Name", Input($name, "Your name", "text", "name"), "Required field", true)
            """,
            "Field": """
            $handle = ""
            root = Field("Handle", Input($handle, "@you", "text", "handle", {required: true, minLength: 3}), "3+ characters", true)
            """,
            "Input": """
            $inVal = ""
            root = Input($inVal, "Type here", "text", "inVal", {required: true})
            """,
            "IconButton": """
            root = IconButton("paperplane.fill", Action([@ToAssistant("Send")]), "Send", "primary")
            """,
            "TextArea": """
            $notes = ""
            root = TextArea($notes, "Notes...", 3, "notes")
            """,
            "Select": """
            $choice = "a"
            root = Select($choice, [SelectItem("a", "Alpha"), SelectItem("b", "Beta")], "Pick one", "choice")
            """,
            "SelectItem": """
            root = SelectItem("a", "Alpha")
            """,
            "Checkbox": """
            $agree = true
            root = Checkbox($agree, "Accept terms", "agree")
            """,
            "Switch": """
            $enabled = true
            root = Switch($enabled, "Enable feature", "enabled")
            """,
            "Slider": """
            $vol = 50
            root = Slider($vol, 0, 100, 5, "Volume", "vol")
            """,
            "RadioGroup": """
            $tier = "pro"
            root = RadioGroup($tier, [{value: "free", label: "Free"}, {value: "pro", label: "Pro"}], "Plan", "tier")
            """,
            "DatePicker": """
            $date = "2026-12-20"
            root = DatePicker($date, "Launch Date", "date")
            """,
            "Button": """
            root = Button("Submit", Action([@ToAssistant("Go")]), "primary", true)
            """,
            "Buttons": """
            root = Buttons([Button("Save", Action([@ToAssistant("Save")]), "primary"), Button("Cancel", Action([@ToAssistant("Cancel")]), "secondary")])
            """,
            "SegmentedControl": """
            $seg = 0
            root = SegmentedControl($seg, ["Day", "Week", "Month"])
            """,
        ]

        XCTAssertEqual(
            Set(samples.keys),
            Set(OpenUILoomLibrary.supportedComponentNames),
            "Test matrix must cover every single component in OpenUILoomLibrary.supportedComponentNames"
        )

        for name in OpenUILoomLibrary.supportedComponentNames {
            let src = try XCTUnwrap(samples[name], "Missing sample for \(name)")
            let result = try compiler.compile(src)
            XCTAssertTrue(result.sandboxStatus.isUntrusted, "\(name) must compile at .untrusted")
            XCTAssertFalse(result.document.nodes.isEmpty, "\(name) produced empty document")
            XCTAssertTrue(result.openUIErrors.isEmpty, "\(name) produced openUIErrors: \(result.openUIErrors)")
            XCTAssertTrue(result.isCompleteAndValid, "\(name) must be complete and valid")
        }
    }

    func testReferenceLibraryVocabularyAndNewPropsEmitVerifiedLoomModifiers() throws {
        let src = """
        root = Stack([hero, links, actions, disabledBtn])
        hero = Box([Title("Centered", 2, null, "center"), Text("Trailing copy", "body", "muted", "right")], 20, "accent")
        links = Row([Icon("star.fill", "yellow", 18), Link("Docs", "https://openui.com"), Icon("../etc/passwd", "red", 18)], 8)
        actions = Buttons([IconButton("paperplane.fill", Action([@ToAssistant("Send")]), "Send", "primary"), IconButton("trash", null, null, "destructive")])
        disabledBtn = Button("Not yet", Action([@ToAssistant("Later")]), "secondary", true)
        """
        let result = try compiler.compile(src)
        XCTAssertTrue(result.isCompleteAndValid, "errors: \(result.openUIErrors)")
        XCTAssertEqual(result.componentCount, 12)

        // Text alignment and Button.disabled map to real Loom modifiers.
        XCTAssertTrue(result.loomSource.contains("Text(\"Centered\").font(.title).color(.text).textAlign(.center)"))
        XCTAssertTrue(result.loomSource.contains("Text(\"Trailing copy\").font(.body).color(.muted).textAlign(.trailing)"))
        XCTAssertTrue(result.loomSource.contains("Button(\"Not yet\") { emit(\"openui_action\", \"action_plan\", \"plan_btn_disabledBtn\") }.background(.surface).color(.text).border(.separator, 1).disabled(true)"))

        // Icon admits plain SF Symbol names only; path-like names degrade to a neutral symbol.
        XCTAssertTrue(result.loomSource.contains("Image(\"star.fill\").color(.yellow).frame(width: 18, height: 18)"))
        XCTAssertFalse(result.loomSource.contains("etc/passwd\").color"))
        XCTAssertTrue(result.loomSource.contains("Image(\"questionmark.circle\").color(.red)"))

        // Link routes through the same `open_url` allowlist as `@OpenUrl`.
        XCTAssertTrue(result.loomSource.contains("Text(\"Docs\").font(.body).color(.accent).underline()"))
        XCTAssertTrue(result.loomSource.contains("emit(\"openui_action\", \"open_url\", \"https://openui.com\")"))

        // IconButton without an action falls back to the spec §6.3 default action (its label/icon name).
        XCTAssertNotNil(result.actionPlans["plan_iconbtn_2"] ?? result.actionPlans.values.first(where: {
            $0.steps == [.continueConversation(message: LangText("trash"), context: nil)]
        }))
        XCTAssertTrue(result.loomSource.contains("Button {"))
        XCTAssertTrue(result.loomSource.contains(".onTap { emit(\"openui_action\", \"action_plan\", \"plan_iconbtn_"))
    }

    func testFormControlRetainsChildInputElementsInDemo() throws {
        let demo = OpenUILoomDemoScript.interactiveOnboardingForm
        let result = try compiler.compile(demo.openUISource, title: demo.title)

        XCTAssertTrue(result.openUIErrors.isEmpty, "Unexpected OpenUI errors: \(result.openUIErrors)")
        XCTAssertTrue(result.parseResult.meta.unresolved.isEmpty, "Unexpected unresolved refs: \(result.parseResult.meta.unresolved)")
        XCTAssertTrue(result.isCompleteAndValid)
        XCTAssertTrue(result.loomSource.contains("input_projectInput"))
        XCTAssertTrue(result.loomSource.contains("input_emailInput"))
        XCTAssertTrue(result.document.nodes.contains { $0.kind == .textField })
    }

    func testAllThreeBuiltInDemoScriptsCompileWithZeroOpenUIErrors() throws {
        XCTAssertEqual(OpenUILoomDemoScript.all.count, 3)
        for demo in OpenUILoomDemoScript.all {
            let result = try compiler.compile(demo.openUISource, title: demo.title)
            XCTAssertTrue(result.isCompleteAndValid, "Demo \(demo.id) must be complete and valid")
            XCTAssertTrue(result.openUIErrors.isEmpty, "Demo \(demo.id) has OpenUI errors: \(result.openUIErrors)")
            XCTAssertTrue(result.parseResult.meta.unresolved.isEmpty, "Demo \(demo.id) has unresolved refs: \(result.parseResult.meta.unresolved)")
            XCTAssertTrue(result.sandboxStatus.isUntrusted, "Demo \(demo.id) must compile at .untrusted")
            XCTAssertGreaterThan(result.componentCount, 10, "Demo \(demo.id) should have rich components")
            XCTAssertFalse(result.document.nodes.isEmpty, "Demo \(demo.id) produced empty document")
        }
    }

    func testMarkdownBlockLevelRendering() throws {
        let md = "# Title\\n## Subheading\\n- Bullet one\\n1. Numbered\\n> Blockquote\\n---\\n```swift\\nlet a = 1\\n```"
        let src = "root = Stack([Markdown(\"\(md)\")])"
        let result = try compiler.compile(src)

        XCTAssertTrue(result.sandboxStatus.isUntrusted)
        XCTAssertTrue(result.openUIErrors.isEmpty)
        XCTAssertFalse(result.document.nodes.isEmpty)

        // Headings map to .font(.title) / .font(.title2), never .title3.
        XCTAssertTrue(result.loomSource.contains("Text(\"Title\").font(.title)"))
        XCTAssertTrue(result.loomSource.contains("Text(\"Subheading\").font(.title2)"))
        XCTAssertFalse(result.loomSource.contains(".title3"))

        // Unordered and ordered lists emit bullet/number HStacks.
        XCTAssertTrue(result.loomSource.contains("HStack(spacing: 6, alignment: .top)"))
        XCTAssertTrue(result.loomSource.contains("Text(\"•\").font(.body).bold().color(.accent)"))
        XCTAssertTrue(result.loomSource.contains("Text(\"Bullet one\")"))
        XCTAssertTrue(result.loomSource.contains("Text(\"1.\").font(.body).bold().color(.accent)"))
        XCTAssertTrue(result.loomSource.contains("Text(\"Numbered\")"))

        // Blockquote, horizontal divider, and fenced code block.
        XCTAssertTrue(result.loomSource.contains("Text(\"Blockquote\")"))
        XCTAssertTrue(result.loomSource.contains("Rect().fill(.secondary)"))
        XCTAssertTrue(result.loomSource.contains("Divider()"))
        XCTAssertTrue(result.loomSource.contains("Text(\"SWIFT\")"))
        XCTAssertTrue(result.loomSource.contains("Text(\"let a = 1\").font(.callout).monospaced().color(.text).selectable()"))
    }

    func testChartDataFidelityMissingValuesAndCategoricalLabels() throws {
        let src = """
        root = Stack([chart1])
        chart1 = LineChart("Weekly Signups", ["W1", "W2", "W3", "W4"], [
          {id: "sig", name: "Signups", color: "#2481cc", values: [10, null, 30, 40]}
        ], true)
        """
        let result = try compiler.compile(src)
        XCTAssertTrue(result.sandboxStatus.isUntrusted)
        XCTAssertTrue(result.openUIErrors.isEmpty)
        XCTAssertFalse(result.loomSource.contains("1796083200"), "Categorical labels must not synthesize fake Dec 1 2026 timestamps")

        let dataSlot = try XCTUnwrap(result.modelOwnedSlotNames.first(where: { $0.hasSuffix("_data") }))
        XCTAssertTrue(result.modelOwnedSlotNames.contains(dataSlot))

        let stateSlot = try XCTUnwrap(result.document.state.first(where: { $0.name == dataSlot }))
        guard case let .record(dataRecord) = stateSlot.initial else {
            XCTFail("Expected chart data slot to hold a record, got \(stateSlot.initial)")
            return
        }

        let xVal = dataRecord["x"] ?? .null
        let seriesVal = dataRecord["series"] ?? .null
        let chartData = ChartData.parse(x: xVal, series: seriesVal)

        XCTAssertTrue(chartData.isSyntheticX, "Categorical labels should use synthetic indices")
        XCTAssertEqual(chartData.x, [0, 1, 2, 3])
        XCTAssertEqual(chartData.series.count, 1)
        XCTAssertEqual(chartData.series[0].values, [10, 0, 30, 40])
        XCTAssertEqual(chartData.series[0].values[2], 30, "Value 30 must remain at index 2 and not shift left")

        for label in ["W1", "W2", "W3", "W4"] {
            XCTAssertTrue(result.loomSource.contains("Text(\"\(label)\")"), "Expected categorical label \(label) in rendered strip")
        }
    }

    /// Date-only labels are calendar days. Loom formats chart X values in the host's `TimeZone.current`, so the
    /// emitter must not anchor them at UTC midnight (which renders "Dec 8" as "Dec 7" west of Greenwich).
    func testDateOnlyChartLabelsKeepTheirCalendarDayInEveryTimeZone() throws {
        let src = """
        root = Stack([chart1])
        chart1 = LineChart("Daily", ["Dec 8", "Dec 9", "2026-12-10"], [
          {id: "a", name: "A", color: "#2481cc", values: [1, 2, 3]}
        ], false)
        """
        // End-to-end in the host time zone (the zone Loom's chart axis formatter uses).
        let result = try compiler.compile(src)
        XCTAssertTrue(result.openUIErrors.isEmpty)
        let dataSlot = try XCTUnwrap(result.modelOwnedSlotNames.first(where: { $0.hasSuffix("_data") }))
        let stateSlot = try XCTUnwrap(result.document.state.first(where: { $0.name == dataSlot }))
        guard case let .record(dataRecord) = stateSlot.initial else {
            return XCTFail("Expected chart data record, got \(stateSlot.initial)")
        }
        let chartData = ChartData.parse(x: dataRecord["x"] ?? .null, series: dataRecord["series"] ?? .null)
        XCTAssertFalse(chartData.isSyntheticX, "Date labels must map to real timestamps")
        XCTAssertEqual(chartData.x.count, 3)
        var hostCalendar = Calendar(identifier: .gregorian)
        hostCalendar.timeZone = .current
        for (x, expectedDay) in zip(chartData.x, [8, 9, 10]) {
            let parts = hostCalendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: x))
            XCTAssertEqual([parts.year, parts.month, parts.day], [2026, 12, expectedDay], "Host zone \(TimeZone.current.identifier)")
        }

        // The anchor keeps the labelled day for every offset from UTC-12 to UTC+14 (DST included).
        let dec8UTCMidnight = 1_796_688_000.0 // 2026-12-08T00:00:00Z
        let zones = ["Etc/GMT+12", "Pacific/Pago_Pago", "America/Los_Angeles", "UTC", "Europe/Berlin",
                     "Asia/Tokyo", "Pacific/Auckland", "Pacific/Kiritimati"]
        for identifier in zones {
            let zone = try XCTUnwrap(TimeZone(identifier: identifier))
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let anchored = LoomEmitter.calendarDayAnchor(utcMidnight: dec8UTCMidnight, in: zone)
            let parts = calendar.dateComponents([.year, .month, .day, .hour], from: Date(timeIntervalSince1970: anchored))
            XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour], [2026, 12, 8, 12], identifier)
        }

        // Full RFC 3339 instants keep their exact time instead of being truncated to a day.
        let instantSrc = """
        root = Stack([chart1])
        chart1 = LineChart("Instants", ["2026-12-08T15:30:00Z", "2026-12-08T16:30:00Z"], [
          {id: "a", name: "A", color: "#2481cc", values: [1, 2]}
        ], false)
        """
        let instantResult = try compiler.compile(instantSrc)
        XCTAssertTrue(instantResult.loomSource.contains("1796743800"), "15:30Z must be preserved exactly")
        XCTAssertTrue(instantResult.loomSource.contains("1796747400"), "16:30Z must be preserved exactly")
    }

    func testAccordionItemAndTabItemCountTowardLimits() throws {
        let accordionSrc = """
        root = Stack([
          Accordion([
            AccordionItem("S1", [Text("Body 1")], true),
            AccordionItem("S2", [Text("Body 2")], false),
            AccordionItem("S3", [Text("Body 3")], false)
          ])
        ])
        """
        // Stack (1) + Accordion (1) + 3 AccordionItem (3) + 3 Text (3) = 8 components.
        let accResult = try compiler.compile(accordionSrc)
        XCTAssertEqual(accResult.componentCount, 8)

        let tightAccCountCompiler = OpenUILoomCompiler(policy: OpenUILoomSandboxPolicy(maxComponentNodes: 6))
        XCTAssertThrowsError(try tightAccCountCompiler.compile(accordionSrc)) { error in
            guard case .componentCountExceeded = error as? OpenUILoomError else {
                XCTFail("Expected componentCountExceeded for AccordionItem count, got \(error)")
                return
            }
        }

        let tightAccDepthCompiler = OpenUILoomCompiler(policy: OpenUILoomSandboxPolicy(maxNestingDepth: 3))
        XCTAssertThrowsError(try tightAccDepthCompiler.compile(accordionSrc)) { error in
            guard case .nestingDepthExceeded = error as? OpenUILoomError else {
                XCTFail("Expected nestingDepthExceeded for AccordionItem nesting, got \(error)")
                return
            }
        }

        let tabsSrc = """
        $tab = 0
        root = Stack([
          Tabs([
            TabItem("T1", [Text("Panel 1")]),
            TabItem("T2", [Text("Panel 2")]),
            TabItem("T3", [Text("Panel 3")])
          ], $tab)
        ])
        """
        // Stack (1) + Tabs (1) + 3 TabItem (3) + 3 Text (3) = 8 components.
        let tabsResult = try compiler.compile(tabsSrc)
        XCTAssertEqual(tabsResult.componentCount, 8)

        let tightTabsCountCompiler = OpenUILoomCompiler(policy: OpenUILoomSandboxPolicy(maxComponentNodes: 6))
        XCTAssertThrowsError(try tightTabsCountCompiler.compile(tabsSrc)) { error in
            guard case .componentCountExceeded = error as? OpenUILoomError else {
                XCTFail("Expected componentCountExceeded for TabItem count, got \(error)")
                return
            }
        }

        let tightTabsDepthCompiler = OpenUILoomCompiler(policy: OpenUILoomSandboxPolicy(maxNestingDepth: 2))
        XCTAssertThrowsError(try tightTabsDepthCompiler.compile(tabsSrc)) { error in
            guard case .nestingDepthExceeded = error as? OpenUILoomError else {
                XCTFail("Expected nestingDepthExceeded for TabItem nesting, got \(error)")
                return
            }
        }
    }

    /// Upstream Loom accepts both `Rect()` and `Rectangle()` as the same rect primitive
    /// (`LoomCore/Document.swift`). The emitter uses `Rect()`, but `Rectangle()` must never be treated as invalid.
    func testRectAndRectangleAreBothValidLoomPrimitives() throws {
        for primitive in ["Rect", "Rectangle"] {
            let src = """
            title "Shapes"

            VStack(spacing: 4, alignment: .leading) {
                \(primitive)().fill(.surface).frame(height: 8).cornerRadius(2)
            }
            """
            let document = try LoomCompiler.compile(src, trust: .untrusted)
            XCTAssertTrue(
                document.nodes.contains { $0.kind == .rect },
                "\(primitive)() must compile under .untrusted to a Loom rect node"
            )
        }
    }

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
        XCTAssertTrue(result.openUIErrors.isEmpty)
        XCTAssertTrue(result.loomSource.contains("Rect()"))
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
        XCTAssertTrue(result.openUIErrors.isEmpty)
        XCTAssertTrue(result.loomSource.contains("Chart(type: .line"))
        XCTAssertTrue(result.loomSource.contains("ChartPreview("))
        XCTAssertTrue(result.loomSource.contains("ChartLegend("))
        XCTAssertTrue(result.loomSource.contains("Chart(type: .bars"))
        XCTAssertTrue(result.loomSource.contains("Chart(type: .area"))
        XCTAssertTrue(result.loomSource.contains("PieChart("))
        XCTAssertFalse(result.document.nodes.isEmpty)
    }
}
