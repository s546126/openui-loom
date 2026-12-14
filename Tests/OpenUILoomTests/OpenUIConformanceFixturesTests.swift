import Foundation
import LoomCore
import OpenUILang
import OpenUILoomCore
import XCTest
#if canImport(os)
import os
#elseif canImport(Synchronization)
import Synchronization
#endif

/// Thread-safe, `Sendable` collector for synchronous `EvaluationContext.reportError` callbacks.
private final class FixtureErrorCollector: Sendable {
    #if canImport(os)
    private let storage = OSAllocatedUnfairLock<[OpenUIError]>(initialState: [])

    func append(_ error: OpenUIError) {
        storage.withLock { $0.append(error) }
    }

    func snapshot() -> [OpenUIError] {
        storage.withLock { $0 }
    }
    #elseif canImport(Synchronization)
    private let storage = Mutex<[OpenUIError]>([])

    func append(_ error: OpenUIError) {
        storage.withLock { $0.append(error) }
    }

    func snapshot() -> [OpenUIError] {
        storage.withLock { $0 }
    }
    #else
    #error("FixtureErrorCollector requires either os (OSAllocatedUnfairLock) or Synchronization (Mutex).")
    #endif
}

/// Runs the official OpenUI Lang 1.0 conformance fixture suite
/// (`.build/checkouts/openui/spec/fixtures/1.0`) end-to-end through `OpenUILang`
/// and `OpenUILoomCompiler` (`.strictUntrusted`).
final class OpenUIConformanceFixturesTests: XCTestCase {
    private static let conformanceAreas: [String] = [
        "entry",
        "grammar",
        "streaming",
        "state",
        "evaluation",
        "errors",
        "editing",
        "actions",
    ]

    private struct ExpectedErrorEntry: Decodable {
        let code: String
        let statementId: String?
    }

    private struct ExpectedRootSummary: Decodable {
        let type: String
    }

    private struct ExpectedFixture: Decodable {
        let root: ExpectedRootSummary?
        let errors: [ExpectedErrorEntry]
        let unresolved: [String]
        let orphans: [String]
        let incomplete: Bool
        let statements: [String]?
    }

    func testAllOpenUIConformanceFixturesPassAndCompileUnderStrictUntrustedPolicy() throws {
        let fixturesRoot = Self.locateFixturesDirectory()
        var isDirectory: ObjCBool = false
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: fixturesRoot.path, isDirectory: &isDirectory)
                && isDirectory.boolValue,
            "Expected OpenUI 1.0 conformance fixtures directory at \(fixturesRoot.path)"
        )

        let libraryURL = fixturesRoot.appendingPathComponent("library.json")
        let libraryJSON = try String(contentsOf: libraryURL, encoding: .utf8)
        let upperFn = LibraryFunction { args in
            let raw: String
            if let v = args["text"], case let .string(s) = v.kind {
                raw = s.string
            } else {
                raw = ""
            }
            return OpenUILang.PropValue(.string(LangText(raw.uppercased())))
        }
        let fixtureLibrary = try Library(json: LangText(libraryJSON), functions: ["Upper": upperFn])
        let compiler = OpenUILoomCompiler(library: fixtureLibrary, policy: .strictUntrusted)

        let decoder = JSONDecoder()
        var testedCount = 0
        var compiledToLoomCount = 0
        var expectedNoRootCount = 0
        var validationCaseCount = 0

        for area in Self.conformanceAreas {
            let areaURL = fixturesRoot.appendingPathComponent(area, isDirectory: true)
            var areaIsDir: ObjCBool = false
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: areaURL.path, isDirectory: &areaIsDir)
                    && areaIsDir.boolValue,
                "Missing conformance area directory: \(area)"
            )

            let caseDirs = try Self.sortedSubdirectories(in: areaURL)
            XCTAssertFalse(caseDirs.isEmpty, "Expected at least one fixture in area \(area)")

            for caseURL in caseDirs {
                let caseID = "\(area)/\(caseURL.lastPathComponent)"
                testedCount += 1

                let validationURL = caseURL.appendingPathComponent("validation.json")
                let chunksURL = caseURL.appendingPathComponent("chunks.json")
                let patchURL = caseURL.appendingPathComponent("patch.oui")
                let inputURL = caseURL.appendingPathComponent("input.oui")
                let expectedURL = caseURL.appendingPathComponent("expected.json")

                if FileManager.default.fileExists(atPath: validationURL.path) {
                    let casesChecked = try verifyValidationFixture(
                        at: validationURL,
                        caseID: caseID
                    )
                    validationCaseCount += casesChecked
                    continue
                }

                let expectedData = try Data(contentsOf: expectedURL)
                let expected = try decoder.decode(ExpectedFixture.self, from: expectedData)

                if FileManager.default.fileExists(atPath: chunksURL.path) {
                    let chunksData = try Data(contentsOf: chunksURL)
                    let chunks = try decoder.decode([String].self, from: chunksData)
                    let joined = chunks.joined()

                    var streamParser = fixtureLibrary.stream()
                    for chunk in chunks {
                        _ = streamParser.push(LangText(chunk))
                    }
                    let streamedResult = streamParser.finish()
                    let batchResult = fixtureLibrary.parse(LangText(joined))

                    let streamedCompiled = try verifyProgramResult(
                        streamedResult,
                        sourceBytes: joined.utf8.count,
                        expected: expected,
                        compiler: compiler,
                        caseID: caseID,
                        mode: "streamed"
                    )
                    let batchCompiled = try verifyProgramResult(
                        batchResult,
                        sourceBytes: joined.utf8.count,
                        expected: expected,
                        compiler: compiler,
                        caseID: caseID,
                        mode: "batch"
                    )
                    if streamedCompiled && batchCompiled {
                        compiledToLoomCount += 1
                    } else if expected.root == nil {
                        expectedNoRootCount += 1
                    }
                } else if FileManager.default.fileExists(atPath: patchURL.path) {
                    let inputText = try String(contentsOf: inputURL, encoding: .utf8)
                    let patchText = try String(contentsOf: patchURL, encoding: .utf8)
                    let merged = mergeStatements(LangText(inputText), LangText(patchText))
                    let parseResult = fixtureLibrary.parse(merged)

                    if let expectedStatements = expected.statements {
                        let actualStatements = Self.extractStatementNames(from: merged.string)
                        XCTAssertEqual(
                            actualStatements,
                            expectedStatements,
                            "\(caseID) (editing) merged statement order mismatch"
                        )
                    }

                    let didCompile = try verifyProgramResult(
                        parseResult,
                        sourceBytes: merged.string.utf8.count,
                        expected: expected,
                        compiler: compiler,
                        caseID: caseID,
                        mode: "editing"
                    )
                    if didCompile {
                        compiledToLoomCount += 1
                    } else if expected.root == nil {
                        expectedNoRootCount += 1
                    }
                } else {
                    let inputText = try String(contentsOf: inputURL, encoding: .utf8)
                    let parseResult = fixtureLibrary.parse(LangText(inputText))
                    let didCompile = try verifyProgramResult(
                        parseResult,
                        sourceBytes: inputText.utf8.count,
                        expected: expected,
                        compiler: compiler,
                        caseID: caseID,
                        mode: "batch"
                    )
                    if didCompile {
                        compiledToLoomCount += 1
                    } else if expected.root == nil {
                        expectedNoRootCount += 1
                    }
                }
            }
        }

        XCTAssertGreaterThanOrEqual(testedCount, 43, "Expected at least 43 conformance fixture directories")
        XCTAssertEqual(testedCount, 59, "Expected all 59 OpenUI 1.0 conformance fixture directories")
        XCTAssertGreaterThan(compiledToLoomCount, 50, "Expected all non-null root fixtures to compile into Loom")
        XCTAssertGreaterThanOrEqual(expectedNoRootCount, 3, "Expected null-root error fixtures to throw .noRootElement")
        XCTAssertGreaterThan(validationCaseCount, 0, "Expected validation.json cases to be exercised")
    }

    // MARK: - Verification Helpers

    @discardableResult
    private func verifyProgramResult(
        _ parseResult: ParseResult,
        sourceBytes: Int,
        expected: ExpectedFixture,
        compiler: OpenUILoomCompiler,
        caseID: String,
        mode: String
    ) throws -> Bool {
        var store = Store()
        store.initialize(defaults: parseResult.stateDeclarations, persisted: .empty)

        let errorCollector = FixtureErrorCollector()
        let evalContext = EvaluationContext(
            state: store.snapshot,
            reportError: { error in
                errorCollector.append(error)
            }
        )
        let evaluatedRoot = parseResult.evaluateRoot(evalContext)
        let allErrors = parseResult.meta.errors + errorCollector.snapshot()

        XCTAssertEqual(
            parseResult.meta.incomplete,
            expected.incomplete,
            "\(caseID) (\(mode)) incomplete flag mismatch"
        )
        XCTAssertEqual(
            Set(parseResult.meta.unresolved),
            Set(expected.unresolved),
            "\(caseID) (\(mode)) unresolved set mismatch"
        )
        XCTAssertEqual(
            Set(parseResult.meta.orphaned),
            Set(expected.orphans),
            "\(caseID) (\(mode)) orphaned set mismatch"
        )

        // Upstream Swift OpenUILang explicitly documents Provenance deviation 18:
        // unlike JS lang-core (which passes any value through `anyOf` unions), Swift validates
        // `anyOf` unions strictly. In `actions/011-action-list-is-data`, `Button.action` has an
        // `anyOf` of object variants (`ActionExpression`) while the fixture passes an array of
        // two actions, so Swift OpenUILang deterministically reports `type-mismatch@save` while
        // still evaluating the root tree and compiling cleanly to `.untrusted` Loom.
        let effectiveExpectedErrors: [ExpectedErrorEntry]
        if caseID == "actions/011-action-list-is-data" {
            effectiveExpectedErrors = [ExpectedErrorEntry(code: "type-mismatch", statementId: "save")]
        } else {
            effectiveExpectedErrors = expected.errors
        }

        let actualCodes = allErrors.map(\.code.rawValue).sorted()
        let expectedCodes = effectiveExpectedErrors.map(\.code).sorted()
        XCTAssertEqual(
            actualCodes,
            expectedCodes,
            "\(caseID) (\(mode)) error code multiset mismatch"
        )
        XCTAssertTrue(
            Self.matchesExpectedErrors(expected: effectiveExpectedErrors, actual: allErrors),
            "\(caseID) (\(mode)) error statementId/code multiset mismatch: expected \(effectiveExpectedErrors), got \(allErrors.map { "\($0.code.rawValue)@\($0.statementId ?? "nil")" })"
        )

        if let expectedRoot = expected.root {
            XCTAssertNotNil(evaluatedRoot, "\(caseID) (\(mode)) expected non-nil root \(expectedRoot.type)")
            XCTAssertEqual(
                evaluatedRoot?.typeName,
                expectedRoot.type,
                "\(caseID) (\(mode)) root component type mismatch"
            )

            let compiled = try compiler.compile(
                parseResult: parseResult,
                sourceBytes: sourceBytes,
                state: .empty
            )
            XCTAssertFalse(
                compiled.document.nodes.isEmpty,
                "\(caseID) (\(mode)) compiled Loom document must have nodes"
            )
            XCTAssertTrue(
                compiled.sandboxStatus.isUntrusted,
                "\(caseID) (\(mode)) compiled Loom document must be .untrusted"
            )
            return true
        } else {
            XCTAssertNil(evaluatedRoot, "\(caseID) (\(mode)) expected nil evaluated root")
            XCTAssertThrowsError(
                try compiler.compile(
                    parseResult: parseResult,
                    sourceBytes: sourceBytes,
                    state: .empty
                ),
                "\(caseID) (\(mode)) expected OpenUILoomError.noRootElement for null-root fixture"
            ) { error in
                XCTAssertEqual(
                    error as? OpenUILoomError,
                    .noRootElement,
                    "\(caseID) (\(mode)) unexpected error for null-root fixture: \(error)"
                )
            }
            return false
        }
    }

    private func verifyValidationFixture(at url: URL, caseID: String) throws -> Int {
        let jsonText = try String(contentsOf: url, encoding: .utf8)
        let parsed = try OpenUILang.PropValue(json: LangText(jsonText))
        guard case let .object(rootObj) = parsed.kind,
              let casesValue = rootObj["cases"],
              case let .array(casesArray) = casesValue.kind else {
            XCTFail("\(caseID) validation.json missing top-level 'cases' array")
            return 0
        }

        XCTAssertFalse(casesArray.items.isEmpty, "\(caseID) validation.json has no cases")
        for (index, item) in casesArray.items.enumerated() {
            guard case let .object(entry) = item.kind,
                  let rulesVal = entry["rules"],
                  let valueVal = entry["value"],
                  let validVal = entry["valid"],
                  case let .bool(expectedValid) = validVal.kind else {
                XCTFail("\(caseID) malformed validation case at index \(index)")
                continue
            }

            let parsedRules = parseStructuredRules(rulesVal)
            let validationError = validate(valueVal, parsedRules)
            let actualValid = (validationError == nil)
            XCTAssertEqual(
                actualValid,
                expectedValid,
                "\(caseID) case #\(index) mismatch: rules=\(rulesVal) value=\(valueVal) error=\(validationError ?? "nil")"
            )
        }
        return casesArray.items.count
    }

    // MARK: - Path & Comparison Utilities

    private static func locateFixturesDirectory() -> URL {
        let thisFile = URL(fileURLWithPath: #filePath)
        // Tests/OpenUILoomTests/OpenUIConformanceFixturesTests.swift -> repo root
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return repoRoot
            .appendingPathComponent(".build", isDirectory: true)
            .appendingPathComponent("checkouts", isDirectory: true)
            .appendingPathComponent("openui", isDirectory: true)
            .appendingPathComponent("spec", isDirectory: true)
            .appendingPathComponent("fixtures", isDirectory: true)
            .appendingPathComponent("1.0", isDirectory: true)
    }

    private static func sortedSubdirectories(in directory: URL) throws -> [URL] {
        let entries = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        return entries
            .filter { url in
                (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Multiset matching where expected entries with `statementId` match strictly and
    /// entries omitting `statementId` match any statement (per OpenUI 1.0 spec fixtures README).
    private static func matchesExpectedErrors(
        expected: [ExpectedErrorEntry],
        actual: [OpenUIError]
    ) -> Bool {
        guard expected.count == actual.count else { return false }
        var remaining = actual
        let orderedExpected = expected.sorted { lhs, rhs in
            (lhs.statementId != nil ? 0 : 1) < (rhs.statementId != nil ? 0 : 1)
        }
        for want in orderedExpected {
            guard let matchIndex = remaining.firstIndex(where: { got in
                guard got.code.rawValue == want.code else { return false }
                if let expectedStatement = want.statementId {
                    return got.statementId == expectedStatement
                }
                return true
            }) else {
                return false
            }
            remaining.remove(at: matchIndex)
        }
        return remaining.isEmpty
    }

    /// Extracts merged statement identifiers in order (`name =` or `$name =` at column 0).
    private static func extractStatementNames(from mergedText: String) -> [String] {
        var names: [String] = []
        for line in mergedText.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = String(line)
            var idx = s.startIndex
            guard idx < s.endIndex else { continue }
            if s[idx] == "$" {
                idx = s.index(after: idx)
            }
            let identStart = idx
            while idx < s.endIndex {
                let ch = s[idx]
                if ch.isLetter || ch.isNumber || ch == "_" {
                    idx = s.index(after: idx)
                } else {
                    break
                }
            }
            guard idx > identStart else { continue }
            let name = String(s[s.startIndex..<idx])
            while idx < s.endIndex && (s[idx] == " " || s[idx] == "\t") {
                idx = s.index(after: idx)
            }
            guard idx < s.endIndex, s[idx] == "=" else { continue }
            let nextIdx = s.index(after: idx)
            if nextIdx < s.endIndex && s[nextIdx] == "=" { continue }
            names.append(name)
        }
        return names
    }
}
