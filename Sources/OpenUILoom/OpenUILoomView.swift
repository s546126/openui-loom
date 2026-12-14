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
/// - Compiles all AI-generated UI at `LoomTrust.untrusted` with bounded node/memory caps.
/// - Preserves Loom `$` state slots (form inputs, toggles, sliders, active tabs), scroll
///   position, and active text-field focus across incremental streaming updates.
/// - Forwards `@ToAssistant`, `@OpenUrl`, `@Set`, `@Reset`, and `@Run` events via `onAction`.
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

    private let loomView: LoomView
    private var lastFieldIDs: [String] = []
    private var pendingFlushWorkItem: DispatchWorkItem?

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

        let placeholderDoc = Self.makePlaceholderDocument(policy: policy)
        var uiContext = LoomUIContext(theme: theme, localize: { $0 })
        uiContext.maximumElements = policy.maxComponentNodes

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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported; use init(frame:library:policy:theme:)")
    }

    /// Resets the view and streaming session back to an idle state.
    public func reset() {
        pendingFlushWorkItem?.cancel()
        pendingFlushWorkItem = nil
        session.reset()
        lastFieldIDs = []
        let placeholder = Self.makePlaceholderDocument(policy: policy)
        loomView.update(context: makeUIContext(), document: placeholder)
        loomView.updateNow(quietAppears: true)
        telemetry = .empty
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
            pendingFlushWorkItem?.cancel()
            pendingFlushWorkItem = nil
            applyStreamUpdate(update, isStreaming: true)
        }
    }

    /// Marks the active stream as complete and flushes the final compiled Loom document.
    public func finishStream() {
        pendingFlushWorkItem?.cancel()
        pendingFlushWorkItem = nil
        syncLiveStateFromLoom()
        let update = session.finish()
        applyStreamUpdate(update, isStreaming: false)
    }

    // MARK: - Private Streaming & Focus Preservation

    private func scheduleDeferredFlush() {
        guard pendingFlushWorkItem == nil else { return }
        let delaySec = max(0.016, session.minCompileIntervalMs / 1000.0)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingFlushWorkItem = nil
            self.syncLiveStateFromLoom()
            if let update = self.session.flushIfNeeded() {
                self.applyStreamUpdate(update, isStreaming: !self.session.isFinished)
            }
        }
        pendingFlushWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delaySec, execute: work)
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

        // 1. Capture scroll offset and currently focused text input ID before swapping the document.
        let savedScrollOffset = loomView.firstScroll()?.scrollOffset
        let savedFocusedID = detectFocusedFieldID()

        // 2. Swap in the newly compiled Loom document.
        //    `LoomView.update(context:document:)` automatically carries over all matching `state`
        //    slots (form values, toggles, sliders, active tabs) to the new `LoomRuntime`.
        loomView.update(context: makeUIContext(), document: compiled.document)
        loomView.updateNow(quietAppears: true)

        // 3. Restore scroll offset so streaming additions never jump the viewport.
        if let savedScrollOffset, let scroll = loomView.firstScroll() {
            let dx = savedScrollOffset.x - scroll.scrollOffset.x
            let dy = savedScrollOffset.y - scroll.scrollOffset.y
            if abs(dx) > 0.5 { loomView.scroll(scroll, byX: dx) }
            if abs(dy) > 0.5 { loomView.scroll(scroll, by: dy) }
        }

        // 4. Restore keyboard focus if the user was actively typing in an Input / TextArea / DatePicker.
        lastFieldIDs = extractFieldIDs(from: compiled.loomSource)
        if let savedFocusedID, loomView.element(id: savedFocusedID) != nil {
            _ = loomView.focusField(id: savedFocusedID)
        }

        // 5. Publish live telemetry including Loom runtime sandbox limit status.
        let runtimeExceeded = loomView.runtime.exceeded
        let status = OpenUILoomSandboxStatus(
            trust: policy.trust,
            sourceBytes: compiled.sandboxStatus.sourceBytes,
            emittedLoomBytes: compiled.sandboxStatus.emittedLoomBytes,
            componentCount: compiled.componentCount,
            stateSlotCount: compiled.stateSlotNames.count,
            runtimeLimitExceeded: runtimeExceeded
        )
        telemetry = OpenUILoomTelemetry(
            compileMilliseconds: compiled.compileMilliseconds,
            componentCount: compiled.componentCount,
            chunkCount: update.chunkCount,
            isStreaming: isStreaming,
            isIncomplete: update.isIncomplete,
            sandboxStatus: status,
            lastLoomSource: compiled.loomSource,
            warnings: compiled.warnings,
            lastError: runtimeExceeded
        )
        onTelemetry?(telemetry)
    }

    private func syncLiveStateFromLoom() {
        var snapshot: [String: Value] = [:]
        for slot in loomView.runtime.document.state {
            if let value = loomView.runtime.value(of: slot.name) {
                snapshot[slot.name] = value
            }
        }
        if !snapshot.isEmpty {
            session.syncHostState(snapshot)
        }
    }

    private func handleLoomEmit(eventName: String, args: [Value]) {
        syncLiveStateFromLoom()
        var snapshot: [String: Value] = [:]
        for slot in loomView.runtime.document.state {
            if let value = loomView.runtime.value(of: slot.name) {
                snapshot[slot.name] = value
            }
        }
        let mapping = session.lastValidResult?.fieldSlotToName ?? [:]
        if let action = OpenUILoomActionDecoder.decode(
            eventName: eventName,
            args: args,
            runtimeState: snapshot,
            fieldSlotToName: mapping
        ) {
            onAction?(action)
        }
    }

    private func detectFocusedFieldID() -> String? {
        guard let responder = window?.firstResponder as? NSView else { return nil }
        for fieldID in lastFieldIDs {
            guard let element = loomView.element(id: fieldID),
                  let native = loomView.nativeView(for: element) else { continue }
            if responder === native || responder.isDescendant(of: native) {
                return fieldID
            }
        }
        return nil
    }

    private func extractFieldIDs(from loomSource: String) -> [String] {
        // Matches `.id("input_...")`, `.id("textarea_...")`, `.id("date_...")`
        let pattern = #"\.id\("((?:input|textarea|date)_[^"]+)"\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = loomSource as NSString
        let matches = regex.matches(in: loomSource, range: NSRange(location: 0, length: ns.length))
        return matches.compactMap { match -> String? in
            guard match.numberOfRanges > 1 else { return nil }
            return ns.substring(with: match.range(at: 1))
        }
    }

    private func makeUIContext() -> LoomUIContext {
        var ctx = LoomUIContext(theme: theme, localize: { $0 })
        ctx.maximumElements = policy.maxComponentNodes
        return ctx
    }

    private static func makePlaceholderDocument(policy: OpenUILoomSandboxPolicy) -> Document {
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
            return try LoomCompiler.compile(placeholder, trust: policy.trust)
        } catch {
            return Document()
        }
    }
}
#endif
