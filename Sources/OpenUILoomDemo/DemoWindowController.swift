#if os(macOS)
import AppKit
import Foundation
import LoomUI
import OpenUILoom
import OpenUILoomCore

@MainActor
final class DemoWindowController: NSWindowController {
    private let openUILoomView: OpenUILoomView
    private let scenarioPopup = NSPopUpButton()
    private let speedPopup = NSPopUpButton()
    private let playPauseButton = NSButton(title: "Pause", target: nil, action: nil)
    private let restartButton = NSButton(title: "Restart", target: nil, action: nil)
    private let themeSegment = NSSegmentedControl(labels: ["Light", "Dark"], trackingMode: .selectOne, target: nil, action: nil)

    private let promptContainer = NSStackView()
    private let promptField = NSTextField()
    private let sendPromptButton = NSButton(title: "Stream LLM", target: nil, action: nil)

    private let inspectorTabs = NSSegmentedControl(labels: ["OpenUI Lang", "Compiled .loom", "Actions"], trackingMode: .selectOne, target: nil, action: nil)
    private let inspectorTextView = NSTextView()
    private let telemetryLabel = NSTextField(labelWithString: "Sandbox: .untrusted | Ready")

    private var streamTimer: Timer?
    private var pendingChunks: [String] = []
    private var chunkIndex: Int = 0
    private var isPaused: Bool = false
    private var actionLog: [String] = []
    private var lastLoomSource: String = ""
    private var openAIClient: OpenAIStreamClient?
    private var liveStreamGeneration: UInt64 = 0

    private let speeds: [(label: String, interval: TimeInterval, chunkSize: Int)] = [
        ("0.5x", 0.070, 12),
        ("1x", 0.035, 16),
        ("2x", 0.018, 22),
        ("4x", 0.010, 36),
        ("Instant", 0.0, 999_999),
    ]

    init() {
        self.openUILoomView = OpenUILoomView(
            frame: NSRect(x: 0, y: 0, width: 680, height: 760),
            policy: .strictUntrusted,
            theme: .light,
            debounceIntervalMs: 28.0
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1240, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "openui-loom — OpenUI Lang 1.0 → Telegram Loom (Core Animation + Metal)"
        window.minSize = NSSize(width: 920, height: 620)
        window.center()

        super.init(window: window)
        setupUI(in: window)
        wireCallbacks()
        startSelectedScenario()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func setupUI(in window: NSWindow) {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = root

        // Top control bar
        for demo in OpenUILoomDemoScript.all {
            scenarioPopup.addItem(withTitle: demo.title)
        }
        scenarioPopup.addItem(withTitle: "Live LLM (OpenAI API)")
        scenarioPopup.target = self
        scenarioPopup.action = #selector(scenarioChanged)

        for sp in speeds {
            speedPopup.addItem(withTitle: sp.label)
        }
        speedPopup.selectItem(at: 1) // 1x default
        speedPopup.target = self
        speedPopup.action = #selector(speedChanged)

        playPauseButton.bezelStyle = .rounded
        playPauseButton.target = self
        playPauseButton.action = #selector(togglePlayPause)

        restartButton.bezelStyle = .rounded
        restartButton.target = self
        restartButton.action = #selector(restartPlayback)

        themeSegment.selectedSegment = 0
        themeSegment.target = self
        themeSegment.action = #selector(themeChanged)

        let toolbar = NSStackView(views: [
            NSTextField(labelWithString: "Scenario:"),
            scenarioPopup,
            NSTextField(labelWithString: "Speed:"),
            speedPopup,
            playPauseButton,
            restartButton,
            NSView(),
            themeSegment,
        ])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 10
        toolbar.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 8, right: 14)
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        // Optional Live LLM prompt bar (shown when Live LLM selected)
        promptField.placeholderString = "Ask any OpenAI-compatible model to generate an interactive macOS UI (requires OPENAI_API_KEY)..."
        promptField.stringValue = "Build an interactive weekend trip planner for Kyoto with a budget slider, checklist switches, and a booking button"
        sendPromptButton.bezelStyle = .rounded
        sendPromptButton.target = self
        sendPromptButton.action = #selector(triggerLiveLLM)

        promptContainer.setViews([promptField, sendPromptButton], in: .leading)
        promptContainer.orientation = .horizontal
        promptContainer.spacing = 8
        promptContainer.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 8, right: 14)
        promptContainer.translatesAutoresizingMaskIntoConstraints = false
        promptContainer.isHidden = true

        // Split view: Left = LoomView, Right = Source / Compiled .loom / Actions
        let splitView = NSSplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.translatesAutoresizingMaskIntoConstraints = false

        let leftPane = NSView()
        openUILoomView.translatesAutoresizingMaskIntoConstraints = false
        leftPane.addSubview(openUILoomView)
        NSLayoutConstraint.activate([
            openUILoomView.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor),
            openUILoomView.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor),
            openUILoomView.topAnchor.constraint(equalTo: leftPane.topAnchor),
            openUILoomView.bottomAnchor.constraint(equalTo: leftPane.bottomAnchor),
        ])

        let rightPane = NSView()
        inspectorTabs.selectedSegment = 0
        inspectorTabs.target = self
        inspectorTabs.action = #selector(refreshInspector)
        inspectorTabs.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        inspectorTextView.isEditable = false
        inspectorTextView.isSelectable = true
        inspectorTextView.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        inspectorTextView.textContainerInset = NSSize(width: 8, height: 8)
        inspectorTextView.autoresizingMask = [.width]
        scroll.documentView = inspectorTextView

        rightPane.addSubview(inspectorTabs)
        rightPane.addSubview(scroll)
        NSLayoutConstraint.activate([
            inspectorTabs.topAnchor.constraint(equalTo: rightPane.topAnchor, constant: 8),
            inspectorTabs.centerXAnchor.constraint(equalTo: rightPane.centerXAnchor),
            scroll.topAnchor.constraint(equalTo: inspectorTabs.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: rightPane.bottomAnchor, constant: -8),
        ])

        splitView.addArrangedSubview(leftPane)
        splitView.addArrangedSubview(rightPane)
        splitView.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        splitView.setHoldingPriority(.defaultHigh, forSubviewAt: 1)

        // Bottom telemetry bar
        telemetryLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        telemetryLabel.textColor = .secondaryLabelColor
        telemetryLabel.translatesAutoresizingMaskIntoConstraints = false

        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(telemetryLabel)
        NSLayoutConstraint.activate([
            telemetryLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 14),
            telemetryLabel.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -14),
            telemetryLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            footer.heightAnchor.constraint(equalToConstant: 28),
        ])

        let mainStack = NSStackView(views: [toolbar, promptContainer, splitView, footer])
        mainStack.orientation = .vertical
        mainStack.spacing = 0
        mainStack.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(mainStack)
        NSLayoutConstraint.activate([
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            mainStack.topAnchor.constraint(equalTo: root.topAnchor),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            leftPane.widthAnchor.constraint(greaterThanOrEqualToConstant: 520),
            rightPane.widthAnchor.constraint(greaterThanOrEqualToConstant: 360),
        ])
    }

    private static func isSensitiveKey(_ key: String) -> Bool {
        let lowered = key.lowercased()
        return lowered.contains("password")
            || lowered.contains("secret")
            || lowered.contains("token")
    }

    private static func redactDictionary(_ values: [String: String]) -> [String: String] {
        var redacted: [String: String] = [:]
        redacted.reserveCapacity(values.count)
        for (key, value) in values {
            redacted[key] = isSensitiveKey(key) ? "[REDACTED]" : value
        }
        return redacted
    }

    private static func redactedSummary(for action: OpenUILoomAction) -> String {
        let sanitized: OpenUILoomAction
        switch action {
        case let .toAssistant(message, context, formValues):
            sanitized = .toAssistant(
                message: message,
                context: redactDictionary(context),
                formValues: redactDictionary(formValues)
            )
        case let .setState(name, value):
            sanitized = .setState(
                name: name,
                value: isSensitiveKey(name) ? "[REDACTED]" : value
            )
        case let .custom(name, payload):
            sanitized = .custom(
                name: name,
                payload: redactDictionary(payload)
            )
        case .openURL, .resetState, .run, .unsupported, .validationFailed:
            sanitized = action
        }
        return sanitized.summary
    }

    private func wireCallbacks() {
        openUILoomView.onAction = { [weak self] action in
            guard let self else { return }
            let timestamp = ISO8601DateFormatter().string(from: Date())
            let safeSummary = Self.redactedSummary(for: action)
            self.actionLog.append("[\(timestamp)] \(safeSummary)")
            if case let .openURL(urlString) = action,
               let url = OpenUILoomURLPolicy.validatedURL(
                   urlString,
                   allowMailto: self.openUILoomView.policy.allowsMailtoURLs
               ) {
                NSWorkspace.shared.open(url)
            }
            if self.inspectorTabs.selectedSegment == 2 {
                self.refreshInspector()
            } else {
                self.telemetryLabel.stringValue = "Action -> \(safeSummary)"
            }
        }

        openUILoomView.onTelemetry = { [weak self] t in
            guard let self else { return }
            self.lastLoomSource = t.lastLoomSource
            let stateText = t.isStreaming ? "Streaming..." : "Complete"
            let ms = String(format: "%.2f", t.compileMilliseconds)
            let exceeded = t.sandboxStatus.runtimeLimitExceeded.map { " | LIMIT: \($0)" } ?? ""
            self.telemetryLabel.stringValue =
                "Sandbox: .\(t.sandboxStatus.trustLevelName) | Compile: \(ms) ms | Components: \(t.componentCount) | Slots: \(t.sandboxStatus.stateSlotCount) | Chunks: \(t.chunkCount) | \(stateText)\(exceeded)"
            self.refreshInspector()
        }
    }

    @objc private func scenarioChanged() {
        let isLive = scenarioPopup.indexOfSelectedItem >= OpenUILoomDemoScript.all.count
        promptContainer.isHidden = !isLive
        if isLive {
            stopPlayback()
            openUILoomView.reset()
            if OpenAIStreamConfig.fromEnvironment() == nil {
                telemetryLabel.stringValue = "Set OPENAI_API_KEY (and optional OPENAI_BASE_URL / OPENAI_MODEL) to use Live LLM mode"
            } else {
                telemetryLabel.stringValue = "Live LLM ready — click 'Stream LLM' to generate OpenUI Lang in real time"
            }
        } else {
            startSelectedScenario()
        }
    }

    @objc private func speedChanged() {
        guard !isPaused, streamTimer != nil else { return }
        scheduleTimer()
    }

    @objc private func togglePlayPause() {
        isPaused.toggle()
        playPauseButton.title = isPaused ? "Resume" : "Pause"
        if isPaused {
            streamTimer?.invalidate()
            streamTimer = nil
        } else if chunkIndex < pendingChunks.count {
            scheduleTimer()
        }
    }

    @objc private func restartPlayback() {
        let isLive = scenarioPopup.indexOfSelectedItem >= OpenUILoomDemoScript.all.count
        if isLive {
            triggerLiveLLM()
        } else {
            startSelectedScenario()
        }
    }

    @objc private func themeChanged() {
        openUILoomView.theme = (themeSegment.selectedSegment == 1) ? .dark : .light
    }

    @objc private func refreshInspector() {
        switch inspectorTabs.selectedSegment {
        case 0:
            inspectorTextView.string = openUILoomView.session.accumulatedSource
        case 1:
            inspectorTextView.string = lastLoomSource
        default:
            inspectorTextView.string = actionLog.isEmpty
                ? "Interact with any Button, Form, Slider, or Tab on the left to inspect emitted OpenUILoomAction events."
                : actionLog.joined(separator: "\n")
        }
        inspectorTextView.scrollToEndOfDocument(nil)
    }

    @objc private func triggerLiveLLM() {
        stopPlayback()
        guard let config = OpenAIStreamConfig.fromEnvironment() else {
            let alert = NSAlert()
            alert.messageText = "OPENAI_API_KEY not set"
            alert.informativeText = "Launch OpenUILoomDemo with OPENAI_API_KEY (and optional OPENAI_BASE_URL / OPENAI_MODEL) to stream live from any OpenAI-compatible endpoint."
            alert.runModal()
            return
        }
        let prompt = promptField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }

        liveStreamGeneration &+= 1
        let gen = liveStreamGeneration

        openUILoomView.reset()
        let client = OpenAIStreamClient(config: config)
        self.openAIClient = client
        telemetryLabel.stringValue = "Connecting to \(config.model)..."
        client.stream(
            userPrompt: prompt,
            onChunk: { [weak self] chunk in
                guard let self, self.liveStreamGeneration == gen else { return }
                self.openUILoomView.push(chunk: chunk)
            },
            onComplete: { [weak self] error in
                guard let self, self.liveStreamGeneration == gen else { return }
                self.openUILoomView.finishStream()
                if let error {
                    self.telemetryLabel.stringValue = "LLM Stream Error: \(error.localizedDescription)"
                }
            }
        )
    }

    private func startSelectedScenario() {
        stopPlayback()
        let idx = max(0, min(scenarioPopup.indexOfSelectedItem, OpenUILoomDemoScript.all.count - 1))
        let demo = OpenUILoomDemoScript.all[idx]
        let speed = speeds[max(0, min(speedPopup.indexOfSelectedItem, speeds.count - 1))]

        openUILoomView.reset()
        isPaused = false
        playPauseButton.title = "Pause"

        if speed.interval == 0 {
            openUILoomView.render(openUISource: demo.openUISource)
            return
        }

        pendingChunks = demo.tokenChunks(chunkSize: speed.chunkSize)
        chunkIndex = 0
        scheduleTimer()
    }

    private func scheduleTimer() {
        streamTimer?.invalidate()
        let speed = speeds[max(0, min(speedPopup.indexOfSelectedItem, speeds.count - 1))]
        guard speed.interval > 0 else {
            while chunkIndex < pendingChunks.count {
                openUILoomView.push(chunk: pendingChunks[chunkIndex])
                chunkIndex += 1
            }
            openUILoomView.finishStream()
            return
        }
        streamTimer = Timer.scheduledTimer(withTimeInterval: speed.interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stepStream()
            }
        }
    }

    private func stepStream() {
        guard !isPaused else { return }
        if chunkIndex < pendingChunks.count {
            openUILoomView.push(chunk: pendingChunks[chunkIndex])
            chunkIndex += 1
        } else {
            streamTimer?.invalidate()
            streamTimer = nil
            openUILoomView.finishStream()
        }
    }

    private func stopPlayback() {
        liveStreamGeneration &+= 1
        streamTimer?.invalidate()
        streamTimer = nil
        openAIClient?.cancel()
        openAIClient = nil
    }
}
#endif
