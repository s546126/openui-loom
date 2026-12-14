# openui-loom

**Stream OpenUI Lang 1.0 directly into Telegram's native macOS UI engine ([Loom](https://github.com/TelegramMessenger/Loom)) — GPU-accelerated Core Animation & Metal rendering, zero WebViews, zero explicit `unsafe` Swift in first-party code, sandboxed at `.untrusted` trust.**

Built for **Burn The Chat** (OpenUI Buildathon — Renderer / Firestarter track).

---

## Screenshots & Demo

*Stage 2 Mac mini verification will populate light/dark PNG renders (via `loomc shot`) and the streaming demo GIF under `docs/shots/`.*

<!-- TODO(Stage 2 Mac mini): populate light/dark PNG screenshots (`tokyo_weekend`, `metrics_dashboard`, `interactive_form`) and demo GIF under `docs/shots/`:
- `docs/shots/demo.gif`
- `docs/shots/tokyo_weekend-light.png` / `docs/shots/tokyo_weekend-dark.png`
- `docs/shots/metrics_dashboard-light.png` / `docs/shots/metrics_dashboard-dark.png`
- `docs/shots/interactive_form-light.png` / `docs/shots/interactive_form-dark.png`
-->

## Highlights

- **Native macOS Rendering (No WebView, No Electron)**: Compiles OpenUI Lang 1.0 ASTs directly into Loom `.loom` documents rendered by `LoomUI` (Core Animation + Metal) with native AppKit text inputs, toggles, segmented controls, and interactive charts.
- **Flicker-Free Streaming with Live State Preservation**: `OpenUILoomStreamSession` handles incomplete/unclosed trailing lines during token-by-token LLM streaming, debounces incremental recompiles, and preserves user form input, sliders, checkboxes, and active tabs across every streamed frame via Loom `$` state slots (`LoomView.update(context:document:)`).
- **Defense-in-Depth Sandbox (`.untrusted` Trust)**: Every AI-generated UI document is compiled with `LoomTrust.untrusted` (blocking custom Metal shaders and non-public library calls), strict node/element/depth/memory ceilings (`OpenUILoomSandboxPolicy`), and safe SF Symbol / image-name sanitization (`LoomRuntimeLimits.isPlainImageName`).
- **Zero Explicit `unsafe` Swift (First-Party)**: Zero explicit `unsafe` Swift APIs (`Unsafe*`, `withUnsafe*`, `unsafeBitCast`, `Unmanaged`, `nonisolated(unsafe)`) in `openui-loom`'s first-party sources and tests (upstream dependencies excluded).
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

| Category | Count | Native Loom Mapping | Degraded / Sandboxed Fallback |
| :--- | :---: | :--- | :--- |
| **Layout** | 12 | `Stack`, `Row`, `Col`, `Column`, `Grid`, `Card`, `Tabs`, `TabItem`, `Accordion`, `AccordionItem`, `Divider`, `Spacer` | — |
| **Text & Display** | 12 | `Text`, `TextContent`, `Title`, `Caption`, `Label`, `Badge`, `Tag`, `Callout`, `Quote` | `Image` (SF Symbols / plain asset names native; remote URLs render as a sandboxed placeholder card), `Code` (monospaced selectable card without syntax highlighting), `Markdown` (block + inline rich mapping) |
| **Data & Charts** | 11 | `List`, `ListItem`, `BarChart`, `LineChart`, `AreaChart`, `PieChart`, `Metric`, `Progress`, `Sparkline`, `Chart` | `Table` (equal-width `VStack`/`HStack` grid) |
| **Forms & Actions** | 14 | `Form`, `FormControl`, `Input`, `TextArea`, `Switch`, `Slider`, `Button`, `Buttons`, `SegmentedControl` | `Select` / `SelectItem` (interactive pill `Wrap`), `RadioGroup` (custom circle rows), `DatePicker` (text input + calendar icon), `Checkbox` (mapped to `Toggle`) |

Charts (`BarChart`, `LineChart`, `AreaChart`, `PieChart`, `Sparkline`, `Chart`) compile directly to Loom's native GPU-accelerated `Chart(...)`, `ChartLegend(...)`, and `PieChart(...)` primitives. Actions support `@ToAssistant`, `@Set`, `@Reset`, `@Run`, and `@OpenUrl` (with `http`/`https`/`mailto` scheme allowlist).

## Quick Start (30 Seconds, Zero API Key)

### Requirements
- macOS 14+ (for `OpenUILoom`, `OpenUILoomDemo`, and `OpenUILoomUITests`; `OpenUILoomCore`, `openui-loom-cli`, and `OpenUILoomTests` are portable)
- Swift Package Manager (Swift 6.4+ required by upstream `OpenUILang`)

<!-- TODO(Stage 2 Mac mini): record exact verified macOS version, Xcode SDK version, and Swift toolchain output (`swift --version`). -->

### 1. Run the Native macOS Demo App (Offline Streaming Mode)

```bash
swift run OpenUILoomDemo
```

The demo window launches immediately with:
- **3 built-in streaming scripts** (no API key needed):
  1. **Tokyo Weekend** — Interactive itinerary cards, dining/transit callouts, and booking `@ToAssistant` actions.
  2. **Metrics Dashboard** — Native Loom `LineChart`, `BarChart`, `PieChart`, `Sparkline`, KPI metrics, and stateful `Tabs`.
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
    switch action {
    case let .toAssistant(message, context, formValues):
        print("To assistant:", message, context, formValues)
    case let .openURL(url):
        print("Open URL:", url)
    default:
        print(action.summary)
    }
}

// Feed token chunks directly from your LLM stream
loomView.push(chunk: tokenChunk)
loomView.finishStream()
```

## Testing & Verification

<!-- TODO(Stage 2 Mac mini): fill measured P50/P95 compile latency & test pass counts -->

### Test Suites

- **Official OpenUI 1.0 Conformance Fixtures (59 fixtures)**: Exercises the 59 official OpenUI Lang 1.0 conformance fixtures alongside `OpenUILangConformanceTests` (hoisting, expressions, `$state` declarations, bindings, actions, and `Library` schema validation).
- **Component Compilation** (`ComponentCompilationTests`): All 49 components compile end-to-end through `OpenUILoomCompiler` -> `LoomCompiler.compile(..., trust: .untrusted)`.
- **Streaming Resilience** (`StreamingResilienceTests`): Token-by-token chunking, unclosed strings/parens/brackets, debouncing, and all 3 demo scripts.
- **P0/P1 Security & State Regression Tests** (`SandboxSecurityTests`, `StateAndActionTests`): `.untrusted` shader rejection, element/node/depth/memory cap enforcement, image path traversal sanitization, strict URL allowlisting (`http`/`https`/`mailto`), stable `$` slot naming across partial -> final frames, secret-slot exclusion, and `@ToAssistant` payload decoding.
- **macOS UI & Integration Tests** (`OpenUILoomUITests`, macOS-only): Live `OpenUILoomView` focus & scroll preservation during streaming, native Loom chart rendering, and OpenAI-compatible SSE streaming integration.

### Mac mini Verification Commands

```bash
# 1. Run all unit, conformance, security, and macOS UI integration tests
swift test

# 2. Run macOS-only UI integration tests explicitly (focus, charts, SSE)
swift test --filter OpenUILoomUITests

# 3. Benchmark token-by-token streaming compilation (measure P50/P95 compile latency)
swift run openui-loom-cli bench-stream --chunk-size 16

# 4. Export demos and run Loom's loomc check, loomc test (--trust untrusted), and loomc shot (light + dark PNGs)
./scripts/verify-loomc.sh

# 5. Launch the native macOS demo app for interactive walkthrough & GIF capture
swift run OpenUILoomDemo
```

## 60-Second Demo Video Storyboard

| Time | Visual | Voiceover / Caption |
| :--- | :--- | :--- |
| **0:00–0:10** | Launch `swift run OpenUILoomDemo`. Show split window: native Core Animation / Metal UI materializing on the left, live OpenUI Lang 1.0 / `.loom` / Actions inspector on the right. | *"AI shouldn't be trapped in Markdown walls or heavy WebViews. `openui-loom` streams OpenUI Lang 1.0 straight into Telegram's native macOS Loom engine."* |
| **0:10–0:25** | Play **Tokyo Weekend** at `1x`. Cards, badges, callouts, and itinerary items stream smoothly; click **Confirm & Reserve Itinerary** and highlight the structured `@ToAssistant` event in the action log. | *"Every line compiles incrementally with zero flicker, and interactive buttons send structured actions right back to your assistant."* |
| **0:25–0:40** | Switch to **Metrics Dashboard**. Show native Loom `LineChart`, `BarChart`, `PieChart`, and `Sparkline`. Switch between **Overview / Breakdown / Regions & SLA** tabs while telemetry displays live compile latency and the `.untrusted` sandbox badge. | *"Native GPU-accelerated charts and stateful tabs — compiled incrementally inside Loom's `.untrusted` security sandbox."* |
| **0:40–0:52** | Switch to **Interactive Form** at `0.5x`. Type an email and toggle switches **while the form is still streaming below** — show typed text and toggles staying intact as new controls appear. | *"Because state lives in Loom `$` slots, users can fill out forms while the model is still streaming — zero lost focus, zero lost input."* |
| **0:52–1:00** | Terminal flash of `swift test` + `./scripts/verify-loomc.sh` passing (`loomc check`, `loomc test`, `loomc shot`) and GitHub repo card. | *"49 components, zero explicit `unsafe` first-party Swift, MIT licensed. Clone and run in 30 seconds."* |

## Pinned Upstream Revisions

- **OpenUI (`thesysdev/openui`)**: `d86e74b85c07b0fcf07363502954471493cf2c71`
- **Loom (`TelegramMessenger/Loom`)**: `992a6b318ec7c17c8c1a68c4b52f4710b2047d42`

## License

MIT — see [LICENSE](LICENSE).
