import Foundation
import LoomCore
import OpenUILang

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
    /// Last non-fatal streaming error (never clears `lastValidResult`).
    public let transientError: String?
}

/// Stateful streaming session that ingests token-by-token or line-by-line OpenUI Lang 1.0,
/// handles unclosed/incomplete lines gracefully, debounces incremental Loom recompilation,
/// and preserves user-edited Loom `$` state slots across every streaming frame.
public final class OpenUILoomStreamSession {
    public let compiler: OpenUILoomCompiler
    public let title: String
    /// Minimum milliseconds between incremental Loom compilations during active streaming.
    /// Set to `0` for synchronous per-chunk compilation in unit tests.
    public var minCompileIntervalMs: Double

    private var streamParser: StreamParser
    private var openUIStore: Store
    private var rawBuffer: String = ""
    private var lastCompileTimestamp: Date?
    private var hasPendingUncompiledInput: Bool = false

    /// Preserved Loom state slot values (form inputs, toggles, sliders, active tabs, accordions)
    /// synced from the host `LoomView.runtime` so streaming updates never wipe user edits.
    public private(set) var preservedLoomState: [String: Value] = [:]
    /// Last known good compiled Loom document (prevents blank flashes on partial lines).
    public private(set) var lastValidResult: OpenUILoomCompileResult?
    /// Number of chunks pushed so far.
    public private(set) var chunkCount: Int = 0
    /// True once `finish()` has been called.
    public private(set) var isFinished: Bool = false

    public init(
        library: Library = OpenUILoomLibrary.standard,
        policy: OpenUILoomSandboxPolicy = .strictUntrusted,
        title: String = "OpenUI Loom Stream",
        minCompileIntervalMs: Double = 32.0
    ) {
        self.compiler = OpenUILoomCompiler(library: library, policy: policy)
        self.title = title
        self.minCompileIntervalMs = minCompileIntervalMs
        self.streamParser = library.stream()
        self.openUIStore = Store()
    }

    /// Full accumulated OpenUI Lang 1.0 source received so far.
    public var accumulatedSource: String { rawBuffer }

    /// Resets the session for a fresh stream.
    public func reset() {
        streamParser = compiler.library.stream()
        openUIStore = Store()
        rawBuffer = ""
        lastCompileTimestamp = nil
        hasPendingUncompiledInput = false
        preservedLoomState = [:]
        lastValidResult = nil
        chunkCount = 0
        isFinished = false
    }

    /// Records a live state slot value edited by the user in `LoomView` (e.g. typing in a
    /// `TextField`, toggling a `Switch`, or selecting a `Tabs` segment) so subsequent
    /// streaming recompiles preserve it verbatim.
    public func syncHostState(_ slotValues: [String: Value]) {
        for (slotName, value) in slotValues {
            preservedLoomState[slotName] = value
            if let logicalName = lastValidResult?.fieldSlotToName[slotName] {
                openUIStore.set(logicalName, Self.propValue(from: value))
            }
        }
    }

    /// Updates a single state slot directly (convenience for tests and host bindings).
    public func setHostState(slot: String, value: Value) {
        syncHostState([slot: value])
    }

    /// Appends a streaming chunk (1 character, 1 token, or multiple lines) and incrementally
    /// compiles a new Loom `Document` when outside the debounce window.
    @discardableResult
    public func push(_ chunk: String, now: Date = Date()) -> OpenUILoomStreamUpdate {
        guard !chunk.isEmpty else {
            return OpenUILoomStreamUpdate(
                compiled: nil,
                wasDebounced: false,
                isIncomplete: lastValidResult?.parseResult.meta.incomplete ?? false,
                chunkCount: chunkCount,
                transientError: nil
            )
        }

        chunkCount += 1
        rawBuffer.append(chunk)
        hasPendingUncompiledInput = true

        // Always advance OpenUILang.StreamParser so incremental statement commits stay O(chunk).
        let parseResult = streamParser.push(LangText(chunk))
        openUIStore.initialize(defaults: parseResult.stateDeclarations, persisted: openUIStore.snapshot)

        if let lastTime = lastCompileTimestamp, minCompileIntervalMs > 0 {
            let elapsedMs = now.timeIntervalSince(lastTime) * 1000.0
            if elapsedMs < minCompileIntervalMs {
                return OpenUILoomStreamUpdate(
                    compiled: nil,
                    wasDebounced: true,
                    isIncomplete: parseResult.meta.incomplete,
                    chunkCount: chunkCount,
                    transientError: nil
                )
            }
        }

        return compileSnapshot(parseResult: parseResult, now: now)
    }

    /// Flushes any debounced pending input without closing the stream.
    @discardableResult
    public func flushIfNeeded(now: Date = Date()) -> OpenUILoomStreamUpdate? {
        guard hasPendingUncompiledInput else { return nil }
        let parseResult = streamParser.set(LangText(rawBuffer))
        return compileSnapshot(parseResult: parseResult, now: now)
    }

    /// Marks the stream complete and compiles the final canonical Loom `Document`.
    @discardableResult
    public func finish(now: Date = Date()) -> OpenUILoomStreamUpdate {
        isFinished = true
        let finalParse = streamParser.finish()
        openUIStore.initialize(defaults: finalParse.stateDeclarations, persisted: openUIStore.snapshot)
        return compileSnapshot(parseResult: finalParse, now: now)
    }

    // MARK: - Private Helpers

    private func compileSnapshot(parseResult: ParseResult, now: Date) -> OpenUILoomStreamUpdate {
        do {
            let result = try compiler.compile(
                parseResult: parseResult,
                sourceBytes: rawBuffer.utf8.count,
                state: openUIStore.snapshot,
                title: title,
                startedAt: now
            )
            lastValidResult = result
            lastCompileTimestamp = now
            hasPendingUncompiledInput = false
            return OpenUILoomStreamUpdate(
                compiled: result,
                wasDebounced: false,
                isIncomplete: parseResult.meta.incomplete,
                chunkCount: chunkCount,
                transientError: nil
            )
        } catch {
            // Keep `lastValidResult` intact so incomplete/unclosed lines never cause flicker or blank UI.
            lastCompileTimestamp = now
            return OpenUILoomStreamUpdate(
                compiled: nil,
                wasDebounced: false,
                isIncomplete: parseResult.meta.incomplete,
                chunkCount: chunkCount,
                transientError: error.localizedDescription
            )
        }
    }

    private static func propValue(from loomValue: Value) -> PropValue {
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
            let pairs = rec.keys.compactMap { k -> (String, PropValue)? in
                guard let v = rec[k] else { return nil }
                return (k, propValue(from: v))
            }
            return .record(pairs)
        case .spans:
            return .string(loomValue.text)
        }
    }
}
