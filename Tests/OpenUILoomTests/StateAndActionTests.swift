import Foundation
import LoomCore
import OpenUILoomCore
import XCTest

/// Verifies Loom `$` state slot generation, state preservation across streaming recompiles
/// (form inputs + active tab selection), and `OpenUILoomActionDecoder` action dispatch.
final class StateAndActionTests: XCTestCase {
    func testFormStateAndTabSelectionSurviveStreamingRecompiles() {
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
        XCTAssertNotNil(u1.compiled)
        XCTAssertTrue(u1.compiled?.stateSlotNames.contains("oui_s_email") == true)
        XCTAssertTrue(u1.compiled?.stateSlotNames.contains("oui_s_activeTab") == true)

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
        XCTAssertNotNil(final.compiled)

        // Preserved state must still hold the user's edits and deterministic slot names
        XCTAssertEqual(session.preservedLoomState["oui_s_email"], .string("alice@openui.dev"))
        XCTAssertEqual(session.preservedLoomState["oui_s_activeTab"], .int(1))
        XCTAssertTrue(final.compiled?.document.slot(named: "oui_s_email") != nil)
        XCTAssertTrue(final.compiled?.document.slot(named: "oui_s_activeTab") != nil)
    }

    func testActionDecodingForToAssistantOpenUrlSetAndReset() {
        let runtimeState: [String: Value] = [
            "oui_s_projectName": .string("openui-loom"),
            "oui_s_guests": .int(3),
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
