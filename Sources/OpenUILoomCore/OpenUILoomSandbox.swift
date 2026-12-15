import Foundation
import LoomCore

/// Security sandbox policy for compiling and running AI-generated OpenUI Lang documents on Loom.
///
/// AI-generated UI is treated as untrusted external code:
/// - Always compiled at `LoomTrust.untrusted` (strictly pinned, unbypassable), which blocks custom
///   Metal `shader` blocks, named SVG file access, and any non-public host library functions.
/// - Enforces strict upper bounds on source size, rendered component count, nesting depth,
///   state slot count, collection sizes, chart/table complexity, and action step counts
///   before Loom even executes a single frame.
public struct OpenUILoomSandboxPolicy: Sendable, Equatable {
    /// Loom trust level. Strictly pinned to `.untrusted` for all AI-generated UI.
    public var trust: LoomTrust { .untrusted }

    /// Maximum UTF-8 byte length accepted for raw OpenUI Lang source.
    public let maxSourceBytes: Int
    /// Maximum UTF-8 byte length accepted for emitted `.loom` source.
    public let maxEmittedLoomBytes: Int
    /// Maximum number of OpenUI component nodes permitted in a single evaluated tree.
    public let maxComponentNodes: Int
    /// Maximum component nesting depth permitted during emission.
    public let maxNestingDepth: Int
    /// Maximum number of Loom `state` slots permitted per compiled document.
    public let maxStateSlots: Int
    /// Maximum number of rows rendered in a single `Table` or `List` under untrusted mode.
    public let maxCollectionItems: Int
    /// Maximum number of series rendered in a single chart component.
    public let maxChartSeries: Int
    /// Maximum number of data points rendered per chart series.
    public let maxChartPointsPerSeries: Int
    /// Maximum total number of cells rendered in a single `Table`.
    public let maxTableCells: Int
    /// Maximum number of selectable options rendered in a `Select` / radio group component.
    public let maxSelectOptions: Int
    /// Maximum number of steps permitted in a single action plan.
    public let maxActionSteps: Int
    /// Whether `mailto:` links/actions may reach the host. Off by default: only absolute
    /// `http`/`https` URLs pass `OpenUILoomURLPolicy` unless the host explicitly opts in here.
    public let allowsMailtoURLs: Bool

    /// Maximum Loom elements allowed for the rendered document, derived from `maxComponentNodes`.
    public var maximumLoomElements: Int {
        min(LoomRuntimeLimits.elements, max(maxComponentNodes, maxComponentNodes * 16))
    }

    public init(
        maxSourceBytes: Int = 256 * 1024,
        maxEmittedLoomBytes: Int = 256 * 1024,
        maxComponentNodes: Int = 2_000,
        maxNestingDepth: Int = 24,
        maxStateSlots: Int = 128,
        maxCollectionItems: Int = 500,
        maxChartSeries: Int = 16,
        maxChartPointsPerSeries: Int = 512,
        maxTableCells: Int = 4_000,
        maxSelectOptions: Int = 100,
        maxActionSteps: Int = 32,
        allowsMailtoURLs: Bool = false
    ) {
        self.maxSourceBytes = max(1, min(maxSourceBytes, LoomRuntimeLimits.sourceBytes))
        self.maxEmittedLoomBytes = max(1, min(maxEmittedLoomBytes, LoomRuntimeLimits.sourceBytes))
        self.maxComponentNodes = max(1, min(maxComponentNodes, LoomRuntimeLimits.elements))
        self.maxNestingDepth = max(1, min(maxNestingDepth, 32))
        self.maxStateSlots = max(1, min(maxStateSlots, 512))
        self.maxCollectionItems = max(1, min(maxCollectionItems, 5_000))
        self.maxChartSeries = max(1, min(maxChartSeries, 64))
        self.maxChartPointsPerSeries = max(1, min(maxChartPointsPerSeries, 2_048))
        self.maxTableCells = max(1, min(maxTableCells, 20_000))
        self.maxSelectOptions = max(1, min(maxSelectOptions, 500))
        self.maxActionSteps = max(1, min(maxActionSteps, 128))
        self.allowsMailtoURLs = allowsMailtoURLs
    }

    /// Strict default sandbox policy for untrusted LLM output.
    public static let strictUntrusted = OpenUILoomSandboxPolicy()
}

/// Errors raised when an OpenUI document violates sandbox boundaries or fails Loom compilation.
public enum OpenUILoomError: Error, LocalizedError, Equatable, Sendable {
    case sourceExceedsByteLimit(actual: Int, limit: Int)
    case emittedLoomExceedsByteLimit(actual: Int, limit: Int)
    case componentCountExceeded(actual: Int, limit: Int)
    case nestingDepthExceeded(actual: Int, limit: Int)
    case stateSlotCountExceeded(actual: Int, limit: Int)
    case stateSlotCollision(slot: String, existing: String, incoming: String)
    case incompleteProgram([String])
    case noRootElement
    case loomCompilationFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .sourceExceedsByteLimit(actual, limit):
            return "OpenUI source (\(actual) bytes) exceeds sandbox limit (\(limit) bytes)."
        case let .emittedLoomExceedsByteLimit(actual, limit):
            return "Emitted Loom source (\(actual) bytes) exceeds sandbox limit (\(limit) bytes)."
        case let .componentCountExceeded(actual, limit):
            return "Component count (\(actual)) exceeds sandbox limit (\(limit))."
        case let .nestingDepthExceeded(actual, limit):
            return "Component nesting depth (\(actual)) exceeds sandbox limit (\(limit))."
        case let .stateSlotCountExceeded(actual, limit):
            return "State slot count (\(actual)) exceeds sandbox limit (\(limit))."
        case let .stateSlotCollision(slot, existing, incoming):
            return "State slot collision on '\(slot)': existing '\(existing)' conflicts with incoming '\(incoming)'."
        case let .incompleteProgram(errors):
            if errors.isEmpty {
                return "OpenUI program is incomplete or contains validation errors."
            }
            return "OpenUI program is incomplete or invalid: \(errors.joined(separator: "; "))"
        case .noRootElement:
            return "OpenUI program did not evaluate to a root component."
        case let .loomCompilationFailed(message):
            return "Loom compilation failed: \(message)"
        }
    }
}

/// Live sandbox status reported after each compile or render pass.
public struct OpenUILoomSandboxStatus: Sendable, Equatable {
    public let trustLevelName: String
    public let isUntrusted: Bool
    public let sourceBytes: Int
    public let emittedLoomBytes: Int
    public let componentCount: Int
    public let stateSlotCount: Int
    public let runtimeLimitExceeded: String?

    public init(
        trust: LoomTrust,
        sourceBytes: Int,
        emittedLoomBytes: Int,
        componentCount: Int,
        stateSlotCount: Int,
        runtimeLimitExceeded: String? = nil
    ) {
        self.trustLevelName = Self.label(for: trust)
        self.isUntrusted = (trust == .untrusted)
        self.sourceBytes = sourceBytes
        self.emittedLoomBytes = emittedLoomBytes
        self.componentCount = componentCount
        self.stateSlotCount = stateSlotCount
        self.runtimeLimitExceeded = runtimeLimitExceeded
    }

    public static func label(for trust: LoomTrust) -> String {
        switch trust {
        case .untrusted: return "untrusted"
        case .user: return "user"
        case .app: return "app"
        }
    }
}
