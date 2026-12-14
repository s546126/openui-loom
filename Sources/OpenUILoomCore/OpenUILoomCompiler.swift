import Foundation
import LoomCompiler
import LoomCore
import OpenUILang

/// Complete output of compiling an OpenUI Lang 1.0 program into a sandboxed Loom `Document`.
public struct OpenUILoomCompileResult {
    /// Compiled Loom bytecode document (compiled under `policy.trust`, default `.untrusted`).
    public let document: Document
    /// Generated `.loom` UTF-8 source text.
    public let loomSource: String
    /// Underlying OpenUI Lang 1.0 parse result.
    public let parseResult: ParseResult
    /// Evaluated root `ElementNode`.
    public let rootElement: ElementNode
    /// End-to-end compile duration in milliseconds (parse/evaluate + emit + LoomCompiler).
    public let compileMilliseconds: Double
    /// Number of rendered OpenUI components.
    public let componentCount: Int
    /// All Loom `state` slot names declared in the document.
    public let stateSlotNames: [String]
    /// Mapping from Loom `state` slot names to logical OpenUI field/state names.
    public let fieldSlotToName: [String: String]
    /// Non-fatal compiler or OpenUI diagnostics.
    public let warnings: [String]
    /// Security sandbox status snapshot.
    public let sandboxStatus: OpenUILoomSandboxStatus
}

/// Compiles OpenUI Lang 1.0 source (or an incremental `OpenUILang.ParseResult`) into a
/// verified, `.untrusted`-sandboxed Telegram Loom `Document`.
public struct OpenUILoomCompiler {
    public let library: Library
    public let policy: OpenUILoomSandboxPolicy

    public init(
        library: Library = OpenUILoomLibrary.standard,
        policy: OpenUILoomSandboxPolicy = .strictUntrusted
    ) {
        self.library = library
        self.policy = policy
    }

    /// One-shot compilation from raw OpenUI Lang 1.0 source text to a sandboxed Loom `Document`.
    public func compile(
        _ openUISource: String,
        state: PropObject = .empty,
        title: String = "OpenUI Loom"
    ) throws -> OpenUILoomCompileResult {
        let sourceBytes = openUISource.utf8.count
        if sourceBytes > policy.maxSourceBytes {
            throw OpenUILoomError.sourceExceedsByteLimit(actual: sourceBytes, limit: policy.maxSourceBytes)
        }
        let start = Date()
        let parseResult = library.parse(LangText(openUISource))
        return try compile(
            parseResult: parseResult,
            sourceBytes: sourceBytes,
            state: state,
            title: title,
            startedAt: start
        )
    }

    /// Compiles an already-parsed `OpenUILang.ParseResult` (used by `OpenUILoomStreamSession`).
    public func compile(
        parseResult: ParseResult,
        sourceBytes: Int,
        state: PropObject = .empty,
        title: String = "OpenUI Loom",
        startedAt: Date = Date()
    ) throws -> OpenUILoomCompileResult {
        var warnings: [String] = []
        for err in parseResult.meta.errors {
            warnings.append("OpenUI[\(err.code.rawValue)]: \(err.message)")
        }

        // Merge declared defaults with caller-supplied persisted state snapshot.
        var store = Store()
        store.initialize(defaults: parseResult.stateDeclarations, persisted: state)
        let evalContext = EvaluationContext(state: store.snapshot)

        guard let rootElement = parseResult.evaluateRoot(evalContext) else {
            throw OpenUILoomError.noRootElement
        }

        let emitter = LoomEmitter(policy: policy)
        let emission = try emitter.emit(
            root: rootElement,
            stateDeclarations: parseResult.stateDeclarations,
            parseResult: parseResult,
            evaluationContext: evalContext,
            title: title
        )

        var loomWarnings: [String] = []
        let document: Document
        do {
            document = try LoomCompiler.compile(
                emission.loomSource,
                trust: policy.trust,
                warnings: { warning in
                    loomWarnings.append("LoomWarning: \(warning)")
                }
            )
        } catch {
            throw OpenUILoomError.loomCompilationFailed("\(error)")
        }

        warnings.append(contentsOf: loomWarnings)
        let elapsedMs = Date().timeIntervalSince(startedAt) * 1000.0
        let status = OpenUILoomSandboxStatus(
            trust: policy.trust,
            sourceBytes: sourceBytes,
            emittedLoomBytes: emission.loomSource.utf8.count,
            componentCount: emission.componentCount,
            stateSlotCount: emission.stateSlotNames.count
        )

        return OpenUILoomCompileResult(
            document: document,
            loomSource: emission.loomSource,
            parseResult: parseResult,
            rootElement: rootElement,
            compileMilliseconds: elapsedMs,
            componentCount: emission.componentCount,
            stateSlotNames: emission.stateSlotNames,
            fieldSlotToName: emission.fieldSlotToName,
            warnings: warnings,
            sandboxStatus: status
        )
    }

    /// Directly compiles raw `.loom` source under this compiler's sandbox policy (used for security tests).
    public func compileRawLoom(_ loomSource: String) throws -> Document {
        let bytes = loomSource.utf8.count
        if bytes > policy.maxSourceBytes {
            throw OpenUILoomError.emittedLoomExceedsByteLimit(actual: bytes, limit: policy.maxSourceBytes)
        }
        do {
            return try LoomCompiler.compile(loomSource, trust: policy.trust)
        } catch {
            throw OpenUILoomError.loomCompilationFailed("\(error)")
        }
    }
}
