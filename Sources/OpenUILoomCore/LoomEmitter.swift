import Foundation
import enum LoomCore.LoomRuntimeLimits
import OpenUILang

/// Validation rules attached to a form field (OpenUI Lang 1.0 spec §5.4), keyed by the field's
/// Loom state slot. `rules` is the raw `{required: true, email: true, ...}` object; the host
/// parses it with `OpenUILang.parseStructuredRules` when a `@ToAssistant` submit runs and writes
/// the first failing message into `errorSlot` (an empty string clears the inline error).
public struct OpenUILoomFieldValidation: Sendable, Equatable {
    /// Loom state slot holding the field's value.
    public let slot: String
    /// Logical OpenUI field name reported in `validation_failed` payloads.
    public let logicalName: String
    /// Loom state slot (`<slot>_err`) that renders the inline error text under the control.
    public let errorSlot: String
    /// Raw OpenUI `rules` object exactly as written in the program.
    public let rules: OpenUILang.PropValue

    public init(slot: String, logicalName: String, errorSlot: String, rules: OpenUILang.PropValue) {
        self.slot = slot
        self.logicalName = logicalName
        self.errorSlot = errorSlot
        self.rules = rules
    }
}

/// Result of emitting an evaluated `OpenUILang.ElementNode` tree into Loom `.loom` source code.
public struct LoomEmission: Sendable, Equatable {
    /// Complete UTF-8 `.loom` document source ready for `LoomCompiler.compile(..., trust: .untrusted)`.
    public let loomSource: String
    /// Total number of OpenUI component nodes emitted.
    public let componentCount: Int
    /// All top-level Loom `state` slot names declared in the emitted document.
    public let stateSlotNames: [String]
    /// Mapping from emitted Loom state slot names to logical OpenUI field/state names.
    public let fieldSlotToName: [String: String]
    /// Model-owned Loom state slots (e.g. chart data, pie slices, sparklines) that host state restoration must not overwrite.
    public let modelOwnedSlotNames: Set<String>
    /// State slots associated with secret/password inputs that must never be exported or serialized with secrets.
    public let secretSlotNames: Set<String>
    /// Mapping from chart visibility state slot names to their unique series IDs.
    public let chartVisibleSlots: [String: [String]]
    /// State slot names backing chart zoom/scroll range scrubbers.
    public let chartRangeSlots: Set<String>
    /// Runtime OpenUI `ActionPlan` table keyed by deterministic plan IDs emitted into Loom actions.
    public let actionPlans: [String: ActionPlan]
    /// Reactive OpenUI field bindings keyed by Loom state slot name.
    public let fieldBindings: [String: ReactiveAssign]
    /// Spec §5.4 validation rules keyed by the validated field's Loom state slot.
    public let fieldValidation: [String: OpenUILoomFieldValidation]

    public init(
        loomSource: String,
        componentCount: Int,
        stateSlotNames: [String],
        fieldSlotToName: [String: String],
        modelOwnedSlotNames: Set<String> = [],
        secretSlotNames: Set<String> = [],
        chartVisibleSlots: [String: [String]] = [:],
        chartRangeSlots: Set<String> = [],
        actionPlans: [String: ActionPlan] = [:],
        fieldBindings: [String: ReactiveAssign] = [:],
        fieldValidation: [String: OpenUILoomFieldValidation] = [:]
    ) {
        self.loomSource = loomSource
        self.componentCount = componentCount
        self.stateSlotNames = stateSlotNames
        self.fieldSlotToName = fieldSlotToName
        self.modelOwnedSlotNames = modelOwnedSlotNames
        self.secretSlotNames = secretSlotNames
        self.chartVisibleSlots = chartVisibleSlots
        self.chartRangeSlots = chartRangeSlots
        self.actionPlans = actionPlans
        self.fieldBindings = fieldBindings
        self.fieldValidation = fieldValidation
    }
}

/// Compiles an evaluated OpenUI Lang 1.0 `ElementNode` tree and `$state` declarations into
/// idiomatic, theme-safe, `.untrusted`-compatible Telegram Loom `.loom` source code.
///
/// Key invariants:
/// - Zero `unsafe` Swift constructs.
/// - Only emits verified Loom primitives (`VStack`, `HStack`, `ZStack`, `Grid`, `Wrap`,
///   `ScrollView`, `Divider`, `Spacer`, `Rect()`, `Circle()`, `Text`, `Span`, `Image`, `Button`,
///   `Toggle`, `Slider`, `Segments`, `Progress`, `TextField`, `Chart`, `ChartPreview`,
///   `ChartLegend`, `PieChart`).
/// - Preserves interactive form inputs, tabs, and accordion states across streaming recompiles
///   by assigning deterministic, lossless Loom `$` state slot names.
public struct LoomEmitter {
    public let policy: OpenUILoomSandboxPolicy

    public init(policy: OpenUILoomSandboxPolicy = .strictUntrusted) {
        self.policy = policy
    }

    /// Emits a complete `.loom` document for the given root `ElementNode` and OpenUI state declarations.
    public func emit(
        root: ElementNode,
        stateDeclarations: PropObject,
        effectiveState: PropObject? = nil,
        parseResult: ParseResult,
        evaluationContext: EvaluationContext,
        title: String = "OpenUI Loom"
    ) throws -> LoomEmission {
        var ctx = Context(
            policy: policy,
            parseResult: parseResult,
            evaluationContext: evaluationContext
        )

        // 1. Register all declared OpenUI `$name` state slots first so bindings resolve deterministically.
        for (rawName, defaultVal) in stateDeclarations.entries {
            let slotName = Self.stateSlotName(for: rawName)
            let initialVal = effectiveState?[rawName] ?? defaultVal
            let literal = Self.loomLiteral(for: initialVal)
            try ctx.declareState(slotName: slotName, logicalName: rawName, initialLiteral: literal)
        }

        // 2. Emit root view body.
        let body = try ctx.emitNode(root, depth: 0, indent: 8)

        // 3. Assemble final `.loom` source document.
        var lines: [String] = []
        lines.append("// Generated by openui-loom (OpenUI Lang 1.0 -> Telegram Loom)")
        lines.append("title \"\(Self.escapeLoomString(title))\"")
        lines.append("")

        for decl in ctx.stateDeclarations {
            lines.append("state \(decl.slotName) = \(decl.initialLiteral)")
        }
        if !ctx.stateDeclarations.isEmpty {
            lines.append("")
        }

        lines.append("ScrollView {")
        lines.append("    VStack(spacing: 14, alignment: .leading) {")
        lines.append(body)
        lines.append("        Spacer()")
        lines.append("    }.padding(16).fillWidth()")
        lines.append("}.fillWidth().fillHeight().background(.groupedBackground)")

        let source = lines.joined(separator: "\n") + "\n"
        let byteCount = source.utf8.count
        if byteCount > policy.maxEmittedLoomBytes {
            throw OpenUILoomError.emittedLoomExceedsByteLimit(actual: byteCount, limit: policy.maxEmittedLoomBytes)
        }

        return LoomEmission(
            loomSource: source,
            componentCount: ctx.componentCount,
            stateSlotNames: ctx.stateDeclarations.map(\.slotName),
            fieldSlotToName: ctx.fieldSlotToName,
            modelOwnedSlotNames: ctx.modelOwnedSlotNames,
            secretSlotNames: ctx.secretSlotNames,
            chartVisibleSlots: ctx.chartVisibleSlots,
            chartRangeSlots: ctx.chartRangeSlots,
            actionPlans: ctx.actionPlans,
            fieldBindings: ctx.fieldBindings,
            fieldValidation: ctx.fieldValidation
        )
    }

    // MARK: - Internal Emission Context

    private struct StateDecl {
        let slotName: String
        var initialLiteral: String
    }

    private struct Context {
        let policy: OpenUILoomSandboxPolicy
        let parseResult: ParseResult
        let evaluationContext: EvaluationContext

        var componentCount: Int = 0
        var nextAutoID: Int = 0
        var emittedBytes: Int = 0
        var currentFormScope: String? = nil

        var stateDeclarations: [StateDecl] = []
        var declaredSlotSet: Set<String> = []
        var fieldSlotToName: [String: String] = [:]
        var unboundFieldOwners: [String: String] = [:]
        var usedIDs: Set<String> = []

        var modelOwnedSlotNames: Set<String> = []
        var secretSlotNames: Set<String> = []
        var chartVisibleSlots: [String: [String]] = [:]
        var chartRangeSlots: Set<String> = []
        var actionPlans: [String: ActionPlan] = [:]
        var fieldBindings: [String: ReactiveAssign] = [:]
        var fieldValidation: [String: OpenUILoomFieldValidation] = [:]

        mutating func chargeBytes(_ chunk: String) throws {
            emittedBytes += chunk.utf8.count
            if emittedBytes > policy.maxEmittedLoomBytes {
                throw OpenUILoomError.emittedLoomExceedsByteLimit(
                    actual: emittedBytes,
                    limit: policy.maxEmittedLoomBytes
                )
            }
        }

        mutating func nextID(prefix: String, node: ElementNode) -> String {
            nextAutoID += 1
            let candidate: String
            if let cid = node.componentId, !cid.isEmpty {
                candidate = "\(prefix)_\(LoomEmitter.encodeSlotSegment(cid))"
            } else {
                candidate = "\(prefix)_\(nextAutoID)"
            }
            if usedIDs.insert(candidate).inserted {
                return candidate
            }
            var unique = "\(candidate)_\(nextAutoID)"
            while !usedIDs.insert(unique).inserted {
                nextAutoID += 1
                unique = "\(candidate)_\(nextAutoID)"
            }
            return unique
        }

        mutating func declareState(
            slotName: String,
            logicalName: String?,
            initialLiteral: String
        ) throws {
            if declaredSlotSet.contains(slotName) {
                if let incoming = logicalName {
                    if let existing = fieldSlotToName[slotName], existing != incoming {
                        throw OpenUILoomError.stateSlotCollision(
                            slot: slotName,
                            existing: existing,
                            incoming: incoming
                        )
                    }
                    if !secretSlotNames.contains(slotName) {
                        fieldSlotToName[slotName] = incoming
                    }
                }
                return
            }
            if stateDeclarations.count >= policy.maxStateSlots {
                throw OpenUILoomError.stateSlotCountExceeded(
                    actual: stateDeclarations.count + 1,
                    limit: policy.maxStateSlots
                )
            }
            try chargeBytes("state \(slotName) = \(initialLiteral)\n")
            declaredSlotSet.insert(slotName)
            stateDeclarations.append(StateDecl(slotName: slotName, initialLiteral: initialLiteral))
            if let logicalName, !secretSlotNames.contains(slotName) {
                fieldSlotToName[slotName] = logicalName
            }
        }

        mutating func markSecretSlot(_ slotName: String) {
            secretSlotNames.insert(slotName)
            fieldSlotToName.removeValue(forKey: slotName)
            if let idx = stateDeclarations.firstIndex(where: { $0.slotName == slotName }) {
                stateDeclarations[idx].initialLiteral = "\"\""
            }
        }

        mutating func emitNode(_ node: ElementNode, depth: Int, indent: Int) throws -> String {
            if depth > policy.maxNestingDepth {
                throw OpenUILoomError.nestingDepthExceeded(actual: depth, limit: policy.maxNestingDepth)
            }
            componentCount += 1
            if componentCount > policy.maxComponentNodes {
                throw OpenUILoomError.componentCountExceeded(
                    actual: componentCount,
                    limit: policy.maxComponentNodes
                )
            }

            let pad = String(repeating: " ", count: indent)
            let props = node.props

            switch node.typeName {
            // MARK: Layout (13)
            case "Stack":
                return try emitStack(node, props: props, depth: depth, indent: indent)
            case "Row":
                return try emitRow(node, props: props, depth: depth, indent: indent)
            case "Col", "Column":
                return try emitCol(node, props: props, depth: depth, indent: indent)
            case "Grid":
                return try emitGrid(node, props: props, depth: depth, indent: indent)
            case "Card":
                return try emitCard(node, props: props, depth: depth, indent: indent)
            case "Box":
                return try emitBox(node, props: props, depth: depth, indent: indent)
            case "Tabs":
                return try emitTabs(node, props: props, depth: depth, indent: indent)
            case "TabItem":
                return try emitChildrenContainer(props["children"], depth: depth, indent: indent, spacing: 10)
            case "Accordion":
                return try emitAccordion(node, props: props, depth: depth, indent: indent)
            case "AccordionItem":
                return try emitAccordionItem(node, props: props, depth: depth, indent: indent)
            case "Divider":
                return try emitDivider(props: props, pad: pad)
            case "Spacer":
                let out: String
                if let size = props["size"]?.asDouble, size.isFinite, size > 0 {
                    let clamped = min(size, 512.0)
                    out = "\(pad)Rect().fill(.clear).frame(height: \(LoomEmitter.formatNumber(clamped)))"
                } else {
                    out = "\(pad)Spacer()"
                }
                try chargeBytes(out)
                return out

            // MARK: Text & Display (15)
            case "Text", "TextContent":
                return try emitText(props: props, pad: pad)
            case "Title":
                return try emitTitle(props: props, pad: pad)
            case "Caption":
                return try emitCaption(props: props, pad: pad)
            case "Label":
                return try emitLabel(props: props, pad: pad)
            case "Markdown":
                return try emitMarkdown(props: props, pad: pad)
            case "Badge", "Tag":
                return try emitBadgeOrTag(props: props, pad: pad, isBadge: node.typeName == "Badge")
            case "Callout":
                return try emitCallout(props: props, pad: pad)
            case "Image", "Photo":
                return try emitImage(props: props, pad: pad)
            case "Icon":
                return try emitIcon(props: props, pad: pad)
            case "Link":
                return try emitLink(node, props: props, pad: pad)
            case "Code":
                return try emitCode(props: props, pad: pad)
            case "Quote":
                return try emitQuote(props: props, pad: pad)

            // MARK: Data & Charts (11)
            case "Metric":
                return try emitMetric(props: props, pad: pad)
            case "Progress":
                return try emitProgress(props: props, pad: pad)
            case "Table":
                return try emitTable(node, props: props, pad: pad)
            case "List":
                return try emitList(node, props: props, depth: depth, indent: indent)
            case "ListItem":
                return try emitListItem(props: props, pad: pad)
            case "BarChart":
                return try emitNativeChart(node, props: props, chartType: props["stacked"]?.asBool == true ? ".stackedBars" : ".bars", showPreview: false, pad: pad)
            case "LineChart":
                return try emitNativeChart(node, props: props, chartType: ".line", showPreview: props["showPreview"]?.asBool ?? false, pad: pad)
            case "AreaChart":
                return try emitNativeChart(node, props: props, chartType: props["stacked"]?.asBool == true ? ".stackedArea" : ".area", showPreview: false, pad: pad)
            case "PieChart":
                return try emitPieChart(node, props: props, pad: pad)
            case "Sparkline":
                return try emitSparkline(node, props: props, pad: pad)
            case "Chart":
                return try emitUnifiedChart(node, props: props, pad: pad)

            // MARK: Forms & Interactive Actions (16)
            case "Form":
                return try emitForm(node, props: props, depth: depth, indent: indent)
            case "FormControl", "Field":
                return try emitFormControl(node, props: props, depth: depth, indent: indent)
            case "Input":
                return try emitInput(node, props: props, pad: pad, multiline: false)
            case "TextArea":
                return try emitInput(node, props: props, pad: pad, multiline: true)
            case "Select":
                return try emitSelect(node, props: props, pad: pad)
            case "SelectItem":
                let lbl = props["label"]?.asString ?? props["value"]?.asString ?? ""
                let out = "\(pad)Text(\"\(LoomEmitter.escapeLoomString(lbl))\").font(.body)"
                try chargeBytes(out)
                return out
            case "Checkbox":
                return try emitToggleControl(node, props: props, pad: pad, prefix: "chk")
            case "Switch":
                return try emitToggleControl(node, props: props, pad: pad, prefix: "sw")
            case "Slider":
                return try emitSlider(node, props: props, pad: pad)
            case "RadioGroup":
                return try emitRadioGroup(node, props: props, pad: pad)
            case "DatePicker":
                return try emitDatePicker(node, props: props, pad: pad)
            case "SegmentedControl":
                return try emitSegmentedControl(node, props: props, pad: pad)
            case "Button":
                return try emitButton(node, props: props, pad: pad)
            case "IconButton":
                return try emitIconButton(node, props: props, pad: pad)
            case "Buttons":
                return try emitButtons(node, props: props, depth: depth, indent: indent)

            default:
                // Graceful fallback for any custom or unknown component name.
                let label = props["text"]?.asString
                    ?? props["title"]?.asString
                    ?? props["label"]?.asString
                    ?? node.typeName
                let out = "\(pad)Text(\"\(LoomEmitter.escapeLoomString(label))\").font(.body).color(.secondary)"
                try chargeBytes(out)
                return out
            }
        }

        // MARK: - Layout Emitters

        private func verticalAlignmentToken(_ raw: String?) -> String {
            switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "start", "leading", "left":
                return ".leading"
            case "center", "middle":
                return ".center"
            case "end", "trailing", "right":
                return ".trailing"
            case "stretch", "fill":
                return ".stretch"
            default:
                return ".leading"
            }
        }

        private func horizontalAlignmentToken(_ raw: String?) -> String {
            switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "start", "leading", "top":
                return ".top"
            case "center", "middle":
                return ".center"
            case "end", "trailing", "bottom":
                return ".bottom"
            case "stretch", "fill":
                return ".stretch"
            default:
                return ".center"
            }
        }

        private mutating func emitStack(_ node: ElementNode, props: PropObject, depth: Int, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let direction = props["direction"]?.asString?.lowercased() ?? "column"
            let gap = LoomEmitter.boundedInt(props["gap"]?.asDouble, fallback: 12, range: 0...128)
            let padding = props["padding"]?.asDouble
            let alignRaw = props["align"]?.asString
            let children = extractChildElements(props["children"])
            let isRow = (direction == "row" || direction == "horizontal")
            let stackName: String
            if isRow {
                let align = horizontalAlignmentToken(alignRaw)
                stackName = "HStack(spacing: \(gap), alignment: \(align))"
            } else {
                let align = verticalAlignmentToken(alignRaw)
                stackName = "VStack(spacing: \(gap), alignment: \(align))"
            }

            var inner: [String] = []
            for child in children {
                inner.append(try emitNode(child, depth: depth + 1, indent: indent + 4))
            }
            if inner.isEmpty {
                let empty = "\(pad)    Spacer()"
                try chargeBytes(empty)
                inner.append(empty)
            }
            var mods = ".fillWidth()"
            if let padding, padding.isFinite, padding > 0 {
                let clamped = min(padding, 128.0)
                mods = ".padding(\(LoomEmitter.formatNumber(clamped)))\(mods)"
            }
            let header = "\(pad)\(stackName) {\n"
            let footer = "\n\(pad)}\(mods)"
            try chargeBytes(header)
            try chargeBytes(footer)
            return "\(header)\(inner.joined(separator: "\n"))\(footer)"
        }

        private mutating func emitRow(_ node: ElementNode, props: PropObject, depth: Int, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let gap = LoomEmitter.boundedInt(props["gap"]?.asDouble, fallback: 10, range: 0...128)
            let wrap = props["wrap"]?.asBool ?? false
            let align = horizontalAlignmentToken(props["align"]?.asString)
            let children = extractChildElements(props["children"])

            var inner: [String] = []
            for child in children {
                inner.append(try emitNode(child, depth: depth + 1, indent: indent + 4))
            }
            if inner.isEmpty {
                let empty = "\(pad)    Spacer()"
                try chargeBytes(empty)
                inner.append(empty)
            }
            let header = wrap ? "\(pad)Wrap(\(gap)) {\n" : "\(pad)HStack(spacing: \(gap), alignment: \(align)) {\n"
            let footer = "\n\(pad)}.fillWidth()"
            try chargeBytes(header)
            try chargeBytes(footer)
            return "\(header)\(inner.joined(separator: "\n"))\(footer)"
        }

        private mutating func emitCol(_ node: ElementNode, props: PropObject, depth: Int, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let gap = LoomEmitter.boundedInt(props["gap"]?.asDouble, fallback: 10, range: 0...128)
            let align = verticalAlignmentToken(props["align"]?.asString)
            let children = extractChildElements(props["children"])

            var inner: [String] = []
            for child in children {
                inner.append(try emitNode(child, depth: depth + 1, indent: indent + 4))
            }
            if inner.isEmpty {
                let empty = "\(pad)    Spacer()"
                try chargeBytes(empty)
                inner.append(empty)
            }
            let header = "\(pad)VStack(spacing: \(gap), alignment: \(align)) {\n"
            let footer = "\n\(pad)}.fillWidth()"
            try chargeBytes(header)
            try chargeBytes(footer)
            return "\(header)\(inner.joined(separator: "\n"))\(footer)"
        }

        private mutating func emitGrid(_ node: ElementNode, props: PropObject, depth: Int, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let cols = LoomEmitter.boundedInt(props["columns"]?.asDouble, fallback: 2, range: 1...6)
            let gap = LoomEmitter.boundedInt(props["gap"]?.asDouble, fallback: 12, range: 0...128)
            let children = extractChildElements(props["children"])

            var inner: [String] = []
            for child in children {
                inner.append(try emitNode(child, depth: depth + 1, indent: indent + 4))
            }
            if inner.isEmpty {
                let empty = "\(pad)    Spacer()"
                try chargeBytes(empty)
                inner.append(empty)
            }
            let header = "\(pad)Grid(\(cols)) {\n"
            let footer = "\n\(pad)}.spacing(\(gap)).fillWidth()"
            try chargeBytes(header)
            try chargeBytes(footer)
            return "\(header)\(inner.joined(separator: "\n"))\(footer)"
        }

        private mutating func emitCard(_ node: ElementNode, props: PropObject, depth: Int, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let title = props["title"]?.asString
            let subtitle = props["subtitle"]?.asString
            let tone = props["tone"]?.asString
            let children = extractChildElements(props["children"])

            var inner: [String] = []
            if let title, !title.isEmpty {
                let line = "\(pad)    Text(\"\(LoomEmitter.escapeLoomString(title))\").font(.headline).color(.text)"
                try chargeBytes(line)
                inner.append(line)
            }
            if let subtitle, !subtitle.isEmpty {
                let line = "\(pad)    Text(\"\(LoomEmitter.escapeLoomString(subtitle))\").font(.caption).color(.secondary)"
                try chargeBytes(line)
                inner.append(line)
            }
            for child in children {
                inner.append(try emitNode(child, depth: depth + 1, indent: indent + 4))
            }
            if inner.isEmpty {
                let empty = "\(pad)    Text(\"Loading...\").font(.caption).color(.secondary)"
                try chargeBytes(empty)
                inner.append(empty)
            }

            let borderMod: String
            if let tone, !tone.isEmpty {
                let token = LoomEmitter.loomColorToken(tone)
                borderMod = ".border(\(token), 1, opacity: 0.35)"
            } else {
                borderMod = ".border(.separator, 1)"
            }
            let header = "\(pad)VStack(spacing: 10, alignment: .leading) {\n"
            let footer = "\n\(pad)}.padding(14).fillWidth().background(.card).cornerRadius(12)\(borderMod)"
            try chargeBytes(header)
            try chargeBytes(footer)
            return "\(header)\(inner.joined(separator: "\n"))\(footer)"
        }

        /// `Box(children, padding?, tone?)`: a padded surface container without a title (reference-library vocabulary).
        private mutating func emitBox(_ node: ElementNode, props: PropObject, depth: Int, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let padding = LoomEmitter.boundedInt(props["padding"]?.asDouble, fallback: 12, range: 0...128)
            let tone = props["tone"]?.asString
            let children = extractChildElements(props["children"])

            var inner: [String] = []
            for child in children {
                inner.append(try emitNode(child, depth: depth + 1, indent: indent + 4))
            }
            if inner.isEmpty {
                let empty = "\(pad)    Spacer()"
                try chargeBytes(empty)
                inner.append(empty)
            }
            let surface: String
            if let tone, !tone.isEmpty {
                let token = LoomEmitter.loomColorToken(tone)
                surface = ".background(\(token), opacity: 0.10).border(\(token), 1, opacity: 0.28)"
            } else {
                surface = ".background(.surface).border(.separator, 1)"
            }
            let header = "\(pad)VStack(spacing: 10, alignment: .leading) {\n"
            let footer = "\n\(pad)}.padding(\(padding)).fillWidth().cornerRadius(10)\(surface)"
            try chargeBytes(header)
            try chargeBytes(footer)
            return "\(header)\(inner.joined(separator: "\n"))\(footer)"
        }

        private mutating func emitTabs(_ node: ElementNode, props: PropObject, depth: Int, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let items = extractChildElements(props["items"])
            guard !items.isEmpty else {
                let empty = "\(pad)VStack(spacing: 8, alignment: .leading) { Text(\"Loading tabs...\").font(.caption).color(.secondary) }.fillWidth()"
                try chargeBytes(empty)
                return empty
            }

            let tabSlot: String
            if let binding = props["activeIndex"]?.bindingValue {
                tabSlot = LoomEmitter.stateSlotName(for: binding.target)
                fieldBindings[tabSlot] = binding
                try declareState(slotName: tabSlot, logicalName: binding.target, initialLiteral: "0")
            } else {
                let id = nextID(prefix: "tab", node: node)
                tabSlot = "oui_\(id)"
                let initialIdx = LoomEmitter.boundedInt(props["activeIndex"]?.asDouble, fallback: 0, range: 0...max(0, items.count - 1))
                try declareState(slotName: tabSlot, logicalName: nil, initialLiteral: "\(initialIdx)")
            }

            let titles = items.enumerated().map { idx, item in
                let label = item.props["label"]?.asString ?? "Tab \(idx + 1)"
                return "\"\(LoomEmitter.escapeLoomString(label))\""
            }

            let segID = nextID(prefix: "tabs", node: node)
            var lines: [String] = []
            let openLine = "\(pad)VStack(spacing: 12, alignment: .leading) {"
            let segLine = "\(pad)    Segments(titles: [\(titles.joined(separator: ", "))], binding: $\(tabSlot)).fillWidth().id(\"\(segID)\")"
            try chargeBytes(openLine)
            try chargeBytes(segLine)
            lines.append(openLine)
            lines.append(segLine)

            for (idx, item) in items.enumerated() {
                let cond = idx == 0 ? "if \(tabSlot) == 0" : "else if \(tabSlot) == \(idx)"
                let branchOpen = "\(pad)    \(cond) {"
                try chargeBytes(branchOpen)
                lines.append(branchOpen)
                let body = try emitNode(item, depth: depth + 1, indent: indent + 8)
                lines.append(body)
                let branchClose = "\(pad)    }"
                try chargeBytes(branchClose)
                lines.append(branchClose)
            }
            let closeLine = "\(pad)}.fillWidth()"
            try chargeBytes(closeLine)
            lines.append(closeLine)
            return lines.joined(separator: "\n")
        }

        private mutating func emitAccordion(_ node: ElementNode, props: PropObject, depth: Int, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let items = extractChildElements(props["items"])
            var inner: [String] = []
            for item in items {
                inner.append(try emitNode(item, depth: depth + 1, indent: indent + 4))
            }
            if inner.isEmpty {
                let empty = "\(pad)    Spacer()"
                try chargeBytes(empty)
                inner.append(empty)
            }
            let header = "\(pad)VStack(spacing: 8, alignment: .leading) {\n"
            let footer = "\n\(pad)}.fillWidth()"
            try chargeBytes(header)
            try chargeBytes(footer)
            return "\(header)\(inner.joined(separator: "\n"))\(footer)"
        }

        private mutating func emitAccordionItem(_ node: ElementNode, props: PropObject, depth: Int, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let title = props["title"]?.asString ?? "Section"
            let expanded = props["expanded"]?.asBool ?? false
            let accID = nextID(prefix: "acc", node: node)
            let slotName = "oui_\(accID)"
            try declareState(slotName: slotName, logicalName: nil, initialLiteral: expanded ? "true" : "false")

            let body = try emitChildrenContainer(props["children"], depth: depth + 1, indent: indent + 8, spacing: 8)
            var wrapperLines: [String] = []
            wrapperLines.append("\(pad)VStack(spacing: 8, alignment: .leading) {")
            wrapperLines.append("\(pad)    HStack(spacing: 8, alignment: .center) {")
            wrapperLines.append("\(pad)        Text(\"\(LoomEmitter.escapeLoomString(title))\").font(.headline).color(.text)")
            wrapperLines.append("\(pad)        Spacer()")
            wrapperLines.append("\(pad)        Text(\(slotName) ? \"Hide\" : \"Show\").font(.caption).color(.accent)")
            wrapperLines.append("\(pad)    }.fillWidth().onTap { withAnimation(0.2) { \(slotName).toggle() } }.id(\"\(accID)\")")
            wrapperLines.append("\(pad)    if \(slotName) {")
            wrapperLines.append("\(pad)        Divider()")
            let footerLines: [String] = [
                "\(pad)    }",
                "\(pad)}.padding(12).fillWidth().background(.card).cornerRadius(10).border(.separator, 1)",
            ]
            for line in wrapperLines { try chargeBytes(line) }
            for line in footerLines { try chargeBytes(line) }
            return (wrapperLines + [body] + footerLines).joined(separator: "\n")
        }

        private mutating func emitChildrenContainer(_ value: OpenUILang.PropValue?, depth: Int, indent: Int, spacing: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let children = extractChildElements(value)
            var inner: [String] = []
            for child in children {
                inner.append(try emitNode(child, depth: depth + 1, indent: indent + 4))
            }
            if inner.isEmpty {
                let empty = "\(pad)    Spacer()"
                try chargeBytes(empty)
                inner.append(empty)
            }
            let header = "\(pad)VStack(spacing: \(spacing), alignment: .leading) {\n"
            let footer = "\n\(pad)}.fillWidth()"
            try chargeBytes(header)
            try chargeBytes(footer)
            return "\(header)\(inner.joined(separator: "\n"))\(footer)"
        }

        private mutating func emitDivider(props: PropObject, pad: String) throws -> String {
            let out: String
            if let label = props["label"]?.asString, !label.isEmpty {
                out = """
                \(pad)HStack(spacing: 8, alignment: .center) {
                \(pad)    Divider().grow()
                \(pad)    Text("\(LoomEmitter.escapeLoomString(label))").font(.caption).color(.secondary)
                \(pad)    Divider().grow()
                \(pad)}.fillWidth()
                """
            } else {
                out = "\(pad)Divider()"
            }
            try chargeBytes(out)
            return out
        }

        // MARK: - Text & Display Emitters

        /// Maps OpenUI `align` values to a Loom `.textAlign(...)` modifier; unknown or absent values emit nothing.
        private static func textAlignModifier(_ raw: String?) -> String {
            switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "center", "middle":
                return ".textAlign(.center).fillWidth()"
            case "end", "trailing", "right":
                return ".textAlign(.trailing).fillWidth()"
            case "start", "leading", "left":
                return ".textAlign(.leading)"
            default:
                return ""
            }
        }

        private mutating func emitText(props: PropObject, pad: String) throws -> String {
            let text = props["text"]?.asString ?? ""
            let variant = props["variant"]?.asString ?? props["size"]?.asString ?? "body"
            let fontStyle = LoomEmitter.loomFontToken(variant)
            let colorMod = props["color"]?.asString.map { ".color(\(LoomEmitter.loomColorToken($0)))" } ?? ".color(.text)"
            let alignMod = Self.textAlignModifier(props["align"]?.asString)
            let out = "\(pad)Text(\"\(LoomEmitter.escapeLoomString(text))\").font(\(fontStyle))\(colorMod)\(alignMod)"
            try chargeBytes(out)
            return out
        }

        private mutating func emitTitle(props: PropObject, pad: String) throws -> String {
            let text = props["text"]?.asString ?? ""
            let level = LoomEmitter.boundedInt(props["level"]?.asDouble, fallback: 1, range: 1...6)
            let fontStyle: String
            switch level {
            case ...1: fontStyle = ".largeTitle"
            case 2: fontStyle = ".title"
            case 3: fontStyle = ".title2"
            default: fontStyle = ".headline"
            }
            let colorMod = props["color"]?.asString.map { ".color(\(LoomEmitter.loomColorToken($0)))" } ?? ".color(.text)"
            let alignMod = Self.textAlignModifier(props["align"]?.asString)
            let out = "\(pad)Text(\"\(LoomEmitter.escapeLoomString(text))\").font(\(fontStyle))\(colorMod)\(alignMod)"
            try chargeBytes(out)
            return out
        }

        private mutating func emitCaption(props: PropObject, pad: String) throws -> String {
            let text = props["text"]?.asString ?? ""
            let color = props["color"]?.asString.map { LoomEmitter.loomColorToken($0) } ?? ".secondary"
            let out = "\(pad)Text(\"\(LoomEmitter.escapeLoomString(text))\").font(.caption).color(\(color))"
            try chargeBytes(out)
            return out
        }

        private mutating func emitLabel(props: PropObject, pad: String) throws -> String {
            let text = props["text"]?.asString ?? ""
            let color = props["color"]?.asString.map { LoomEmitter.loomColorToken($0) } ?? ".text"
            let out = "\(pad)Text(\"\(LoomEmitter.escapeLoomString(text))\").font(.subheadline).bold().color(\(color))"
            try chargeBytes(out)
            return out
        }

        private enum MarkdownBlock {
            case paragraph(String)
            case heading(level: Int, text: String)
            case codeBlock(language: String, code: String)
            case blockquote(String)
            case listItem(marker: String, text: String)
            case divider
        }

        private static func parseMarkdownBlocks(_ rawText: String) -> [MarkdownBlock] {
            let normalized = rawText
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let rawLines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

            var blocks: [MarkdownBlock] = []
            var idx = 0

            func isHorizontalRule(_ trimmed: String) -> Bool {
                guard trimmed.count >= 3 else { return false }
                let noSpaces = trimmed.filter { $0 != " " && $0 != "\t" }
                guard noSpaces.count >= 3, let first = noSpaces.first else { return false }
                guard first == "-" || first == "*" || first == "_" else { return false }
                return noSpaces.allSatisfy { $0 == first }
            }

            func parseHeading(_ line: String) -> (Int, String)? {
                let trimmed = line.drop(while: { $0 == " " })
                var hashes = 0
                var cursor = trimmed.startIndex
                while cursor < trimmed.endIndex, trimmed[cursor] == "#", hashes < 6 {
                    hashes += 1
                    cursor = trimmed.index(after: cursor)
                }
                guard hashes >= 1, cursor < trimmed.endIndex, trimmed[cursor] == " " else {
                    return nil
                }
                let content = trimmed[trimmed.index(after: cursor)...].trimmingCharacters(in: .whitespaces)
                return (hashes, content)
            }

            func parseListItem(_ line: String) -> (String, String)? {
                let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
                if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                    let content = String(trimmed.dropFirst(2))
                    return ("•", content)
                }
                var cursor = trimmed.startIndex
                var digits = ""
                while cursor < trimmed.endIndex, let scalar = trimmed[cursor].unicodeScalars.first,
                      trimmed[cursor].unicodeScalars.count == 1,
                      scalar.value >= 48 && scalar.value <= 57, digits.count < 6 {
                    digits.append(trimmed[cursor])
                    cursor = trimmed.index(after: cursor)
                }
                if !digits.isEmpty, cursor < trimmed.endIndex, trimmed[cursor] == "." {
                    let afterDot = trimmed.index(after: cursor)
                    if afterDot < trimmed.endIndex, trimmed[afterDot] == " " {
                        let content = String(trimmed[trimmed.index(after: afterDot)...])
                        return ("\(digits).", content)
                    }
                }
                return nil
            }

            func parseFenceStart(_ line: String) -> String? {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("```") else { return nil }
                let rest = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if rest.contains("`") { return nil }
                return rest
            }

            func isBlockquote(_ line: String) -> Bool {
                let trimmed = line.drop(while: { $0 == " " })
                return trimmed.hasPrefix(">")
            }

            while idx < rawLines.count {
                let line = rawLines[idx]
                let trimmed = line.trimmingCharacters(in: .whitespaces)

                if trimmed.isEmpty {
                    idx += 1
                    continue
                }

                // Fenced code block
                if let lang = parseFenceStart(line) {
                    idx += 1
                    var codeLines: [String] = []
                    while idx < rawLines.count {
                        let candidate = rawLines[idx].trimmingCharacters(in: .whitespaces)
                        if candidate.hasPrefix("```") {
                            idx += 1
                            break
                        }
                        codeLines.append(rawLines[idx])
                        idx += 1
                    }
                    blocks.append(.codeBlock(language: lang, code: codeLines.joined(separator: "\n")))
                    continue
                }

                // Heading
                if let (level, text) = parseHeading(line) {
                    blocks.append(.heading(level: level, text: text))
                    idx += 1
                    continue
                }

                // Horizontal rule
                if isHorizontalRule(trimmed) {
                    blocks.append(.divider)
                    idx += 1
                    continue
                }

                // Blockquote (group consecutive `>` lines)
                if isBlockquote(line) {
                    var quoteLines: [String] = []
                    while idx < rawLines.count, isBlockquote(rawLines[idx]) {
                        let stripped = rawLines[idx].drop(while: { $0 == " " }).dropFirst()
                        if stripped.hasPrefix(" ") {
                            quoteLines.append(String(stripped.dropFirst()))
                        } else {
                            quoteLines.append(String(stripped))
                        }
                        idx += 1
                    }
                    blocks.append(.blockquote(quoteLines.joined(separator: "\n")))
                    continue
                }

                // List item
                if let (marker, content) = parseListItem(line) {
                    blocks.append(.listItem(marker: marker, text: content))
                    idx += 1
                    continue
                }

                // Plain paragraph (group consecutive plain lines)
                var paraLines: [String] = [line]
                idx += 1
                while idx < rawLines.count {
                    let next = rawLines[idx]
                    let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty
                        || parseFenceStart(next) != nil
                        || parseHeading(next) != nil
                        || isHorizontalRule(nextTrimmed)
                        || isBlockquote(next)
                        || parseListItem(next) != nil {
                        break
                    }
                    paraLines.append(next)
                    idx += 1
                }
                blocks.append(.paragraph(paraLines.joined(separator: "\n")))
            }

            return blocks
        }

        private mutating func emitMarkdownBlock(_ block: MarkdownBlock, pad: String) throws -> String {
            let linkHandler = ".onLink { emit(\"\(OpenUILoomActionDecoder.linkEventName)\", url) }"
            switch block {
            case let .paragraph(text):
                let out = "\(pad)Text(\"\(LoomEmitter.escapeLoomString(text))\").font(.body).color(.text).markdown(.rich)\(linkHandler)"
                try chargeBytes(out)
                return out

            case let .heading(level, text):
                let fontStyle: String
                switch level {
                case ...1: fontStyle = ".title"
                case 2: fontStyle = ".title2"
                case 3: fontStyle = ".headline"
                default: fontStyle = ".subheadline"
                }
                let weightMod = level >= 4 ? ".bold()" : ""
                let out = "\(pad)Text(\"\(LoomEmitter.escapeLoomString(text))\").font(\(fontStyle))\(weightMod).color(.text).markdown(.rich)\(linkHandler)"
                try chargeBytes(out)
                return out

            case let .codeBlock(language, code):
                var lines: [String] = []
                lines.append("\(pad)VStack(spacing: 6, alignment: .leading) {")
                if !language.isEmpty {
                    lines.append("\(pad)    Text(\"\(LoomEmitter.escapeLoomString(language.uppercased()))\").font(.footnote).bold().color(.secondary)")
                }
                lines.append("\(pad)    Text(\"\(LoomEmitter.escapeLoomString(code))\").font(.callout).monospaced().color(.text).selectable()")
                lines.append("\(pad)}.padding(12).fillWidth().background(.surface).cornerRadius(8).border(.separator, 1)")
                let out = lines.joined(separator: "\n")
                try chargeBytes(out)
                return out

            case let .blockquote(text):
                let lineCount = max(1, text.split(separator: "\n", omittingEmptySubsequences: false).count)
                let barHeight = min(140, max(20, lineCount * 20))
                let out = """
                \(pad)HStack(spacing: 10, alignment: .top) {
                \(pad)    Rect().fill(.secondary).frame(width: 3, height: \(barHeight)).cornerRadius(2)
                \(pad)    Text("\(LoomEmitter.escapeLoomString(text))").font(.body).color(.secondary).markdown(.rich)\(linkHandler).grow()
                \(pad)}.fillWidth()
                """
                try chargeBytes(out)
                return out

            case let .listItem(marker, text):
                let out = """
                \(pad)HStack(spacing: 6, alignment: .top) {
                \(pad)    Text("\(LoomEmitter.escapeLoomString(marker))").font(.body).bold().color(.accent)
                \(pad)    Text("\(LoomEmitter.escapeLoomString(text))").font(.body).color(.text).markdown(.rich)\(linkHandler).grow()
                \(pad)}.fillWidth()
                """
                try chargeBytes(out)
                return out

            case .divider:
                let out = "\(pad)Divider()"
                try chargeBytes(out)
                return out
            }
        }

        private mutating func emitMarkdown(props: PropObject, pad: String) throws -> String {
            let text = props["text"]?.asString ?? ""
            let blocks = Self.parseMarkdownBlocks(text)

            if blocks.isEmpty {
                let out = "\(pad)Text(\"\(LoomEmitter.escapeLoomString(text))\").font(.body).color(.text).markdown(.rich).onLink { emit(\"\(OpenUILoomActionDecoder.linkEventName)\", url) }"
                try chargeBytes(out)
                return out
            }

            if blocks.count == 1 {
                return try emitMarkdownBlock(blocks[0], pad: pad)
            }

            let innerPad = pad + "    "
            var rendered: [String] = []
            for block in blocks {
                rendered.append(try emitMarkdownBlock(block, pad: innerPad))
            }
            let header = "\(pad)VStack(spacing: 6, alignment: .leading) {\n"
            let footer = "\n\(pad)}.fillWidth()"
            try chargeBytes(header)
            try chargeBytes(footer)
            return "\(header)\(rendered.joined(separator: "\n"))\(footer)"
        }

        private mutating func emitBadgeOrTag(props: PropObject, pad: String, isBadge: Bool) throws -> String {
            let text = props["text"]?.asString ?? ""
            let colorToken = LoomEmitter.loomColorToken(props["color"]?.asString ?? (isBadge ? "accent" : "gray"))
            let radius = isBadge ? 999 : 6
            let out = "\(pad)Text(\"\(LoomEmitter.escapeLoomString(text))\").font(.caption).bold().color(\(colorToken)).padding(h: 8, v: 3).background(\(colorToken), opacity: 0.14).cornerRadius(\(radius))"
            try chargeBytes(out)
            return out
        }

        private mutating func emitCallout(props: PropObject, pad: String) throws -> String {
            let title = props["title"]?.asString ?? ""
            let body = props["body"]?.asString ?? ""
            let toneToken = LoomEmitter.loomColorToken(props["tone"]?.asString ?? "info")
            var lines: [String] = []
            lines.append("\(pad)HStack(spacing: 10, alignment: .top) {")
            lines.append("\(pad)    Rect().fill(\(toneToken)).frame(width: 4, height: \(body.isEmpty ? 20 : 38)).cornerRadius(2)")
            lines.append("\(pad)    VStack(spacing: 4, alignment: .leading) {")
            lines.append("\(pad)        Text(\"\(LoomEmitter.escapeLoomString(title))\").font(.headline).color(\(toneToken))")
            if !body.isEmpty {
                lines.append("\(pad)        Text(\"\(LoomEmitter.escapeLoomString(body))\").font(.body).color(.text)")
            }
            lines.append("\(pad)    }.grow()")
            lines.append("\(pad)}.padding(12).fillWidth().background(\(toneToken), opacity: 0.10).cornerRadius(10).border(\(toneToken), 1, opacity: 0.28)")
            let out = lines.joined(separator: "\n")
            try chargeBytes(out)
            return out
        }

        private mutating func emitImage(props: PropObject, pad: String) throws -> String {
            let src = props["src"]?.asString ?? ""
            let alt = props["alt"]?.asString ?? "Image"
            let w = LoomEmitter.boundedInt(props["width"]?.asDouble, fallback: 0, range: 0...1024)
            let h = LoomEmitter.boundedInt(props["height"]?.asDouble, fallback: 0, range: 0...1024)

            let out: String
            // Under Loom .untrusted sandbox, only plain SF Symbol / bundle names are admitted by Image().
            if LoomRuntimeLimits.isPlainImageName(src) {
                let fw = w > 0 ? w : 24
                let fh = h > 0 ? h : 24
                out = "\(pad)Image(\"\(LoomEmitter.escapeLoomString(src))\").color(.accent).frame(width: \(fw), height: \(fh)).accessibilityLabel(\"\(LoomEmitter.escapeLoomString(alt))\")"
            } else {
                // Remote URL or non-symbol asset: render a safe native media placeholder card (zero network I/O in untrusted VM).
                let boxHeight = h > 0 ? min(max(h, 64), 240) : 96
                out = """
                \(pad)HStack(spacing: 12, alignment: .center) {
                \(pad)    Image("photo").color(.secondary).frame(width: 28, height: 28)
                \(pad)    VStack(spacing: 2, alignment: .leading) {
                \(pad)        Text("\(LoomEmitter.escapeLoomString(alt))").font(.headline).color(.text)
                \(pad)        Text("\(LoomEmitter.escapeLoomString(src.isEmpty ? "Sandboxed media placeholder" : src))").font(.caption).color(.secondary).lineLimit(1)
                \(pad)    }.grow()
                \(pad)}.padding(12).frame(height: \(boxHeight)).fillWidth().background(.surface).cornerRadius(10).border(.separator, 1)
                """
            }
            try chargeBytes(out)
            return out
        }

        /// `Icon(name, color?, size?)`: SF Symbol / theme image under the same `.untrusted` plain-name rule as `Image`.
        private mutating func emitIcon(props: PropObject, pad: String) throws -> String {
            let rawName = props["name"]?.asString ?? ""
            // Unknown or unsafe names degrade to a neutral symbol instead of an empty frame or a file lookup.
            let name = LoomRuntimeLimits.isPlainImageName(rawName) ? rawName : "questionmark.circle"
            let size = LoomEmitter.boundedInt(props["size"]?.asDouble, fallback: 20, range: 8...256)
            let color = LoomEmitter.loomColorToken(props["color"]?.asString ?? "accent")
            let out = "\(pad)Image(\"\(LoomEmitter.escapeLoomString(name))\").color(\(color)).frame(width: \(size), height: \(size)).accessibilityLabel(\"\(LoomEmitter.escapeLoomString(rawName))\")"
            try chargeBytes(out)
            return out
        }

        /// `Link(text, url)`: inline accent link routed through the same `open_url` allowlist as `@OpenUrl`.
        private mutating func emitLink(_ node: ElementNode, props: PropObject, pad: String) throws -> String {
            let text = props["text"]?.asString ?? props["url"]?.asString ?? ""
            let url = props["url"]?.asString ?? ""
            let linkID = nextID(prefix: "link", node: node)
            let escURL = LoomEmitter.escapeLoomString(url)
            let out = "\(pad)Text(\"\(LoomEmitter.escapeLoomString(text))\").font(.body).color(.accent).underline().cursor(\"pointingHand\").onTap { emit(\"\(OpenUILoomActionDecoder.actionEventName)\", \"open_url\", \"\(escURL)\") }.accessibilityLabel(\"\(LoomEmitter.escapeLoomString(text))\").id(\"\(linkID)\")"
            try chargeBytes(out)
            return out
        }

        private mutating func emitCode(props: PropObject, pad: String) throws -> String {
            let text = props["text"]?.asString ?? ""
            let lang = props["language"]?.asString ?? ""
            var lines: [String] = []
            lines.append("\(pad)VStack(spacing: 6, alignment: .leading) {")
            if !lang.isEmpty {
                lines.append("\(pad)    Text(\"\(LoomEmitter.escapeLoomString(lang.uppercased()))\").font(.footnote).bold().color(.secondary)")
            }
            lines.append("\(pad)    Text(\"\(LoomEmitter.escapeLoomString(text))\").font(.callout).monospaced().color(.text).selectable()")
            lines.append("\(pad)}.padding(12).fillWidth().background(.surface).cornerRadius(8).border(.separator, 1)")
            let out = lines.joined(separator: "\n")
            try chargeBytes(out)
            return out
        }

        private mutating func emitQuote(props: PropObject, pad: String) throws -> String {
            let text = props["text"]?.asString ?? ""
            let author = props["author"]?.asString ?? ""
            var lines: [String] = []
            lines.append("\(pad)HStack(spacing: 10, alignment: .top) {")
            lines.append("\(pad)    Rect().fill(.secondary).frame(width: 3, height: \(author.isEmpty ? 22 : 38)).cornerRadius(2)")
            lines.append("\(pad)    VStack(spacing: 4, alignment: .leading) {")
            lines.append("\(pad)        Text { Span(\"\(LoomEmitter.escapeLoomString(text))\").italic() }.font(.body).color(.text)")
            if !author.isEmpty {
                lines.append("\(pad)        Text(\"— \(LoomEmitter.escapeLoomString(author))\").font(.caption).color(.secondary)")
            }
            lines.append("\(pad)    }.grow()")
            lines.append("\(pad)}.padding(h: 8, v: 4).fillWidth()")
            let out = lines.joined(separator: "\n")
            try chargeBytes(out)
            return out
        }

        // MARK: - Data & Charts Emitters

        private mutating func emitMetric(props: PropObject, pad: String) throws -> String {
            let label = props["label"]?.asString ?? ""
            let value = props["value"]?.asDisplayString ?? "0"
            let delta = props["delta"]?.asString
            let toneToken = LoomEmitter.loomColorToken(props["tone"]?.asString ?? "green")

            var lines: [String] = []
            lines.append("\(pad)VStack(spacing: 4, alignment: .leading) {")
            lines.append("\(pad)    Text(\"\(LoomEmitter.escapeLoomString(label))\").font(.caption).color(.secondary)")
            lines.append("\(pad)    Text(\"\(LoomEmitter.escapeLoomString(value))\").font(.title).bold().color(.text)")
            if let delta, !delta.isEmpty {
                lines.append("\(pad)    Text(\"\(LoomEmitter.escapeLoomString(delta))\").font(.caption).bold().color(\(toneToken))")
            }
            lines.append("\(pad)}.padding(12).fillWidth().background(.surface).cornerRadius(10).border(.separator, 1)")
            let out = lines.joined(separator: "\n")
            try chargeBytes(out)
            return out
        }

        private mutating func emitProgress(props: PropObject, pad: String) throws -> String {
            let rawVal = props["value"]?.asDouble.flatMap { $0.isFinite ? $0 : nil } ?? 0.0
            let explicitMax = props["max"]?.asDouble.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
            let maxVal = max(0.0001, explicitMax ?? (rawVal > 1.0 ? 100.0 : 1.0))
            let ratio = rawVal / maxVal
            let fraction = ratio.isFinite ? min(1.0, max(0.0, ratio)) : 0.0
            let label = props["label"]?.asString ?? ""
            let tint = LoomEmitter.loomColorToken(props["color"]?.asString ?? "accent")
            let pct = LoomEmitter.boundedInt(fraction * 100.0, fallback: 0, range: 0...100)
            let pctText = "\(pct)%"

            var lines: [String] = []
            lines.append("\(pad)VStack(spacing: 6, alignment: .leading) {")
            if !label.isEmpty {
                lines.append("\(pad)    HStack(spacing: 8, alignment: .center) {")
                lines.append("\(pad)        Text(\"\(LoomEmitter.escapeLoomString(label))\").font(.subheadline).color(.text)")
                lines.append("\(pad)        Spacer()")
                lines.append("\(pad)        Text(\"\(pctText)\").font(.caption).bold().color(.secondary)")
                lines.append("\(pad)    }.fillWidth()")
            }
            lines.append("\(pad)    Progress(\(LoomEmitter.formatNumber(fraction))).tint(\(tint)).fillWidth().accessibilityLabel(\"\(LoomEmitter.escapeLoomString(label.isEmpty ? "Progress" : label))\")")
            lines.append("\(pad)}.fillWidth()")
            let out = lines.joined(separator: "\n")
            try chargeBytes(out)
            return out
        }

        private mutating func emitTable(_ node: ElementNode, props: PropObject, pad: String) throws -> String {
            let rawHeaders = props["headers"]?.arrayValue?.items.map { $0.asDisplayString } ?? []
            let rawRows = props["rows"]?.arrayValue?.items ?? []
            let caption = props["caption"]?.asString

            var remainingCells = policy.maxTableCells
            let headers = Array(rawHeaders.prefix(remainingCells))
            remainingCells -= headers.count

            var emittedRows: [[String]] = []
            for rowVal in rawRows.prefix(policy.maxCollectionItems) {
                guard remainingCells > 0 else { break }
                let rawCells = rowVal.arrayValue?.items.map { $0.asDisplayString } ?? [rowVal.asDisplayString]
                let cappedCells = Array(rawCells.prefix(remainingCells))
                guard !cappedCells.isEmpty else { continue }
                remainingCells -= cappedCells.count
                emittedRows.append(cappedCells)
            }

            var lines: [String] = []
            func appendLine(_ line: String) throws {
                try chargeBytes(line + "\n")
                lines.append(line)
            }

            try appendLine("\(pad)VStack(spacing: 0, alignment: .leading) {")
            if let caption, !caption.isEmpty {
                try appendLine("\(pad)    Text(\"\(LoomEmitter.escapeLoomString(caption))\").font(.caption).color(.secondary).padding(h: 12, v: 6)")
            }
            if !headers.isEmpty {
                try appendLine("\(pad)    HStack(spacing: 8, alignment: .center) {")
                for h in headers {
                    try appendLine("\(pad)        Text(\"\(LoomEmitter.escapeLoomString(h))\").font(.caption).bold().color(.secondary).grow()")
                }
                try appendLine("\(pad)    }.padding(h: 12, v: 8).fillWidth().background(.surface)")
                try appendLine("\(pad)    Divider()")
            }
            for (rIdx, cells) in emittedRows.enumerated() {
                try appendLine("\(pad)    HStack(spacing: 8, alignment: .center) {")
                for cell in cells {
                    try appendLine("\(pad)        Text(\"\(LoomEmitter.escapeLoomString(cell))\").font(.callout).color(.text).grow()")
                }
                try appendLine("\(pad)    }.padding(h: 12, v: 8).fillWidth()")
                if rIdx + 1 < emittedRows.count {
                    try appendLine("\(pad)    Divider()")
                }
            }
            try appendLine("\(pad)}.fillWidth().background(.card).cornerRadius(10).border(.separator, 1)")
            return lines.joined(separator: "\n")
        }

        private mutating func emitList(_ node: ElementNode, props: PropObject, depth: Int, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let rawItems = props["items"]?.arrayValue?.items ?? []
            let items = Array(rawItems.prefix(policy.maxCollectionItems))
            let ordered = props["ordered"]?.asBool ?? false

            var lines: [String] = []
            let header = "\(pad)VStack(spacing: 8, alignment: .leading) {"
            try chargeBytes(header + "\n")
            lines.append(header)
            for (idx, item) in items.enumerated() {
                if case let .element(el) = item.kind {
                    lines.append(try emitNode(el, depth: depth + 1, indent: indent + 4))
                } else {
                    let prefix = ordered ? "\(idx + 1)." : "•"
                    let text = item.asDisplayString
                    let itemBlock = """
                    \(pad)    HStack(spacing: 8, alignment: .top) {
                    \(pad)        Text("\(prefix)").font(.body).bold().color(.accent)
                    \(pad)        Text("\(LoomEmitter.escapeLoomString(text))").font(.body).color(.text).grow()
                    \(pad)    }.fillWidth()
                    """
                    try chargeBytes(itemBlock + "\n")
                    lines.append(itemBlock)
                }
            }
            let footer = "\(pad)}.fillWidth()"
            try chargeBytes(footer)
            lines.append(footer)
            return lines.joined(separator: "\n")
        }

        private mutating func emitListItem(props: PropObject, pad: String) throws -> String {
            let title = props["title"]?.asString ?? ""
            let subtitle = props["subtitle"]?.asString ?? ""
            let trailing = props["trailing"]?.asString ?? ""
            let badge = props["badge"]?.asString ?? ""

            var lines: [String] = []
            lines.append("\(pad)HStack(spacing: 10, alignment: .center) {")
            lines.append("\(pad)    VStack(spacing: 2, alignment: .leading) {")
            lines.append("\(pad)        Text(\"\(LoomEmitter.escapeLoomString(title))\").font(.body).bold().color(.text)")
            if !subtitle.isEmpty {
                lines.append("\(pad)        Text(\"\(LoomEmitter.escapeLoomString(subtitle))\").font(.caption).color(.secondary)")
            }
            lines.append("\(pad)    }.grow()")
            if !badge.isEmpty {
                lines.append("\(pad)    Text(\"\(LoomEmitter.escapeLoomString(badge))\").font(.caption).bold().color(.accent).padding(h: 8, v: 3).background(.accent, opacity: 0.14).cornerRadius(999)")
            }
            if !trailing.isEmpty {
                lines.append("\(pad)    Text(\"\(LoomEmitter.escapeLoomString(trailing))\").font(.callout).color(.secondary)")
            }
            lines.append("\(pad)}.padding(h: 12, v: 8).fillWidth().background(.surface).cornerRadius(8)")
            let out = lines.joined(separator: "\n")
            try chargeBytes(out)
            return out
        }

        private mutating func emitUnifiedChart(_ node: ElementNode, props: PropObject, pad: String) throws -> String {
            let kind = (props["kind"]?.asString ?? "line").lowercased()
            switch kind {
            case "bar", "bars":
                return try emitNativeChart(node, props: props, chartType: ".bars", showPreview: false, pad: pad)
            case "stackedbar", "stackedbars":
                return try emitNativeChart(node, props: props, chartType: ".stackedBars", showPreview: false, pad: pad)
            case "area":
                return try emitNativeChart(node, props: props, chartType: ".area", showPreview: false, pad: pad)
            case "stackedarea":
                return try emitNativeChart(node, props: props, chartType: ".stackedArea", showPreview: false, pad: pad)
            case "percent":
                return try emitNativeChart(node, props: props, chartType: ".percent", showPreview: false, pad: pad)
            case "step":
                return try emitNativeChart(node, props: props, chartType: ".step", showPreview: false, pad: pad)
            case "pie":
                return try emitPieChart(node, props: props, pad: pad)
            default:
                return try emitNativeChart(node, props: props, chartType: ".line", showPreview: true, pad: pad)
            }
        }

        private mutating func emitNativeChart(
            _ node: ElementNode,
            props: PropObject,
            chartType: String,
            showPreview: Bool,
            pad: String
        ) throws -> String {
            let title = props["title"]?.asString ?? "Chart"
            let parsedSeries = parseChartSeries(props["series"])
            let rawLabels = Array((props["labels"]?.arrayValue?.items ?? []).prefix(policy.maxChartPointsPerSeries))
            let pointCount = min(
                policy.maxChartPointsPerSeries,
                max(
                    rawLabels.count,
                    parsedSeries.map(\.values.count).max() ?? 0
                )
            )
            guard !parsedSeries.isEmpty, pointCount > 0 else {
                let placeholder = "\(pad)VStack(spacing: 6, alignment: .leading) { Text(\"\(LoomEmitter.escapeLoomString(title))\").font(.headline); Text(\"Streaming chart data...\").font(.caption).color(.secondary) }.padding(12).fillWidth().background(.card).cornerRadius(12)"
                try chargeBytes(placeholder)
                return placeholder
            }

            let chartID = nextID(prefix: "chart", node: node)
            let dataSlot = "oui_\(chartID)_data"
            let rangeSlot = "oui_\(chartID)_range"
            let visSlot = "oui_\(chartID)_vis"

            // Resolve X coordinates deterministically: real UTC timestamps if all labels are dates/timestamps,
            // otherwise empty `[]` so Loom uses synthetic natural indices `0..<pointCount` without fake dates.
            let resolvedTimestamps = Self.parseChartTimestamps(from: rawLabels, expectedCount: pointCount)
            let xCoordLiteral: String
            let categoricalLabels: [String]
            if let timestamps = resolvedTimestamps {
                xCoordLiteral = timestamps.map { LoomEmitter.formatNumber($0) }.joined(separator: ", ")
                categoricalLabels = []
            } else {
                xCoordLiteral = ""
                let displayLabels = rawLabels.map { $0.asDisplayString }
                categoricalLabels = displayLabels.contains(where: { !$0.isEmpty }) ? displayLabels : []
            }

            let seriesLiterals = parsedSeries.map { s -> String in
                let padded = (0..<pointCount).map { i -> String in
                    let v = (i < s.values.count ? s.values[i] : nil) ?? 0.0
                    return LoomEmitter.formatNumber(v)
                }
                let escColor = LoomEmitter.escapeLoomString(s.color)
                return "[\"id\": \"\(LoomEmitter.escapeLoomString(s.id))\", \"name\": \"\(LoomEmitter.escapeLoomString(s.name))\", \"color\": \"\(escColor)\", \"darkColor\": \"\(escColor)\", \"values\": [\(padded.joined(separator: ", "))]]"
            }
            let visLiterals = parsedSeries.map { "\"\(LoomEmitter.escapeLoomString($0.id))\"" }

            let dataLiteral = "[\"x\": [\(xCoordLiteral)], \"series\": [\(seriesLiterals.joined(separator: ", "))]]"
            try declareState(slotName: dataSlot, logicalName: nil, initialLiteral: dataLiteral)
            try declareState(slotName: rangeSlot, logicalName: nil, initialLiteral: "[0.0, 1.0]")
            try declareState(slotName: visSlot, logicalName: nil, initialLiteral: "[\(visLiterals.joined(separator: ", "))]")

            modelOwnedSlotNames.insert(dataSlot)
            chartVisibleSlots[visSlot] = parsedSeries.map(\.id)
            chartRangeSlots.insert(rangeSlot)

            var lines: [String] = []
            func appendLine(_ line: String) throws {
                try chargeBytes(line + "\n")
                lines.append(line)
            }

            try appendLine("\(pad)VStack(spacing: 8, alignment: .leading) {")
            try appendLine("\(pad)    Chart(type: \(chartType), series: \(dataSlot).series, x: \(dataSlot).x, range: $\(rangeSlot), visible: $\(visSlot), title: \"\(LoomEmitter.escapeLoomString(title))\", style: .glass).height(220).id(\"\(chartID)\")")

            if !categoricalLabels.isEmpty {
                let sampledLabels: [String]
                if categoricalLabels.count <= 12 {
                    sampledLabels = categoricalLabels
                } else {
                    let maxLabels = 12
                    sampledLabels = (0..<maxLabels).map { i in
                        let idx = (i * (categoricalLabels.count - 1)) / (maxLabels - 1)
                        return categoricalLabels[idx]
                    }
                }
                try appendLine("\(pad)    HStack(spacing: 4, alignment: .center) {")
                for lbl in sampledLabels {
                    try appendLine("\(pad)        Text(\"\(LoomEmitter.escapeLoomString(lbl))\").font(.caption).color(.secondary).grow()")
                }
                try appendLine("\(pad)    }.fillWidth()")
            }

            if showPreview && pointCount >= 3 {
                try appendLine("\(pad)    ChartPreview(type: \(chartType), series: \(dataSlot).series, x: \(dataSlot).x, range: $\(rangeSlot), visible: $\(visSlot), minRange: 0.1).height(48)")
            }
            if parsedSeries.count > 1 {
                try appendLine("\(pad)    ChartLegend(series: \(dataSlot).series, visible: $\(visSlot), style: .glass)")
            }
            try appendLine("\(pad)}.padding(12).fillWidth().background(.card).cornerRadius(12).border(.separator, 1)")
            return lines.joined(separator: "\n")
        }

        private mutating func emitPieChart(_ node: ElementNode, props: PropObject, pad: String) throws -> String {
            let title = props["title"]?.asString ?? "Breakdown"
            let maxSlices = min(policy.maxChartPointsPerSeries, 64)
            let rawSlices = Array((props["slices"]?.arrayValue?.items ?? props["series"]?.arrayValue?.items ?? []).prefix(maxSlices))
            let centerText = props["centerText"]?.asString

            let palette = ["#2481cc", "#34C759", "#FF9500", "#AF52DE", "#FF2D55", "#5AC8FA"]
            struct ValidSlice {
                let index: Int
                let name: String
                let value: Double
                let color: String
            }

            var validSlices: [ValidSlice] = []
            var rawTotal = 0.0
            for (idx, sliceVal) in rawSlices.enumerated() {
                let obj = sliceVal.objectValue
                let name = obj?["name"]?.asString ?? obj?["label"]?.asString ?? "Slice \(idx + 1)"
                let rawValue = obj?["value"]?.asDouble ?? obj?["count"]?.asDouble ?? sliceVal.asDouble ?? 0.0
                guard rawValue.isFinite, rawValue > 0 else { continue }
                let nextTotal = rawTotal + rawValue
                guard nextTotal.isFinite else { continue }
                rawTotal = nextTotal
                let color = LoomEmitter.resolveHexColor(obj?["color"]?.asString, fallback: palette[idx % palette.count])
                validSlices.append(ValidSlice(index: idx, name: name, value: rawValue, color: color))
            }

            guard !validSlices.isEmpty, rawTotal.isFinite, rawTotal > 0 else {
                let placeholder = "\(pad)VStack(spacing: 6, alignment: .leading) { Text(\"\(LoomEmitter.escapeLoomString(title))\").font(.headline); Text(\"Streaming pie chart...\").font(.caption).color(.secondary) }.padding(12).fillWidth().background(.card).cornerRadius(12)"
                try chargeBytes(placeholder)
                return placeholder
            }

            let hasFractional = validSlices.contains { $0.value.rounded() != $0.value }
            let needsScaling = hasFractional || rawTotal < 100.0 || rawTotal > 1_000_000.0

            var items: [String] = []
            items.reserveCapacity(validSlices.count)
            for slice in validSlices {
                let normalizedCount: Int
                if needsScaling {
                    let scaled = (slice.value / rawTotal) * 1_000_000.0
                    normalizedCount = LoomEmitter.boundedInt(scaled, fallback: 1, range: 1...1_000_000)
                } else {
                    normalizedCount = LoomEmitter.boundedInt(slice.value, fallback: 1, range: 1...1_000_000)
                }
                let escColor = LoomEmitter.escapeLoomString(slice.color)
                items.append("[\"id\": \"s\(slice.index)\", \"count\": \(normalizedCount), \"color\": \"\(escColor)\", \"badge\": \"\(LoomEmitter.escapeLoomString(slice.name))\"]")
            }

            let pieID = nextID(prefix: "pie", node: node)
            let slot = "oui_\(pieID)_items"
            try declareState(slotName: slot, logicalName: nil, initialLiteral: "[\(items.joined(separator: ", "))]")
            modelOwnedSlotNames.insert(slot)

            let label = centerText ?? LoomEmitter.formatNumber(rawTotal)
            let out = """
            \(pad)VStack(spacing: 8, alignment: .leading) {
            \(pad)    Text("\(LoomEmitter.escapeLoomString(title))").font(.headline).color(.text)
            \(pad)    PieChart(\(slot), text: "\(LoomEmitter.escapeLoomString(label))").height(210).id("\(pieID)")
            \(pad)}.padding(12).fillWidth().background(.card).cornerRadius(12).border(.separator, 1)
            """
            try chargeBytes(out)
            return out
        }

        private mutating func emitSparkline(_ node: ElementNode, props: PropObject, pad: String) throws -> String {
            let rawItems = Array((props["values"]?.arrayValue?.items ?? []).prefix(policy.maxChartPointsPerSeries))
            let parsedValues: [Double?] = rawItems.map { item in
                guard let d = item.asDouble, d.isFinite else { return nil }
                return d
            }
            let label = props["label"]?.asString ?? ""
            let color = LoomEmitter.resolveHexColor(props["color"]?.asString, fallback: "#2481cc")
            guard !parsedValues.isEmpty, parsedValues.contains(where: { $0 != nil }) else {
                let placeholder = "\(pad)Rect().fill(.surface).frame(height: 44).cornerRadius(6)"
                try chargeBytes(placeholder)
                return placeholder
            }

            let sparkID = nextID(prefix: "spark", node: node)
            let dataSlot = "oui_\(sparkID)_data"
            let vals = parsedValues.map { LoomEmitter.formatNumber($0 ?? 0.0) }
            let escColor = LoomEmitter.escapeLoomString(color)
            let literal = "[\"x\": [], \"series\": [[\"id\": \"sp\", \"name\": \"\(LoomEmitter.escapeLoomString(label.isEmpty ? "Trend" : label))\", \"color\": \"\(escColor)\", \"values\": [\(vals.joined(separator: ", "))]]]]"
            try declareState(slotName: dataSlot, logicalName: nil, initialLiteral: literal)
            modelOwnedSlotNames.insert(dataSlot)

            var lines: [String] = []
            lines.append("\(pad)VStack(spacing: 4, alignment: .leading) {")
            if !label.isEmpty {
                lines.append("\(pad)    Text(\"\(LoomEmitter.escapeLoomString(label))\").font(.caption).color(.secondary)")
            }
            lines.append("\(pad)    Chart(type: .line, series: \(dataSlot).series, x: \(dataSlot).x, header: false, animated: false).height(56).id(\"\(sparkID)\")")
            lines.append("\(pad)}.fillWidth()")
            let out = lines.joined(separator: "\n")
            try chargeBytes(out)
            return out
        }

        // MARK: - Forms & Interactive Controls Emitters

        private mutating func emitForm(_ node: ElementNode, props: PropObject, depth: Int, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let name = props["name"]?.asString ?? "form"
            let previousScope = currentFormScope
            let encodedScope = LoomEmitter.encodeSlotSegment(name)
            currentFormScope = previousScope.map { "\($0)__\(encodedScope)" } ?? encodedScope
            defer { currentFormScope = previousScope }

            let children = extractChildElements(props["children"])
            var inner: [String] = []
            for child in children {
                inner.append(try emitNode(child, depth: depth + 1, indent: indent + 4))
            }
            if inner.isEmpty {
                let empty = "\(pad)    Spacer()"
                try chargeBytes(empty)
                inner.append(empty)
            }
            let header = "\(pad)VStack(spacing: 12, alignment: .leading) {\n"
            let footer = "\n\(pad)}.padding(14).fillWidth().background(.card).cornerRadius(12).border(.separator, 1).id(\"form_\(LoomEmitter.sanitizeIdentifier(name))\")"
            try chargeBytes(header)
            try chargeBytes(footer)
            return "\(header)\(inner.joined(separator: "\n"))\(footer)"
        }

        private mutating func emitFormControl(_ node: ElementNode, props: PropObject, depth: Int, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let label = props["label"]?.asString ?? ""
            let hint = props["hint"]?.asString ?? ""
            let required = props["required"]?.asBool ?? false
            let labelText = required ? "\(label) *" : label

            var lines: [String] = []
            let header = "\(pad)VStack(spacing: 6, alignment: .leading) {"
            try chargeBytes(header + "\n")
            lines.append(header)
            if !labelText.isEmpty {
                let labelLine = "\(pad)    Text(\"\(LoomEmitter.escapeLoomString(labelText))\").font(.subheadline).bold().color(.text)"
                try chargeBytes(labelLine + "\n")
                lines.append(labelLine)
            }
            if case let .element(controlEl)? = props["control"]?.kind {
                lines.append(try emitNode(controlEl, depth: depth + 1, indent: indent + 4))
            }
            if !hint.isEmpty {
                let hintLine = "\(pad)    Text(\"\(LoomEmitter.escapeLoomString(hint))\").font(.caption).color(.secondary)"
                try chargeBytes(hintLine + "\n")
                lines.append(hintLine)
            }
            let footer = "\(pad)}.fillWidth()"
            try chargeBytes(footer)
            lines.append(footer)
            return lines.joined(separator: "\n")
        }

        private mutating func emitInput(_ node: ElementNode, props: PropObject, pad: String, multiline: Bool) throws -> String {
            let placeholder = props["placeholder"]?.asString ?? (multiline ? "Enter details..." : "Enter value...")
            let inputType = props["type"]?.asString?.lowercased() ?? "text"
            let logicalName = props["name"]?.asString
            let fieldID = nextID(prefix: multiline ? "textarea" : "input", node: node)

            let isSecretInput = !multiline && (
                inputType == "password"
                    || inputType == "secret"
                    || inputType == "otp"
                    || inputType == "pin"
            )

            if isSecretInput {
                // Secret/password isolation: NEVER bind to a Loom state slot or emit secret defaults.
                if let binding = props["value"]?.bindingValue {
                    let boundSlot = LoomEmitter.stateSlotName(for: binding.target)
                    markSecretSlot(boundSlot)
                }
                let baseSecretKey = logicalName ?? props["value"]?.bindingValue?.target ?? fieldID
                let secretKey = currentFormScope.map { "\($0).\(baseSecretKey)" } ?? baseSecretKey
                let out = "\(pad)TextField(\"\(LoomEmitter.escapeLoomString(placeholder))\").secure(true).secretField(\"\(LoomEmitter.escapeLoomString(secretKey))\").fillWidth().accessibilityLabel(\"\(LoomEmitter.escapeLoomString(logicalName ?? placeholder))\").id(\"\(fieldID)\")"
                try chargeBytes(out)
                return out
            }

            let slot = try resolveFieldSlot(
                node: node,
                propValue: props["value"],
                logicalName: logicalName,
                prefix: multiline ? "ta" : "in",
                defaultLiteral: "\"\(LoomEmitter.escapeLoomString(props["value"]?.asString ?? ""))\""
            )
            var mods = ".fillWidth().accessibilityLabel(\"\(LoomEmitter.escapeLoomString(logicalName ?? placeholder))\").id(\"\(fieldID)\")"
            if multiline {
                let rows = LoomEmitter.boundedInt(props["rows"]?.asDouble, fallback: 4, range: 2...10)
                mods = ".lineLimit(\(rows))\(mods)"
            }
            let out = "\(pad)TextField(\"\(LoomEmitter.escapeLoomString(placeholder))\", text: $\(slot))\(mods)"
            try chargeBytes(out)
            return try attachValidation(
                to: out,
                slot: slot,
                logicalName: logicalName ?? props["value"]?.bindingValue?.target ?? fieldID,
                rules: props["rules"],
                pad: pad
            )
        }

        /// Spec §5.4: when a field carries a non-empty `rules` object, declares an `<slot>_err`
        /// state slot and renders the inline error text beneath the control. The host writes the
        /// first failing message into the slot on submit and clears it once the field passes.
        private mutating func attachValidation(
            to controlSource: String,
            slot: String,
            logicalName: String,
            rules: OpenUILang.PropValue?,
            pad: String
        ) throws -> String {
            guard let rules, let rulesObject = rules.objectValue, !rulesObject.isEmpty else {
                return controlSource
            }
            let errorSlot = "\(slot)_err"
            try declareState(slotName: errorSlot, logicalName: nil, initialLiteral: "\"\"")
            fieldValidation[slot] = OpenUILoomFieldValidation(
                slot: slot,
                logicalName: logicalName,
                errorSlot: errorSlot,
                rules: rules
            )
            let header = "\(pad)VStack(spacing: 4, alignment: .leading) {"
            let errorLines = [
                "\(pad)    if \(errorSlot) != \"\" {",
                "\(pad)        Text(\(errorSlot)).font(.caption).color(.red).id(\"\(errorSlot)\")",
                "\(pad)    }",
                "\(pad)}.fillWidth()",
            ]
            try chargeBytes(header + "\n")
            for line in errorLines { try chargeBytes(line + "\n") }
            let indentedControl = controlSource
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { "    \($0)" }
                .joined(separator: "\n")
            return ([header, indentedControl] + errorLines).joined(separator: "\n")
        }

        private mutating func emitToggleControl(_ node: ElementNode, props: PropObject, pad: String, prefix: String) throws -> String {
            let label = props["label"]?.asString ?? ""
            let logicalName = props["name"]?.asString ?? (label.isEmpty ? nil : label)
            let initialBool = props["value"]?.asBool ?? false
            let slot = try resolveFieldSlot(
                node: node,
                propValue: props["value"],
                logicalName: logicalName,
                prefix: prefix,
                defaultLiteral: initialBool ? "true" : "false"
            )
            let ctrlID = nextID(prefix: prefix, node: node)
            let out = """
            \(pad)HStack(spacing: 10, alignment: .center) {
            \(pad)    Text("\(LoomEmitter.escapeLoomString(label))").font(.body).color(.text).grow()
            \(pad)    Toggle(isOn: $\(slot)).accessibilityLabel("\(LoomEmitter.escapeLoomString(label))").id("\(ctrlID)")
            \(pad)}.fillWidth()
            """
            try chargeBytes(out)
            return out
        }

        private mutating func emitSlider(_ node: ElementNode, props: PropObject, pad: String) throws -> String {
            let rawMin = props["min"]?.asDouble.flatMap { $0.isFinite ? $0 : nil } ?? 0.0
            let minV = min(1e12, max(-1e12, rawMin))
            let rawMax = props["max"]?.asDouble.flatMap { $0.isFinite ? $0 : nil } ?? 100.0
            let clampedMax = min(1e12, max(-1e12, rawMax))
            let maxV = clampedMax > minV ? clampedMax : (minV + 1.0)
            let stepV = props["step"]?.asDouble.flatMap { ($0.isFinite && $0 > 0) ? min($0, maxV - minV) : nil }
            let label = props["label"]?.asString ?? ""
            let logicalName = props["name"]?.asString ?? (label.isEmpty ? nil : label)
            let rawInitial = props["value"]?.asDouble.flatMap { $0.isFinite ? $0 : nil } ?? minV
            let initialVal = min(maxV, max(minV, rawInitial))
            let slot = try resolveFieldSlot(
                node: node,
                propValue: props["value"],
                logicalName: logicalName,
                prefix: "sl",
                defaultLiteral: LoomEmitter.formatNumber(initialVal)
            )
            let ctrlID = nextID(prefix: "slider", node: node)
            let stepArg = stepV.map { ", step: \(LoomEmitter.formatNumber($0))" } ?? ""

            var lines: [String] = []
            lines.append("\(pad)VStack(spacing: 4, alignment: .leading) {")
            lines.append("\(pad)    HStack(spacing: 8, alignment: .center) {")
            if !label.isEmpty {
                lines.append("\(pad)        Text(\"\(LoomEmitter.escapeLoomString(label))\").font(.subheadline).color(.text)")
            }
            lines.append("\(pad)        Spacer()")
            lines.append("\(pad)        Text(\"\\(round(\(slot)))\").font(.caption).bold().color(.accent)")
            lines.append("\(pad)    }.fillWidth()")
            lines.append("\(pad)    Slider(value: $\(slot), min: \(LoomEmitter.formatNumber(minV)), max: \(LoomEmitter.formatNumber(maxV))\(stepArg)).fillWidth().accessibilityLabel(\"\(LoomEmitter.escapeLoomString(label.isEmpty ? "Slider" : label))\").id(\"\(ctrlID)\")")
            lines.append("\(pad)}.fillWidth()")
            let out = lines.joined(separator: "\n")
            try chargeBytes(out)
            return out
        }

        private mutating func emitSelect(_ node: ElementNode, props: PropObject, pad: String) throws -> String {
            let rawItems = Array((props["items"]?.arrayValue?.items ?? []).prefix(policy.maxSelectOptions))
            var options: [(value: String, label: String)] = []
            for item in rawItems {
                if case let .element(el) = item.kind {
                    let v = el.props["value"]?.asString ?? el.props["label"]?.asString ?? ""
                    let l = el.props["label"]?.asString ?? v
                    options.append((v, l))
                } else if let obj = item.objectValue {
                    let v = obj["value"]?.asString ?? obj["label"]?.asString ?? ""
                    let l = obj["label"]?.asString ?? v
                    options.append((v, l))
                } else {
                    let s = item.asDisplayString
                    options.append((s, s))
                }
            }
            guard !options.isEmpty else {
                let placeholder = props["placeholder"]?.asString ?? "Select..."
                let out = "\(pad)Text(\"\(LoomEmitter.escapeLoomString(placeholder))\").font(.caption).color(.secondary)"
                try chargeBytes(out)
                return out
            }

            let logicalName = props["name"]?.asString
            let defaultVal = props["value"]?.asString ?? options[0].value
            let slot = try resolveFieldSlot(
                node: node,
                propValue: props["value"],
                logicalName: logicalName,
                prefix: "sel",
                defaultLiteral: "\"\(LoomEmitter.escapeLoomString(defaultVal))\""
            )
            let ctrlID = nextID(prefix: "select", node: node)

            // Render interactive pill selector bound to the string state slot.
            var lines: [String] = []
            func appendLine(_ line: String) throws {
                try chargeBytes(line + "\n")
                lines.append(line)
            }
            try appendLine("\(pad)Wrap(8) {")
            for (idx, opt) in options.enumerated() {
                let escVal = LoomEmitter.escapeLoomString(opt.value)
                let escLbl = LoomEmitter.escapeLoomString(opt.label)
                try appendLine("\(pad)    Text(\"\(escLbl)\").font(.callout).color(\(slot) == \"\(escVal)\" ? .accentText : .text).padding(h: 12, v: 6).background(\(slot) == \"\(escVal)\" ? .accent : .surface).cornerRadius(8).border(.separator, 1).onTap { \(slot) = \"\(escVal)\" }.id(\"\(ctrlID)_\(idx)\")")
            }
            try appendLine("\(pad)}.fillWidth()")
            return try attachValidation(
                to: lines.joined(separator: "\n"),
                slot: slot,
                logicalName: logicalName ?? props["value"]?.bindingValue?.target ?? ctrlID,
                rules: props["rules"],
                pad: pad
            )
        }

        private mutating func emitRadioGroup(_ node: ElementNode, props: PropObject, pad: String) throws -> String {
            let rawOptions = Array((props["options"]?.arrayValue?.items ?? []).prefix(policy.maxSelectOptions))
            let label = props["label"]?.asString ?? ""
            let logicalName = props["name"]?.asString ?? (label.isEmpty ? nil : label)

            var options: [(value: String, label: String)] = []
            for item in rawOptions {
                if let obj = item.objectValue {
                    let v = obj["value"]?.asString ?? obj["label"]?.asString ?? ""
                    let l = obj["label"]?.asString ?? v
                    options.append((v, l))
                } else {
                    let s = item.asDisplayString
                    options.append((s, s))
                }
            }
            guard !options.isEmpty else {
                let out = "\(pad)Text(\"\(LoomEmitter.escapeLoomString(label))\").font(.caption).color(.secondary)"
                try chargeBytes(out)
                return out
            }

            let defaultVal = props["value"]?.asString ?? options[0].value
            let slot = try resolveFieldSlot(
                node: node,
                propValue: props["value"],
                logicalName: logicalName,
                prefix: "radio",
                defaultLiteral: "\"\(LoomEmitter.escapeLoomString(defaultVal))\""
            )
            let ctrlID = nextID(prefix: "radio", node: node)

            var lines: [String] = []
            func appendLine(_ line: String) throws {
                try chargeBytes(line + "\n")
                lines.append(line)
            }
            try appendLine("\(pad)VStack(spacing: 6, alignment: .leading) {")
            if !label.isEmpty {
                try appendLine("\(pad)    Text(\"\(LoomEmitter.escapeLoomString(label))\").font(.subheadline).bold().color(.text)")
            }
            for (idx, opt) in options.enumerated() {
                let escVal = LoomEmitter.escapeLoomString(opt.value)
                let escLbl = LoomEmitter.escapeLoomString(opt.label)
                try appendLine("\(pad)    HStack(spacing: 8, alignment: .center) {")
                try appendLine("\(pad)        Circle().fill(\(slot) == \"\(escVal)\" ? .accent : .clear).frame(width: 14, height: 14).border(\(slot) == \"\(escVal)\" ? .accent : .secondary, 2)")
                try appendLine("\(pad)        Text(\"\(escLbl)\").font(.body).color(.text)")
                try appendLine("\(pad)        Spacer()")
                try appendLine("\(pad)    }.padding(h: 8, v: 6).fillWidth().background(.surface).cornerRadius(8).onTap { \(slot) = \"\(escVal)\" }.id(\"\(ctrlID)_\(idx)\")")
            }
            try appendLine("\(pad)}.fillWidth()")
            return try attachValidation(
                to: lines.joined(separator: "\n"),
                slot: slot,
                logicalName: logicalName ?? props["value"]?.bindingValue?.target ?? ctrlID,
                rules: props["rules"],
                pad: pad
            )
        }

        private mutating func emitDatePicker(_ node: ElementNode, props: PropObject, pad: String) throws -> String {
            let label = props["label"]?.asString ?? "Date (YYYY-MM-DD)"
            let logicalName = props["name"]?.asString ?? label
            let defaultVal = props["value"]?.asString ?? ""
            let slot = try resolveFieldSlot(
                node: node,
                propValue: props["value"],
                logicalName: logicalName,
                prefix: "date",
                defaultLiteral: "\"\(LoomEmitter.escapeLoomString(defaultVal))\""
            )
            let ctrlID = nextID(prefix: "date", node: node)
            let out = """
            \(pad)HStack(spacing: 10, alignment: .center) {
            \(pad)    Image("calendar").color(.accent).frame(width: 16, height: 16)
            \(pad)    TextField("\(LoomEmitter.escapeLoomString(label))", text: $\(slot)).fillWidth().accessibilityLabel("\(LoomEmitter.escapeLoomString(label))").id("\(ctrlID)")
            \(pad)}.fillWidth()
            """
            try chargeBytes(out)
            return try attachValidation(
                to: out,
                slot: slot,
                logicalName: logicalName,
                rules: props["rules"],
                pad: pad
            )
        }

        private mutating func emitSegmentedControl(_ node: ElementNode, props: PropObject, pad: String) throws -> String {
            let options = Array((props["options"]?.arrayValue?.items ?? []).prefix(policy.maxSelectOptions)).map { $0.asDisplayString }
            guard !options.isEmpty else {
                let out = "\(pad)Spacer()"
                try chargeBytes(out)
                return out
            }
            let initialIdx = LoomEmitter.boundedInt(props["value"]?.asDouble, fallback: 0, range: 0...max(0, options.count - 1))
            let slot = try resolveFieldSlot(
                node: node,
                propValue: props["value"],
                logicalName: nil,
                prefix: "seg",
                defaultLiteral: "\(initialIdx)"
            )
            let ctrlID = nextID(prefix: "seg", node: node)
            let titles = options.map { "\"\(LoomEmitter.escapeLoomString($0))\"" }.joined(separator: ", ")
            let out = "\(pad)Segments(titles: [\(titles)], binding: $\(slot)).fillWidth().id(\"\(ctrlID)\")"
            try chargeBytes(out)
            return out
        }

        private mutating func emitButton(_ node: ElementNode, props: PropObject, pad: String) throws -> String {
            let label = props["label"]?.asString ?? "Action"
            let variant = (props["variant"]?.asString ?? "primary").lowercased()
            let btnID = nextID(prefix: "btn", node: node)
            let planID = "plan_\(btnID)"
            let actionBody = emitActionBody(props["action"], planID: planID, fallbackLabel: label)

            let styleMods: String
            switch variant {
            case "secondary", "outline":
                styleMods = ".background(.surface).color(.text).border(.separator, 1)"
            case "destructive", "danger":
                styleMods = ".background(.red).color(.white)"
            case "ghost", "link":
                styleMods = ".background(.clear).color(.accent)"
            default:
                styleMods = ""
            }
            let bodyBlock = actionBody.isEmpty ? "{ }" : "{ \(actionBody) }"
            let disabledMod = props["disabled"]?.asBool == true ? ".disabled(true)" : ""
            let out = "\(pad)Button(\"\(LoomEmitter.escapeLoomString(label))\") \(bodyBlock)\(styleMods)\(disabledMod).id(\"\(btnID)\")"
            try chargeBytes(out)
            return out
        }

        /// `IconButton(icon, action?, label?, variant?)`: a compact `Button { Image + optional label }.onTap { ... }`.
        private mutating func emitIconButton(_ node: ElementNode, props: PropObject, pad: String) throws -> String {
            let rawIcon = props["icon"]?.asString ?? ""
            let icon = LoomRuntimeLimits.isPlainImageName(rawIcon) ? rawIcon : "questionmark.circle"
            let label = props["label"]?.asString ?? ""
            let variant = (props["variant"]?.asString ?? "secondary").lowercased()
            let btnID = nextID(prefix: "iconbtn", node: node)
            let planID = "plan_\(btnID)"
            let fallbackLabel = label.isEmpty ? rawIcon : label
            let actionBody = emitActionBody(props["action"], planID: planID, fallbackLabel: fallbackLabel)

            let (iconColor, styleMods): (String, String)
            switch variant {
            case "primary":
                (iconColor, styleMods) = (".accentText", ".background(.accent)")
            case "destructive", "danger":
                (iconColor, styleMods) = (".white", ".background(.red)")
            case "ghost", "link":
                (iconColor, styleMods) = (".accent", ".background(.clear)")
            default:
                (iconColor, styleMods) = (".accent", ".background(.surface).border(.separator, 1)")
            }

            var lines: [String] = []
            lines.append("\(pad)Button {")
            lines.append("\(pad)    HStack(spacing: 6, alignment: .center) {")
            lines.append("\(pad)        Image(\"\(LoomEmitter.escapeLoomString(icon))\").color(\(iconColor)).frame(width: 16, height: 16)")
            if !label.isEmpty {
                lines.append("\(pad)        Text(\"\(LoomEmitter.escapeLoomString(label))\").font(.callout).color(\(iconColor))")
            }
            lines.append("\(pad)    }.padding(h: 10, v: 6)")
            let tapBlock = actionBody.isEmpty ? "" : ".onTap { \(actionBody) }"
            lines.append("\(pad)}\(tapBlock)\(styleMods).cornerRadius(8).accessibilityLabel(\"\(LoomEmitter.escapeLoomString(fallbackLabel))\").id(\"\(btnID)\")")
            let out = lines.joined(separator: "\n")
            try chargeBytes(out)
            return out
        }

        private mutating func emitButtons(_ node: ElementNode, props: PropObject, depth: Int, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let children = extractChildElements(props["items"])
            var inner: [String] = []
            for child in children {
                inner.append(try emitNode(child, depth: depth + 1, indent: indent + 4))
            }
            if inner.isEmpty {
                let empty = "\(pad)    Spacer()"
                try chargeBytes(empty)
                inner.append(empty)
            }
            let header = "\(pad)Wrap(8) {\n"
            let footer = "\n\(pad)}.fillWidth()"
            try chargeBytes(header)
            try chargeBytes(footer)
            return "\(header)\(inner.joined(separator: "\n"))\(footer)"
        }

        // MARK: - Action & State Helpers

        /// Emits the Loom action body for a button.
        ///
        /// Every `@ToAssistant` (including the spec §6.3 default action of a button without an
        /// `action` prop, which sends its label) is routed through a host-side `action_plan` so
        /// `OpenUILoomStreamSession.executeActionPlan` can attach form values, run spec §5.4
        /// validation, and apply `@Set`/`@Reset` steps in order. A lone `@OpenUrl` stays a direct
        /// `open_url` emit because it carries no form state and is allowlisted at decode time.
        private mutating func emitActionBody(_ value: OpenUILang.PropValue?, planID: String, fallbackLabel: String) -> String {
            let escPlanID = LoomEmitter.escapeLoomString(planID)
            let planEmit = "emit(\"\(OpenUILoomActionDecoder.actionEventName)\", \"action_plan\", \"\(escPlanID)\")"

            let isDefaultAction: Bool
            if let value {
                if case .null = value.kind { isDefaultAction = true } else { isDefaultAction = false }
            } else {
                isDefaultAction = true
            }
            if isDefaultAction {
                actionPlans[planID] = ActionPlan(
                    steps: [.continueConversation(message: LangText(fallbackLabel), context: nil)]
                )
                return planEmit
            }

            guard let value, case let .action(plan) = value.kind else {
                return ""
            }

            let nonUnknownSteps = plan.steps.filter { step in
                if case .unknown = step { return false }
                return true
            }
            let effectiveSteps = Array(nonUnknownSteps.prefix(policy.maxActionSteps))
            guard !effectiveSteps.isEmpty else {
                return ""
            }

            actionPlans[planID] = ActionPlan(steps: effectiveSteps)

            if effectiveSteps.count == 1, case let .openURL(url) = effectiveSteps[0] {
                let esc = LoomEmitter.escapeLoomString(url.string)
                return "emit(\"\(OpenUILoomActionDecoder.actionEventName)\", \"open_url\", \"\(esc)\")"
            }

            return planEmit
        }

        private mutating func resolveFieldSlot(
            node: ElementNode,
            propValue: OpenUILang.PropValue?,
            logicalName: String?,
            prefix: String,
            defaultLiteral: String
        ) throws -> String {
            if let binding = propValue?.bindingValue {
                let slot = LoomEmitter.stateSlotName(for: binding.target)
                fieldBindings[slot] = binding
                try declareState(slotName: slot, logicalName: binding.target, initialLiteral: defaultLiteral)
                return slot
            }

            let scopePrefix: String
            if let formScope = currentFormScope, !formScope.isEmpty {
                scopePrefix = "oui_f_\(formScope)_"
            } else {
                scopePrefix = "oui_f_"
            }

            let candidate: String
            if let logicalName, !logicalName.isEmpty {
                candidate = "\(scopePrefix)\(LoomEmitter.encodeSlotSegment(logicalName))"
            } else if let cid = node.componentId, !cid.isEmpty {
                candidate = "\(scopePrefix)\(LoomEmitter.encodeSlotSegment(cid))"
            } else {
                nextAutoID += 1
                candidate = "\(scopePrefix)\(prefix)_\(nextAutoID)"
            }

            let ownerTag = "\(node.typeName):\(node.componentId ?? "")"
            var slot = candidate
            if declaredSlotSet.contains(slot) {
                if let existingLogical = fieldSlotToName[slot],
                   let incomingLogical = logicalName,
                   existingLogical != incomingLogical {
                    throw OpenUILoomError.stateSlotCollision(
                        slot: slot,
                        existing: existingLogical,
                        incoming: incomingLogical
                    )
                }
                if let existingOwner = unboundFieldOwners[slot], existingOwner != ownerTag || node.componentId == nil {
                    if let cid = node.componentId, !cid.isEmpty {
                        let disambiguated = "\(candidate)_\(LoomEmitter.encodeSlotSegment(cid))"
                        if !declaredSlotSet.contains(disambiguated) {
                            slot = disambiguated
                        } else {
                            nextAutoID += 1
                            slot = "\(candidate)_\(nextAutoID)"
                        }
                    } else {
                        nextAutoID += 1
                        slot = "\(candidate)_\(nextAutoID)"
                    }
                }
            }

            unboundFieldOwners[slot] = ownerTag
            try declareState(slotName: slot, logicalName: logicalName ?? slot, initialLiteral: defaultLiteral)
            return slot
        }

        private func extractChildElements(_ value: OpenUILang.PropValue?) -> [ElementNode] {
            guard let value else { return [] }
            let cap = policy.maxComponentNodes + 1
            switch value.kind {
            case let .element(el):
                return [el]
            case let .array(arr):
                var out: [ElementNode] = []
                out.reserveCapacity(min(arr.items.count, cap))
                for item in arr.items {
                    if out.count >= cap { break }
                    switch item.kind {
                    case let .element(el):
                        out.append(el)
                    case let .array(nested):
                        for sub in nested.items {
                            if out.count >= cap { break }
                            if case let .element(el) = sub.kind {
                                out.append(el)
                            }
                        }
                    default:
                        break
                    }
                }
                return out
            default:
                return []
            }
        }

        private struct ParsedSeries {
            let id: String
            let name: String
            let color: String
            let values: [Double?]
        }

        private func parseChartSeries(_ value: OpenUILang.PropValue?) -> [ParsedSeries] {
            guard let rawItems = value?.arrayValue?.items else { return [] }
            let items = rawItems.prefix(policy.maxChartSeries)
            let palette = ["#2481cc", "#34C759", "#FF9500", "#AF52DE", "#FF2D55", "#5AC8FA"]
            var out: [ParsedSeries] = []
            var seenIDs: Set<String> = []

            for (idx, item) in items.enumerated() {
                if let obj = item.objectValue {
                    let name = obj["name"]?.asString ?? obj["label"]?.asString ?? "Series \(idx + 1)"
                    let baseID = obj["id"]?.asString.flatMap { $0.isEmpty ? nil : $0 } ?? "y\(idx)"
                    var uniqueID = baseID
                    if !seenIDs.insert(uniqueID).inserted {
                        var suffix = 2
                        while !seenIDs.insert("\(baseID)_\(suffix)").inserted {
                            suffix += 1
                        }
                        uniqueID = "\(baseID)_\(suffix)"
                    }
                    let color = LoomEmitter.resolveHexColor(obj["color"]?.asString, fallback: palette[idx % palette.count])
                    let rawVals = obj["values"]?.arrayValue?.items ?? obj["data"]?.arrayValue?.items ?? []
                    let vals: [Double?] = rawVals.prefix(policy.maxChartPointsPerSeries).map { v in
                        guard let d = v.asDouble, d.isFinite else { return nil }
                        return d
                    }
                    out.append(ParsedSeries(id: uniqueID, name: name, color: color, values: vals))
                }
            }
            return out
        }

        private static let englishMonthNumbers: [String: Int] = [
            "jan": 1, "january": 1,
            "feb": 2, "february": 2,
            "mar": 3, "march": 3,
            "apr": 4, "april": 4,
            "may": 5,
            "jun": 6, "june": 6,
            "jul": 7, "july": 7,
            "aug": 8, "august": 8,
            "sep": 9, "sept": 9, "september": 9,
            "oct": 10, "october": 10,
            "nov": 11, "november": 11,
            "dec": 12, "december": 12,
        ]

        private static func utcEpochSeconds(year: Int, month: Int, day: Int) -> Double? {
            guard (1970...2200).contains(year), (1...12).contains(month), (1...31).contains(day) else {
                return nil
            }
            let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            let daysInMonth = [0, 31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            guard day <= daysInMonth[month] else { return nil }
            let y = year - (month <= 2 ? 1 : 0)
            let era = (y >= 0 ? y : y - 399) / 400
            let yoe = y - era * 400
            let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            let days = era * 146097 + doe - 719468
            return Double(days) * 86400.0
        }

        /// Date-only chart labels ("Dec 8", "2026-12-08") name a calendar day, not an instant. Loom formats
        /// chart X values in the rendering host's `TimeZone.current`, so a UTC-midnight anchor renders as the
        /// previous day west of Greenwich (and UTC noon as the next day at UTC+12...+14). Anchor each day at
        /// local noon of the host time zone so the axis always shows the labelled calendar day.
        static func calendarDayAnchor(utcMidnight: Double) -> Double {
            LoomEmitter.calendarDayAnchor(utcMidnight: utcMidnight, in: .current)
        }

        private static func parseRFC3339Instant(_ s: String) -> Double? {
            let withFraction = ISO8601DateFormatter()
            withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = withFraction.date(from: s) { return date.timeIntervalSince1970 }
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            return plain.date(from: s)?.timeIntervalSince1970
        }

        private static func parseASCIIInt(_ s: Substring) -> Int? {
            guard !s.isEmpty, s.utf8.count <= 9 else { return nil }
            var value = 0
            for byte in s.utf8 {
                guard byte >= 48 && byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }

        private static func parseTimestampLabelUTC(_ item: OpenUILang.PropValue, defaultYear: Int = 2026) -> Double? {
            switch item.kind {
            case let .number(n):
                return n.isFinite ? n : nil
            case let .string(s):
                let trimmed = s.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }

                // 1. Finite numeric timestamp literal (ASCII digits / sign / optional fraction)
                let bytes = Array(trimmed.utf8)
                if bytes.allSatisfy({ ($0 >= 48 && $0 <= 57) || $0 == 46 || $0 == 45 || $0 == 43 }),
                   let num = Double(trimmed), num.isFinite {
                    return num
                }

                // 2. ISO date `YYYY-MM-DD` (or `YYYY-MM-DDT...` / `YYYY-MM-DD ...`)
                if bytes.count >= 10, bytes[4] == 45, bytes[7] == 45 {
                    let prefixEnd = trimmed.index(trimmed.startIndex, offsetBy: 10)
                    let datePart = trimmed[..<prefixEnd]
                    let remainder = trimmed[prefixEnd...]
                    if remainder.isEmpty || remainder.hasPrefix("T") || remainder.hasPrefix(" ") {
                        let parts = datePart.split(separator: "-", omittingEmptySubsequences: false)
                        if parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
                           let y = parseASCIIInt(parts[0]),
                           let m = parseASCIIInt(parts[1]),
                           let d = parseASCIIInt(parts[2]),
                           let dayStart = utcEpochSeconds(year: y, month: m, day: d) {
                            // Full RFC 3339 instants keep their exact time; date-only labels (or times we
                            // cannot parse strictly) denote a calendar day and are anchored at local noon.
                            if !remainder.isEmpty, let instant = parseRFC3339Instant(trimmed) {
                                return instant
                            }
                            return calendarDayAnchor(utcMidnight: dayStart)
                        }
                    }
                }

                // 3. Deterministic English `MMM d` or `MMM d, YYYY` (e.g. "Dec 8", "Jan 15, 2026")
                let tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" })
                if tokens.count == 2 || tokens.count == 3,
                   let month = englishMonthNumbers[tokens[0].lowercased()],
                   let day = parseASCIIInt(tokens[1]) {
                    let year: Int
                    if tokens.count == 3 {
                        guard tokens[2].count == 4, let parsedYear = parseASCIIInt(tokens[2]) else {
                            return nil
                        }
                        year = parsedYear
                    } else {
                        year = defaultYear
                    }
                    return utcEpochSeconds(year: year, month: month, day: day).map { calendarDayAnchor(utcMidnight: $0) }
                }

                return nil
            default:
                return nil
            }
        }

        private static func parseChartTimestamps(from labelItems: [OpenUILang.PropValue], expectedCount: Int) -> [Double]? {
            guard !labelItems.isEmpty, labelItems.count == expectedCount else { return nil }
            var timestamps: [Double] = []
            timestamps.reserveCapacity(expectedCount)
            for item in labelItems {
                guard let ts = parseTimestampLabelUTC(item) else {
                    return nil
                }
                timestamps.append(ts)
            }
            return timestamps
        }
    }

    // MARK: - Static Utilities

    /// Maps the UTC-midnight epoch of a calendar day to local noon of that day in `timeZone`, so Loom's
    /// chart axis (formatted in the rendering host's `TimeZone.current`) shows the labelled day.
    public static func calendarDayAnchor(utcMidnight: Double, in timeZone: TimeZone) -> Double {
        let utcNoon = utcMidnight + 12 * 3600
        let offset = timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: utcNoon))
        return utcNoon - Double(offset)
    }

    /// Maps an OpenUI `$name` state variable to a valid, collision-free, losslessly encoded Loom `state` slot name.
    public static func stateSlotName(for openUIStateName: String) -> String {
        let stripped = openUIStateName.hasPrefix("$") ? String(openUIStateName.dropFirst()) : openUIStateName
        return "oui_s_\(encodeSlotSegment(stripped))"
    }

    /// Sanitizes an arbitrary identifier into ASCII `[a-zA-Z0-9_]` starting with a letter or underscore.
    public static func sanitizeIdentifier(_ raw: String) -> String {
        var result = ""
        for scalar in raw.unicodeScalars {
            if (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122)
                || scalar.value == 95 {
                result.unicodeScalars.append(scalar)
            } else {
                result.append("_")
            }
        }
        if result.isEmpty { return "x" }
        if let first = result.unicodeScalars.first, first.value >= 48 && first.value <= 57 {
            return "_\(result)"
        }
        return result
    }

    /// Injective, lossless identifier encoding for Loom state slot segments.
    ///
    /// Pure `[a-zA-Z][a-zA-Z0-9_]*` strings not starting with `"e__x_"` pass through verbatim;
    /// all other strings are prefixed with `"e__x_"` and encode every non-alphanumeric scalar
    /// (including `_`, `-`, punctuation, spaces, and non-ASCII Unicode scalars) as `_u<hex>_`.
    public static func encodeSlotSegment(_ raw: String) -> String {
        let scalars = raw.unicodeScalars
        if let first = scalars.first,
           ((first.value >= 65 && first.value <= 90) || (first.value >= 97 && first.value <= 122)),
           !raw.hasPrefix("e__x_"),
           scalars.allSatisfy({
               ($0.value >= 48 && $0.value <= 57)
                   || ($0.value >= 65 && $0.value <= 90)
                   || ($0.value >= 97 && $0.value <= 122)
                   || $0.value == 95
           }) {
            return raw
        }

        var out = "e__x_"
        out.reserveCapacity(raw.utf8.count + 8)
        for scalar in scalars {
            if (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122) {
                out.unicodeScalars.append(scalar)
            } else {
                out.append("_u")
                out.append(String(scalar.value, radix: 16))
                out.append("_")
            }
        }
        return out
    }

    /// Escapes a string literal safely for Loom `.loom` source.
    ///
    /// Iterates Unicode scalars, normalizes `\r\n` and `\r` to `\n`, escapes `\`, `"`, `\n`, and `\t`,
    /// and strips all other C0 control characters (`< 0x20`, including `\u{0000}`, `\u{0001}`, and
    /// `\u{0002}` Loom interpolation sentinels) as well as DEL (`0x7F`).
    public static func escapeLoomString(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count + 8)
        let scalars = s.unicodeScalars
        var idx = scalars.startIndex
        while idx < scalars.endIndex {
            let scalar = scalars[idx]
            let nextIdx = scalars.index(after: idx)
            switch scalar.value {
            case 0x5C: // \
                out.append("\\\\")
            case 0x22: // "
                out.append("\\\"")
            case 0x0A: // \n
                out.append("\\n")
            case 0x0D: // \r (collapse \r\n into a single \n)
                if nextIdx < scalars.endIndex, scalars[nextIdx].value == 0x0A {
                    idx = scalars.index(after: nextIdx)
                    out.append("\\n")
                    continue
                }
                out.append("\\n")
            case 0x09: // \t
                out.append("\\t")
            case 0x00..<0x20, 0x7F:
                break
            default:
                out.unicodeScalars.append(scalar)
            }
            idx = nextIdx
        }
        return out
    }

    /// Strictly validates an ASCII `#RRGGBB` or `#RRGGBBAA` hex color string.
    public static func validatedHexColor(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(trimmed.utf8)
        guard bytes.count == 7 || bytes.count == 9, bytes[0] == 0x23 else {
            return nil
        }
        for byte in bytes.dropFirst() {
            let isHex = (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x46)
                || (byte >= 0x61 && byte <= 0x66)
            if !isHex {
                return nil
            }
        }
        return trimmed
    }

    /// Safely converts an optional `Double` into an `Int` clamped within `range`, never trapping on NaN/Inf/overflow.
    public static func boundedInt(_ value: Double?, fallback: Int, range: ClosedRange<Int>) -> Int {
        let safeFallback = min(range.upperBound, max(range.lowerBound, fallback))
        guard let v = value, v.isFinite else { return safeFallback }
        if v <= Double(range.lowerBound) { return range.lowerBound }
        if v >= Double(range.upperBound) { return range.upperBound }
        let rounded = v.rounded()
        if rounded <= Double(range.lowerBound) { return range.lowerBound }
        if rounded >= Double(range.upperBound) { return range.upperBound }
        return min(range.upperBound, max(range.lowerBound, Int(rounded)))
    }

    public static func formatNumber(_ d: Double) -> String {
        guard d.isFinite else { return "0" }
        if d == 0 { return "0" }
        if d.rounded() == d, abs(d) < 1e12 {
            return "\(Int(d))"
        }
        let formatted = String(format: "%.6f", d)
            .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
        if formatted == "-0" || formatted.isEmpty {
            return "0"
        }
        return formatted
    }

    /// Converts an `OpenUILang.PropValue` into a Loom constant expression literal.
    public static func loomLiteral(for value: OpenUILang.PropValue) -> String {
        loomLiteral(value, depth: 0)
    }

    private static func loomLiteral(_ value: OpenUILang.PropValue, depth: Int) -> String {
        if depth > 16 { return "nil" }
        switch value.kind {
        case .null:
            return "nil"
        case let .bool(b):
            return b ? "true" : "false"
        case let .number(n):
            return formatNumber(n)
        case let .string(s):
            return "\"\(escapeLoomString(s.string))\""
        case let .array(arr):
            let items = arr.items.map { loomLiteral($0, depth: depth + 1) }
            return "[\(items.joined(separator: ", "))]"
        case let .object(obj):
            if obj.isEmpty { return "[:]" }
            let pairs = obj.entries.map { k, v in
                "\"\(escapeLoomString(k))\": \(loomLiteral(v, depth: depth + 1))"
            }
            return "[\(pairs.joined(separator: ", "))]"
        case .element, .action, .binding:
            return "nil"
        }
    }

    /// Maps OpenUI color names or strictly validated `#RRGGBB`/`#RRGGBBAA` hex literals to verified Loom theme tokens.
    public static func loomColorToken(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hex = validatedHexColor(trimmed) {
            return "\"\(escapeLoomString(hex.lowercased()))\""
        }
        switch trimmed.lowercased() {
        case "ink", "primary", "text": return ".text"
        case "muted": return ".muted"
        case "faint", "secondary", "gray", "grey": return ".secondary"
        case "surface": return ".surface"
        case "card": return ".card"
        case "accent", "brand", "chart1": return ".accent"
        case "info", "blue": return ".blue"
        case "success", "green", "positive", "chart2": return ".green"
        case "warning", "orange", "amber", "chart3": return ".orange"
        case "danger", "destructive", "error", "red", "negative", "chart5": return ".red"
        case "yellow": return ".yellow"
        case "purple", "violet", "chart4": return ".purple"
        case "pink", "magenta": return ".pink"
        case "teal", "cyan", "chart6": return ".teal"
        case "indigo": return ".indigo"
        case "white": return ".white"
        case "black": return ".black"
        case "clear", "transparent": return ".clear"
        default: return ".accent"
        }
    }

    /// Resolves a chart series color into a validated hex string suitable for Loom `Chart` / `PieChart`.
    public static func resolveHexColor(_ raw: String?, fallback: String) -> String {
        let safeFallback = validatedHexColor(fallback) ?? "#2481cc"
        guard let raw else { return safeFallback }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hex = validatedHexColor(trimmed) {
            return hex
        }
        switch trimmed.lowercased() {
        case "accent", "blue", "info", "chart1": return "#2481cc"
        case "green", "success", "chart2": return "#34C759"
        case "orange", "warning", "chart3": return "#FF9500"
        case "purple", "chart4": return "#AF52DE"
        case "red", "danger", "error", "chart5": return "#FF3B30"
        case "teal", "chart6": return "#5AC8FA"
        case "pink": return "#FF2D55"
        case "yellow": return "#FFCC00"
        case "indigo": return "#5856D6"
        default: return safeFallback
        }
    }

    /// Maps OpenUI text variant names to verified Loom theme font styles.
    public static func loomFontToken(_ variant: String) -> String {
        switch variant.lowercased() {
        case "largetitle", "h1", "display": return ".largeTitle"
        case "title", "heading", "h2", "xl": return ".title"
        case "title2", "h3", "lg": return ".title2"
        case "headline", "h4", "md": return ".headline"
        case "callout": return ".callout"
        case "subheadline", "subhead", "sm": return ".subheadline"
        case "caption", "xs": return ".caption"
        case "footnote": return ".footnote"
        default: return ".body"
        }
    }
}

// MARK: - OpenUILang.PropValue Convenience Extensions

private extension OpenUILang.PropValue {
    var asString: String? {
        if case let .string(s) = kind { return s.string }
        return nil
    }

    var asDouble: Double? {
        switch kind {
        case let .number(n): return n
        case let .string(s): return Double(s.string)
        default: return nil
        }
    }

    var asBool: Bool? {
        if case let .bool(b) = kind { return b }
        return nil
    }

    var arrayValue: PropArray? {
        if case let .array(a) = kind { return a }
        return nil
    }

    var objectValue: PropObject? {
        if case let .object(o) = kind { return o }
        return nil
    }

    var bindingValue: ReactiveAssign? {
        if case let .binding(b) = kind { return b }
        return nil
    }

    var asDisplayString: String {
        switch kind {
        case .null: return ""
        case let .bool(b): return b ? "true" : "false"
        case let .number(n): return LoomEmitter.formatNumber(n)
        case let .string(s): return s.string
        case let .element(el):
            return el.props["text"]?.asString ?? el.props["label"]?.asString ?? el.typeName
        default:
            return description
        }
    }
}
