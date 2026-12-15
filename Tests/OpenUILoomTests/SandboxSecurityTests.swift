import Foundation
import LoomCompiler
import LoomCore
import OpenUILang
import OpenUILoomCore
import XCTest

/// Verifies Loom `.untrusted` sandbox enforcement and openui-loom security invariants:
/// - Strict `.untrusted` policy pinning and element caps.
/// - Valid custom Metal `shader` blocks rejected specifically for trust (with `.app` positive control).
/// - Color token / hex injection blocked across all color sites.
/// - Loom control-character interpolation sentinels (`\u{0001}`, `\u{0002}`), NUL, and `\r` safely escaped.
/// - Streaming byte limit enforced before buffer append (including multi-byte UTF-8 boundaries) plus emitter structural caps.
/// - Bounded numeric conversions and `PieChart` normalization without overflow or zero-truncation.
/// - Secret/password input isolation across emission, action decoding, and cross-frame streaming transitions.
/// - Strict http/https URL allowlist (mailto host opt-in), Markdown onLink routing, action-plan URL policy, and streaming link suppression.
/// - Component node limit and remote image URL sandboxing.
final class SandboxSecurityTests: XCTestCase {
    func testDefaultPolicyIsStrictlyUntrusted() {
        let defaultPolicy = OpenUILoomSandboxPolicy.strictUntrusted
        XCTAssertEqual(defaultPolicy.trust, .untrusted)
        XCTAssertGreaterThanOrEqual(defaultPolicy.maximumLoomElements, defaultPolicy.maxComponentNodes * 16)

        let customPolicy = OpenUILoomSandboxPolicy(maxSourceBytes: 1024)
        XCTAssertEqual(customPolicy.trust, .untrusted)
        XCTAssertGreaterThanOrEqual(customPolicy.maximumLoomElements, customPolicy.maxComponentNodes * 16)
    }

    func testValidShaderRejectedOnlyForTrust() throws {
        let compiler = OpenUILoomCompiler(policy: .strictUntrusted)
        let validShader = """
        shader wash \"\"\"
        LOOM_COLOR_EFFECT(wash) { return color; }
        \"\"\"
        Text("hi").colorEffect("wash")
        """

        // Positive control: the exact shader syntax compiles cleanly under `.app` trust.
        let appDocument = try LoomCompiler.compile(validShader, trust: .app)
        XCTAssertFalse(appDocument.nodes.isEmpty)

        // Negative check: under `.untrusted`, the same valid shader must be rejected for trust.
        XCTAssertThrowsError(try compiler.compileRawLoom(validShader)) { error in
            guard case let .loomCompilationFailed(msg) = error as? OpenUILoomError else {
                XCTFail("Expected loomCompilationFailed for custom shader under .untrusted, got \(error)")
                return
            }
            XCTAssertTrue(
                msg.contains("custom Metal needs app trust"),
                "Expected trust-level rejection message, got: \(msg)"
            )
        }
    }

    func testMalformedShaderSyntaxRejected() {
        let compiler = OpenUILoomCompiler(policy: .strictUntrusted)
        let malformedShader = """
        shader badFill {
            float4 fragment(float2 uv) { return float4(1, 0, 0, 1); }
        }
        VStack {
            Text("Attempted malformed shader")
        }
        """
        XCTAssertThrowsError(try compiler.compileRawLoom(malformedShader)) { error in
            guard case .loomCompilationFailed = error as? OpenUILoomError else {
                XCTFail("Expected loomCompilationFailed for malformed shader syntax, got \(error)")
                return
            }
        }
    }

    func testColorInjectionBlockedAcrossAllColorSites() throws {
        let rejectedMaliciousColors = [
            "#\");emi",
            "#\"]];x",
            "#\"]];xy",
            "#GGGGGG",
            "#12345\n",
            "#123\n456",
            "#123456\nx",
            "#123456\"",
            "#1234567\"",
        ]

        for badColor in rejectedMaliciousColors {
            XCTAssertNil(
                LoomEmitter.validatedHexColor(badColor),
                "validatedHexColor must reject \(badColor.debugDescription)"
            )
            XCTAssertEqual(
                LoomEmitter.loomColorToken(badColor),
                ".accent",
                "loomColorToken must fall back to .accent for \(badColor.debugDescription)"
            )
            XCTAssertEqual(
                LoomEmitter.resolveHexColor(badColor, fallback: "#2481cc"),
                "#2481cc",
                "resolveHexColor must fall back to safe hex for \(badColor.debugDescription)"
            )
            XCTAssertEqual(
                LoomEmitter.resolveHexColor(badColor, fallback: badColor),
                "#2481cc",
                "resolveHexColor must reject malicious fallback too"
            )
        }

        // Trailing newline is stripped before hex validation and never leaks raw newlines.
        XCTAssertFalse(LoomEmitter.loomColorToken("#123456\n").contains("\n"))
        XCTAssertFalse(LoomEmitter.resolveHexColor("#123456\n", fallback: "#2481cc").contains("\n"))

        // Valid 6-digit and 8-digit hex colors must be accepted.
        XCTAssertEqual(LoomEmitter.validatedHexColor("#2481cc"), "#2481cc")
        XCTAssertEqual(LoomEmitter.validatedHexColor("#2481cc80"), "#2481cc80")
        XCTAssertEqual(LoomEmitter.loomColorToken("#2481cc"), "\"#2481cc\"")
        XCTAssertEqual(LoomEmitter.loomColorToken("#2481cc80"), "\"#2481cc80\"")
        XCTAssertEqual(LoomEmitter.resolveHexColor("#2481cc", fallback: "#000000"), "#2481cc")
        XCTAssertEqual(LoomEmitter.resolveHexColor("#2481cc80", fallback: "#000000"), "#2481cc80")

        // End-to-end compilation across every color-accepting component site.
        let compiler = OpenUILoomCompiler(policy: .strictUntrusted)
        let src = """
        root = Stack([
          Badge("Status", "#\\");emi"),
          Text("Body", "body", "#\\"]];x"),
          Title("Heading", 2, "#GGGGGG"),
          Callout("Notice", "Details", "#123456\\""),
          PieChart("Mix", [
            {name: "A", value: 60, color: "#12345\\n"},
            {name: "B", value: 40, color: "#123456\\n"}
          ], "100%"),
          Sparkline([10, 20, 30], "#\\");emi", "Trend"),
          BarChart("Orders", ["Mon", "Tue"], [
            {id: "s1", name: "S1", color: "#\\"]];xy", values: [12, 18]}
          ], false)
        ])
        """
        let result = try compiler.compile(src)
        XCTAssertTrue(result.sandboxStatus.isUntrusted)
        XCTAssertFalse(result.document.nodes.isEmpty)
        XCTAssertFalse(result.loomSource.contains("emit("), "Color injection must never inject emit() statements")
        XCTAssertTrue(result.document.actions.isEmpty, "Color injection must never inject Loom actions")

        // PieChart / Sparkline / Chart series colors are interpolated into data literals: every emitted
        // `"color"` / `"darkColor"` value must be a strictly validated hex literal (malicious input -> palette fallback).
        var emittedColors: [String] = []
        for key in ["\"color\": \"", "\"darkColor\": \""] {
            for tail in result.loomSource.components(separatedBy: key).dropFirst() {
                emittedColors.append(String(tail.prefix { $0 != "\"" }))
            }
        }
        XCTAssertGreaterThanOrEqual(emittedColors.count, 4, "PieChart, Sparkline and BarChart colors must all be emitted")
        for color in emittedColors {
            XCTAssertNotNil(LoomEmitter.validatedHexColor(color), "Emitted chart color must be strict hex, got \(color.debugDescription)")
        }
    }

    func testLoomReservedControlCharsAndCarriageReturnEscaped() throws {
        // Direct escaping checks: CR and CRLF normalize to escaped newline, never literal 'r';
        // Loom interpolation sentinels (\u{0001}, \u{0002}) and NUL are stripped.
        XCTAssertEqual(LoomEmitter.escapeLoomString("a\rb"), "a\\nb")
        XCTAssertEqual(LoomEmitter.escapeLoomString("a\r\nb"), "a\\nb")
        XCTAssertEqual(LoomEmitter.escapeLoomString("a\u{0001}x\u{0002}b"), "axb")
        XCTAssertEqual(LoomEmitter.escapeLoomString("a\u{0000}b"), "ab")
        XCTAssertFalse(LoomEmitter.escapeLoomString("a\rb").contains("r"))
        XCTAssertEqual(LoomEmitter.escapeLoomString("\\(injected)"), "\\\\(injected)")
        XCTAssertEqual(LoomEmitter.escapeLoomString("say \"hi\" \\ 🚀 e\u{0301}"), "say \\\"hi\\\" \\\\ 🚀 e\u{0301}")

        let compiler = OpenUILoomCompiler(policy: .strictUntrusted)
        let src = """
        $secret = "LEAK"
        root = Stack([
          Text("a\\rb"),
          Text("c\\r\\nd"),
          Text("hi\\u0001oui_s_secret\\u0002\\u0000 \\\\(oui_s_secret) \\"q\\" \\\\ 🚀 e\\u0301"),
          Button("Btn \\u0001oui_s_secret\\u0002 \\"now\\" \\\\(oui_s_secret) \\r\\n🚀 e\\u0301", Action([@ToAssistant("Safe \\u0001oui_s_secret\\u0002 \\\\(oui_s_secret) \\r\\n")]), "primary")
        ])
        """
        let result = try compiler.compile(src)
        XCTAssertTrue(result.sandboxStatus.isUntrusted)
        XCTAssertFalse(result.document.nodes.isEmpty)
        XCTAssertEqual(result.document.actions.count, 1, "No extra actions may be injected")
        XCTAssertFalse(result.loomSource.unicodeScalars.contains("\u{0001}"))
        XCTAssertFalse(result.loomSource.unicodeScalars.contains("\u{0002}"))
        XCTAssertFalse(result.loomSource.unicodeScalars.contains("\u{0000}"))
        XCTAssertFalse(result.loomSource.unicodeScalars.contains("\r"))

        // Every Text node (including Button's inner label node) must remain a plain constant string,
        // never a Loom interpolation expression referencing `$secret`.
        var decodedTexts: [String] = []
        for node in result.document.nodes where node.kind == .text {
            guard case let .constant(.string(text))? = node.prop(.text) else {
                XCTFail("Expected constant string on Text node, got \(String(describing: node.prop(.text)))")
                continue
            }
            XCTAssertFalse(text.contains("LEAK"), "Secret state must never be interpolated into text: \(text)")
            decodedTexts.append(text)
        }
        XCTAssertTrue(decodedTexts.contains("a\nb"))
        XCTAssertTrue(decodedTexts.contains("c\nd"))
        XCTAssertFalse(decodedTexts.contains("arb"))
        XCTAssertTrue(decodedTexts.contains("hioui_s_secret \\(oui_s_secret) \"q\" \\ 🚀 e\u{0301}"))
    }

    func testStreamingByteLimitEnforcedBeforeAppend() throws {
        let tightPolicy = OpenUILoomSandboxPolicy(maxSourceBytes: 128)
        let session = OpenUILoomStreamSession(policy: tightPolicy, minCompileIntervalMs: 0)

        let initialChunk = "root = Stack([Text(\"ok\")])\n"
        let initialBytes = initialChunk.utf8.count
        XCTAssertLessThan(initialBytes, 128)

        let u1 = session.push(initialChunk)
        XCTAssertNotNil(u1.compiled)
        XCTAssertNotNil(session.lastValidResult)
        XCTAssertEqual(session.phase, .receiving)
        XCTAssertEqual(session.accumulatedSource.utf8.count, initialBytes)

        // Multi-byte UTF-8 chunk whose UTF-8 length exceeds the remaining budget (27 + 123 = 150 > 128).
        let oversizedUTF8Chunk = "// " + String(repeating: "é", count: 60)
        let u2 = session.push(oversizedUTF8Chunk)
        XCTAssertNil(u2.compiled)
        XCTAssertNotNil(u2.transientError)
        XCTAssertEqual(session.phase, .failed)
        XCTAssertLessThanOrEqual(session.accumulatedSource.utf8.count, 128)
        XCTAssertEqual(session.accumulatedSource.utf8.count, initialBytes, "Oversized chunk must not be appended")
        XCTAssertNotNil(session.lastValidResult, "Last trusted frame must be preserved after failure")

        // Subsequent pushes stay rejected until reset().
        let u3 = session.push("// tiny\n")
        XCTAssertNil(u3.compiled)
        XCTAssertNotNil(u3.transientError)
        XCTAssertEqual(session.phase, .failed)
        XCTAssertEqual(session.accumulatedSource.utf8.count, initialBytes)

        // Reset restores session so fresh valid input compiles again.
        session.reset()
        XCTAssertEqual(session.phase, .idle)
        XCTAssertTrue(session.accumulatedSource.isEmpty)
        let u4 = session.push(initialChunk)
        XCTAssertNotNil(u4.compiled)
        XCTAssertEqual(session.phase, .receiving)

        // Exact multi-byte UTF-8 boundary check: character count fits (40 <= 64), UTF-8 bytes exceed (70 > 64).
        let boundarySession = OpenUILoomStreamSession(
            policy: OpenUILoomSandboxPolicy(maxSourceBytes: 64),
            minCompileIntervalMs: 0
        )
        let b1 = boundarySession.push(initialChunk)
        XCTAssertNotNil(b1.compiled)
        let emojiChunk = "// " + String(repeating: "🚀", count: 10)
        XCTAssertLessThanOrEqual(initialChunk.count + emojiChunk.count, 64)
        XCTAssertGreaterThan(initialChunk.utf8.count + emojiChunk.utf8.count, 64)
        let b2 = boundarySession.push(emojiChunk)
        XCTAssertNil(b2.compiled)
        XCTAssertEqual(boundarySession.phase, .failed)
        XCTAssertEqual(boundarySession.accumulatedSource.utf8.count, initialBytes)

        // One-shot compile and pre-parsed compile enforce sourceBytes limit.
        let compiler = OpenUILoomCompiler(policy: tightPolicy)
        let huge = "root = Stack([Text(\"" + String(repeating: "A", count: 512) + "\")])"
        XCTAssertThrowsError(try compiler.compile(huge)) { error in
            guard case .sourceExceedsByteLimit = error as? OpenUILoomError else {
                XCTFail("Expected sourceExceedsByteLimit, got \(error)")
                return
            }
        }
        let parsed = compiler.library.parse(LangText(initialChunk))
        XCTAssertThrowsError(try compiler.compile(parseResult: parsed, sourceBytes: 999_999)) { error in
            guard case .sourceExceedsByteLimit = error as? OpenUILoomError else {
                XCTFail("Expected sourceExceedsByteLimit for pre-parsed compile, got \(error)")
                return
            }
        }

        // Emitted .loom byte limit is independently enforced during lowering and raw compile.
        let tightEmittedCompiler = OpenUILoomCompiler(
            policy: OpenUILoomSandboxPolicy(maxSourceBytes: 1024, maxEmittedLoomBytes: 64)
        )
        XCTAssertThrowsError(try tightEmittedCompiler.compile(initialChunk)) { error in
            guard case .emittedLoomExceedsByteLimit = error as? OpenUILoomError else {
                XCTFail("Expected emittedLoomExceedsByteLimit, got \(error)")
                return
            }
        }

        // Emitter structural limits: maxChartSeries, maxTableCells, maxSelectOptions.
        let chartCompiler = OpenUILoomCompiler(policy: OpenUILoomSandboxPolicy(maxChartSeries: 2))
        let fiveSeriesChart = """
        root = Stack([
          LineChart("Multi", ["W1", "W2"], [
            {id: "s1", name: "S1", values: [1, 2]},
            {id: "s2", name: "S2", values: [2, 3]},
            {id: "s3", name: "S3", values: [3, 4]},
            {id: "s4", name: "S4", values: [4, 5]},
            {id: "s5", name: "S5", values: [5, 6]}
          ], false)
        ])
        """
        let chartResult = try chartCompiler.compile(fiveSeriesChart)
        XCTAssertEqual(chartResult.chartVisibleSlots.values.first?.count, 2)

        let tableCompiler = OpenUILoomCompiler(policy: OpenUILoomSandboxPolicy(maxTableCells: 4))
        let wideTable = """
        root = Stack([
          Table(["H1", "H2"], [
            ["R1C1", "R1C2"],
            ["R2C1", "R2C2"],
            ["R3C1", "R3C2"]
          ], "Capped")
        ])
        """
        let tableResult = try tableCompiler.compile(wideTable)
        XCTAssertTrue(tableResult.loomSource.contains("R1C1"))
        XCTAssertTrue(tableResult.loomSource.contains("R1C2"))
        XCTAssertFalse(tableResult.loomSource.contains("R2C1"))
        XCTAssertFalse(tableResult.loomSource.contains("R3C1"))

        let selectCompiler = OpenUILoomCompiler(policy: OpenUILoomSandboxPolicy(maxSelectOptions: 2))
        let manyOptions = """
        $choice = "o1"
        root = Stack([
          Select($choice, [
            SelectItem("o1", "Opt1"),
            SelectItem("o2", "Opt2"),
            SelectItem("o3", "Opt3"),
            SelectItem("o4", "Opt4"),
            SelectItem("o5", "Opt5")
          ], "Pick", "choice")
        ])
        """
        let selectResult = try selectCompiler.compile(manyOptions)
        XCTAssertTrue(selectResult.loomSource.contains("Opt1"))
        XCTAssertTrue(selectResult.loomSource.contains("Opt2"))
        XCTAssertFalse(selectResult.loomSource.contains("Opt3"))
        XCTAssertFalse(selectResult.loomSource.contains("Opt5"))
    }

    func testBoundedNumericConversionAndPieChartOverflow() throws {
        // Direct boundedInt invariants: non-finite -> fallback; extreme finite -> clamped bounds.
        XCTAssertEqual(LoomEmitter.boundedInt(Double.nan, fallback: 5, range: 1...10), 5)
        XCTAssertEqual(LoomEmitter.boundedInt(Double.infinity, fallback: 5, range: 1...10), 5)
        XCTAssertEqual(LoomEmitter.boundedInt(-Double.infinity, fallback: 5, range: 1...10), 5)
        XCTAssertEqual(LoomEmitter.boundedInt(1e300, fallback: 5, range: 1...10), 10)
        XCTAssertEqual(LoomEmitter.boundedInt(-1e300, fallback: 5, range: 1...10), 1)
        XCTAssertEqual(LoomEmitter.boundedInt(nil, fallback: 5, range: 1...10), 5)

        // Extreme numeric inputs across layout, controls, and media must compile without trapping.
        let compiler = OpenUILoomCompiler(policy: .strictUntrusted)
        let extremeSrc = """
        $notes = ""
        $slZero = 1e300
        $slNeg = -1e300
        root = Stack([
          Grid([Text("A"), Text("B")], 1e300, -1e300),
          Tabs([TabItem("One", [Text("1")]), TabItem("Two", [Text("2")])], 1e300),
          Image("star.fill", "Star", 1e300, -1e300),
          TextArea($notes, "Notes", 1e300, "notes"),
          Slider($slZero, -1e300, 1e300, 0, "Zero step", "slZero"),
          Slider($slNeg, 0, 100, -5, "Negative step", "slNeg"),
          Progress(1e300, "Extreme Progress", -1e300, "accent"),
          Spacer(1e300)
        ], "column", 1e300, 1e300)
        """
        let extremeResult = try compiler.compile(extremeSrc)
        XCTAssertTrue(extremeResult.sandboxStatus.isUntrusted)
        XCTAssertFalse(extremeResult.document.nodes.isEmpty)

        // PieChart with huge values (1e18 x 3) must normalize cleanly without Int overflow.
        let hugePieSrc = """
        root = Stack([
          PieChart("Huge Mix", [
            {name: "A", value: 1e18, color: "#2481cc"},
            {name: "B", value: 1e18, color: "#34C759"},
            {name: "C", value: 1e18, color: "#FF9500"}
          ])
        ])
        """
        let hugePie = try compiler.compile(hugePieSrc)
        let hugeCounts = try extractPieCounts(from: hugePie)
        XCTAssertEqual(hugeCounts.count, 3)
        XCTAssertTrue(hugeCounts.allSatisfy { $0 >= 1 })
        XCTAssertLessThanOrEqual(hugeCounts.reduce(0, +), 1_000_064)

        // PieChart with fractional slices (0.25, 0.75) must preserve positive proportions without zero-truncation.
        let fractionalPieSrc = """
        root = Stack([
          PieChart("Fractional Mix", [
            {name: "Quarter", value: 0.25, color: "#2481cc"},
            {name: "ThreeQuarters", value: 0.75, color: "#34C759"}
          ])
        ])
        """
        let fractionalPie = try compiler.compile(fractionalPieSrc)
        let fractionalCounts = try extractPieCounts(from: fractionalPie)
        XCTAssertEqual(fractionalCounts.count, 2)
        XCTAssertTrue(fractionalCounts.allSatisfy { $0 >= 1 })
        XCTAssertGreaterThan(fractionalCounts[1], fractionalCounts[0])
        XCTAssertLessThanOrEqual(fractionalCounts.reduce(0, +), 1_000_064)
    }

    func testPasswordSecretFieldIsolation() throws {
        let compiler = OpenUILoomCompiler(policy: .strictUntrusted)
        let src = """
        $pw = "TOP_SECRET_123"
        $user = "alice"
        root = Stack([
          Input($user, "Username", "text", "user"),
          Input($pw, "Password", "password", "pw")
        ])
        """
        let result = try compiler.compile(src)
        XCTAssertTrue(result.loomSource.contains(".secretField("))
        XCTAssertTrue(result.loomSource.contains(".secure(true)"))
        XCTAssertFalse(result.loomSource.contains("text: $oui_s_pw"))
        XCTAssertFalse(result.loomSource.contains("TOP_SECRET_123"))
        XCTAssertTrue(result.secretSlotNames.contains("oui_s_pw"))
        XCTAssertNil(result.fieldSlotToName["oui_s_pw"])
        XCTAssertEqual(result.fieldSlotToName["oui_s_user"], "$user")

        // Action decoder must never leak excluded secret slots in formValues or action.summary.
        let decoded = OpenUILoomActionDecoder.decode(
            eventName: OpenUILoomActionDecoder.actionEventName,
            args: [.string("to_assistant"), .string("Sign in")],
            runtimeState: [
                "oui_s_pw": .string("TOP_SECRET_123"),
                "oui_s_user": .string("alice"),
            ],
            fieldSlotToName: ["oui_s_user": "user"],
            excludedSecretSlots: ["oui_s_pw"]
        )
        guard case let .toAssistant(_, _, formValues) = decoded else {
            XCTFail("Expected .toAssistant action, got \(String(describing: decoded))")
            return
        }
        XCTAssertEqual(formValues, ["user": "alice"])
        XCTAssertFalse(formValues.values.contains("TOP_SECRET_123"))
        XCTAssertFalse(decoded?.summary.contains("TOP_SECRET_123") == true)

        // Even if a caller accidentally maps the secret slot, excludedSecretSlots must block it.
        let decodedWithMapping = OpenUILoomActionDecoder.decode(
            eventName: OpenUILoomActionDecoder.actionEventName,
            args: [.string("to_assistant"), .string("Sign in")],
            runtimeState: [
                "oui_s_pw": .string("TOP_SECRET_123"),
                "oui_s_user": .string("alice"),
            ],
            fieldSlotToName: ["oui_s_user": "user", "oui_s_pw": "pw"],
            excludedSecretSlots: ["oui_s_pw"]
        )
        guard case let .toAssistant(_, _, filteredValues) = decodedWithMapping else {
            XCTFail("Expected .toAssistant action, got \(String(describing: decodedWithMapping))")
            return
        }
        XCTAssertEqual(filteredValues, ["user": "alice"])
        XCTAssertFalse(decodedWithMapping?.summary.contains("TOP_SECRET_123") == true)

        // Cross-frame streaming transition: plain Input before `"password"` arrives -> password Input scrubs preservedLoomState.
        let session = OpenUILoomStreamSession(minCompileIntervalMs: 0)
        let frame1 = """
        $pw = ""
        root = Stack([pwField])
        pwField = Input($pw, "Password"
        """
        _ = session.push(frame1)
        session.syncHostState(["oui_s_pw": .string("TOP_SECRET_123")])
        XCTAssertEqual(session.preservedLoomState["oui_s_pw"], .string("TOP_SECRET_123"))

        _ = session.push(", \"password\", \"pw\")\n")
        let finalUpdate = session.finish()
        let finalResult = try XCTUnwrap(finalUpdate.compiled)
        XCTAssertTrue(finalResult.secretSlotNames.contains("oui_s_pw"))
        XCTAssertNil(session.preservedLoomState["oui_s_pw"], "Transition to password input must scrub preservedLoomState")
        XCTAssertFalse(finalResult.loomSource.contains("TOP_SECRET_123"))

        // Subsequent host state sync for that secret slot must also be ignored.
        session.syncHostState(["oui_s_pw": .string("LATER_SECRET")])
        XCTAssertNil(session.preservedLoomState["oui_s_pw"])
    }

    func testCoreURLAllowlistPolicy() {
        let allowedURLs = [
            "https://openui.com",
            "http://example.com",
            "HTTPS://OpenUI.com/path?q=1",
        ]
        for url in allowedURLs {
            XCTAssertTrue(OpenUILoomURLPolicy.isAllowed(url), "Expected URL to be allowed: \(url)")

            let openAction = OpenUILoomActionDecoder.decode(
                eventName: OpenUILoomActionDecoder.actionEventName,
                args: [.string("open_url"), .string(url)]
            )
            XCTAssertEqual(openAction, .openURL(url: url))

            let linkAction = OpenUILoomActionDecoder.decode(
                eventName: OpenUILoomActionDecoder.linkEventName,
                args: [.string(url)]
            )
            XCTAssertEqual(linkAction, .openURL(url: url))
        }

        let blockedURLs = [
            "javascript:alert(1)",
            "JavaScript:alert(1)",
            "file:///etc/passwd",
            "data:text/html,hi",
            "vbscript:msgbox(1)",
            "ftp://example.com/x",
            "/admin",
            "//evil.example/path",
            "openui.com",
            "https://",
            "https:///nohost",
            "https://openui.com@evil.example/",
            "https://user:pass@evil.example/",
            "https://openui.com\u{0000}.evil.example",
            "https://openui.com\n",
            "mailto:judge@openui.dev",
            "MAILTO:judge@openui.dev",
            "",
            "   ",
        ]
        for badURL in blockedURLs {
            XCTAssertFalse(OpenUILoomURLPolicy.isAllowed(badURL), "Expected URL to be blocked: \(badURL.debugDescription)")
            let expectedBlocked = OpenUILoomAction.custom(
                name: "blocked_url",
                payload: [
                    "url": badURL,
                    "reason": "disallowed_scheme",
                ]
            )

            let openAction = OpenUILoomActionDecoder.decode(
                eventName: OpenUILoomActionDecoder.actionEventName,
                args: [.string("open_url"), .string(badURL)]
            )
            XCTAssertEqual(openAction, expectedBlocked, "open_url must block \(badURL.debugDescription)")

            let linkAction = OpenUILoomActionDecoder.decode(
                eventName: OpenUILoomActionDecoder.linkEventName,
                args: [.string(badURL)]
            )
            XCTAssertEqual(linkAction, expectedBlocked, "openui_link must block \(badURL.debugDescription)")
        }

        // `mailto:` is host opt-in only: allowed solely when explicitly authorized, and still needs a recipient.
        XCTAssertFalse(OpenUILoomSandboxPolicy.strictUntrusted.allowsMailtoURLs)
        XCTAssertTrue(OpenUILoomURLPolicy.isAllowed("mailto:judge@openui.dev", allowMailto: true))
        XCTAssertFalse(OpenUILoomURLPolicy.isAllowed("mailto:", allowMailto: true))
        XCTAssertFalse(OpenUILoomURLPolicy.isAllowed("javascript:alert(1)", allowMailto: true))
        XCTAssertEqual(
            OpenUILoomActionDecoder.decode(
                eventName: OpenUILoomActionDecoder.actionEventName,
                args: [.string("open_url"), .string("mailto:judge@openui.dev")],
                allowMailto: true
            ),
            .openURL(url: "mailto:judge@openui.dev")
        )

        // Links clicked while streaming must be suppressed.
        XCTAssertNil(
            OpenUILoomActionDecoder.decode(
                eventName: OpenUILoomActionDecoder.linkEventName,
                args: [.string("https://openui.com")],
                isStreaming: true
            )
        )
        XCTAssertNil(
            OpenUILoomActionDecoder.decode(
                eventName: OpenUILoomActionDecoder.linkEventName,
                args: [.string("javascript:alert(1)")],
                isStreaming: true
            )
        )
    }

    /// Every Markdown block that renders links must route `onLink` through the shared
    /// `openui_link` event (and therefore `OpenUILoomURLPolicy`) — never a raw host open.
    func testMarkdownOnLinkRoutesThroughSharedURLPolicy() throws {
        let compiler = OpenUILoomCompiler(policy: .strictUntrusted)
        let src = """
        root = Stack([
          Markdown("Plain [safe](https://openui.com) and [bad](javascript:alert(1))"),
          Markdown("# Heading\\n\\n- item [x](file:///etc/passwd)\\n\\n> quote [m](mailto:a@b.c)\\n\\nTail [t](https://openui.com)")
        ])
        """
        let result = try compiler.compile(src)
        XCTAssertTrue(result.sandboxStatus.isUntrusted)

        let onLinkCount = result.loomSource.components(separatedBy: ".onLink {").count - 1
        XCTAssertGreaterThan(onLinkCount, 0, "Markdown text must wire onLink")
        let routedCount = result.loomSource
            .components(separatedBy: ".onLink { emit(\"\(OpenUILoomActionDecoder.linkEventName)\", url) }")
            .count - 1
        XCTAssertEqual(onLinkCount, routedCount, "Every onLink handler must emit the policy-checked openui_link event")

        // The reference-library `Link` component routes through the same `open_url` decode path.
        let linkResult = try compiler.compile("root = Stack([Link(\"Bad\", \"javascript:alert(1)\"), Link(\"Mail\", \"mailto:a@b.c\")])")
        XCTAssertTrue(linkResult.loomSource.contains("emit(\"\(OpenUILoomActionDecoder.actionEventName)\", \"open_url\", \"javascript:alert(1)\")"))
        XCTAssertEqual(
            OpenUILoomActionDecoder.decode(
                eventName: OpenUILoomActionDecoder.actionEventName,
                args: [.string("open_url"), .string("mailto:a@b.c")]
            ),
            .custom(name: "blocked_url", payload: ["url": "mailto:a@b.c", "reason": "disallowed_scheme"]),
            "Link to mailto must be blocked unless the host opts in"
        )

        // The emitted handler must decode through the shared policy: unsafe link targets never become `.openURL`.
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "mailto:a@b.c"] {
            let decoded = OpenUILoomActionDecoder.decode(
                eventName: OpenUILoomActionDecoder.linkEventName,
                args: [.string(bad)]
            )
            if case .openURL = decoded {
                XCTFail("Markdown link \(bad) must be blocked by OpenUILoomURLPolicy")
            }
        }
    }

    /// Multi-step action plans executed host-side must apply the same URL policy as single-step buttons,
    /// and an explicitly empty `Action([])` must remain a no-op (never fall back to `@ToAssistant`).
    func testActionPlanOpenUrlUsesSharedPolicyAndEmptyActionIsNoop() throws {
        let src = """
        $n = 0
        root = Stack([badBtn, goodBtn, emptyBtn])
        badBtn = Button("Bad", Action([@Set($n, 1), @OpenUrl("javascript:alert(1)")]))
        goodBtn = Button("Good", Action([@Set($n, 2), @OpenUrl("https://openui.com")]))
        emptyBtn = Button("Noop", Action([]))
        """
        let session = OpenUILoomStreamSession(minCompileIntervalMs: 0)
        _ = session.push(src + "\n")
        let compiled = try XCTUnwrap(session.finish().compiled)
        XCTAssertNil(compiled.actionPlans["plan_btn_emptyBtn"])
        XCTAssertFalse(compiled.loomSource.contains("\"to_assistant\""))

        let bad = session.executeActionPlan(id: "plan_btn_badBtn")
        XCTAssertEqual(bad.actions.count, 2)
        XCTAssertFalse(bad.actions.contains { if case .openURL = $0 { return true }; return false })
        XCTAssertEqual(
            bad.actions.last,
            .custom(name: "blocked_url", payload: ["url": "javascript:alert(1)", "reason": "disallowed_scheme"])
        )

        let good = session.executeActionPlan(id: "plan_btn_goodBtn")
        XCTAssertEqual(good.actions.last, .openURL(url: "https://openui.com"))
    }

    func testSandboxEnforcesComponentNodeLimit() {
        let tightPolicy = OpenUILoomSandboxPolicy(maxComponentNodes: 5)
        let compiler = OpenUILoomCompiler(policy: tightPolicy)
        let manyNodes = """
        root = Stack([
          Text("1"), Text("2"), Text("3"), Text("4"), Text("5"), Text("6")
        ])
        """
        XCTAssertThrowsError(try compiler.compile(manyNodes)) { error in
            guard case .componentCountExceeded = error as? OpenUILoomError else {
                XCTFail("Expected componentCountExceeded, got \(error)")
                return
            }
        }
    }

    func testRemoteImageUrlIsSandboxedToSafePlaceholder() throws {
        let compiler = OpenUILoomCompiler(policy: .strictUntrusted)
        let src = """
        root = Stack([
          Image("https://evil.example/../../etc/passwd", "Untrusted Image", 200, 120)
        ])
        """
        let result = try compiler.compile(src)
        XCTAssertFalse(result.loomSource.contains("Image(\"https://"))
        XCTAssertTrue(result.loomSource.contains("Image(\"photo\")"))
    }

    // MARK: - Helpers

    private func extractPieCounts(from result: OpenUILoomCompileResult) throws -> [Int] {
        let slotName = try XCTUnwrap(result.modelOwnedSlotNames.first(where: { $0.hasSuffix("_items") }))
        let slot = try XCTUnwrap(result.document.state.first(where: { $0.name == slotName }))
        let items = try XCTUnwrap(slot.initial.asList)
        return try items.map { item in
            guard case let .record(record) = item else {
                XCTFail("Expected record for pie slice item, got \(item)")
                return 0
            }
            return try XCTUnwrap(record["count"]?.asInt)
        }
    }
}
