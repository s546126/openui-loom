import Foundation
import LoomCore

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
    /// Custom or fallback event emitted by the rendered UI.
    case custom(name: String, payload: [String: String])

    /// Concise human-readable description for logs and demo telemetry.
    public var summary: String {
        switch self {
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
        fieldSlotToName: [String: String] = [:]
    ) -> OpenUILoomAction? {
        if eventName == linkEventName, let url = args.first?.asString, !url.isEmpty {
            return .openURL(url: url)
        }

        if eventName == actionEventName {
            guard let kind = args.first?.asString else { return nil }
            switch kind {
            case "to_assistant":
                let message = args.count > 1 ? (args[1].asString ?? args[1].text) : ""
                let contextMap = args.count > 2 ? decodeStringMap(args[2]) : [:]
                let formValues = extractFormValues(from: runtimeState, mapping: fieldSlotToName)
                return .toAssistant(message: message, context: contextMap, formValues: formValues)

            case "open_url":
                let url = args.count > 1 ? (args[1].asString ?? args[1].text) : ""
                return .openURL(url: url)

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

    private static func extractFormValues(
        from runtimeState: [String: Value],
        mapping: [String: String]
    ) -> [String: String] {
        var out: [String: String] = [:]
        for (slotName, value) in runtimeState {
            if let logicalName = mapping[slotName] {
                out[logicalName] = stringifyValue(value)
            } else if slotName.hasPrefix("oui_s_") {
                let logicalName = String(slotName.dropFirst("oui_s_".count))
                out[logicalName] = stringifyValue(value)
            } else if slotName.hasPrefix("oui_f_") {
                let logicalName = String(slotName.dropFirst("oui_f_".count))
                out[logicalName] = stringifyValue(value)
            }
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
            if d.rounded() == d, abs(d) < 1e12 {
                return "\(Int(d))"
            }
            return String(format: "%.2f", d)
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
