import Foundation
import LoomCore

/// Security sandbox policy for compiling and running AI-generated OpenUI Lang documents on Loom.
///
/// AI-generated UI is treated as untrusted external code:
/// - Always compiled at `LoomTrust.untrusted` (default), which blocks custom Metal `shader`
///   blocks, named SVG file access, and any non-public host library functions.
/// - Enforces strict upper bounds on source size, rendered component count, nesting depth,
///   and state slot count before Loom even executes a single frame.
public struct OpenUILoomSandboxPolicy: Sendable, Equatable {
    /// Loom trust level. Defaults to `.untrusted` for all AI-generated UI.
    public var trust: LoomTrust
    /// Maximum UTF-8 byte length accepted for OpenUI source and emitted `.loom` source.
    public var maxSourceBytes: Int
    /// Maximum number of OpenUI component nodes permitted in a single evaluated tree.
    public var maxComponentNodes: Int
    /// Maximum component nesting depth permitted during emission.
    public var maxNestingDepth: Int
    /// Maximum number of Loom `state` slots permitted per compiled document.
    public var maxStateSlots: Int
    /// Maximum number of rows rendered in a single `Table` or `List` under untrusted mode.
    public var maxCollectionItems: Int

    public init(
        trust: LoomTrust = .untrusted,
        maxSourceBytes: Int = 256 * 1024,
        maxComponentNodes: Int = 2_000,
        maxNestingDepth: Int = 24,
        maxStateSlots: Int = 128,
        maxCollectionItems: Int = 500
    ) {
        self.trust = trust
        self.maxSourceBytes = min(maxSourceBytes, LoomRuntimeLimits.sourceBytes)
        self.maxComponentNodes = min(maxComponentNodes, LoomRuntimeLimits.elements)
        self.maxNestingDepth = max(1, min(maxNestingDepth, 32))
        self.maxStateSlots = max(1, min(maxStateSlots, 512))
        self.maxCollectionItems = max(1, min(maxCollectionItems, 5_000))
    }

    /// Strict default sandbox policy for untrusted LLM output.
    public static let strictUntrusted = OpenUILoomSandboxPolicy()
}

/// Errors raised when an OpenUI document violates sandbox boundaries or fails Loom compilation.
public enum OpenUILoomError: Error, LocalizedError, Equatable {
    case sourceExceedsByteLimit(actual: Int, limit: Int)
    case emittedLoomExceedsByteLimit(actual: Int, limit: Int)
    case componentCountExceeded(actual: Int, limit: Int)
    case nestingDepthExceeded(actual: Int, limit: Int)
    case stateSlotCountExceeded(actual: Int, limit: Int)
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
