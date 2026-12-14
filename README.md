# openui-loom

**Stream OpenUI Lang 1.0 directly into Telegram's native macOS UI engine ([Loom](https://github.com/TelegramMessenger/Loom)) — GPU-accelerated Core Animation & Metal rendering, zero WebViews, zero `unsafe` Swift, sandboxed at `.untrusted` trust.**

Built for **Burn The Chat** (OpenUI Buildathon — Renderer / Firestarter track).

---

## Highlights

- **Native macOS Rendering (No WebView, No Electron)**: Compiles OpenUI Lang 1.0 ASTs directly into Loom `.loom` documents rendered by `LoomUI` (Core Animation + Metal) with native AppKit text inputs, toggles, pickers, and interactive charts.
- **Flicker-Free Streaming with Live State Preservation**: `OpenUILoomStreamSession` handles incomplete/unclosed trailing lines during token-by-token LLM streaming, debounces incremental recompiles, and preserves user form input, sliders, checkboxes, and active tabs across every streamed frame via Loom `$` state slots (`LoomView.update(context:document:)`).
- **Defense-in-Depth Sandbox (`.untrusted` Trust)**: Every AI-generated UI document is compiled with `LoomTrust.untrusted` (blocking custom Metal shaders and non-public library calls), strict node/element/depth/memory ceilings (`OpenUILoomSandboxPolicy`), and safe SF Symbol / image-name sanitization (`LoomRuntimeLimits.isPlainImageName`).
- **Zero `unsafe` Swift**: Follows Loom's strict zero-`unsafe` policy — zero `Unsafe*`, `withUnsafe*`, `unsafeBitCast`, `Unmanaged`, or `nonisolated(unsafe)` anywhere in the package.
- **30-Second Offline Demo + Live LLM Mode**: Ships with 3 rich offline streaming scripts (no API key required) plus an OpenAI-compatible SSE client (`OPENAI_BASE_URL` / `OPENAI_API_KEY` / `OPENAI_MODEL`) for real-time model streaming.

## Architecture

```
LLM Stream (SSE / Offline Replay)
        │  token chunks
        ▼
OpenUI Lang 1.0 (OpenUILang.StreamParser + Store)
        │  hoisted AST + reactive $state defaults
        ▼
OpenUILoomCompiler + LoomEmitter
        │  sanitized .loom source (49 components, stable slot names)
        ▼
LoomCompiler.compile(..., trust: .untrusted)
        │  verified LoomCore.Document (no shaders, bounded ops & memory)
        ▼
OpenUILoomView (LoomUI.LoomView — Core Animation + Metal)
        │  emit("openui_action", ...) -> onAction(OpenUILoomAction)
        ▼
Host macOS App (preserves $state slots, focus & scroll across updates)
```

## Component Coverage (49 Components & Aliases)

| Category | Count | Components |
| :--- | :---: | :--- |
| **Layout** | 12 | `Stack`, `Row`, `Col`, `Column`, `Grid`, `Card`, `Tabs`, `TabItem`, `Accordion`, `AccordionItem`, `Divider`, `Spacer` |
| **Text & Display** | 12 | `Text`, `TextContent`, `Title`, `Caption`, `Label`, `Markdown`, `Badge`, `Tag`, `Callout`, `Image`, `Code`, `Quote` |
| **Data & Charts** | 11 | `Table`, `List`, `ListItem`, `BarChart`, `LineChart`, `AreaChart`, `PieChart`, `Metric`, `Progress`, `Sparkline`, `Chart` |
| **Forms & Actions** | 14 | `Form`, `FormControl`, `Input`, `TextArea`, `Select`, `SelectItem`, `Checkbox`, `Switch`, `Slider`, `RadioGroup`, `DatePicker`, `Button`, `Buttons`, `SegmentedControl` |

Charts (`BarChart`, `LineChart`, `AreaChart`, `PieChart`, `Sparkline`, `Chart`) compile directly to Loom's native GPU-accelerated `Chart(...)`, `ChartLegend(...)`, and `PieChart(...)` primitives. Actions support `@ToAssistant`, `@Set`, `@Reset`, and `@OpenUrl` (with `http`/`https`/`mailto` scheme allowlist).

## Quick Start (30 Seconds, Zero API Key)

### Requirements
- macOS 14+ (verified against Swift 6.4 / Xcode 27.2 SDK)
- Swift Package Manager (Swift 6.4+ required by upstream `OpenUILang`)

### 1. Run the Native macOS Demo App (Offline Streaming Mode)

```bash
swift run OpenUILoomDemo
```

The demo window launches immediately with:
- **3 built-in streaming scripts** (no API key needed):
  1. **Tokyo Weekend** — Interactive itinerary cards, dining/transit callouts, and booking `@ToAssistant` actions.
  2. **Metrics Dashboard** — Native Loom `LineChart`, `BarChart`, `AreaChart`, `PieChart`, `Sparkline`, KPI metrics, and stateful `Tabs`.
  3. **Interactive Form** — Multi-section submission form (`Input`, `TextArea`, `Select`, `Checkbox`, `Switch`, `Slider`, `RadioGroup`, `DatePicker`) you can type into *while the UI is still streaming* without losing input or focus.
- **Playback speed selector** (`0.5x`, `1x`, `2x`, `4x`, `Instant`) + live **OpenUI Lang 1.0 source / Action Log** inspector.
- **Live Telemetry Bar**: Compile latency (ms), rendered component count, active `$` state slots, and `.untrusted` sandbox status.

### 2. Optional: Live LLM Streaming Mode

Switch the toolbar to **Live LLM** or set OpenAI-compatible environment variables before launching:

```bash
export OPENAI_BASE_URL="https://api.openai.com/v1"
export OPENAI_API_KEY="sk-..."
export OPENAI_MODEL="gpt-4o-mini"
swift run OpenUILoomDemo
```

### 3. Add `openui-loom` to Your Swift Package

```swift
dependencies: [
    .package(url: "https://github.com/<your-org>/openui-loom.git", from: "0.1.0"),
]
```

```swift
import OpenUILoom
import OpenUILoomCore

let loomView = OpenUILoomView(frame: bounds)
loomView.onAction = { action in
    // Handle @ToAssistant / @OpenUrl / custom actions
    print(action.kind, action.message ?? "", action.stateSnapshot)
}

// Feed token chunks directly from your LLM stream
loomView.pushChunk(tokenChunk)
loomView.finishStream()
```

## Testing & Verification

### Unit & Conformance Tests

```bash
swift test
```

Covers:
- **OpenUI Lang 1.0 Conformance** (`OpenUILangConformanceTests`): hoisting, expressions, `$state` declarations, bindings, actions, and `Library` schema validation.
- **Component Compilation** (`ComponentCompilationTests`): all 49 components compile end-to-end through `OpenUILoomCompiler` -> `LoomCompiler.compile(..., trust: .untrusted)`.
- **Streaming Resilience** (`StreamingResilienceTests`): token-by-token chunking, unclosed strings/parens/brackets, debouncing, and 3 demo scripts.
- **State Preservation & Action Dispatch** (`StateAndActionTests`): stable `$` slot naming across partial -> final frames, `@ToAssistant` payload decoding, and URL scheme filtering.
- **Sandbox Security** (`SandboxSecurityTests`): `.untrusted` shader rejection, element/node cap enforcement, and image path traversal sanitization.

### CLI & Loom `loomc` Verification (macOS)

```bash
# Benchmark token-by-token streaming compilation
swift run openui-loom-cli bench-stream --chunk-size 16

# Export demos and run Loom's loomc check, loomc test, and loomc shot (light + dark PNGs)
./scripts/verify-loomc.sh
```

## 60-Second Demo Video Storyboard

| Time | Visual | Voiceover / Caption |
| :--- | :--- | :--- |
| **0:00–0:10** | Launch `swift run OpenUILoomDemo`. Show split window: OpenUI Lang 1.0 streaming on the left, native Core Animation / Metal UI materializing on the right. | *"AI shouldn't be trapped in Markdown walls or heavy WebViews. `openui-loom` streams OpenUI Lang 1.0 straight into Telegram's native macOS Loom engine."* |
| **0:10–0:25** | Play **Tokyo Weekend** at `1x`. Cards, badges, callouts, and itinerary items stream smoothly; click **Book This Weekend** and highlight the structured `@ToAssistant` event in the action log. | *"Every line compiles incrementally with zero flicker, and interactive buttons send structured actions right back to your assistant."* |
| **0:25–0:40** | Switch to **Metrics Dashboard**. Show native Loom `LineChart`, `BarChart`, `PieChart`, and `Sparkline`. Switch between **Overview / Latency / Regions** tabs while telemetry displays `< 2 ms` compile time and `.untrusted` sandbox badge. | *"Native GPU-accelerated charts and stateful tabs — compiled in milliseconds inside Loom's `.untrusted` security sandbox."* |
| **0:40–0:52** | Switch to **Interactive Form** at `0.5x`. Type an email and toggle switches **while the form is still streaming below** — show typed text and toggles staying intact as new controls appear. | *"Because state lives in Loom `$` slots, users can fill out forms while the model is still streaming — zero lost focus, zero lost input."* |
| **0:52–1:00** | Terminal flash of `swift test` + `./scripts/verify-loomc.sh` passing (`loomc check`, `loomc test`, `loomc shot`) and GitHub repo card. | *"49 components, zero `unsafe` Swift, MIT licensed. Clone and run in 30 seconds."* |

## Upstream Versions Verified Against

- **OpenUI (`thesysdev/openui`)**: `d86e74b85c07b0fcf07363502954471493cf2c71`
- **Loom (`TelegramMessenger/Loom`)**: `992a6b318ec7c17c8c1a68c4b52f4710b2047d42`

## License

MIT — see [LICENSE](LICENSE).
