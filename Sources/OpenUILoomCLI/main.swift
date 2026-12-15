import Foundation
import LoomCompiler
import LoomCore
import OpenUILoomCore

private func printUsage() {
    print("""
    openui-loom-cli — OpenUI Lang 1.0 -> Telegram Loom (.untrusted) compiler & verifier

    Usage:
      openui-loom-cli compile <input.oui> [--out <output.loom>] [--allow-incomplete]
      openui-loom-cli export-demos <output-dir>
      openui-loom-cli bench-stream [--chunk-size <N>]
    """)
}

private func printValidationDiagnostics(prefix: String, result: OpenUILoomCompileResult) {
    fputs("[openui-loom] ERROR: \(prefix)\n", stderr)
    if result.parseResult.meta.incomplete {
        fputs("  - Program is incomplete (unterminated statement or trailing tokens)\n", stderr)
    }
    if !result.parseResult.meta.unresolved.isEmpty {
        fputs("  - Unresolved references: \(result.parseResult.meta.unresolved.joined(separator: ", "))\n", stderr)
    }
    for err in result.openUIErrors {
        fputs("  - OpenUI[\(err.code.rawValue)]: \(err.message)\n", stderr)
    }
}

private func runCompile(args: [String]) -> Int32 {
    var inputPath: String?
    var outPath: String?
    var allowIncomplete = false

    var idx = 0
    while idx < args.count {
        switch args[idx] {
        case "--out":
            guard idx + 1 < args.count else {
                fputs("[openui-loom] ERROR: --out requires a file path\n", stderr)
                return 1
            }
            outPath = args[idx + 1]
            idx += 2
        case "--allow-incomplete":
            allowIncomplete = true
            idx += 1
        default:
            if inputPath == nil {
                inputPath = args[idx]
            }
            idx += 1
        }
    }

    guard let inputPath else {
        printUsage()
        return 1
    }
    do {
        let source = try String(contentsOfFile: inputPath, encoding: .utf8)
        let compiler = OpenUILoomCompiler()
        let result = try compiler.compile(source, title: URL(fileURLWithPath: inputPath).deletingPathExtension().lastPathComponent)
        let hasValidationIssues =
            !result.openUIErrors.isEmpty
            || result.parseResult.meta.incomplete
            || !result.parseResult.meta.unresolved.isEmpty
        if !allowIncomplete && hasValidationIssues {
            printValidationDiagnostics(
                prefix: "Compilation of '\(inputPath)' failed validation (pass --allow-incomplete to emit partial output):",
                result: result
            )
            return 1
        }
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
            guard result.isCompleteAndValid else {
                printValidationDiagnostics(
                    prefix: "Demo '\(demo.id)' is incomplete or has OpenUI errors:",
                    result: result
                )
                return 1
            }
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
            scroll(100000)
            tap("btn_bookBtn")
            expectEvent("openui_action", args: ["to_assistant", "Book the Tokyo Weekend itinerary with my selected traveler count and Suica option", ["city": "Tokyo", "tier": "express"]], count: 1)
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
            expect(element("input_emailInput").exists)
            type("input_emailInput", "judge@openui.dev")
            expect(state("oui_s_maintainerEmail") == "judge@openui.dev")
            scroll(100000)
            tap("btn_submitBtn")
            expectEvent("openui_action", args: ["to_assistant", "Review and submit my Burn The Chat OpenUI Buildathon entry", ["event": "burn-the-chat-2026"]], count: 1)
        }
        """
    default:
        return """
        test "unconfigured demo must define explicit assertions" {
            expect(false)
        }
        """
    }
}

private func percentile(_ sorted: [Double], _ p: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    if sorted.count == 1 { return sorted[0] }
    let clamped = min(1.0, max(0.0, p))
    let position = clamped * Double(sorted.count - 1)
    let lower = Int(position.rounded(.down))
    let upper = Int(position.rounded(.up))
    if lower == upper {
        return sorted[lower]
    }
    let weight = position - Double(lower)
    return sorted[lower] + (sorted[upper] - sorted[lower]) * weight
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
        var frameTimesMs: [Double] = []
        for chunk in chunks {
            let u = session.push(chunk)
            if let c = u.compiled {
                compiledFrames += 1
                frameTimesMs.append(c.compileMilliseconds)
            }
        }
        let final = session.finish()
        if let c = final.compiled {
            let samples = (frameTimesMs.isEmpty ? [c.compileMilliseconds] : frameTimesMs).sorted()
            let totalCompileMs = samples.reduce(0, +)
            let avg = totalCompileMs / Double(samples.count)
            let p50 = percentile(samples, 0.50)
            let p95 = percentile(samples, 0.95)
            let paddedID = demo.id.padding(toLength: 20, withPad: " ", startingAt: 0)
            let metrics = String(
                format: "chunks=%3d frames=%3d p50=%.2f ms p95=%.2f ms avg=%.2f ms final=%.2f ms components=%2d slots=%2d",
                chunks.count,
                compiledFrames,
                p50,
                p95,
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
