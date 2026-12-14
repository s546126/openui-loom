import Foundation
import LoomCore
import OpenUILoomCore
import XCTest

/// Tests token-by-token streaming, incomplete/unclosed line recovery, commit gating on
/// invalid final streams, debounce coalescing with cached-parse flushing, and cancel/reset
/// lifecycle generation guards across all 3 built-in demo scripts.
final class StreamingResilienceTests: XCTestCase {
    func testIncompleteAndUnclosedLinesRecoverGracefully() {
        let session = OpenUILoomStreamSession(minCompileIntervalMs: 0)

        // Chunk 1: root references `c1` before `c1` is defined -> preview only, not committed
        let u1 = session.push("root = Stack([c1])\n")
        XCTAssertNotNil(u1.compiled)
        XCTAssertNotNil(session.lastPreviewResult)
        XCTAssertNil(session.lastCommittedResult)
        XCTAssertEqual(session.phase, .receiving)

        // Chunk 2: unclosed string literal mid-token -> preview stays preserved, still uncommitted
        let u2 = session.push("c1 = Card(\"Tokyo Week")
        XCTAssertNotNil(session.lastPreviewResult)
        XCTAssertNotNil(session.lastValidResult)
        XCTAssertNil(session.lastCommittedResult)
        XCTAssertTrue(u2.isIncomplete)

        // Chunk 3: closes string and finishes card
        let u3 = session.push("end\", [Text(\"Shibuya\")])\n")
        XCTAssertNotNil(u3.compiled)
        XCTAssertFalse(u3.isIncomplete)

        let final = session.finish()
        XCTAssertNotNil(final.compiled)
        XCTAssertNotNil(session.lastCommittedResult)
        XCTAssertEqual(session.phase, .finished)
        XCTAssertFalse(final.isIncomplete)
        XCTAssertTrue(final.compiled?.loomSource.contains("Tokyo Weekend") == true)
        XCTAssertTrue(final.compiled?.loomSource.contains("Shibuya") == true)
    }

    func testInvalidFinalChunkCannotCommit() {
        // Case A: unclosed string at EOF fails to commit
        let sessionA = OpenUILoomStreamSession(minCompileIntervalMs: 0)
        let partial = sessionA.push("root = Stack([Text(\"unclosed")
        XCTAssertTrue(partial.isIncomplete)
        XCTAssertNil(sessionA.lastCommittedResult)

        let finalA = sessionA.finish()
        XCTAssertEqual(sessionA.phase, .failed)
        XCTAssertTrue(sessionA.isFinished)
        XCTAssertNil(sessionA.lastCommittedResult)
        XCTAssertNil(finalA.compiled)
        XCTAssertNotNil(finalA.transientError)

        // Pushing after `.failed` must be rejected without modifying `accumulatedSource`
        let failedSource = sessionA.accumulatedSource
        let failedChunks = sessionA.chunkCount
        let rejectedAfterFail = sessionA.push("\")])\n")
        XCTAssertNil(rejectedAfterFail.compiled)
        XCTAssertNotNil(rejectedAfterFail.transientError)
        XCTAssertEqual(sessionA.accumulatedSource, failedSource)
        XCTAssertEqual(sessionA.chunkCount, failedChunks)
        XCTAssertEqual(sessionA.phase, .failed)

        // Case B: unresolved component reference fails to commit on finish
        let sessionB = OpenUILoomStreamSession(minCompileIntervalMs: 0)
        let previewB = sessionB.push("root = Stack([missingChild])\n")
        XCTAssertNotNil(previewB.compiled)
        XCTAssertNil(sessionB.lastCommittedResult)

        let finalB = sessionB.finish()
        XCTAssertEqual(sessionB.phase, .failed)
        XCTAssertTrue(sessionB.isFinished)
        XCTAssertNil(sessionB.lastCommittedResult)
        XCTAssertNil(finalB.compiled)
        XCTAssertNotNil(finalB.transientError)

        // Pushing after a successful `finish()` must also be rejected without modifying `accumulatedSource`
        let sessionC = OpenUILoomStreamSession(minCompileIntervalMs: 0)
        _ = sessionC.push("root = Stack([Text(\"Done\")])\n")
        let finalC = sessionC.finish()
        XCTAssertEqual(sessionC.phase, .finished)
        XCTAssertNotNil(finalC.compiled)

        let finishedSource = sessionC.accumulatedSource
        let finishedChunks = sessionC.chunkCount
        let rejectedAfterFinish = sessionC.push("extra = Text(\"Ignored\")\n")
        XCTAssertNil(rejectedAfterFinish.compiled)
        XCTAssertNotNil(rejectedAfterFinish.transientError)
        XCTAssertEqual(sessionC.accumulatedSource, finishedSource)
        XCTAssertEqual(sessionC.chunkCount, finishedChunks)
        XCTAssertEqual(sessionC.phase, .finished)
    }

    func testEveryChunkBoundaryMatchesBatchForAllDemos() throws {
        let compiler = OpenUILoomCompiler()

        for demo in OpenUILoomDemoScript.all {
            let batch = try compiler.compile(demo.openUISource, title: demo.title)
            XCTAssertTrue(batch.isCompleteAndValid, "Batch compile should be valid for \(demo.id)")

            let chunkSizes = demo.id == OpenUILoomDemoScript.tokyoWeekend.id ? [11, 1] : [11]
            for chunkSize in chunkSizes {
                let session = OpenUILoomStreamSession(title: demo.title, minCompileIntervalMs: 0)
                let chunks = demo.tokenChunks(chunkSize: chunkSize)
                for chunk in chunks {
                    _ = session.push(chunk)
                }
                let final = session.finish()
                XCTAssertNotNil(
                    final.compiled,
                    "Final compile failed for \(demo.id) (chunkSize=\(chunkSize)): \(final.transientError ?? "")"
                )
                XCTAssertNotNil(
                    session.lastCommittedResult,
                    "Expected lastCommittedResult for \(demo.id) (chunkSize=\(chunkSize))"
                )
                XCTAssertEqual(session.phase, .finished)
                XCTAssertEqual(final.chunkCount, chunks.count)
                XCTAssertFalse(final.isIncomplete)
                XCTAssertEqual(final.compiled?.componentCount, batch.componentCount)
                XCTAssertEqual(final.compiled?.stateSlotNames, batch.stateSlotNames)
                XCTAssertEqual(session.lastCommittedResult?.componentCount, batch.componentCount)
                XCTAssertEqual(session.lastCommittedResult?.stateSlotNames, batch.stateSlotNames)
            }
        }
    }

    func testDebounceCoalescesRapidChunksAndFlushUsesCachedParse() {
        // 1. Synthetic `Date` debounce + `flushIfNeeded(now:)`
        let session = OpenUILoomStreamSession(minCompileIntervalMs: 100.0)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        let u1 = session.push("root = Stack([t1])\n", now: t0)
        XCTAssertNotNil(u1.compiled)
        XCTAssertFalse(u1.wasDebounced)
        XCTAssertNil(session.flushIfNeeded(now: t0.addingTimeInterval(0.005)))

        // 10 ms later -> debounced
        let u2 = session.push("t1 = Text(\"Hello", now: t0.addingTimeInterval(0.010))
        XCTAssertNil(u2.compiled)
        XCTAssertTrue(u2.wasDebounced)

        // 20 ms later -> coalesced within debounce window
        let u3 = session.push(" Loom\")\n", now: t0.addingTimeInterval(0.020))
        XCTAssertNil(u3.compiled)
        XCTAssertTrue(u3.wasDebounced)

        // Flush compiles the cached ParseResult cleanly without closing the stream
        let flushed = session.flushIfNeeded(now: t0.addingTimeInterval(0.150))
        XCTAssertNotNil(flushed)
        XCTAssertNotNil(flushed?.compiled)
        XCTAssertFalse(flushed?.wasDebounced ?? true)
        XCTAssertEqual(session.phase, .receiving)
        XCTAssertTrue(flushed?.compiled?.loomSource.contains("Hello Loom") == true)
        XCTAssertNil(session.flushIfNeeded(now: t0.addingTimeInterval(0.200)))

        let finalSynthetic = session.finish(now: t0.addingTimeInterval(0.250))
        XCTAssertNotNil(finalSynthetic.compiled)
        XCTAssertEqual(session.phase, .finished)

        // 2. Default monotonic clock (`now: nil`) works without error
        let monotonicSession = OpenUILoomStreamSession(minCompileIntervalMs: 1000.0)
        let m1 = monotonicSession.push("root = Stack([t1])\n")
        XCTAssertNotNil(m1.compiled)
        XCTAssertFalse(m1.wasDebounced)
        XCTAssertNil(m1.transientError)

        let m2 = monotonicSession.push("t1 = Text(\"Monotonic Clock\")\n")
        XCTAssertNil(m2.transientError)
        if m2.wasDebounced {
            let mFlushed = monotonicSession.flushIfNeeded()
            XCTAssertNotNil(mFlushed?.compiled)
            XCTAssertTrue(mFlushed?.compiled?.loomSource.contains("Monotonic Clock") == true)
        } else {
            XCTAssertNotNil(m2.compiled)
            XCTAssertTrue(m2.compiled?.loomSource.contains("Monotonic Clock") == true)
        }

        let mFinal = monotonicSession.finish()
        XCTAssertNotNil(mFinal.compiled)
        XCTAssertEqual(monotonicSession.phase, .finished)
        XCTAssertTrue(mFinal.compiled?.loomSource.contains("Monotonic Clock") == true)
    }

    func testCancelAndResetIncrementGenerationAndBlockFurtherPushes() {
        let session = OpenUILoomStreamSession(minCompileIntervalMs: 0)
        XCTAssertEqual(session.phase, .idle)
        let g0 = session.generation

        let u1 = session.push("root = Stack([t1])\n")
        XCTAssertEqual(session.phase, .receiving)
        XCTAssertNotNil(u1.compiled)
        XCTAssertNil(session.lastCommittedResult)

        session.cancel()
        let g1 = session.generation
        XCTAssertEqual(session.phase, .cancelled)
        XCTAssertTrue(session.isFinished)
        XCTAssertGreaterThan(g1, g0)

        let sourceAtCancel = session.accumulatedSource
        let chunksAtCancel = session.chunkCount
        let ignoredPush = session.push("t1 = Text(\"Ignored after cancel\")\n")
        XCTAssertNil(ignoredPush.compiled)
        XCTAssertNotNil(ignoredPush.transientError)
        XCTAssertEqual(session.accumulatedSource, sourceAtCancel)
        XCTAssertEqual(session.chunkCount, chunksAtCancel)
        XCTAssertEqual(session.phase, .cancelled)

        let cancelledFinish = session.finish()
        XCTAssertNil(cancelledFinish.compiled)
        XCTAssertNotNil(cancelledFinish.transientError)
        XCTAssertNil(session.lastCommittedResult)
        XCTAssertEqual(session.phase, .cancelled)
        XCTAssertNil(session.flushIfNeeded())

        session.reset()
        let g2 = session.generation
        XCTAssertEqual(session.phase, .idle)
        XCTAssertFalse(session.isFinished)
        XCTAssertGreaterThan(g2, g1)
        XCTAssertEqual(session.accumulatedSource, "")
        XCTAssertEqual(session.chunkCount, 0)
        XCTAssertNil(session.lastCommittedResult)
        XCTAssertNil(session.lastPreviewResult)

        let freshPush = session.push("root = Stack([Text(\"Fresh after reset\")])\n")
        XCTAssertNotNil(freshPush.compiled)
        XCTAssertEqual(session.phase, .receiving)

        let freshFinal = session.finish()
        XCTAssertNotNil(freshFinal.compiled)
        XCTAssertNotNil(session.lastCommittedResult)
        XCTAssertEqual(session.phase, .finished)
        XCTAssertTrue(freshFinal.compiled?.loomSource.contains("Fresh after reset") == true)
    }

    // MARK: - Real-world LLM output shapes: prose + markdown fences, CRLF, mid-token chunking

    func testProseWrappedMarkdownFenceStreamsTokenByTokenAndEqualsBatch() throws {
        // Chat models routinely wrap the program in prose and a ```openui fence (spec §1.2 / §4.4).
        let reply = """
        Sure! Here is an interactive itinerary for your trip:

        ```openui
        $guests = 2
        root = Stack([hero, picker, cta])
        hero = Card("Kyoto Day Trip", [Markdown("Temples, **matcha**, and a river walk.")], "Nov 3")
        picker = Slider($guests, 1, 6, 1, "Travelers", "guests")
        cta = Button("Book it", Action([@ToAssistant("Book the Kyoto day trip")]), "primary")
        ```

        Let me know if you want a rainy-day alternative.
        """
        let compiler = OpenUILoomCompiler()
        let batch = try compiler.compile(reply, title: "OpenUI Loom Stream")
        XCTAssertTrue(batch.isCompleteAndValid, "batch errors: \(batch.openUIErrors)")
        XCTAssertEqual(batch.componentCount, 5)
        XCTAssertFalse(batch.loomSource.contains("Sure! Here is"), "prose outside the fence must never render")
        XCTAssertFalse(batch.loomSource.contains("rainy-day"), "trailing prose must never render")

        for chunkSize in [1, 7] {
            let session = OpenUILoomStreamSession(minCompileIntervalMs: 0)
            var idx = reply.startIndex
            var sawPreview = false
            while idx < reply.endIndex {
                let next = reply.index(idx, offsetBy: chunkSize, limitedBy: reply.endIndex) ?? reply.endIndex
                let update = session.push(String(reply[idx..<next]))
                XCTAssertNil(update.transientError, "chunkSize=\(chunkSize): \(update.transientError ?? "")")
                if update.compiled != nil { sawPreview = true }
                idx = next
            }
            XCTAssertTrue(sawPreview, "chunkSize=\(chunkSize): expected intermediate previews while the fence streamed")
            let final = session.finish()
            let compiled = try XCTUnwrap(final.compiled, "chunkSize=\(chunkSize): \(final.transientError ?? "")")
            XCTAssertEqual(session.phase, .finished)
            XCTAssertEqual(compiled.componentCount, batch.componentCount, "chunkSize=\(chunkSize)")
            XCTAssertEqual(compiled.stateSlotNames, batch.stateSlotNames, "chunkSize=\(chunkSize)")
            XCTAssertEqual(compiled.loomSource, batch.loomSource, "chunkSize=\(chunkSize): streamed result must equal the batch parse")
        }
    }

    func testCRLFLineEndingsAndTrailingPartialLineStreamLikeLF() throws {
        let lf = "$n = 1\nroot = Stack([a, b])\na = Text(\"Alpha\")\nb = Metric(\"Count\", $n)\n"
        let crlf = lf.replacingOccurrences(of: "\n", with: "\r\n")
        let compiler = OpenUILoomCompiler()
        let expected = try compiler.compile(lf)

        let session = OpenUILoomStreamSession(minCompileIntervalMs: 0)
        // Split so that one chunk ends on "\r" and the next starts with "\n".
        let splitIndex = crlf.range(of: "\r\n")!.lowerBound
        let head = String(crlf[..<crlf.index(after: splitIndex)])
        let tail = String(crlf[crlf.index(after: splitIndex)...])
        _ = session.push(head)
        _ = session.push(tail)
        let compiled = try XCTUnwrap(session.finish().compiled)
        XCTAssertTrue(compiled.isCompleteAndValid)
        XCTAssertEqual(compiled.componentCount, expected.componentCount)
        XCTAssertEqual(compiled.stateSlotNames, expected.stateSlotNames)
        XCTAssertFalse(compiled.loomSource.contains("\r"), "carriage returns must never reach the Loom source")
    }

    func testUserEditsAtEveryChunkBoundarySurviveStreamingOfTheInteractiveForm() throws {
        // Streams the interactive form demo in 24-char chunks and simulates a user editing fields
        // at *every* chunk boundary (typing, toggling, sliding). No edit may be lost or reverted.
        let demo = OpenUILoomDemoScript.interactiveOnboardingForm
        let session = OpenUILoomStreamSession(title: demo.title, minCompileIntervalMs: 0)
        let edits: [String: Value] = [
            "oui_s_projectName": .string("loom-judge-entry"),
            "oui_s_maintainerEmail": .string("judge@openui.dev"),
            "oui_s_strictSandbox": .bool(false),
            "oui_s_maxNodes": .int(1300),
            "oui_s_track": .string("library"),
        ]

        var applied: Set<String> = []
        for chunk in demo.tokenChunks(chunkSize: 24) {
            let update = session.push(chunk)
            XCTAssertNil(update.transientError)
            // Every intermediate preview must already reflect the edits made before this chunk.
            if let preview = update.compiled {
                for slot in applied {
                    if let idx = preview.document.slot(named: slot) {
                        XCTAssertEqual(preview.document.state[idx].initial, edits[slot], "slot \(slot) reverted mid-stream")
                    }
                }
            }
            // Edit each field as soon as its slot exists in the latest preview document.
            if let doc = session.lastValidResult?.document {
                for (slot, value) in edits where !applied.contains(slot) && doc.slot(named: slot) != nil {
                    session.syncHostState([slot: value])
                    applied.insert(slot)
                }
            }
        }
        XCTAssertEqual(applied, Set(edits.keys), "every edited slot must have appeared during the stream")

        let final = try XCTUnwrap(session.finish().compiled)
        XCTAssertTrue(final.isCompleteAndValid)
        for (slot, value) in edits {
            let idx = try XCTUnwrap(final.document.slot(named: slot), "missing \(slot)")
            XCTAssertEqual(final.document.state[idx].initial, value, "final document lost edit for \(slot)")
            XCTAssertEqual(session.preservedLoomState[slot], value)
        }
        // Untouched declared defaults stay pristine (`$publicMit = true`, `$gpuTier = "metal"`).
        XCTAssertEqual(final.document.state[try XCTUnwrap(final.document.slot(named: "oui_s_publicMit"))].initial, .bool(true))
        XCTAssertEqual(final.document.state[try XCTUnwrap(final.document.slot(named: "oui_s_gpuTier"))].initial, .string("metal"))
    }
}
