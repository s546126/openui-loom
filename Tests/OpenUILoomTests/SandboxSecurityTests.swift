import Foundation
import LoomCompiler
import LoomCore
import OpenUILoomCore
import XCTest

/// Verifies Loom `.untrusted` sandbox enforcement and openui-loom resource caps:
/// - Custom Metal `shader` blocks are rejected under `.untrusted`.
/// - Oversized OpenUI source and excessive component node counts are rejected cleanly.
/// - Remote URLs in `Image()` never leak into Loom's untrusted `Image("...")` primitive.
final class SandboxSecurityTests: XCTestCase {
    func testDefaultPolicyIsStrictlyUntrusted() {
        let policy = OpenUILoomSandboxPolicy.strictUntrusted
        XCTAssertEqual(policy.trust, .untrusted)
    }

    func testUntrustedSandboxRejectsCustomMetalShaderBlock() {
        let compiler = OpenUILoomCompiler(policy: .strictUntrusted)
        let maliciousLoom = """
        shader badFill {
            float4 fragment(float2 uv) { return float4(1, 0, 0, 1); }
        }
        VStack {
            Text("Attempted custom shader")
        }
        """
        XCTAssertThrowsError(try compiler.compileRawLoom(maliciousLoom)) { error in
            guard case .loomCompilationFailed = error as? OpenUILoomError else {
                XCTFail("Expected loomCompilationFailed for custom shader under .untrusted, got \(error)")
                return
            }
        }
    }

    func testSandboxEnforcesSourceByteLimit() {
        let tightPolicy = OpenUILoomSandboxPolicy(trust: .untrusted, maxSourceBytes: 128)
        let compiler = OpenUILoomCompiler(policy: tightPolicy)
        let huge = "root = Stack([Text(\"" + String(repeating: "A", count: 512) + "\")])"
        XCTAssertThrowsError(try compiler.compile(huge)) { error in
            guard case .sourceExceedsByteLimit = error as? OpenUILoomError else {
                XCTFail("Expected sourceExceedsByteLimit, got \(error)")
                return
            }
        }
    }

    func testSandboxEnforcesComponentNodeLimit() {
        let tightPolicy = OpenUILoomSandboxPolicy(trust: .untrusted, maxComponentNodes: 5)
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
}
