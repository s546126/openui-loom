import Foundation
import OpenUILoomCore
import XCTest

/// Tests token-by-token streaming, incomplete/unclosed line recovery, debounce coalescing,
/// and last-valid-document preservation across all 3 built-in demo scripts.
final class StreamingResilienceTests: XCTestCase {
    func testIncompleteAndUnclosedLinesRecoverGracefully() {
        let session = OpenUILoomStreamSession(minCompileIntervalMs: 0)

        // Chunk 1: root references `c1` before `c1` is defined
        let u1 = session.push("root = Stack([c1])\n")
        XCTAssertNotNil(u1.compiled)

        // Chunk 2: unclosed string literal mid-token
        let u2 = session.push("c1 = Card(\"Tokyo Week")
        XCTAssertNotNil(session.lastValidResult)
        XCTAssertTrue(u2.isIncomplete)

        // Chunk 3: closes string and finishes card
        let u3 = session.push("end\", [Text(\"Shibuya\")])\n")
        XCTAssertNotNil(u3.compiled)

        let final = session.finish()
        XCTAssertNotNil(final.compiled)
        XCTAssertFalse(final.isIncomplete)
        XCTAssertTrue(final.compiled?.loomSource.contains("Tokyo Weekend") == true)
        XCTAssertTrue(final.compiled?.loomSource.contains("Shibuya") == true)
    }

    func testTokenByTokenStreamingAcrossAllDemos() {
        for demo in OpenUILoomDemoScript.all {
            let session = OpenUILoomStreamSession(title: demo.title, minCompileIntervalMs: 0)
            let chunks = demo.tokenChunks(chunkSize: 11)
            for chunk in chunks {
                _ = session.push(chunk)
            }
            let final = session.finish()
            XCTAssertNotNil(final.compiled, "Final compile failed for \(demo.id): \(final.transientError ?? "")")
            XCTAssertEqual(final.chunkCount, chunks.count)
            XCTAssertFalse(final.isIncomplete)
        }
    }

    func testDebounceCoalescesRapidChunks() {
        let session = OpenUILoomStreamSession(minCompileIntervalMs: 100.0)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        let u1 = session.push("root = Stack([t1])\n", now: t0)
        XCTAssertNotNil(u1.compiled)
        XCTAssertFalse(u1.wasDebounced)

        // 10 ms later -> debounced
        let u2 = session.push("t1 = Text(\"Hello", now: t0.addingTimeInterval(0.010))
        XCTAssertNil(u2.compiled)
        XCTAssertTrue(u2.wasDebounced)

        // 150 ms later -> compiles again
        let u3 = session.push(" Loom\")\n", now: t0.addingTimeInterval(0.150))
        XCTAssertNotNil(u3.compiled)
        XCTAssertFalse(u3.wasDebounced)
        XCTAssertTrue(u3.compiled?.loomSource.contains("Hello Loom") == true)
    }
}
