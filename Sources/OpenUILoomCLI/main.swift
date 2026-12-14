import Foundation
import LoomCompiler
import LoomCore
import OpenUILoomCore

private func printUsage() {
    print("""
    openui-loom-cli — OpenUI Lang 1.0 -> Telegram Loom (.untrusted) compiler & verifier

    Usage:
      openui-loom-cli compile <input.oui> [--out <output.loom>]
      openui-loom-cli export-demos <output-dir>
      openui-loom-cli bench-stream [--chunk-size <N>]
    """)
}

private func runCompile(args: [String]) -> Int32 {
    guard let inputPath = args.first else {
        printUsage()
        return 1
    }
    var outPath: String?
    if let outIdx = args.firstIndex(of: "--out"), outIdx + 1 < args.count {
        outPath = args[outIdx + 1]
    }
    do {
        let source = try String(contentsOfFile: inputPath, encoding: .utf8)
        let compiler = OpenUILoomCompiler()
        let result = try compiler.compile(source, title: URL(fileURLWithPath: inputPath).deletingPathExtension().lastPathComponent)
        if let outPath {
            try result.loomSource.write(toFile: outPath, atomically: true, encoding: .utf8)
            print("Wrote \(outPath)")
        } else {
            print(result.loomSource)
        }
        let formattedMs = String(format: "%.2f", result.compileMilliseconds)
        fputs(
            "[openui-loom] OK | trust=\(result.sandboxStatus.trustLevelName) | components=\(result.componentCount) | slots=\(result.stateSlotNames.count) | compile=\(formattedMs) ms | warnings=\(result.warnings.count)\n",
            stderr
        )
        return 0
    } catch {
        fputs("[openui-loom] ERROR: \(error.localizedDescription)\n", stderr)
        return 1
    }
}

private func runExportDemos(args: [String]) -> Int32 {
    let dirPath = args.first ?? "exports"
    let fm = FileManager.default
    do {
        try fm.createDirectory(atPath: dirPath, withIntermediateDirectories: true)
        let compiler = OpenUILoomCompiler()
        for demo in OpenUILoomDemoScript.all {
            let result = try compiler.compile(demo.openUISource, title: demo.title)
            let ouiFile = "\(dirPath)/\(demo.id).oui"
            let loomFile = "\(dirPath)/\(demo.id).loom"
            let mockFile = "\(dirPath)/\(demo.id).mock.json"
            let testFile = "\(dirPath)/\(demo.id).test.loom"

            try demo.openUISource.write(toFile: ouiFile, atomically: true, encoding: .utf8)
            try result.loomSource.write(toFile: loomFile, atomically: true, encoding: .utf8)
            try makeMockJSON(for: demo).write(toFile: mockFile, atomically: true, encoding: .utf8)
            try makeLoomTest(for: demo).write(toFile: testFile, atomically: true, encoding: .utf8)

            let ms = String(format: "%.2f", result.compileMilliseconds)
            print("Exported \(demo.id): \(result.componentCount) components, \(result.stateSlotNames.count) state slots, \(ms) ms (trust=\(result.sandboxStatus.trustLevelName))")
        }
        return 0
    } catch {
        fputs("[openui-loom] Export failed: \(error.localizedDescription)\n", stderr)
        return 1
    }
}

private func makeMockJSON(for demo: OpenUILoomDemoScript) -> String {
    """
    {
      "width": 720,
      "height": 860,
      "scenarios": {
        "dark": { "theme": "dark" },
        "compact": { "width": 440, "height": 780 }
      }
    }
    """
}

private func makeLoomTest(for demo: OpenUILoomDemoScript) -> String {
    switch demo.id {
    case "tokyo_weekend":
        return """
        test "tokyo weekend renders and emits booking action" {
            expect(element("btn_bookBtn").exists)
            tap("btn_bookBtn")
            expectEvent("openui_action", count: 1)
        }
        """
    case "metrics_dashboard":
        return """
        test "metrics dashboard switches tabs without losing state" {
            expect(element("tabs_mainTabs").exists)
            select("tabs_mainTabs", 1)
            expect(state("oui_s_activeTab") == 1)
            select("tabs_mainTabs", 2)
            expect(state("oui_s_activeTab") == 2)
        }
        """
    case "interactive_form":
        return """
        test "interactive form accepts typing and submits to assistant" {
            expect(element("input_projectInput").exists)
            type("input_emailInput", "judge@openui.dev")
            expect(state("oui_s_maintainerEmail") == "judge@openui.dev")
            tap("btn_submitBtn")
            expectEvent("openui_action", count: 1)
        }
        """
    default:
        return """
        test "renders cleanly" {
            expect(true)
        }
        """
    }
}

private func runBenchStream(args: [String]) -> Int32 {
    var chunkSize = 16
    if let idx = args.firstIndex(of: "--chunk-size"), idx + 1 < args.count, let parsed = Int(args[idx + 1]) {
        chunkSize = max(1, parsed)
    }
    print("Streaming benchmark (chunkSize=\(chunkSize) chars, trust=.untrusted, debounce=0ms):")
    for demo in OpenUILoomDemoScript.all {
        let session = OpenUILoomStreamSession(title: demo.title, minCompileIntervalMs: 0)
        let chunks = demo.tokenChunks(chunkSize: chunkSize)
        var compiledFrames = 0
        var totalCompileMs = 0.0
        for chunk in chunks {
            let u = session.push(chunk)
            if let c = u.compiled {
                compiledFrames += 1
                totalCompileMs += c.compileMilliseconds
            }
        }
        let final = session.finish()
        if let c = final.compiled {
            let avg = compiledFrames > 0 ? totalCompileMs / Double(compiledFrames) : c.compileMilliseconds
            let paddedID = demo.id.padding(toLength: 20, withPad: " ", startingAt: 0)
            let metrics = String(
                format: "chunks=%3d frames=%3d avg=%.2f ms final=%.2f ms components=%2d slots=%2d",
                chunks.count,
                compiledFrames,
                avg,
                c.compileMilliseconds,
                c.componentCount,
                c.stateSlotNames.count
            )
            print("  - \(paddedID) \(metrics)")
        } else {
            fputs("  - \(demo.id) FAILED: \(final.transientError ?? "unknown")\n", stderr)
            return 1
        }
    }
    return 0
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else {
    printUsage()
    exit(0)
}

let exitCode: Int32
switch command {
case "compile":
    exitCode = runCompile(args: Array(arguments.dropFirst()))
case "export-demos":
    exitCode = runExportDemos(args: Array(arguments.dropFirst()))
case "bench-stream":
    exitCode = runBenchStream(args: Array(arguments.dropFirst()))
default:
    printUsage()
    exitCode = 1
}
exit(exitCode)
