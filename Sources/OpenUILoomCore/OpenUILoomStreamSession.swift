import Foundation
import enum LoomCore.Value
import OpenUILang

/// Lifecycle phase of an `OpenUILoomStreamSession`.
public enum OpenUILoomStreamPhase: String, Sendable, Equatable {
    case idle
    case receiving
    case finished
    case failed
    case cancelled
}

/// Result of executing a host-side OpenUI `ActionPlan` against an `OpenUILoomStreamSession`.
public struct OpenUILoomActionExecution {
    public let actions: [OpenUILoomAction]
    public let didMutateState: Bool
    public let mutatedSlots: [String: Value]
    public let recompiled: OpenUILoomCompileResult?

    public init(
        actions: [OpenUILoomAction],
        didMutateState: Bool,
        mutatedSlots: [String: Value],
        recompiled: OpenUILoomCompileResult?
    ) {
        self.actions = actions
        self.didMutateState = didMutateState
        self.mutatedSlots = mutatedSlots
        self.recompiled = recompiled
    }
}

/// Result of feeding a chunk (or finishing) into `OpenUILoomStreamSession`.
public struct OpenUILoomStreamUpdate {
    /// Newly compiled Loom document, if recompilation ran and succeeded on this turn.
    /// When debounced or when an incomplete line is still being received, this is `nil`
    /// while `session.lastValidResult` continues holding the last known good document.
    public let compiled: OpenUILoomCompileResult?
    /// True if this push was coalesced by the debounce window (`minCompileIntervalMs`).
    public let wasDebounced: Bool
    /// True if the underlying OpenUI stream still has unclosed strings or brackets.
    public let isIncomplete: Bool
    /// Total chunks received in this session so far.
    public let chunkCount: Int
    /// Last non-fatal streaming error (never clears `lastCommittedResult` or `lastPreviewResult`).
    public let transientError: String?

    public init(
        compiled: OpenUILoomCompileResult?,
        wasDebounced: Bool,
        isIncomplete: Bool,
        chunkCount: Int,
        transientError: String?
    ) {
        self.compiled = compiled
        self.wasDebounced = wasDebounced
        self.isIncomplete = isIncomplete
        self.chunkCount = chunkCount
        self.transientError = transientError
    }
}

/// Stateful streaming session that ingests token-by-token or line-by-line OpenUI Lang 1.0,
/// handles unclosed/incomplete lines gracefully, debounces incremental Loom recompilation,
/// executes action plans, and preserves user-edited Loom `$` state slots across every streaming frame.
public final class OpenUILoomStreamSession {
    public let compiler: OpenUILoomCompiler
    public let title: String
    /// Minimum milliseconds between incremental Loom compilations during active streaming.
    /// Set to `0` for synchronous per-chunk compilation in unit tests.
    public var minCompileIntervalMs: Double

    private let clock = ContinuousClock()
    private var streamParser: StreamParser
    private var openUIStore: Store
    private var externalPersisted: PropObject = .empty
    private var rawBuffer: String = ""
    private var rawByteCount: Int = 0
    private var latestParseResult: ParseResult?
    private var lastCompileInstant: ContinuousClock.Instant?
    private var lastCompileDate: Date?
    private var lastSyncedLoomState: [String: Value] = [:]
    private var hasPendingUncompiledInput: Bool = false
    private var lastTerminalError: String?

    /// Current lifecycle phase of the streaming session.
    public private(set) var phase: OpenUILoomStreamPhase = .idle
    /// Monotonically incremented on `reset()` and `cancel()` so stale async callbacks can be ignored.
    public private(set) var generation: UInt64 = 0
    /// Preserved Loom state slot values (form inputs, toggles, sliders, active tabs, accordions)
    /// synced from the host `LoomView.runtime` so streaming updates never wipe user edits.
    public private(set) var preservedLoomState: [String: Value] = [:]
    /// Most recent compiled preview document (may include partial/incomplete streaming frames).
    public private(set) var lastPreviewResult: OpenUILoomCompileResult?
    /// Most recent complete, error-free committed Loom document.
    public private(set) var lastCommittedResult: OpenUILoomCompileResult?
    /// Last known good compiled Loom document (prefers committed over preview).
    public var lastValidResult: OpenUILoomCompileResult? { lastCommittedResult ?? lastPreviewResult }
    /// Number of chunks pushed so far.
    public private(set) var chunkCount: Int = 0
    /// True once `finish()` or `cancel()` has completed.
    public private(set) var isFinished: Bool = false

    public init(
        library: Library = OpenUILoomLibrary.standard,
        policy: OpenUILoomSandboxPolicy = .strictUntrusted,
        title: String = "OpenUI Loom Stream",
        minCompileIntervalMs: Double = 32.0,
        persistedState: PropObject = .empty
    ) {
        self.compiler = OpenUILoomCompiler(library: library, policy: policy)
        self.title = title
        self.minCompileIntervalMs = minCompileIntervalMs
        self.streamParser = library.stream()
        self.openUIStore = Store()
        self.externalPersisted = persistedState
        if !persistedState.isEmpty {
            self.openUIStore.initialize(defaults: .empty, persisted: persistedState)
        }
    }

    /// Full accumulated OpenUI Lang 1.0 source received so far.
    public var accumulatedSource: String { rawBuffer }

    /// Current snapshot of the OpenUI `Store` (all `$state` values in declaration order).
    public var currentStoreSnapshot: PropObject { openUIStore.snapshot }

    /// Resets the session for a fresh stream and bumps `generation`.
    public func reset() {
        generation &+= 1
        streamParser = compiler.library.stream()
        openUIStore = Store()
        if !externalPersisted.isEmpty {
            openUIStore.initialize(defaults: .empty, persisted: externalPersisted)
        }
        rawBuffer = ""
        rawByteCount = 0
        latestParseResult = nil
        lastCompileInstant = nil
        lastCompileDate = nil
        lastSyncedLoomState = [:]
        hasPendingUncompiledInput = false
        lastTerminalError = nil
        preservedLoomState = [:]
        lastPreviewResult = nil
        lastCommittedResult = nil
        chunkCount = 0
        isFinished = false
        phase = .idle
    }

    /// Cancels the active stream, prevents further pushes or commits, and bumps `generation`.
    public func cancel() {
        generation &+= 1
        phase = .cancelled
        isFinished = true
        hasPendingUncompiledInput = false
        lastTerminalError = "Stream session was cancelled."
    }

    /// Records live state slot values edited by the user in `LoomView` (e.g. typing in a
    /// `TextField`, toggling a `Switch`, or selecting a `Tabs` segment) so subsequent
    /// streaming recompiles preserve them while keeping untouched defaults pristine.
    public func syncHostState(_ slotValues: [String: Value], secretSlotNames: Set<String> = []) {
        let activeResult = lastValidResult
        let knownSecretSlots = secretSlotNames.union(activeResult?.secretSlotNames ?? [])
        let modelOwnedSlots = activeResult?.modelOwnedSlotNames ?? []

        // Scrub any secret slots from preserved/synced caches (handles cross-frame plain -> password transitions).
        for secretSlot in knownSecretSlots {
            preservedLoomState.removeValue(forKey: secretSlot)
            lastSyncedLoomState.removeValue(forKey: secretSlot)
        }

        let activeParseResult = latestParseResult ?? activeResult?.parseResult

        for (slotName, value) in slotValues {
            if knownSecretSlots.contains(slotName) || modelOwnedSlots.contains(slotName) {
                continue
            }

            let previousSynced = lastSyncedLoomState[slotName]
            guard previousSynced != value else {
                continue
            }

            lastSyncedLoomState[slotName] = value
            preservedLoomState[slotName] = value

            if let binding = activeResult?.fieldBindings[slotName],
               let parseResult = activeParseResult {
                let written = parseResult.setValue(
                    binding,
                    to: Self.propValue(from: value),
                    EvaluationContext(state: openUIStore.snapshot)
                )
                openUIStore.set(binding.target, written, pristine: false)
            } else if let logicalName = activeResult?.fieldSlotToName[slotName] {
                openUIStore.set(logicalName, Self.propValue(from: value), pristine: false)
            }
        }
    }

    /// Updates a single state slot directly (convenience for tests and host bindings).
    public func setHostState(slot: String, value: Value) {
        syncHostState([slot: value])
    }

    /// Executes an OpenUI `ActionPlan` by ID against the current session store and runtime state.
    public func executeActionPlan(
        id planID: String,
        runtimeState: [String: Value] = [:],
        secretSlotNames: Set<String> = []
    ) -> OpenUILoomActionExecution {
        guard let activeResult = lastValidResult,
              let plan = activeResult.actionPlans[planID]
        else {
            return OpenUILoomActionExecution(
                actions: [],
                didMutateState: false,
                mutatedSlots: [:],
                recompiled: nil
            )
        }
        let parseResult = latestParseResult ?? activeResult.parseResult

        let knownSecretSlots = secretSlotNames.union(activeResult.secretSlotNames)

        if !runtimeState.isEmpty {
            syncHostState(runtimeState, secretSlotNames: secretSlotNames)
        }

        var effectiveRuntimeState = preservedLoomState
        for (slotName, value) in runtimeState where !knownSecretSlots.contains(slotName) {
            effectiveRuntimeState[slotName] = value
        }

        var actions: [OpenUILoomAction] = []
        var didMutateState = false
        var mutatedSlots: [String: Value] = [:]
        var stopPlan = false

        for step in plan.steps.prefix(compiler.policy.maxActionSteps) {
            if stopPlan { break }
            switch step {
            case let .set(target, valueAST):
                let newVal = parseResult.evaluate(
                    valueAST,
                    EvaluationContext(state: openUIStore.snapshot)
                )
                openUIStore.set(target, newVal, pristine: false)
                let slot = LoomEmitter.stateSlotName(for: target)
                let loomVal = Self.loomValue(from: newVal)
                if !knownSecretSlots.contains(slot) {
                    preservedLoomState[slot] = loomVal
                    lastSyncedLoomState[slot] = loomVal
                    mutatedSlots[slot] = loomVal
                    effectiveRuntimeState[slot] = loomVal
                }
                actions.append(
                    .setState(
                        name: target,
                        value: OpenUILoomActionDecoder.stringifyValue(loomVal)
                    )
                )
                didMutateState = true

            case let .reset(targets):
                for target in targets {
                    let defVal: OpenUILang.PropValue = parseResult.stateDeclarations[target] ?? .null
                    openUIStore.set(target, defVal, pristine: true)
                    let slot = LoomEmitter.stateSlotName(for: target)
                    let loomVal = Self.loomValue(from: defVal)
                    if !knownSecretSlots.contains(slot) {
                        preservedLoomState[slot] = loomVal
                        lastSyncedLoomState[slot] = loomVal
                        mutatedSlots[slot] = loomVal
                        effectiveRuntimeState[slot] = loomVal
                    }
                }
                actions.append(.resetState(names: targets))
                didMutateState = true

            case let .continueConversation(message, context):
                // Spec §5.4: a form submits only when every field passes its `rules`.
                // Error slots are written for the host to render inline; a failure stops the plan
                // (like a failed mutation in spec §6.3) so later steps never run on invalid input.
                let validation = Self.validateFields(
                    of: activeResult,
                    runtimeState: effectiveRuntimeState
                )
                for (errorSlot, loomVal) in validation.slotUpdates {
                    preservedLoomState[errorSlot] = loomVal
                    lastSyncedLoomState[errorSlot] = loomVal
                    mutatedSlots[errorSlot] = loomVal
                    effectiveRuntimeState[errorSlot] = loomVal
                    didMutateState = true
                }
                if !validation.errors.isEmpty {
                    actions.append(.validationFailed(message: message.string, errors: validation.errors))
                    stopPlan = true
                    break
                }

                let ctxMap = Self.decodeStringMap(from: context)
                let formValues = OpenUILoomActionDecoder.extractFormValues(
                    from: effectiveRuntimeState,
                    mapping: activeResult.fieldSlotToName,
                    excludedSecretSlots: knownSecretSlots
                )
                actions.append(
                    .toAssistant(
                        message: message.string,
                        context: ctxMap,
                        formValues: formValues
                    )
                )

            case let .openURL(url):
                if let valid = OpenUILoomURLPolicy.validatedURL(
                    url.string,
                    allowMailto: compiler.policy.allowsMailtoURLs
                ) {
                    actions.append(.openURL(url: valid.absoluteString))
                } else {
                    actions.append(
                        .custom(
                            name: "blocked_url",
                            payload: [
                                "url": url.string,
                                "reason": "disallowed_scheme",
                            ]
                        )
                    )
                }

            case let .run(statementId, refType):
                actions.append(
                    .unsupported(
                        kind: refType.rawValue,
                        detail: "Action @Run(\(statementId)) (\(refType.rawValue)) is not supported"
                    )
                )

            case let .custom(name, params):
                var payload: [String: String] = [:]
                for (key, value) in params.entries where !value.isAbsent {
                    payload[key] = OpenUILoomActionDecoder.stringifyValue(Self.loomValue(from: value))
                }
                actions.append(.custom(name: name, payload: payload))

            case .unknown:
                continue
            }
        }

        var recompiled: OpenUILoomCompileResult?
        if didMutateState {
            if let result = try? compiler.compile(
                parseResult: parseResult,
                sourceBytes: rawByteCount,
                effectiveState: openUIStore.snapshot,
                title: title
            ) {
                lastPreviewResult = result
                if result.isCompleteAndValid {
                    lastCommittedResult = result
                }
                seedSyncedState(from: result)
                recompiled = result
            }
        }

        return OpenUILoomActionExecution(
            actions: actions,
            didMutateState: didMutateState,
            mutatedSlots: mutatedSlots,
            recompiled: recompiled
        )
    }

    /// Appends a streaming chunk (1 character, 1 token, or multiple lines) and incrementally
    /// compiles a new Loom `Document` when outside the debounce window.
    @discardableResult
    public func push(_ chunk: String, now: Date? = nil) -> OpenUILoomStreamUpdate {
        if phase == .finished || phase == .failed || phase == .cancelled {
            let reason: String
            switch phase {
            case .finished:
                reason = "Stream session has already finished."
            case .cancelled:
                reason = "Stream session was cancelled."
            case .failed:
                reason = lastTerminalError ?? "Stream session has failed."
            default:
                reason = "Stream session is closed."
            }
            return OpenUILoomStreamUpdate(
                compiled: nil,
                wasDebounced: false,
                isIncomplete: latestParseResult?.meta.incomplete
                    ?? lastValidResult?.parseResult.meta.incomplete
                    ?? false,
                chunkCount: chunkCount,
                transientError: reason
            )
        }

        guard !chunk.isEmpty else {
            return OpenUILoomStreamUpdate(
                compiled: nil,
                wasDebounced: false,
                isIncomplete: latestParseResult?.meta.incomplete
                    ?? lastValidResult?.parseResult.meta.incomplete
                    ?? false,
                chunkCount: chunkCount,
                transientError: nil
            )
        }

        let chunkBytes = chunk.utf8.count
        let limit = compiler.policy.maxSourceBytes
        if chunkBytes > limit - rawByteCount {
            let (sum, overflow) = rawByteCount.addingReportingOverflow(chunkBytes)
            let actual = overflow ? Int.max : sum
            let err = OpenUILoomError.sourceExceedsByteLimit(actual: actual, limit: limit)
            phase = .failed
            lastTerminalError = err.localizedDescription
            hasPendingUncompiledInput = false
            return OpenUILoomStreamUpdate(
                compiled: nil,
                wasDebounced: false,
                isIncomplete: latestParseResult?.meta.incomplete
                    ?? lastValidResult?.parseResult.meta.incomplete
                    ?? false,
                chunkCount: chunkCount,
                transientError: err.localizedDescription
            )
        }

        phase = .receiving
        chunkCount += 1
        rawBuffer.append(chunk)
        rawByteCount += chunkBytes
        hasPendingUncompiledInput = true

        // Always advance OpenUILang.StreamParser so incremental statement commits stay O(chunk).
        let parseResult = streamParser.push(LangText(chunk))
        latestParseResult = parseResult
        openUIStore.initialize(defaults: parseResult.stateDeclarations, persisted: externalPersisted)

        if shouldDebounce(now: now) {
            return OpenUILoomStreamUpdate(
                compiled: nil,
                wasDebounced: true,
                isIncomplete: parseResult.meta.incomplete,
                chunkCount: chunkCount,
                transientError: nil
            )
        }

        return compileSnapshot(parseResult: parseResult, now: now, isFinal: false)
    }

    /// Flushes any debounced pending input without closing the stream or re-parsing `rawBuffer`.
    @discardableResult
    public func flushIfNeeded(now: Date? = nil) -> OpenUILoomStreamUpdate? {
        guard phase == .idle || phase == .receiving else { return nil }
        guard hasPendingUncompiledInput, let parseResult = latestParseResult else { return nil }
        return compileSnapshot(parseResult: parseResult, now: now, isFinal: false)
    }

    /// Marks the stream complete and compiles the final canonical Loom `Document`.
    @discardableResult
    public func finish(now: Date? = nil) -> OpenUILoomStreamUpdate {
        if phase == .failed || phase == .cancelled {
            isFinished = true
            hasPendingUncompiledInput = false
            let errorMessage = lastTerminalError ?? (
                phase == .cancelled ? "Stream session was cancelled." : "Stream session failed."
            )
            return OpenUILoomStreamUpdate(
                compiled: nil,
                wasDebounced: false,
                isIncomplete: latestParseResult?.meta.incomplete
                    ?? lastValidResult?.parseResult.meta.incomplete
                    ?? false,
                chunkCount: chunkCount,
                transientError: errorMessage
            )
        }

        let finalParse = streamParser.finish()
        latestParseResult = finalParse
        openUIStore.initialize(defaults: finalParse.stateDeclarations, persisted: externalPersisted)
        return compileSnapshot(parseResult: finalParse, now: now, isFinal: true)
    }

    // MARK: - Value Conversions

    /// Converts an `OpenUILang.PropValue` into a `LoomCore.Value`.
    public static func loomValue(from propValue: OpenUILang.PropValue) -> Value {
        switch propValue.kind {
        case .null:
            return .null
        case let .bool(b):
            return .bool(b)
        case let .number(n):
            if n.isFinite, n.rounded() == n, abs(n) < 9_007_199_254_740_992.0 {
                return .int(Int(n))
            }
            return .double(n)
        case let .string(text):
            return .string(text.string)
        case let .array(array):
            return .list(array.items.map(loomValue(from:)))
        case let .object(object):
            var fields: [String: Value] = [:]
            fields.reserveCapacity(object.count)
            for (key, value) in object.entries where !value.isAbsent {
                fields[key] = loomValue(from: value)
            }
            return .record(fields)
        case .element, .action, .binding:
            return .string(propValue.description)
        }
    }

    /// Converts a `LoomCore.Value` into an `OpenUILang.PropValue`.
    public static func propValue(from loomValue: Value) -> OpenUILang.PropValue {
        switch loomValue {
        case .null:
            return .null
        case let .bool(b):
            return .bool(b)
        case let .int(i):
            return .number(Double(i))
        case let .double(d):
            return .number(d)
        case let .string(s):
            return .string(s)
        case let .list(items):
            return .list(items.map(propValue(from:)))
        case let .record(rec):
            let pairs = rec.keys.compactMap { k -> (String, OpenUILang.PropValue)? in
                guard let v = rec[k] else { return nil }
                return (k, propValue(from: v))
            }
            return .record(pairs)
        case .spans:
            return .string(loomValue.text)
        }
    }

    // MARK: - Spec §5.4 Form Validation

    /// Outcome of validating every rule-bearing field in a compiled document.
    public struct FieldValidationOutcome: Equatable {
        /// First failing message per logical field name (empty when the form may submit).
        public let errors: [String: String]
        /// Error-slot writes the host must apply (`""` clears a previously shown message).
        public let slotUpdates: [String: Value]
    }

    /// Validates every field that declared `rules` against the live runtime state (spec §5.4).
    ///
    /// Only error slots whose text actually changes are included in `slotUpdates`, so a clean
    /// resubmit after fixing a field clears the inline message exactly once.
    public static func validateFields(
        of result: OpenUILoomCompileResult,
        runtimeState: [String: Value]
    ) -> FieldValidationOutcome {
        var errors: [String: String] = [:]
        var slotUpdates: [String: Value] = [:]
        for slot in result.fieldValidation.keys.sorted() {
            guard let field = result.fieldValidation[slot] else { continue }
            let rules = parseStructuredRules(field.rules)
            let currentValue: Value
            if let live = runtimeState[slot] {
                currentValue = live
            } else if let idx = result.document.slot(named: slot), idx < result.document.state.count {
                currentValue = result.document.state[idx].initial
            } else {
                currentValue = .null
            }
            let message = validate(propValue(from: currentValue), rules) ?? ""
            if !message.isEmpty {
                // Report under the same key `@ToAssistant` form values use for this slot.
                errors[result.fieldSlotToName[slot] ?? field.logicalName] = message
            }
            let previous = runtimeState[field.errorSlot]?.asString ?? ""
            if previous != message {
                slotUpdates[field.errorSlot] = .string(message)
            }
        }
        return FieldValidationOutcome(errors: errors, slotUpdates: slotUpdates)
    }

    // MARK: - Private Helpers

    private func shouldDebounce(now: Date?) -> Bool {
        guard minCompileIntervalMs > 0 else { return false }
        if let syntheticNow = now {
            guard let lastDate = lastCompileDate else { return false }
            let elapsedMs = syntheticNow.timeIntervalSince(lastDate) * 1000.0
            return elapsedMs < minCompileIntervalMs
        } else {
            guard let lastInstant = lastCompileInstant else { return false }
            let elapsed = lastInstant.duration(to: clock.now)
            let elapsedMs = (Double(elapsed.components.seconds) * 1_000.0)
                + (Double(elapsed.components.attoseconds) / 1e15)
            return elapsedMs < minCompileIntervalMs
        }
    }

    private func recordCompileTimestamp(now: Date?) {
        if let syntheticNow = now {
            lastCompileDate = syntheticNow
        } else {
            lastCompileInstant = clock.now
        }
    }

    private func seedSyncedState(from result: OpenUILoomCompileResult) {
        let secretSlots = result.secretSlotNames
        for secretSlot in secretSlots {
            preservedLoomState.removeValue(forKey: secretSlot)
            lastSyncedLoomState.removeValue(forKey: secretSlot)
        }
        for slot in result.document.state {
            if secretSlots.contains(slot.name) {
                continue
            }
            if preservedLoomState[slot.name] == nil || lastSyncedLoomState[slot.name] == nil {
                lastSyncedLoomState[slot.name] = slot.initial
            }
        }
    }

    private func compileSnapshot(
        parseResult: ParseResult,
        now: Date?,
        isFinal: Bool
    ) -> OpenUILoomStreamUpdate {
        let startedAt = now ?? Date()
        do {
            let result = try compiler.compile(
                parseResult: parseResult,
                sourceBytes: rawByteCount,
                effectiveState: openUIStore.snapshot,
                title: title,
                startedAt: startedAt
            )
            recordCompileTimestamp(now: now)
            hasPendingUncompiledInput = false
            lastPreviewResult = result
            seedSyncedState(from: result)

            if isFinal {
                if result.isCompleteAndValid {
                    lastCommittedResult = result
                    phase = .finished
                    isFinished = true
                    return OpenUILoomStreamUpdate(
                        compiled: result,
                        wasDebounced: false,
                        isIncomplete: parseResult.meta.incomplete,
                        chunkCount: chunkCount,
                        transientError: nil
                    )
                } else {
                    let diagnostics = Self.incompleteDiagnosticMessages(for: parseResult, result: result)
                    let err = OpenUILoomError.incompleteProgram(diagnostics)
                    phase = .failed
                    isFinished = true
                    lastTerminalError = err.localizedDescription
                    return OpenUILoomStreamUpdate(
                        compiled: nil,
                        wasDebounced: false,
                        isIncomplete: parseResult.meta.incomplete,
                        chunkCount: chunkCount,
                        transientError: err.localizedDescription
                    )
                }
            } else {
                if result.isCompleteAndValid {
                    lastCommittedResult = result
                }
                return OpenUILoomStreamUpdate(
                    compiled: result,
                    wasDebounced: false,
                    isIncomplete: parseResult.meta.incomplete,
                    chunkCount: chunkCount,
                    transientError: nil
                )
            }
        } catch {
            // Keep `lastCommittedResult` and `lastPreviewResult` intact on failure.
            recordCompileTimestamp(now: now)
            hasPendingUncompiledInput = false
            if isFinal {
                phase = .failed
                isFinished = true
                lastTerminalError = error.localizedDescription
            }
            // Spec §2.2: "While streaming, a missing entry is not an error." Prose or a markdown
            // fence opener arriving before `root = ...` must not surface as a transient error.
            let awaitingRoot = !isFinal && (error as? OpenUILoomError) == .noRootElement
            return OpenUILoomStreamUpdate(
                compiled: nil,
                wasDebounced: false,
                isIncomplete: parseResult.meta.incomplete,
                chunkCount: chunkCount,
                transientError: awaitingRoot ? nil : error.localizedDescription
            )
        }
    }

    private static func incompleteDiagnosticMessages(
        for parseResult: ParseResult,
        result: OpenUILoomCompileResult
    ) -> [String] {
        var messages: [String] = []
        if parseResult.meta.incomplete {
            messages.append("Unclosed string or bracket in OpenUI stream")
        }
        if !parseResult.meta.unresolved.isEmpty {
            messages.append("Unresolved references: \(parseResult.meta.unresolved.joined(separator: ", "))")
        }
        for err in result.openUIErrors {
            messages.append("OpenUI[\(err.code.rawValue)]: \(err.message)")
        }
        return messages
    }

    private static func decodeStringMap(from propValue: OpenUILang.PropValue?) -> [String: String] {
        guard let propValue else { return [:] }
        switch propValue.kind {
        case .null:
            return [:]
        case let .object(obj):
            var out: [String: String] = [:]
            for (key, value) in obj.entries where !value.isAbsent {
                out[key] = OpenUILoomActionDecoder.stringifyValue(Self.loomValue(from: value))
            }
            return out
        default:
            let text = OpenUILoomActionDecoder.stringifyValue(Self.loomValue(from: propValue))
            return text.isEmpty ? [:] : ["value": text]
        }
    }
}
