# openui-loom

**OpenUI Lang 1.0 → Telegram's native macOS UI engine ([Loom](https://github.com/TelegramMessenger/Loom)), streamed token by token.**
GPU-composited Core Animation + Metal rendering. No WebView, no Electron, no explicit `unsafe` Swift. Every AI-generated document runs inside Loom's `.untrusted` sandbox, and users can type into a form while the model is still streaming it.

[![Platform](https://img.shields.io/badge/macOS-14%2B-black)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-6.4-F05138)](#requirements)
[![OpenUI 1.0 fixtures](https://img.shields.io/badge/OpenUI%201.0%20fixtures-59%2F59-2481cc)](#spec-coverage)
[![Components](https://img.shields.io/badge/components-55-34C759)](#component-coverage-55-components--aliases)
[![Sandbox](https://img.shields.io/badge/Loom%20trust-.untrusted-AF52DE)](#the-code-sandbox-and-safety)
[![License](https://img.shields.io/badge/license-MIT-lightgrey)](LICENSE)

Built for **Burn The Chat** (OpenUI Buildathon, Renderer / Firestarter track).

## 30-second tour

| Judging axis | What openui-loom does | Where to look |
| :--- | :--- | :--- |
| **Spec coverage** | All **59/59** official OpenUI Lang 1.0 conformance fixtures run end to end (parse → emit → `LoomCompiler.compile(trust: .untrusted)`). 55 components, including the reference-library vocabulary (`Icon`, `Link`, `Photo`, `Box`, `Field`, `IconButton`). Spec §5.4 **validation rules** render native inline errors and gate `@ToAssistant`. Spec §6.3 one-action shorthand, default button action, `@Set` / `@Reset` / `@OpenUrl`, form scoping, pristine-aware state. | [`Sources/OpenUILoomCore/LoomEmitter.swift`](Sources/OpenUILoomCore/LoomEmitter.swift), [`Tests/OpenUILoomTests/OpenUIConformanceFixturesTests.swift`](Tests/OpenUILoomTests/OpenUIConformanceFixturesTests.swift) |
| **Streaming quality** | Incremental `StreamParser` → `.loom` recompile per chunk with debounce, unclosed string/bracket tolerance, prose + ```` ```openui ```` fence extraction, CRLF, and **byte-for-byte equality with the batch parse** at stream end. User edits (typing, toggles, sliders, tabs) survive every frame via Loom `$` state slots; keyboard focus and IME composition are protected while a text field is active. | [`Sources/OpenUILoomCore/OpenUILoomStreamSession.swift`](Sources/OpenUILoomCore/OpenUILoomStreamSession.swift), [`Sources/OpenUILoom/OpenUILoomView.swift`](Sources/OpenUILoom/OpenUILoomView.swift), [`Tests/OpenUILoomTests/StreamingResilienceTests.swift`](Tests/OpenUILoomTests/StreamingResilienceTests.swift) |
| **The code** | Zero explicit `unsafe` Swift in first-party sources and tests. Trust level is a read-only `.untrusted` constant, not a setting. Hard caps on bytes, nodes, depth, slots, chart points, table cells and action steps before Loom runs a single frame. One shared URL policy: absolute `http` / `https` only, no embedded credentials; `mailto` only when the host opts in. Every first-party target builds in Swift 6 language mode. Portable core: the compiler, CLI and portable unit tests build and pass on **Linux** too. | [`Sources/OpenUILoomCore/OpenUILoomSandbox.swift`](Sources/OpenUILoomCore/OpenUILoomSandbox.swift), [`Tests/OpenUILoomTests/SandboxSecurityTests.swift`](Tests/OpenUILoomTests/SandboxSecurityTests.swift) |

## Quick start (zero API key)

### Requirements
- macOS 14+ for the renderer (`OpenUILoom`), the demo app and the UI tests.
- Swift 6.4+ (required by upstream `OpenUILang`). All first-party targets use Swift 6 language mode (`.swiftLanguageMode(.v6)`) with no `@preconcurrency` / `@unchecked Sendable` escapes.
- macOS builds compile Loom's `LoomUI` Metal shader, so Xcode's Metal Toolchain component must be installed (`xcodebuild -downloadComponent MetalToolchain`). `OpenUILoomCore`, `openui-loom-cli` and `OpenUILoomTests` also build on Linux with the same toolchain.

### 1. Run the native macOS demo

```bash
git clone https://github.com/s546126/openui-loom.git
cd openui-loom
swift run OpenUILoomDemo
```

The window opens with three offline streaming scripts (no network, no key):

1. **Tokyo Weekend**: itinerary cards, badges, Markdown, accordion, slider and a `@ToAssistant` booking action.
2. **Metrics Dashboard**: native Loom `LineChart` / `BarChart` / `PieChart` / `Sparkline` with range scrubber, legend pills and stateful tabs.
3. **Interactive Form**: type into inputs, flip switches and move sliders **while the form is still streaming**. Nothing you entered is lost.

Toolbar: playback speed (`0.5x` … `Instant`), light / dark theme, and a live inspector showing the OpenUI source, the compiled `.loom` document and the action log. The telemetry bar reports compile latency, component count, state slots and the live `.untrusted` sandbox status.

### 2. Compile a program from the command line (macOS or Linux)

```bash
swift run openui-loom-cli compile examples/validated_form.oui        # prints the generated .loom source
swift run openui-loom-cli compile examples/hello.oui --out hello.loom
swift run openui-loom-cli bench-stream --chunk-size 16              # P50 / P95 per-chunk compile latency
swift test                                                          # 46 portable tests (+4 macOS UI tests on a Mac)
```

### 3. Optional: stream from a live model

Any OpenAI-compatible `/chat/completions` endpoint works:

```bash
export OPENAI_BASE_URL="https://api.openai.com/v1"
export OPENAI_API_KEY="sk-..."
export OPENAI_MODEL="gpt-4o-mini"
swift run OpenUILoomDemo      # pick "Live LLM (OpenAI API)" in the Scenario menu
```

### 4. Embed in your own app

```swift
import OpenUILoom
import OpenUILoomCore

let loomView = OpenUILoomView(frame: bounds)   // policy defaults to .strictUntrusted
loomView.onAction = { action in
    switch action {
    case let .toAssistant(message, context, formValues):
        print("To assistant:", message, context, formValues)
    case let .openURL(url):
        print("Open URL:", url)                  // already allowlisted (http / https; mailto only if the host opted in)
    case let .validationFailed(message, errors):
        print("Blocked \(message):", errors)     // spec §5.4 rules failed; inline errors are already shown
    default:
        print(action.summary)
    }
}

// Feed chunks straight from your LLM stream, then close the stream.
loomView.push(chunk: tokenChunk)
loomView.finishStream()

// Or render a complete program in one call.
loomView.render(openUISource: program)
```

`OpenUILoomView.push(chunk:)`, `finishStream()`, `render(openUISource:)`, `reset()`, `onAction` and `onTelemetry` are the whole host surface. Headless hosts can drive `OpenUILoomStreamSession` and `OpenUILoomCompiler` directly without AppKit.

## Screenshots (real Loom renders, `.untrusted` sandbox)

Rendered headlessly on macOS with `loomc shot --trust untrusted --all` (default `1440×1720` and compact `880×1560` variants live under [`docs/shots/`](docs/shots/)).

| Demo | Light | Dark |
| :--- | :---: | :---: |
| **Tokyo Weekend** | ![Tokyo Weekend Light](docs/shots/tokyo_weekend-default.png) | ![Tokyo Weekend Dark](docs/shots/tokyo_weekend-default-dark.png) |
| **Metrics Dashboard** | ![Metrics Dashboard Light](docs/shots/metrics_dashboard-default.png) | ![Metrics Dashboard Dark](docs/shots/metrics_dashboard-default-dark.png) |
| **Interactive Form** | ![Interactive Form Light](docs/shots/interactive_form-default.png) | ![Interactive Form Dark](docs/shots/interactive_form-default-dark.png) |

## Architecture

```
LLM stream (SSE) or offline replay
        │  token chunks (prose + ```openui fences welcome)
        ▼
OpenUILang.StreamParser + Store            incremental statements, hoisting, pristine-aware $state
        │  ParseResult + effective state
        ▼
OpenUILoomCompiler → LoomEmitter           55 components → sanitized .loom source, deterministic slot names
        │  byte / node / depth / slot caps enforced here
        ▼
LoomCompiler.compile(trust: .untrusted)    verified LoomCore.Document: no shaders, bounded work & memory
        │
        ▼
OpenUILoomView (LoomUI.LoomView)           Core Animation + Metal; carries $ slots, scroll & focus across frames
        │  emit("openui_action", "action_plan", id)
        ▼
OpenUILoomStreamSession.executeActionPlan  validation rules → @Set / @Reset → @ToAssistant / @OpenUrl → onAction
```

Package layout: `OpenUILoomCore` (pure Swift, portable), `OpenUILoom` (macOS renderer), `openui-loom-cli` (compile / export / bench), `OpenUILoomDemo` (macOS app), `OpenUILoomTests` (portable), `OpenUILoomUITests` (macOS).

## Spec coverage

| OpenUI Lang 1.0 section | Status |
| :--- | :--- |
| §1 Grammar, fences, comments, multi-line ternaries | Upstream `OpenUILang` parser (pinned revision), exercised by all `grammar/` fixtures |
| §2.2 Entry resolution, library-root fallback with non-fatal `no-root` | Supported; a missing entry **while streaming is not an error** |
| §2.3 Hoisting, unresolved references, orphans | Supported; unresolved children are left out, never rendered as placeholders |
| §3 Evaluation, operators, built-ins (`@Count`, `@Filter`, `@Sort`, …) | Upstream evaluator; results flow into Loom literals |
| §4 Streaming (completion, pending tail, no placeholders, stream end = batch parse) | Supported and regression-tested at 1-char granularity, including prose + fence wrappers and CRLF |
| §5.1 State store, pristine defaults, late declarations | Supported; user edits are never overwritten by a later default |
| §5.2 Two-way `$binding` props | `Input`, `TextArea`, `Select`, `Checkbox`, `Switch`, `Slider`, `RadioGroup`, `DatePicker`, `SegmentedControl`, `Tabs.activeIndex` |
| §5.3 Form scoping, page-level fields | Nested `Form` names produce collision-free scoped slots |
| §5.4 Validation rules (`required`, `email`, `url`, `numeric`, `min`, `max`, `minLength`, `maxLength`, `pattern`) | **Supported**: first failing message renders under the control, `@ToAssistant` is blocked until every field passes |
| §6.3 Actions: `Action([...])`, bare single action, default button action, `@Set`, `@Reset`, `@ToAssistant` context + form state, `@OpenUrl` | Supported; every `@ToAssistant` carries the current form values |
| §6.1 / §6.2 / `@Run` Queries, mutations, tool resolution | **Intentionally not executed**: no tool runtime inside the sandbox; `@Run` is reported as `.unsupported` |
| §8 Drop-and-render error recovery | Upstream; errors surface as diagnostics, the last good document stays on screen |

Conformance fixtures: 59/59 pass (58 exact, 1 documented upstream Swift `OpenUILang` deviation on `actions/011-action-list-is-data`, which reports `type-mismatch` for an action list used as data).

## Component coverage (55 components & aliases)

| Category | Count | Native Loom mapping | Degraded / sandboxed fallback |
| :--- | :---: | :--- | :--- |
| **Layout** | 13 | `Stack`, `Row`, `Col`, `Column`, `Grid`, `Card`, `Box`, `Tabs`, `TabItem`, `Accordion`, `AccordionItem`, `Divider`, `Spacer` | — |
| **Text & Display** | 15 | `Text`, `TextContent`, `Title`, `Caption`, `Label`, `Badge`, `Tag`, `Callout`, `Quote`, `Icon`, `Link` | `Image` / `Photo` (SF Symbols and plain asset names render natively; remote URLs become a sandboxed placeholder card with zero network I/O), `Code` (monospaced selectable card), `Markdown` (block + inline rich mapping) |
| **Data & Charts** | 11 | `List`, `ListItem`, `BarChart`, `LineChart`, `AreaChart`, `PieChart`, `Metric`, `Progress`, `Sparkline`, `Chart` | `Table` (equal-width `VStack` / `HStack` grid) |
| **Forms & Actions** | 16 | `Form`, `FormControl`, `Field`, `Input`, `TextArea`, `Switch`, `Slider`, `Button`, `IconButton`, `Buttons`, `SegmentedControl` | `Select` / `SelectItem` (interactive pill `Wrap`), `RadioGroup` (custom circle rows), `DatePicker` (text input + calendar icon), `Checkbox` (mapped to `Toggle`) |

Charts compile to Loom's GPU-accelerated `Chart(...)`, `ChartPreview(...)`, `ChartLegend(...)` and `PieChart(...)` primitives, with model-owned data slots refreshed on every stream frame while user-owned series visibility and range selections are preserved. Text supports `variant`, `color` and `align`; buttons support `variant` and `disabled`.

## Streaming quality

- **Every chunk is a valid frame.** Unclosed strings and brackets are closed implicitly for the preview; the final document is committed only when the program is complete, resolved and error-free.
- **Stream end equals batch.** `StreamingResilienceTests` streams every demo and a prose-wrapped ```` ```openui ```` reply at 1-character and 7-character granularity and asserts the resulting `.loom` source is identical to the one-shot compile.
- **State survives.** Form values, toggles, sliders, tabs and accordions live in deterministic Loom `$` slots (`oui_s_<name>`, `oui_f_<form>_<field>`). A late or corrected default never overwrites a user edit (spec §4.6 / §5.1), and a test edits fields at every chunk boundary of the interactive form to prove it.
- **Focus and IME are protected.** While a Loom text field has keyboard focus during streaming, `OpenUILoomView` defers the document swap and applies it when the field blurs or the stream finishes. Non-text controls keep updating live. Scroll offset is restored after each swap.
- **Debounce without staleness.** Rapid chunks are coalesced (default 32 ms); the cached `ParseResult` is flushed, not re-parsed, so nothing is dropped.
- **Lifecycle guards.** `cancel()` / `reset()` bump a generation counter so stale async callbacks (including in-flight SSE) are ignored.

## The code: sandbox and safety

- `OpenUILoomSandboxPolicy.trust` is a read-only computed property pinned to `.untrusted`; there is no API to raise it. The live `LoomRuntime.trust` is reported in telemetry on every frame.
- `.untrusted` blocks custom Metal `shader` blocks, named SVG file access and non-public library functions at compile time.
- Caps enforced before compilation: source bytes, emitted bytes, component nodes, nesting depth, state slots, collection items, chart series and points, table cells, select options, action steps.
- `@OpenUrl`, `Link`, Markdown links and host-executed action plans pass through one URL policy: absolute `http` / `https` only; control characters, embedded credentials (`https://trusted@evil.example`) and protocol-relative URLs are rejected. `mailto` is accepted only when the host opts in with `OpenUILoomSandboxPolicy(allowsMailtoURLs: true)`. Everything else is reported as `blocked_url`.
- Secret inputs (`type: "password"`, `"secret"`, `"otp"`, `"pin"`) never bind to a state slot, are never exported with form values and never carry validation rules.
- Zero explicit `unsafe` Swift (`Unsafe*`, `withUnsafe*`, `unsafeBitCast`, `Unmanaged`, `nonisolated(unsafe)`) in `Sources/` and `Tests/`; concurrency uses `Sendable` value types, `@MainActor` hosts and `OSAllocatedUnfairLock` / `Mutex`.

## Testing & verification

| Environment | Command | Result |
| :--- | :--- | :--- |
| Linux, Debian 13, Swift 6.4.3, `main` @ `f1110fe` | `swift build --build-tests` | PASS, 0 first-party warnings |
| Linux, Debian 13, Swift 6.4.3, `main` @ `f1110fe` | `swift test` (portable `OpenUILoomTests`) | **42 / 42 PASS** |
| Linux, Debian 13, Swift 6.4.3, `main` @ `f1110fe` | `swift run openui-loom-cli compile examples/*.oui` | PASS, 0 OpenUI errors, 0 Loom warnings |
| Apple Silicon Mac mini (Apple M6, macOS 27.0.1, Xcode 27.3, Swift 6.4.4), Swift 6 language mode | `swift build`, `swift build -c release` | PASS, 0 errors, 0 first-party warnings |
| Apple Silicon Mac mini, Swift 6 language mode | `swift test` | **50 / 50 PASS** (46 portable `OpenUILoomTests` + 4 `OpenUILoomUITests`: focus protection, chart state refresh, SSE cancellation isolation, safe placeholder) |
| Apple Silicon Mac mini | `./scripts/verify-loomc.sh` | PASS: `loomc check` (0 errors, 0 warnings), `loomc test` (3/3, button events asserted with exact `args:`) and `loomc shot --all` (15 PNGs) at `--trust untrusted` |

### Streaming compile latency (`bench-stream`, Mac mini, `main` @ `3ce2518`)

`chunkSize = 16`, `trust = .untrusted`, `debounce = 0 ms`, full parse + emit + `LoomCompiler.compile` per chunk:

| Demo | Chunks / frames | Components / slots | Release P50 / P95 | Debug P50 / P95 |
| :--- | :---: | :---: | :---: | :---: |
| `tokyo_weekend` | 162 / 160 | 30 / 4 | **0.14 ms / 0.26 ms** | 1.91 ms / 3.29 ms |
| `metrics_dashboard` | 149 / 148 | 22 / 9 | **0.14 ms / 0.27 ms** | 1.63 ms / 3.58 ms |
| `interactive_form` | 167 / 155 | 25 / 9 | **0.10 ms / 0.20 ms** | 1.25 ms / 2.60 ms |

At 60 Hz one frame is 16.67 ms; release P95 compile latency is more than 60× under budget.

### Test suites

- **Official conformance fixtures** (`OpenUIConformanceFixturesTests`): all 59 OpenUI Lang 1.0 fixtures, streamed and batch, compiled under `.strictUntrusted`.
- **Component compilation** (`ComponentCompilationTests`): every one of the 55 components, the reference-library vocabulary, `align` / `disabled`, Markdown blocks, chart data fidelity and nesting limits.
- **Streaming resilience** (`StreamingResilienceTests`): token-by-token chunking, unclosed literals, prose + fence wrappers, CRLF, debounce + cached flush, cancel / reset, edits at every chunk boundary.
- **State & actions** (`StateAndActionTests`): pristine-aware slot preservation, Unicode and cross-form slot names, runtime `@Set` / `@Reset`, spec §6.3 one-action and default action, spec §5.4 validation gating and inline error clearing.
- **Sandbox security** (`SandboxSecurityTests`): shader rejection at `.untrusted`, caps, color and control-character injection, URL allowlist, secret-field isolation, remote image placeholder.
- **macOS UI** (`OpenUILoomUITests`): live `OpenUILoomView` focus protection, chart refresh with preserved tab state, safe placeholder, SSE cancellation isolation.

### Reproduce on a Mac

```bash
swift test                                            # unit + conformance + security + macOS UI tests
swift test --filter OpenUILoomUITests                 # macOS-only UI integration tests
swift run openui-loom-cli bench-stream --chunk-size 16
./scripts/verify-loomc.sh                             # export demos, loomc check / test / shot at --trust untrusted
swift run OpenUILoomDemo
```

## 60-second demo storyboard

| Time | Visual | Caption |
| :--- | :--- | :--- |
| 0:00–0:10 | `swift run OpenUILoomDemo`. Native UI materialises on the left, OpenUI / `.loom` / actions inspector on the right. | "openui-loom streams OpenUI Lang 1.0 straight into Telegram's native macOS Loom engine. No WebView." |
| 0:10–0:25 | Tokyo Weekend at `1x`. Cards, badges and callouts stream in; click **Confirm & Reserve Itinerary**; the structured `@ToAssistant` event appears in the log. | "Every chunk compiles incrementally. Buttons send structured actions with the live form state." |
| 0:25–0:40 | Metrics Dashboard. Native `LineChart`, `BarChart`, `PieChart`, `Sparkline`; switch tabs while the sandbox badge and compile latency update. | "GPU charts and stateful tabs, compiled inside Loom's `.untrusted` sandbox." |
| 0:40–0:52 | Interactive Form at `0.5x`. Type an email and flip switches while fields keep arriving below. | "State lives in Loom `$` slots, so users fill forms while the model is still streaming. Nothing is lost." |
| 0:52–1:00 | `swift test` and `./scripts/verify-loomc.sh` passing. | "55 components, 59/59 spec fixtures, zero unsafe Swift, MIT." |

## Pinned upstream revisions

- **OpenUI** (`thesysdev/openui`): `d86e74b85c07b0fcf07363502954471493cf2c71`
- **Loom** (`TelegramMessenger/Loom`): `992a6b318ec7c17c8c1a68c4b52f4710b2047d42`

## License

MIT, see [LICENSE](LICENSE).
