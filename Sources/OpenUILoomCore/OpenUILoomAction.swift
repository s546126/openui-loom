import Foundation
import LoomCore

/// Strict URL allowlist policy shared by Markdown `onLink`, `@OpenUrl` button actions, and
/// host-executed action plans.
///
/// Mirrors upstream OpenUI runtime semantics: only absolute `http`/`https` Web URLs are accepted by
/// default. `mailto:` is opt-in and must be explicitly authorized by the host
/// (`OpenUILoomSandboxPolicy.allowsMailtoURLs`), because it launches an external application.
public enum OpenUILoomURLPolicy {
    /// Schemes accepted by default (matched case-insensitively).
    public static let allowedSchemes: Set<String> = ["http", "https"]
    /// Schemes that are only accepted when the host explicitly opts in.
    public static let hostOptInSchemes: Set<String> = ["mailto"]

    /// Validates a raw URL string against the untrusted URL policy.
    ///
    /// Rejects control characters, empty/relative/protocol-relative URLs, non-allowlisted schemes
    /// (such as `javascript:`, `file:`, `data:`), `http`/`https` URLs without a host or carrying
    /// embedded credentials (`https://trusted@evil.example`), and — unless `allowMailto` is `true` —
    /// every `mailto:` URL. Opted-in `mailto:` URLs still require a recipient.
    public static func validatedURL(_ raw: String, allowMailto: Bool = false) -> URL? {
        // Reject any C0, DEL, or C1 control characters before parsing to prevent
        // scheme-smuggling or header-injection parser differentials.
        guard !raw.unicodeScalars.contains(where: {
            $0.value < 0x20 || $0.value == 0x7F || (0x80...0x9F).contains($0.value)
        }) else {
            return nil
        }

        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased()
        else {
            return nil
        }

        switch scheme {
        case "http", "https":
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil
            else {
                return nil
            }
            return url

        case "mailto":
            guard allowMailto,
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            else {
                return nil
            }
            let recipient = components.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !recipient.isEmpty else {
                return nil
            }
            return url

        default:
            return nil
        }
    }

    /// Returns `true` if `raw` is permitted by `OpenUILoomURLPolicy`.
    public static func isAllowed(_ raw: String, allowMailto: Bool = false) -> Bool {
        validatedURL(raw, allowMailto: allowMailto) != nil
    }
}

/// Structured action emitted from an interactive Loom document back to the host application.
public enum OpenUILoomAction: Equatable, Sendable {
    /// `@ToAssistant(message, context?)` triggered by a button or form submit.
    case toAssistant(message: String, context: [String: String], formValues: [String: String])
    /// `@OpenUrl(url)` triggered by a button or link.
    case openURL(url: String)
    /// `@Set($target, value)` state mutation notification.
    case setState(name: String, value: String)
    /// `@Reset($a, $b)` state reset notification.
    case resetState(names: [String])
    /// `@Run(statementId)` query/mutation trigger.
    case run(statementId: String)
    /// Explicitly unsupported OpenUI action kind emitted for diagnostics.
    case unsupported(kind: String, detail: String)
    /// Custom or fallback event emitted by the rendered UI.
    case custom(name: String, payload: [String: String])
    /// A `@ToAssistant` submit was blocked because one or more form fields failed their
    /// spec §5.4 `rules` (`errors` maps logical field names to the first failing message).
    case validationFailed(message: String, errors: [String: String])

    /// Concise human-readable description for logs and demo telemetry.
    public var summary: String {
        switch self {
        case let .validationFailed(message, errors):
            let pairs = errors.keys.sorted().map { "\($0)=\(errors[$0] ?? "")" }.joined(separator: ", ")
            return "validation_failed(\"\(message)\") | errors: {\(pairs)}"
        case let .toAssistant(message, context, formValues):
            var parts = ["@ToAssistant(\"\(message)\")"]
            if !formValues.isEmpty {
                let pairs = formValues.keys.sorted().map { "\($0)=\(formValues[$0] ?? "")" }.joined(separator: ", ")
                parts.append("form: {\(pairs)}")
            }
            if !context.isEmpty {
                let pairs = context.keys.sorted().map { "\($0)=\(context[$0] ?? "")" }.joined(separator: ", ")
                parts.append("ctx: {\(pairs)}")
            }
            return parts.joined(separator: " | ")
        case let .openURL(url):
            return "@OpenUrl(\(url))"
        case let .setState(name, value):
            return "@Set(\(name) = \(value))"
        case let .resetState(names):
            return "@Reset(\(names.joined(separator: ", ")))"
        case let .run(statementId):
            return "@Run(\(statementId))"
        case let .unsupported(kind, detail):
            return detail.isEmpty ? "unsupported(\(kind))" : "unsupported(\(kind): \(detail))"
        case let .custom(name, payload):
            if payload.isEmpty { return "custom(\(name))" }
            let pairs = payload.keys.sorted().map { "\($0)=\(payload[$0] ?? "")" }.joined(separator: ", ")
            return "custom(\(name): \(pairs))"
        }
    }
}

/// Decodes raw Loom `onEmit(name, args)` callbacks into typed `OpenUILoomAction` values.
public enum OpenUILoomActionDecoder {
    public static let actionEventName = "openui_action"
    public static let linkEventName = "openui_link"

    /// Converts a Loom `emit(...)` invocation and current runtime state snapshot into an `OpenUILoomAction`.
    public static func decode(
        eventName: String,
        args: [Value],
        runtimeState: [String: Value] = [:],
        fieldSlotToName: [String: String] = [:],
        excludedSecretSlots: Set<String> = [],
        allowedFormSlots: Set<String>? = nil,
        isStreaming: Bool = false,
        allowMailto: Bool = false
    ) -> OpenUILoomAction? {
        if eventName == linkEventName {
            if isStreaming {
                return nil
            }
            let raw = args.first?.asString ?? args.first?.text ?? ""
            if let valid = OpenUILoomURLPolicy.validatedURL(raw, allowMailto: allowMailto) {
                return .openURL(url: valid.absoluteString)
            }
            return .custom(
                name: "blocked_url",
                payload: [
                    "url": raw,
                    "reason": "disallowed_scheme",
                ]
            )
        }

        if eventName == actionEventName {
            guard let kind = args.first?.asString else { return nil }
            switch kind {
            case "to_assistant":
                let message = args.count > 1 ? (args[1].asString ?? args[1].text) : ""
                let contextMap = args.count > 2 ? decodeStringMap(args[2]) : [:]
                let formValues = extractFormValues(
                    from: runtimeState,
                    mapping: fieldSlotToName,
                    excludedSecretSlots: excludedSecretSlots,
                    allowedFormSlots: allowedFormSlots
                )
                return .toAssistant(message: message, context: contextMap, formValues: formValues)

            case "open_url":
                let raw = args.count > 1 ? (args[1].asString ?? args[1].text) : ""
                if let valid = OpenUILoomURLPolicy.validatedURL(raw, allowMailto: allowMailto) {
                    return .openURL(url: valid.absoluteString)
                }
                return .custom(
                    name: "blocked_url",
                    payload: [
                        "url": raw,
                        "reason": "disallowed_scheme",
                    ]
                )

            case "set_state":
                let name = args.count > 1 ? (args[1].asString ?? "") : ""
                let value = args.count > 2 ? stringifyValue(args[2]) : ""
                return .setState(name: name, value: value)

            case "reset_state":
                let names: [String]
                if args.count > 1, let list = args[1].asList {
                    names = list.compactMap(\.asString)
                } else if args.count > 1, let single = args[1].asString {
                    names = [single]
                } else {
                    names = []
                }
                return .resetState(names: names)

            case "run":
                let statementId = args.count > 1 ? (args[1].asString ?? "") : ""
                return .run(statementId: statementId)

            case "unsupported":
                let unsupportedKind = args.count > 1 ? (args[1].asString ?? stringifyValue(args[1])) : ""
                let detail = args.count > 2 ? (args[2].asString ?? stringifyValue(args[2])) : ""
                return .unsupported(kind: unsupportedKind, detail: detail)

            default:
                var payload: [String: String] = [:]
                for (index, arg) in args.dropFirst().enumerated() {
                    payload["arg\(index)"] = stringifyValue(arg)
                }
                return .custom(name: kind, payload: payload)
            }
        }

        // Generic Loom emit fallback
        var payload: [String: String] = [:]
        for (index, arg) in args.enumerated() {
            payload["arg\(index)"] = stringifyValue(arg)
        }
        return .custom(name: eventName, payload: payload)
    }

    private static func decodeStringMap(_ value: Value) -> [String: String] {
        switch value {
        case let .record(record):
            var out: [String: String] = [:]
            for key in record.keys {
                if let v = record[key] {
                    out[key] = stringifyValue(v)
                }
            }
            return out
        case .null:
            return [:]
        default:
            let text = stringifyValue(value)
            return text.isEmpty ? [:] : ["value": text]
        }
    }

    /// Extracts form values from `runtimeState` using a strict slot whitelist.
    ///
    /// Only slots explicitly present in `mapping` are eligible (arbitrary state slot prefixes
    /// are never scraped). Any slot listed in `excludedSecretSlots` is skipped, and if
    /// `allowedFormSlots` is provided, only slots contained in that set are included.
    public static func extractFormValues(
        from runtimeState: [String: Value],
        mapping: [String: String],
        excludedSecretSlots: Set<String> = [],
        allowedFormSlots: Set<String>? = nil
    ) -> [String: String] {
        var out: [String: String] = [:]
        for slotName in runtimeState.keys.sorted() {
            guard !excludedSecretSlots.contains(slotName) else { continue }
            if let allowed = allowedFormSlots, !allowed.contains(slotName) {
                continue
            }
            guard let logicalName = mapping[slotName], let value = runtimeState[slotName] else {
                continue
            }
            out[logicalName] = stringifyValue(value)
        }
        return out
    }

    public static func stringifyValue(_ value: Value) -> String {
        switch value {
        case .null:
            return ""
        case let .bool(b):
            return b ? "true" : "false"
        case let .int(i):
            return "\(i)"
        case let .double(d):
            if d.isFinite {
                if d == 0 {
                    return "0"
                }
                if d.rounded() == d, abs(d) < 1e12 {
                    return "\(Int(d))"
                }
                return String(d)
            }
            return String(d)
        case let .string(s):
            return s
        case let .list(items):
            return "[" + items.map(stringifyValue).joined(separator: ", ") + "]"
        case let .record(rec):
            let pairs = rec.keys.sorted().compactMap { key -> String? in
                guard let val = rec[key] else { return nil }
                return "\(key): \(stringifyValue(val))"
            }
            return "{" + pairs.joined(separator: ", ") + "}"
        case .spans:
            return value.text
        }
    }
}
