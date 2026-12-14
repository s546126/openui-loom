import Foundation
import LoomCompiler
import LoomCore
import OpenUILang
#if canImport(os)
import os
#elseif canImport(Synchronization)
import Synchronization
#endif

/// Thread-safe, `Sendable` collector for synchronous runtime `OpenUIError` callbacks
/// backed by standard library locking primitives.
private final class EvalErrorCollector: Sendable {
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
    #error("OpenUILoomCompiler requires either os (OSAllocatedUnfairLock) or Synchronization (Mutex).")
    #endif
}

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
    /// Model-owned Loom state slots that host state restoration must not overwrite.
    public let modelOwnedSlotNames: Set<String>
    /// State slots associated with secret/password inputs that must never be exported or persisted.
    public let secretSlotNames: Set<String>
    /// Mapping from chart visibility state slot names to their unique series IDs.
    public let chartVisibleSlots: [String: [String]]
    /// State slot names backing chart zoom/scroll range scrubbers.
    public let chartRangeSlots: Set<String>
    /// Runtime OpenUI `ActionPlan` table keyed by deterministic plan IDs emitted into Loom actions.
    public let actionPlans: [String: ActionPlan]
    /// Reactive OpenUI field bindings keyed by Loom state slot name.
    public let fieldBindings: [String: ReactiveAssign]
    /// Non-warning OpenUI parse and runtime evaluation errors.
    public let openUIErrors: [OpenUIError]
    /// True only when the parsed program is complete, has no unresolved references, and has zero `openUIErrors`.
    public let isCompleteAndValid: Bool
    /// Non-fatal compiler or OpenUI warning diagnostics.
    public let warnings: [String]
    /// Security sandbox status snapshot.
    public let sandboxStatus: OpenUILoomSandboxStatus
    /// Spec §5.4 validation rules keyed by the validated field's Loom state slot.
    public let fieldValidation: [String: OpenUILoomFieldValidation]

    public init(
        document: Document,
        loomSource: String,
        parseResult: ParseResult,
        rootElement: ElementNode,
        compileMilliseconds: Double,
        componentCount: Int,
        stateSlotNames: [String],
        fieldSlotToName: [String: String],
        modelOwnedSlotNames: Set<String>,
        secretSlotNames: Set<String>,
        chartVisibleSlots: [String: [String]],
        chartRangeSlots: Set<String>,
        actionPlans: [String: ActionPlan],
        fieldBindings: [String: ReactiveAssign],
        openUIErrors: [OpenUIError],
        isCompleteAndValid: Bool,
        warnings: [String],
        sandboxStatus: OpenUILoomSandboxStatus,
        fieldValidation: [String: OpenUILoomFieldValidation] = [:]
    ) {
        self.document = document
        self.loomSource = loomSource
        self.parseResult = parseResult
        self.rootElement = rootElement
        self.compileMilliseconds = compileMilliseconds
        self.componentCount = componentCount
        self.stateSlotNames = stateSlotNames
        self.fieldSlotToName = fieldSlotToName
        self.modelOwnedSlotNames = modelOwnedSlotNames
        self.secretSlotNames = secretSlotNames
        self.chartVisibleSlots = chartVisibleSlots
        self.chartRangeSlots = chartRangeSlots
        self.actionPlans = actionPlans
        self.fieldBindings = fieldBindings
        self.openUIErrors = openUIErrors
        self.isCompleteAndValid = isCompleteAndValid
        self.warnings = warnings
        self.sandboxStatus = sandboxStatus
        self.fieldValidation = fieldValidation
    }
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
            effectiveState: nil,
            title: title,
            startedAt: start
        )
    }

    /// Compiles an already-parsed `OpenUILang.ParseResult` (used by `OpenUILoomStreamSession`).
    public func compile(
        parseResult: ParseResult,
        sourceBytes: Int,
        state: PropObject = .empty,
        effectiveState: PropObject? = nil,
        title: String = "OpenUI Loom",
        startedAt: Date = Date()
    ) throws -> OpenUILoomCompileResult {
        if sourceBytes > policy.maxSourceBytes {
            throw OpenUILoomError.sourceExceedsByteLimit(actual: sourceBytes, limit: policy.maxSourceBytes)
        }

        let resolvedEffectiveState: PropObject
        if let effectiveState {
            resolvedEffectiveState = effectiveState
        } else {
            // Merge declared defaults with caller-supplied persisted state snapshot.
            var store = Store()
            store.initialize(defaults: parseResult.stateDeclarations, persisted: state)
            resolvedEffectiveState = store.snapshot
        }

        let evalErrorCollector = EvalErrorCollector()
        let evalContext = EvaluationContext(
            state: resolvedEffectiveState,
            reportError: { error in
                evalErrorCollector.append(error)
            }
        )

        guard let rootElement = parseResult.evaluateRoot(evalContext) else {
            throw OpenUILoomError.noRootElement
        }

        let emitter = LoomEmitter(policy: policy)
        let emission = try emitter.emit(
            root: rootElement,
            stateDeclarations: parseResult.stateDeclarations,
            effectiveState: resolvedEffectiveState,
            parseResult: parseResult,
            evaluationContext: evalContext,
            title: title
        )

        let emittedLoomBytes = emission.loomSource.utf8.count
        if emittedLoomBytes > policy.maxEmittedLoomBytes {
            throw OpenUILoomError.emittedLoomExceedsByteLimit(actual: emittedLoomBytes, limit: policy.maxEmittedLoomBytes)
        }

        var openUIErrors: [OpenUIError] = []
        var warnings: [String] = []
        for err in parseResult.meta.errors + evalErrorCollector.snapshot() {
            if err.severity == .warning {
                warnings.append("OpenUI[\(err.code.rawValue)]: \(err.message)")
            } else {
                openUIErrors.append(err)
            }
        }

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
        let isCompleteAndValid =
            !parseResult.meta.incomplete
            && parseResult.meta.unresolved.isEmpty
            && openUIErrors.isEmpty

        let elapsedMs = Date().timeIntervalSince(startedAt) * 1000.0
        let status = OpenUILoomSandboxStatus(
            trust: policy.trust,
            sourceBytes: sourceBytes,
            emittedLoomBytes: emittedLoomBytes,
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
            modelOwnedSlotNames: emission.modelOwnedSlotNames,
            secretSlotNames: emission.secretSlotNames,
            chartVisibleSlots: emission.chartVisibleSlots,
            chartRangeSlots: emission.chartRangeSlots,
            actionPlans: emission.actionPlans,
            fieldBindings: emission.fieldBindings,
            openUIErrors: openUIErrors,
            isCompleteAndValid: isCompleteAndValid,
            warnings: warnings,
            sandboxStatus: status,
            fieldValidation: emission.fieldValidation
        )
    }

    /// Directly compiles raw `.loom` source under this compiler's sandbox policy (used for security tests).
    public func compileRawLoom(_ loomSource: String) throws -> Document {
        let bytes = loomSource.utf8.count
        if bytes > policy.maxEmittedLoomBytes {
            throw OpenUILoomError.emittedLoomExceedsByteLimit(actual: bytes, limit: policy.maxEmittedLoomBytes)
        }
        do {
            return try LoomCompiler.compile(loomSource, trust: policy.trust)
        } catch {
            throw OpenUILoomError.loomCompilationFailed("\(error)")
        }
    }
}
