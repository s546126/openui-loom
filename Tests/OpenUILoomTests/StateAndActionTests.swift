import Foundation
import LoomCore
import OpenUILang
import OpenUILoomCore
import XCTest

/// Verifies Loom `$` state slot generation, pristine-aware state preservation across streaming
/// recompiles, collision-free Unicode and form-scoped slots, runtime action plan execution,
/// and strict whitelisted `OpenUILoomActionDecoder` dispatch.
final class StateAndActionTests: XCTestCase {
    func testFormStateAndTabSelectionSurviveStreamingRecompiles() throws {
        let session = OpenUILoomStreamSession(minCompileIntervalMs: 0)

        // Phase 1: stream form header + email input + tabs
        let part1 = """
        $email = ""
        $activeTab = 0
        root = Stack([emailField, tabs, footer])
        emailField = Input($email, "Email", "email", "email")
        tabs = Tabs([TabItem("A", [Text("Tab A")]), TabItem("B", [Text("Tab B")])], $activeTab)
        """
        let u1 = session.push(part1 + "\n")
        let preview = try XCTUnwrap(u1.compiled)
        XCTAssertTrue(preview.stateSlotNames.contains("oui_s_email"))
        XCTAssertTrue(preview.stateSlotNames.contains("oui_s_activeTab"))
        XCTAssertEqual(preview.document.state.first(where: { $0.name == "oui_s_email" })?.initial, .string(""))
        XCTAssertEqual(preview.document.state.first(where: { $0.name == "oui_s_activeTab" })?.initial, .int(0))
        XCTAssertEqual(session.currentStoreSnapshot["$email"], OpenUILang.PropValue.string(""))
        XCTAssertEqual(session.currentStoreSnapshot["$activeTab"], OpenUILang.PropValue.number(0))

        // Simulate user typing into the email field and switching to Tab 1 mid-stream!
        session.syncHostState([
            "oui_s_email": .string("alice@openui.dev"),
            "oui_s_activeTab": .int(1),
        ])

        // Phase 2: remaining tokens arrive
        let part2 = """
        footer = Button("Submit", Action([@ToAssistant("Send form")]), "primary")
        """
        _ = session.push(part2 + "\n")
        let final = session.finish()
        let compiled = try XCTUnwrap(final.compiled)

        // Preserved state, OpenUI store snapshot, and compiled Loom document state must all reflect the user's edits
        XCTAssertEqual(session.preservedLoomState["oui_s_email"], .string("alice@openui.dev"))
        XCTAssertEqual(session.preservedLoomState["oui_s_activeTab"], .int(1))
        XCTAssertEqual(session.currentStoreSnapshot["$email"], OpenUILang.PropValue.string("alice@openui.dev"))
        XCTAssertEqual(session.currentStoreSnapshot["$activeTab"], OpenUILang.PropValue.number(1))
        XCTAssertNotNil(compiled.document.slot(named: "oui_s_email"))
        XCTAssertNotNil(compiled.document.slot(named: "oui_s_activeTab"))
        XCTAssertEqual(
            compiled.document.state.first(where: { $0.name == "oui_s_email" })?.initial,
            .string("alice@openui.dev")
        )
        XCTAssertEqual(
            compiled.document.state.first(where: { $0.name == "oui_s_activeTab" })?.initial,
            .int(1)
        )
    }

    func testLateStateDeclarationReplacesPristineWhilePreservingUserEdit() throws {
        let session = OpenUILoomStreamSession(minCompileIntervalMs: 0)

        // Chunk 1: forward references `$city` and `$note` -> auto-declared as pristine `null`
        let u1 = session.push("root = Stack([Text($city), Input($note, \"Note\")])\n")
        XCTAssertNotNil(u1.compiled)
        XCTAssertEqual(session.currentStoreSnapshot["$city"], OpenUILang.PropValue.null)
        XCTAssertEqual(session.currentStoreSnapshot["$note"], OpenUILang.PropValue.null)

        // User edits `$note`; untouched `$city` remains pristine (even if host re-syncs unchanged `.null`)
        session.syncHostState(["oui_s_note": .string("User typed")])
        session.syncHostState([
            "oui_s_city": .null,
            "oui_s_note": .string("User typed"),
        ])

        // Chunk 2: late state declarations arrive
        let chunk2 = """
        $city = "Tokyo"
        $note = "Default note"
        """
        _ = session.push(chunk2 + "\n")
        let final = session.finish()
        let compiled = try XCTUnwrap(final.compiled)

        // `$city` was still pristine -> replaced with `"Tokyo"`, while user-edited `$note` kept `"User typed"`
        XCTAssertEqual(session.currentStoreSnapshot["$city"], OpenUILang.PropValue.string("Tokyo"))
        XCTAssertEqual(session.currentStoreSnapshot["$note"], OpenUILang.PropValue.string("User typed"))
        XCTAssertEqual(
            compiled.document.state.first(where: { $0.name == "oui_s_city" })?.initial,
            .string("Tokyo")
        )
        XCTAssertEqual(
            compiled.document.state.first(where: { $0.name == "oui_s_note" })?.initial,
            .string("User typed")
        )
        XCTAssertTrue(compiled.loomSource.contains("Tokyo"))
        XCTAssertTrue(compiled.loomSource.contains("User typed"))
        XCTAssertFalse(compiled.loomSource.contains("Default note"))
    }

    func testLosslessCollisionFreeSlotsForUnicodeAndCrossFormFields() throws {
        // 1. Unicode and punctuation-colliding names must map to distinct, valid ASCII Loom identifiers
        let nameSlot = LoomEmitter.stateSlotName(for: "姓名")
        let emailSlot = LoomEmitter.stateSlotName(for: "邮箱")
        let dashSlot = LoomEmitter.stateSlotName(for: "a-b")
        let underscoreSlot = LoomEmitter.stateSlotName(for: "a_b")

        let allSlots = [nameSlot, emailSlot, dashSlot, underscoreSlot]
        XCTAssertEqual(Set(allSlots).count, allSlots.count, "Slot names must be pairwise distinct: \(allSlots)")

        for slot in allSlots {
            XCTAssertFalse(slot.isEmpty)
            let scalars = Array(slot.unicodeScalars)
            let first = try XCTUnwrap(scalars.first)
            let validStart = (first.value >= 65 && first.value <= 90)
                || (first.value >= 97 && first.value <= 122)
                || first.value == 95
            XCTAssertTrue(validStart, "Slot must start with ASCII letter or underscore: \(slot)")
            XCTAssertTrue(
                scalars.allSatisfy {
                    ($0.value >= 48 && $0.value <= 57)
                        || ($0.value >= 65 && $0.value <= 90)
                        || ($0.value >= 97 && $0.value <= 122)
                        || $0.value == 95
                },
                "Slot must contain only ASCII [a-zA-Z0-9_]: \(slot)"
            )
        }

        // 2. Two Forms containing identical field names must receive distinct form-scoped slots
        let src = """
        root = Stack([billingForm, shippingForm])
        billingForm = Form("billing", [Input(null, "Name", "text", "name")])
        shippingForm = Form("shipping", [Input(null, "Name", "text", "name")])
        """
        let compiler = OpenUILoomCompiler()
        let result = try compiler.compile(src)

        let billingSlot = "oui_f_billing_name"
        let shippingSlot = "oui_f_shipping_name"
        XCTAssertNotEqual(billingSlot, shippingSlot)
        XCTAssertTrue(result.stateSlotNames.contains(billingSlot))
        XCTAssertTrue(result.stateSlotNames.contains(shippingSlot))
        XCTAssertNotNil(result.document.slot(named: billingSlot))
        XCTAssertNotNil(result.document.slot(named: shippingSlot))
        XCTAssertTrue(result.loomSource.contains("$\(billingSlot)"))
        XCTAssertTrue(result.loomSource.contains("$\(shippingSlot)"))

        // Verify independent edits across the two form slots do not clobber each other
        let session = OpenUILoomStreamSession(minCompileIntervalMs: 0)
        _ = session.push(src + "\n")
        _ = session.finish()
        session.syncHostState([
            billingSlot: .string("Billing Alice"),
            shippingSlot: .string("Shipping Bob"),
        ])
        XCTAssertEqual(session.preservedLoomState[billingSlot], .string("Billing Alice"))
        XCTAssertEqual(session.preservedLoomState[shippingSlot], .string("Shipping Bob"))
    }

    func testRepeatedSetEvaluatesAtRuntimeAndResetRestoresPristine() throws {
        let src = """
        $count = 0
        $doubled = 0
        root = Stack([Text($count), incBtn, seqBtn, resetBtn, emptyBtn])
        incBtn = Button("Add", Action([@Set($count, $count + 1)]))
        seqBtn = Button("Step", Action([@Set($count, $count + 2), @Set($doubled, $count * 2)]))
        resetBtn = Button("Reset", Action([@Reset($count, $doubled)]))
        emptyBtn = Button("Noop", Action([]))
        """

        let session = OpenUILoomStreamSession(minCompileIntervalMs: 0)
        _ = session.push(src + "\n")
        let final = session.finish()
        let compiled = try XCTUnwrap(final.compiled)

        // `incBtn` must dispatch a runtime `action_plan` (not pre-evaluated constant `= 1`),
        // and `emptyBtn` must emit a no-op block without falling back to `to_assistant`.
        XCTAssertTrue(compiled.loomSource.contains("\"action_plan\", \"plan_btn_incBtn\""))
        XCTAssertFalse(compiled.loomSource.contains("oui_s_count = 1"))
        XCTAssertFalse(compiled.loomSource.contains("\"to_assistant\""))
        XCTAssertNotNil(compiled.actionPlans["plan_btn_incBtn"])
        XCTAssertNotNil(compiled.actionPlans["plan_btn_seqBtn"])
        XCTAssertNotNil(compiled.actionPlans["plan_btn_resetBtn"])
        XCTAssertNil(compiled.actionPlans["plan_btn_emptyBtn"])

        // Execute `incBtn` 3 times -> $count becomes 1, 2, 3
        for expected in 1...3 {
            let exec = session.executeActionPlan(id: "plan_btn_incBtn")
            XCTAssertTrue(exec.didMutateState)
            XCTAssertEqual(exec.actions, [.setState(name: "$count", value: "\(expected)")])
            XCTAssertEqual(exec.mutatedSlots["oui_s_count"], .int(expected))
            XCTAssertEqual(session.currentStoreSnapshot["$count"], OpenUILang.PropValue.number(Double(expected)))
            XCTAssertEqual(session.preservedLoomState["oui_s_count"], .int(expected))
            XCTAssertTrue(exec.recompiled?.loomSource.contains("state oui_s_count = \(expected)") == true)
        }

        // Execute `seqBtn` -> $count becomes 5 and $doubled reads updated $count to become 10
        let seqExec = session.executeActionPlan(id: "plan_btn_seqBtn")
        XCTAssertTrue(seqExec.didMutateState)
        XCTAssertEqual(
            seqExec.actions,
            [
                .setState(name: "$count", value: "5"),
                .setState(name: "$doubled", value: "10"),
            ]
        )
        XCTAssertEqual(seqExec.mutatedSlots["oui_s_count"], .int(5))
        XCTAssertEqual(seqExec.mutatedSlots["oui_s_doubled"], .int(10))
        XCTAssertEqual(session.currentStoreSnapshot["$count"], OpenUILang.PropValue.number(5))
        XCTAssertEqual(session.currentStoreSnapshot["$doubled"], OpenUILang.PropValue.number(10))
        XCTAssertTrue(seqExec.recompiled?.loomSource.contains("state oui_s_count = 5") == true)
        XCTAssertTrue(seqExec.recompiled?.loomSource.contains("state oui_s_doubled = 10") == true)

        // Execute `resetBtn` -> restores declared defaults (0, 0) and marks slots pristine again
        let resetExec = session.executeActionPlan(id: "plan_btn_resetBtn")
        XCTAssertTrue(resetExec.didMutateState)
        XCTAssertEqual(resetExec.actions, [.resetState(names: ["$count", "$doubled"])])
        XCTAssertEqual(resetExec.mutatedSlots["oui_s_count"], .int(0))
        XCTAssertEqual(resetExec.mutatedSlots["oui_s_doubled"], .int(0))
        XCTAssertEqual(session.currentStoreSnapshot["$count"], OpenUILang.PropValue.number(0))
        XCTAssertEqual(session.currentStoreSnapshot["$doubled"], OpenUILang.PropValue.number(0))
        XCTAssertEqual(session.preservedLoomState["oui_s_count"], .int(0))
        XCTAssertEqual(session.preservedLoomState["oui_s_doubled"], .int(0))
        XCTAssertTrue(resetExec.recompiled?.loomSource.contains("state oui_s_count = 0") == true)
        XCTAssertTrue(resetExec.recompiled?.loomSource.contains("state oui_s_doubled = 0") == true)
    }

    func testUnsupportedRunActionReportsUnsupported() throws {
        // 1. Executing an action plan containing `@Run(q1)` (`.run(statementId: "q1", refType: .query)`)
        let src = """
        q1 = Query("fetchUsers", {})
        root = Stack([runBtn])
        runBtn = Button("Refresh", Action([@Run(q1)]))
        """
        let session = OpenUILoomStreamSession(minCompileIntervalMs: 0)
        _ = session.push(src + "\n")
        let final = session.finish()
        let compiled = try XCTUnwrap(final.compiled)

        let plan = try XCTUnwrap(compiled.actionPlans["plan_btn_runBtn"])
        XCTAssertEqual(plan.steps, [.run(statementId: "q1", refType: .query)])

        let exec = session.executeActionPlan(id: "plan_btn_runBtn")
        XCTAssertFalse(exec.didMutateState)
        XCTAssertNil(exec.recompiled)
        XCTAssertEqual(
            exec.actions,
            [
                .unsupported(
                    kind: "query",
                    detail: "Action @Run(q1) (query) is not supported"
                ),
            ]
        )

        // 2. Decoding an explicit `"unsupported"` action event reports `.unsupported`
        let decoded = OpenUILoomActionDecoder.decode(
            eventName: OpenUILoomActionDecoder.actionEventName,
            args: [
                .string("unsupported"),
                .string("query"),
                .string("Action @Run(q1) (query) is not supported"),
            ]
        )
        XCTAssertEqual(
            decoded,
            .unsupported(
                kind: "query",
                detail: "Action @Run(q1) (query) is not supported"
            )
        )
    }

    func testActionDecodingForToAssistantOpenUrlSetAndReset() {
        let runtimeState: [String: Value] = [
            "oui_s_projectName": .string("openui-loom"),
            "oui_s_guests": .int(3),
            "oui_s_unmapped": .string("must-not-be-scraped"),
        ]
        let mapping = [
            "oui_s_projectName": "projectName",
            "oui_s_guests": "guests",
        ]

        let toAssistant = OpenUILoomActionDecoder.decode(
            eventName: OpenUILoomActionDecoder.actionEventName,
            args: [
                .string("to_assistant"),
                .string("Book Tokyo trip"),
                .record(["city": .string("Tokyo")]),
            ],
            runtimeState: runtimeState,
            fieldSlotToName: mapping
        )
        XCTAssertEqual(
            toAssistant,
            .toAssistant(
                message: "Book Tokyo trip",
                context: ["city": "Tokyo"],
                formValues: ["guests": "3", "projectName": "openui-loom"]
            )
        )
        if case let .toAssistant(_, _, formValues) = toAssistant {
            XCTAssertNil(formValues["unmapped"])
            XCTAssertNil(formValues["oui_s_unmapped"])
        } else {
            XCTFail("Expected .toAssistant action")
        }

        let openURL = OpenUILoomActionDecoder.decode(
            eventName: OpenUILoomActionDecoder.actionEventName,
            args: [.string("open_url"), .string("https://openui.com")]
        )
        XCTAssertEqual(openURL, .openURL(url: "https://openui.com"))

        let setState = OpenUILoomActionDecoder.decode(
            eventName: OpenUILoomActionDecoder.actionEventName,
            args: [.string("set_state"), .string("guests"), .int(4)]
        )
        XCTAssertEqual(setState, .setState(name: "guests", value: "4"))

        let resetState = OpenUILoomActionDecoder.decode(
            eventName: OpenUILoomActionDecoder.actionEventName,
            args: [.string("reset_state"), .list([.string("guests"), .string("notes")])]
        )
        XCTAssertEqual(resetState, .resetState(names: ["guests", "notes"]))
    }
}
