#if os(macOS)
import AppKit
import Foundation
import LoomCompiler
import LoomCore
import LoomUI
import OpenUILang
import OpenUILoomCore

/// Live telemetry emitted by `OpenUILoomView` after each streaming or one-shot render pass.
public struct OpenUILoomTelemetry: Sendable, Equatable {
    public let compileMilliseconds: Double
    public let componentCount: Int
    public let chunkCount: Int
    public let isStreaming: Bool
    public let isIncomplete: Bool
    public let sandboxStatus: OpenUILoomSandboxStatus
    public let lastLoomSource: String
    public let warnings: [String]
    public let lastError: String?

    public static let empty = OpenUILoomTelemetry(
        compileMilliseconds: 0,
        componentCount: 0,
        chunkCount: 0,
        isStreaming: false,
        isIncomplete: false,
        sandboxStatus: OpenUILoomSandboxStatus(
            trust: .untrusted,
            sourceBytes: 0,
            emittedLoomBytes: 0,
            componentCount: 0,
            stateSlotCount: 0
        ),
        lastLoomSource: "",
        warnings: [],
        lastError: nil
    )
}

/// Drop-in macOS `NSView` that streams OpenUI Lang 1.0 directly into Telegram's Loom
/// Core Animation / Metal engine under an explicit `.untrusted` security sandbox.
///
/// Key guarantees:
/// - Compiles and executes all AI-generated UI at `LoomTrust.untrusted` with bounded node/memory caps.
/// - Preserves Loom `$` state slots (form inputs, toggles, sliders, active tabs), scroll
///   position, and active text-field / IME composition across incremental streaming updates.
/// - Never exports or persists secret/password slot values.
/// - Executes OpenUI `ActionPlan` events (`@Set`, `@Reset`, `@ToAssistant`, `@OpenUrl`, `@Run`)
///   and forwards typed `OpenUILoomAction` events via `onAction`.
public final class OpenUILoomView: NSView {
    /// Callback invoked on the main thread whenever an interactive control emits an OpenUI action.
    public var onAction: ((OpenUILoomAction) -> Void)?
    /// Callback invoked on the main thread after each compile/render update with live telemetry.
    public var onTelemetry: ((OpenUILoomTelemetry) -> Void)?

    /// Active Loom visual theme (`.light` or `.dark`).
    public var theme: LoomTheme {
        didSet {
            loomView.replaceTheme(theme)
        }
    }

    /// Active security sandbox policy (defaults to `.strictUntrusted`).
    public let policy: OpenUILoomSandboxPolicy

    /// Most recent telemetry snapshot.
    public private(set) var telemetry: OpenUILoomTelemetry = .empty

    /// Underlying streaming session (exposed read-only for inspection).
    public let session: OpenUILoomStreamSession

    /// True when a compiled streaming update is deferred because the user is actively typing/composing in a field.
    public var hasDeferredFocusUpdate: Bool {
        deferredStreamUpdate != nil
    }

    /// Currently focused Loom text field identifier, if any.
    public var activeFocusedFieldID: String? {
        loomView.focusedFieldId
    }

    /// Live trust level reported directly by the underlying `LoomRuntime`.
    public var runtimeTrust: LoomTrust {
        loomView.runtime.trust
    }

    /// Reads the live value of a Loom runtime state slot (handy for inspection and UI tests).
    public func runtimeValue(of slot: String) -> Value? {
        loomView.runtime.value(of: slot)
    }

    /// Moves keyboard focus to a Loom text input element by ID.
    @discardableResult
    public func focusField(id: String) -> Bool {
        loomView.focusField(id: id)
    }

    private let loomView: LoomView
    private var pendingFlushTask: Task<Void, Never>?
    private var streamGeneration: UInt64 = 0
    private var deferredStreamUpdate: OpenUILoomStreamUpdate?
    private var previousChartSeriesIDs: [String: [String]] = [:]

    public init(
        frame: NSRect = .zero,
        library: Library = OpenUILoomLibrary.standard,
        policy: OpenUILoomSandboxPolicy = .strictUntrusted,
        theme: LoomTheme = .light,
        debounceIntervalMs: Double = 32.0
    ) {
        self.policy = policy
        self.theme = theme
        self.session = OpenUILoomStreamSession(
            library: library,
            policy: policy,
            minCompileIntervalMs: debounceIntervalMs
        )

        let placeholderDoc = Self.makeSafePlaceholderDocument(policy: policy)
        var uiContext = LoomUIContext(theme: theme, localize: { $0 })
        uiContext.maximumElements = policy.maximumLoomElements

        self.loomView = LoomView(
            document: placeholderDoc,
            context: uiContext,
            initialState: [:],
            frame: frame,
            trust: policy.trust
        )

        super.init(frame: frame)
        self.wantsLayer = true
        self.loomView.translatesAutoresizingMaskIntoConstraints = false
        self.addSubview(self.loomView)
        NSLayoutConstraint.activate([
            self.loomView.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            self.loomView.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            self.loomView.topAnchor.constraint(equalTo: self.topAnchor),
            self.loomView.bottomAnchor.constraint(equalTo: self.bottomAnchor),
        ])

        self.loomView.onEmit = { [weak self] eventName, args in
            self?.handleLoomEmit(eventName: eventName, args: args)
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleTextDidEndEditing(_:)),
            name: NSControl.textDidEndEditingNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleTextDidEndEditing(_:)),
            name: NSText.didEndEditingNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported; use init(frame:library:policy:theme:)")
    }

    /// Resets the view and streaming session back to an idle state.
    public func reset() {
        streamGeneration &+= 1
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        deferredStreamUpdate = nil
        previousChartSeriesIDs = [:]
        session.reset()
        let placeholder = Self.makeSafePlaceholderDocument(policy: policy)
        loomView.update(context: makeUIContext(), document: placeholder)
        loomView.updateNow(quietAppears: true)
        telemetry = Self.makeEmptyTelemetry(trust: loomView.runtime.trust)
        onTelemetry?(telemetry)
    }

    /// One-shot convenience method to render a complete OpenUI Lang 1.0 program immediately.
    public func render(openUISource: String) {
        reset()
        _ = session.push(openUISource)
        let finalUpdate = session.finish()
        applyStreamUpdate(finalUpdate, isStreaming: false)
    }

    /// Appends a streaming chunk (token, partial line, or multi-line slice) to the live render.
    public func push(chunk: String) {
        syncLiveStateFromLoom()
        let update = session.push(chunk)
        if update.wasDebounced {
            scheduleDeferredFlush()
        } else {
            pendingFlushTask?.cancel()
            pendingFlushTask = nil
            applyStreamUpdate(
                update,
                isStreaming: !session.isFinished && session.phase == .receiving
            )
        }
    }

    /// Marks the active stream as complete and flushes the final compiled Loom document.
    public func finishStream() {
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        let deferred = deferredStreamUpdate
        deferredStreamUpdate = nil
        syncLiveStateFromLoom()
        let update = session.finish()
        if update.compiled != nil {
            applyStreamUpdate(update, isStreaming: false)
        } else if let deferred {
            applyStreamUpdate(deferred, isStreaming: false)
            if let errorMessage = update.transientError {
                let prev = telemetry
                telemetry = OpenUILoomTelemetry(
                    compileMilliseconds: prev.compileMilliseconds,
                    componentCount: prev.componentCount,
                    chunkCount: update.chunkCount,
                    isStreaming: false,
                    isIncomplete: update.isIncomplete,
                    sandboxStatus: prev.sandboxStatus,
                    lastLoomSource: prev.lastLoomSource,
                    warnings: prev.warnings,
                    lastError: errorMessage
                )
                onTelemetry?(telemetry)
            }
        } else {
            applyStreamUpdate(update, isStreaming: false)
        }
    }

    /// Applies any deferred streaming update once keyboard focus has left all Loom text inputs.
    public func flushDeferredFocusUpdateIfNeeded() {
        guard loomView.focusedFieldId == nil, let deferred = deferredStreamUpdate else {
            return
        }
        deferredStreamUpdate = nil
        syncLiveStateFromLoom()
        let isCurrentlyStreaming = !session.isFinished && session.phase == .receiving
        if let flushed = session.flushIfNeeded(), flushed.compiled != nil {
            applyStreamUpdate(flushed, isStreaming: isCurrentlyStreaming)
        } else {
            applyStreamUpdate(deferred, isStreaming: isCurrentlyStreaming)
        }
    }

    /// Compiles the placeholder Loom document under `policy.trust`, guaranteeing a valid non-empty
    /// root `Document` (`Document(nodes: [Node(kind: .vstack)])`) even if compilation fails.
    public static func makeSafePlaceholderDocument(
        policy: OpenUILoomSandboxPolicy,
        compiler: (String, LoomTrust) throws -> Document = { try LoomCompiler.compile($0, trust: $1) }
    ) -> Document {
        let placeholder = """
        title "OpenUI Loom"
        VStack(spacing: 8, alignment: .center) {
            Spacer()
            Text("Ready for OpenUI Lang 1.0 Stream").font(.headline).color(.secondary)
            Text("Loom Core Animation + Metal · Sandbox: .untrusted").font(.caption).color(.muted)
            Spacer()
        }.fillWidth().fillHeight().background(.groupedBackground)
        """
        do {
            let compiled = try compiler(placeholder, policy.trust)
            if !compiled.nodes.isEmpty {
                return compiled
            }
        } catch {
            // Fall through to minimal guaranteed valid root document.
        }
        return Document(nodes: [Node(kind: .vstack)])
    }

    // MARK: - Private Streaming, Focus & Chart State Management

    @objc private func handleTextDidEndEditing(_ notification: Notification) {
        guard deferredStreamUpdate != nil else { return }
        if loomView.focusedFieldId == nil {
            flushDeferredFocusUpdateIfNeeded()
        } else {
            let gen = streamGeneration
            Task { @MainActor [weak self] in
                guard let self, self.streamGeneration == gen else { return }
                self.flushDeferredFocusUpdateIfNeeded()
            }
        }
    }

    private func scheduleDeferredFlush() {
        guard pendingFlushTask == nil else { return }
        let gen = streamGeneration
        let delayMs = max(16, Int(session.minCompileIntervalMs.rounded(.up)))
        pendingFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, !Task.isCancelled, self.streamGeneration == gen else { return }
            self.pendingFlushTask = nil
            self.syncLiveStateFromLoom()
            if let update = self.session.flushIfNeeded() {
                self.applyStreamUpdate(
                    update,
                    isStreaming: !self.session.isFinished && self.session.phase == .receiving
                )
            }
        }
    }

    private func applyStreamUpdate(_ update: OpenUILoomStreamUpdate, isStreaming: Bool) {
        guard let compiled = update.compiled else {
            // Preserve currently rendered LoomView on transient incomplete lines.
            let prev = telemetry
            telemetry = OpenUILoomTelemetry(
                compileMilliseconds: prev.compileMilliseconds,
                componentCount: prev.componentCount,
                chunkCount: update.chunkCount,
                isStreaming: isStreaming,
                isIncomplete: update.isIncomplete,
                sandboxStatus: prev.sandboxStatus,
                lastLoomSource: prev.lastLoomSource,
                warnings: prev.warnings,
                lastError: update.transientError
            )
            onTelemetry?(telemetry)
            return
        }

        // P1-1 / P1-9: Protect active typing and IME composition by deferring document swaps
        // while a Loom text input holds keyboard focus during active streaming.
        if isStreaming, loomView.focusedFieldId != nil {
            deferredStreamUpdate = update
            let prev = telemetry
            telemetry = OpenUILoomTelemetry(
                compileMilliseconds: prev.compileMilliseconds,
                componentCount: prev.componentCount,
                chunkCount: update.chunkCount,
                isStreaming: true,
                isIncomplete: update.isIncomplete,
                sandboxStatus: prev.sandboxStatus,
                lastLoomSource: prev.lastLoomSource,
                warnings: prev.warnings,
                lastError: update.transientError
            )
            onTelemetry?(telemetry)
            return
        }

        deferredStreamUpdate = nil
        applyCompiledDocument(
            compiled,
            chunkCount: update.chunkCount,
            isStreaming: isStreaming,
            isIncomplete: update.isIncomplete,
            additionalRuntimeMutations: [:]
        )
    }

    private func applyCompiledDocument(
        _ compiled: OpenUILoomCompileResult,
        chunkCount: Int,
        isStreaming: Bool,
        isIncomplete: Bool,
        additionalRuntimeMutations: [String: Value]
    ) {
        // 1. Capture scroll offset and currently focused text input ID before swapping the document.
        let savedScrollOffset = loomView.firstScroll()?.scrollOffset
        let savedFocusedID = loomView.focusedFieldId

        // 2. Swap in the newly compiled Loom document.
        //    `LoomView.update(context:document:)` automatically carries over matching non-secret
        //    `state` slots to the new `LoomRuntime`.
        loomView.update(context: makeUIContext(), document: compiled.document)

        // 3. P1-4: Refresh model-owned slots (e.g. chart data) from the new document's initial values,
        //    reconcile chart visibility series selections, and validate chart range bounds.
        refreshModelOwnedAndChartSlots(for: compiled)

        // 4. Apply any explicit host-side action plan state mutations over carried-over values.
        if !additionalRuntimeMutations.isEmpty {
            let secrets = activeSecretSlotNames()
            for (slotName, value) in additionalRuntimeMutations where !secrets.contains(slotName) {
                loomView.runtime.set(slotName, value)
            }
        }

        loomView.updateNow(quietAppears: true)

        // 5. Restore scroll offset so streaming additions never jump the viewport.
        if let savedScrollOffset, let scroll = loomView.firstScroll() {
            let dx = savedScrollOffset.x - scroll.scrollOffset.x
            let dy = savedScrollOffset.y - scroll.scrollOffset.y
            if abs(dx) > 0.5 { loomView.scroll(scroll, byX: dx) }
            if abs(dy) > 0.5 { loomView.scroll(scroll, by: dy) }
        }

        // 6. Restore keyboard focus if a text input was focused during a non-deferred swap.
        if let savedFocusedID, loomView.element(id: savedFocusedID) != nil {
            _ = loomView.focusField(id: savedFocusedID)
        }

        // 7. Publish live telemetry reporting real `loomView.runtime.trust` and runtime limit status.
        let runtimeExceeded = loomView.runtime.exceeded
        let status = OpenUILoomSandboxStatus(
            trust: loomView.runtime.trust,
            sourceBytes: compiled.sandboxStatus.sourceBytes,
            emittedLoomBytes: compiled.sandboxStatus.emittedLoomBytes,
            componentCount: compiled.componentCount,
            stateSlotCount: compiled.stateSlotNames.count,
            runtimeLimitExceeded: runtimeExceeded
        )
        telemetry = OpenUILoomTelemetry(
            compileMilliseconds: compiled.compileMilliseconds,
            componentCount: compiled.componentCount,
            chunkCount: chunkCount,
            isStreaming: isStreaming,
            isIncomplete: isIncomplete,
            sandboxStatus: status,
            lastLoomSource: compiled.loomSource,
            warnings: compiled.warnings,
            lastError: runtimeExceeded
        )
        onTelemetry?(telemetry)
    }

    private func refreshModelOwnedAndChartSlots(for compiled: OpenUILoomCompileResult) {
        for slotName in compiled.modelOwnedSlotNames {
            if let idx = compiled.document.slot(named: slotName), idx < compiled.document.state.count {
                loomView.runtime.set(slotName, compiled.document.state[idx].initial)
            }
        }

        for (visSlot, newSeriesIDs) in compiled.chartVisibleSlots {
            let previousIDs = Set(previousChartSeriesIDs[visSlot] ?? [])
            let currentVisible: Set<String>
            if let list = loomView.runtime.value(of: visSlot)?.asList {
                currentVisible = Set(list.compactMap(\.asString))
            } else {
                currentVisible = Set(newSeriesIDs)
            }

            var reconciled: [String] = []
            reconciled.reserveCapacity(newSeriesIDs.count)
            for seriesID in newSeriesIDs {
                if previousIDs.contains(seriesID) {
                    if currentVisible.contains(seriesID) {
                        reconciled.append(seriesID)
                    }
                } else {
                    reconciled.append(seriesID)
                }
            }
            loomView.runtime.set(visSlot, .list(reconciled.map { .string($0) }))
        }
        previousChartSeriesIDs = compiled.chartVisibleSlots

        for rangeSlot in compiled.chartRangeSlots {
            var isValidRange = false
            if let list = loomView.runtime.value(of: rangeSlot)?.asList,
               list.count == 2,
               let lo = Self.finiteNumericDouble(list[0]),
               let hi = Self.finiteNumericDouble(list[1]),
               lo >= 0.0,
               lo < hi,
               hi <= 1.0 {
                isValidRange = true
            }
            if !isValidRange {
                loomView.runtime.set(rangeSlot, .list([.double(0.0), .double(1.0)]))
            }
        }
    }

    private func activeSecretSlotNames() -> Set<String> {
        var secrets = loomView.runtime.secretSlotNames
        if let validSecrets = session.lastValidResult?.secretSlotNames {
            secrets.formUnion(validSecrets)
        }
        if let previewSecrets = session.lastPreviewResult?.secretSlotNames {
            secrets.formUnion(previewSecrets)
        }
        return secrets
    }

    private func syncLiveStateFromLoom() {
        let secrets = activeSecretSlotNames()
        var excluded = secrets
        if let modelOwned = session.lastValidResult?.modelOwnedSlotNames {
            excluded.formUnion(modelOwned)
        }
        if let previewModelOwned = session.lastPreviewResult?.modelOwnedSlotNames {
            excluded.formUnion(previewModelOwned)
        }

        var snapshot: [String: Value] = [:]
        for slot in loomView.runtime.document.state {
            guard !excluded.contains(slot.name) else { continue }
            if let value = loomView.runtime.value(of: slot.name) {
                snapshot[slot.name] = value
            }
        }
        if !snapshot.isEmpty || !secrets.isEmpty {
            session.syncHostState(snapshot, secretSlotNames: secrets)
        }
    }

    private func handleLoomEmit(eventName: String, args: [Value]) {
        syncLiveStateFromLoom()
        let secrets = activeSecretSlotNames()
        var snapshot: [String: Value] = [:]
        for slot in loomView.runtime.document.state {
            guard !secrets.contains(slot.name) else { continue }
            if let value = loomView.runtime.value(of: slot.name) {
                snapshot[slot.name] = value
            }
        }

        // P1-6: Execute host-side OpenUI ActionPlans emitted by interactive controls.
        if eventName == OpenUILoomActionDecoder.actionEventName,
           args.first?.asString == "action_plan",
           args.count > 1,
           let planID = args[1].asString {
            let exec = session.executeActionPlan(
                id: planID,
                runtimeState: snapshot,
                secretSlotNames: secrets
            )
            if exec.didMutateState {
                if let recompiled = exec.recompiled {
                    applyCompiledDocument(
                        recompiled,
                        chunkCount: session.chunkCount,
                        isStreaming: !session.isFinished && session.phase == .receiving,
                        isIncomplete: recompiled.parseResult.meta.incomplete,
                        additionalRuntimeMutations: exec.mutatedSlots
                    )
                } else {
                    for (slotName, val) in exec.mutatedSlots where !secrets.contains(slotName) {
                        loomView.runtime.set(slotName, val)
                    }
                    loomView.updateNow(quietAppears: true)
                }
            }
            for action in exec.actions {
                onAction?(action)
            }
            return
        }

        let mapping = session.lastValidResult?.fieldSlotToName ?? [:]
        let allowedFormSlots = Set(mapping.keys).subtracting(secrets)
        let isCurrentlyStreaming = !session.isFinished && session.phase == .receiving
        if let action = OpenUILoomActionDecoder.decode(
            eventName: eventName,
            args: args,
            runtimeState: snapshot,
            fieldSlotToName: mapping,
            excludedSecretSlots: secrets,
            allowedFormSlots: allowedFormSlots,
            isStreaming: isCurrentlyStreaming,
            allowMailto: policy.allowsMailtoURLs
        ) {
            onAction?(action)
        }
    }

    private func makeUIContext() -> LoomUIContext {
        var ctx = LoomUIContext(theme: theme, localize: { $0 })
        ctx.maximumElements = policy.maximumLoomElements
        return ctx
    }

    private static func finiteNumericDouble(_ value: Value) -> Double? {
        switch value {
        case let .double(d):
            return d.isFinite ? d : nil
        case let .int(i):
            return Double(i)
        default:
            return nil
        }
    }

    private static func makeEmptyTelemetry(trust: LoomTrust) -> OpenUILoomTelemetry {
        OpenUILoomTelemetry(
            compileMilliseconds: 0,
            componentCount: 0,
            chunkCount: 0,
            isStreaming: false,
            isIncomplete: false,
            sandboxStatus: OpenUILoomSandboxStatus(
                trust: trust,
                sourceBytes: 0,
                emittedLoomBytes: 0,
                componentCount: 0,
                stateSlotCount: 0
            ),
            lastLoomSource: "",
            warnings: [],
            lastError: nil
        )
    }
}
#endif
