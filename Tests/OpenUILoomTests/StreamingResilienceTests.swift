import Foundation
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
}
