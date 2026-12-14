#if os(macOS)
import AppKit
import Foundation
import LoomCompiler
import LoomCore
import LoomUI
import OpenUILang
import OpenUILoom
import OpenUILoomCore
import XCTest

@MainActor
final class OpenUILoomUIHostTests: XCTestCase {
    private func makeHostedView(
        frame: NSRect = NSRect(x: 0, y: 0, width: 640, height: 720),
        debounceIntervalMs: Double = 0
    ) -> (OpenUILoomView, NSWindow) {
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let view = OpenUILoomView(frame: frame, debounceIntervalMs: debounceIntervalMs)
        window.contentView = view
        window.layoutIfNeeded()
        return (view, window)
    }

    // MARK: - P1-1 & P1-9: Focus Protection During Active Streaming

    func testFocusProtectionDefersDocumentRebuildWhileTypingAndFlushesOnFinish() {
        let (view, window) = makeHostedView()
        defer {
            window.makeFirstResponder(nil)
            window.contentView = nil
            window.close()
        }

        let initialChunk = """
        $email = ""
        root = Stack([emailInput, footer])
        emailInput = Input($email, "Email", "email", "email")
        """
        view.push(chunk: initialChunk + "\n")
        window.layoutIfNeeded()

        let didFocus = view.focusField(id: "input_emailInput")
        XCTAssertTrue(didFocus, "Expected focusField(id: \"input_emailInput\") to focus the Loom text field")
        XCTAssertEqual(view.activeFocusedFieldID, "input_emailInput")
        XCTAssertFalse(view.hasDeferredFocusUpdate)

        // Stream a second chunk while the user is actively focused inside `input_emailInput`.
        let secondChunk = """
        footer = Text("Streaming summary arrived while typing", "body")
        """
        view.push(chunk: secondChunk + "\n")

        XCTAssertTrue(
            view.hasDeferredFocusUpdate,
            "Streaming update must be deferred while a Loom text field holds focus"
        )
        XCTAssertEqual(
            view.activeFocusedFieldID,
            "input_emailInput",
            "Deferred streaming update must not break active text-field focus"
        )
        XCTAssertFalse(
            view.telemetry.lastLoomSource.contains("Streaming summary arrived while typing"),
            "Document should not swap until typing finishes or the stream completes"
        )

        // Finishing the stream must flush the deferred content into the rendered document.
        view.finishStream()

        XCTAssertFalse(view.hasDeferredFocusUpdate)
        XCTAssertTrue(
            view.telemetry.lastLoomSource.contains("Streaming summary arrived while typing"),
            "Second chunk content must be rendered after finishStream()"
        )
        XCTAssertEqual(view.runtimeTrust, .untrusted)
    }

    // MARK: - P1-4: Model-Owned Chart Data Updates While Preserving User State

    func testChartDataUpdatesAcrossDocumentsWhilePreservingUserState() throws {
        let (view, window) = makeHostedView()
        defer {
            window.makeFirstResponder(nil)
            window.contentView = nil
            window.close()
        }

        let initialStreamChunk = """
        $activeTab = 0
        root = Stack([tabs])
        tabs = Tabs([overviewTab, notesTab], $activeTab)
        overviewTab = TabItem("Overview", [chart1])
        notesTab = TabItem("Notes", [Text("Operator notes", "body")])
        chart1 = LineChart("Traffic", ["D1", "D2", "D3"], [{id: "visits", name: "Visits", color: "#2481cc", values: [10, 20, 30]}], true)
        """
        view.push(chunk: initialStreamChunk + "\n")
        window.layoutIfNeeded()

        let dataSlot = view.session.lastValidResult?.modelOwnedSlotNames
            .first(where: { $0 == "oui_chart_chart1_data" })
            ?? view.session.lastValidResult?.modelOwnedSlotNames
                .first(where: { $0.hasPrefix("oui_chart_") && $0.hasSuffix("_data") })
        let resolvedDataSlot = try XCTUnwrap(dataSlot, "Expected model-owned chart data slot")
        XCTAssertEqual(resolvedDataSlot, "oui_chart_chart1_data")

        let initialChartData = try Self.parseChartData(from: view.runtimeValue(of: resolvedDataSlot))
        XCTAssertEqual(initialChartData.count, 3)
        XCTAssertEqual(initialChartData.series.first?.values, [10, 20, 30])
        XCTAssertEqual(view.runtimeValue(of: "oui_s_activeTab"), .int(0))

        // Simulate the user switching to Tab 1 in the live LoomView runtime.
        let loomView = try XCTUnwrap(view.subviews.compactMap({ $0 as? LoomView }).first)
        loomView.runtime.set("oui_s_activeTab", .int(1))
        loomView.updateNow(quietAppears: true)
        XCTAssertEqual(view.runtimeValue(of: "oui_s_activeTab"), .int(1))

        // Push an updated definition of the SAME chart ID `chart1` with 7 points.
        let updatedChartChunk = """
        chart1 = LineChart("Traffic", ["D1", "D2", "D3", "D4", "D5", "D6", "D7"], [{id: "visits", name: "Visits", color: "#2481cc", values: [10, 20, 30, 40, 50, 60, 70]}], true)
        """
        view.push(chunk: updatedChartChunk + "\n")
        view.finishStream()

        let updatedChartData = try Self.parseChartData(from: view.runtimeValue(of: resolvedDataSlot))
        XCTAssertEqual(
            updatedChartData.count,
            7,
            "Live LoomView.runtime must update chart data to 7 points instead of staying frozen at 3"
        )
        XCTAssertEqual(updatedChartData.series.first?.values, [10, 20, 30, 40, 50, 60, 70])
        XCTAssertEqual(
            view.runtimeValue(of: "oui_s_activeTab"),
            .int(1),
            "User-owned tab selection must be preserved across chart data updates"
        )
        XCTAssertEqual(view.runtimeTrust, .untrusted)
    }

    // MARK: - P1-10: Safe Placeholder Document Fallback

    func testSafePlaceholderDocumentNeverReturnsEmptyDocumentOnFailure() {
        let doc = OpenUILoomView.makeSafePlaceholderDocument(
            policy: .strictUntrusted,
            compiler: { _, _ in
                throw OpenUILoomError.loomCompilationFailed("injected")
            }
        )

        XCTAssertFalse(doc.nodes.isEmpty, "Safe placeholder fallback must never return an empty node table")
        XCTAssertEqual(doc.root, 0)

        let runtime = LoomRuntime(document: doc, trust: .untrusted)
        XCTAssertEqual(runtime.trust, .untrusted)
        XCTAssertNotNil(runtime.root)
        XCTAssertNil(runtime.exceeded)

        let hosted = LoomView(
            document: doc,
            frame: NSRect(x: 0, y: 0, width: 320, height: 240),
            trust: .untrusted
        )
        hosted.updateNow(quietAppears: true)
        XCTAssertEqual(hosted.runtime.trust, .untrusted)
        XCTAssertNil(hosted.runtime.exceeded)

        // Also verify empty-nodes compiler output falls back safely.
        let emptyFallback = OpenUILoomView.makeSafePlaceholderDocument(
            policy: .strictUntrusted,
            compiler: { _, _ in Document(nodes: []) }
        )
        XCTAssertFalse(emptyFallback.nodes.isEmpty)
        XCTAssertEqual(emptyFallback.root, 0)
    }

    // MARK: - P1-8: Deterministic SSE Cancellation & Generation Isolation

    func testOpenAIStreamClientCancellationGenerationIsolation() async {
        let client = OpenAIStreamClient(
            config: OpenAIStreamConfig(
                baseURL: "https://example.invalid/v1",
                apiKey: "test",
                model: "test"
            )
        )

        // Stream A yields one chunk and suspends before being cancelled.
        let (streamA, continuationA) = AsyncThrowingStream<String, Error>.makeStream()
        var streamAChunks: [String] = []
        var streamACompletions = 0
        let streamAFirstChunk = expectation(description: "Stream A delivered first chunk")

        client.stream(
            lines: streamA,
            onChunk: { chunk in
                streamAChunks.append(chunk)
                if streamAChunks.count == 1 {
                    streamAFirstChunk.fulfill()
                }
            },
            onComplete: { _ in
                streamACompletions += 1
            }
        )
        let genA = client.currentGeneration
        XCTAssertEqual(genA, 1)

        continuationA.yield(#"data: {"choices":[{"delta":{"content":"chunkA1"}}]}"#)
        await fulfillment(of: [streamAFirstChunk], timeout: 2.0)

        // Cancel Stream A, then emit stale trailing lines and EOF on Stream A.
        client.cancel()
        XCTAssertEqual(client.currentGeneration, genA + 1)

        continuationA.yield(#"data: {"choices":[{"delta":{"content":"staleA2"}}]}"#)
        continuationA.yield("data: [DONE]")
        continuationA.finish()

        // Start Stream B and verify Stream A never interferes with Stream B.
        let (streamB, continuationB) = AsyncThrowingStream<String, Error>.makeStream()
        var streamBChunks: [String] = []
        var streamBCompletions = 0
        var streamBError: Error?
        let streamBFinished = expectation(description: "Stream B completed cleanly")

        client.stream(
            lines: streamB,
            onChunk: { chunk in
                streamBChunks.append(chunk)
            },
            onComplete: { error in
                streamBCompletions += 1
                streamBError = error
                streamBFinished.fulfill()
            }
        )
        let genB = client.currentGeneration
        XCTAssertGreaterThan(genB, genA)

        continuationB.yield(#"data: {"choices":[{"delta":{"content":"chunkB1"}}]}"#)
        continuationB.yield(#"data: {"choices":[{"delta":{"content":"chunkB2"}}]}"#)
        continuationB.yield("data: [DONE]")
        continuationB.finish()

        await fulfillment(of: [streamBFinished], timeout: 2.0)
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(streamAChunks, ["chunkA1"], "Cancelled Stream A must not emit stale chunks")
        XCTAssertEqual(streamACompletions, 0, "Cancelled Stream A must never call onComplete")
        XCTAssertEqual(streamBChunks, ["chunkB1", "chunkB2"])
        XCTAssertEqual(streamBCompletions, 1)
        XCTAssertNil(streamBError)

        // Also verify direct superseding (starting Stream D while Stream C is active without explicit cancel).
        let (streamC, continuationC) = AsyncThrowingStream<String, Error>.makeStream()
        var streamCChunks: [String] = []
        var streamCCompletions = 0
        let streamCFirstChunk = expectation(description: "Stream C delivered first chunk")

        client.stream(
            lines: streamC,
            onChunk: { chunk in
                streamCChunks.append(chunk)
                if streamCChunks.count == 1 {
                    streamCFirstChunk.fulfill()
                }
            },
            onComplete: { _ in
                streamCCompletions += 1
            }
        )

        continuationC.yield(#"data: {"choices":[{"delta":{"content":"chunkC1"}}]}"#)
        await fulfillment(of: [streamCFirstChunk], timeout: 2.0)

        let (streamD, continuationD) = AsyncThrowingStream<String, Error>.makeStream()
        var streamDChunks: [String] = []
        var streamDCompletions = 0
        var streamDError: Error?
        let streamDFinished = expectation(description: "Stream D completed cleanly")

        client.stream(
            lines: streamD,
            onChunk: { chunk in
                streamDChunks.append(chunk)
            },
            onComplete: { error in
                streamDCompletions += 1
                streamDError = error
                streamDFinished.fulfill()
            }
        )

        continuationC.yield(#"data: {"choices":[{"delta":{"content":"staleC2"}}]}"#)
        continuationC.yield("data: [DONE]")
        continuationC.finish()

        continuationD.yield(#"data: {"choices":[{"delta":{"content":"chunkD1"}}]}"#)
        continuationD.yield("data: [DONE]")
        continuationD.finish()

        await fulfillment(of: [streamDFinished], timeout: 2.0)
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(streamCChunks, ["chunkC1"])
        XCTAssertEqual(streamCCompletions, 0, "Superseded Stream C must never call onComplete")
        XCTAssertEqual(streamDChunks, ["chunkD1"])
        XCTAssertEqual(streamDCompletions, 1)
        XCTAssertNil(streamDError)
    }

    // MARK: - Helpers

    private static func parseChartData(from value: Value?) throws -> ChartData {
        let unwrapped = try XCTUnwrap(value, "Expected non-nil chart data slot value")
        guard case let .record(record) = unwrapped else {
            throw NSError(
                domain: "OpenUILoomUIHostTests",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Expected chart data slot to hold a Loom record, got \(unwrapped)"]
            )
        }
        return ChartData.parse(
            x: record["x"] ?? .null,
            series: record["series"] ?? .null
        )
    }
}
#endif
