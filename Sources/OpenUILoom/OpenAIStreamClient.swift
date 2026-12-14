#if os(macOS)
import Foundation
import OpenUILoomCore

/// Configuration for streaming OpenUI Lang 1.0 from any OpenAI-compatible Chat Completions API.
///
/// Reads environment variables:
/// - `OPENAI_BASE_URL` (default: `https://api.openai.com/v1`)
/// - `OPENAI_API_KEY` (required for live model streaming)
/// - `OPENAI_MODEL` (default: `gpt-4o-mini`)
public struct OpenAIStreamConfig: Sendable {
    public let baseURL: String
    public let apiKey: String
    public let model: String

    public init(baseURL: String, apiKey: String, model: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }

    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> OpenAIStreamConfig? {
        guard let key = env["OPENAI_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            return nil
        }
        let base = env["OPENAI_BASE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = env["OPENAI_MODEL"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return OpenAIStreamConfig(
            baseURL: (base?.isEmpty == false ? base! : "https://api.openai.com/v1"),
            apiKey: key,
            model: (model?.isEmpty == false ? model! : "gpt-4o-mini")
        )
    }
}

/// Lightweight, zero-dependency SSE client that streams OpenUI Lang 1.0 tokens from
/// any OpenAI-compatible `/chat/completions` endpoint directly into `OpenUILoomView`.
public final class OpenAIStreamClient {
    public let config: OpenAIStreamConfig
    private var activeTask: Task<Void, Never>?

    public init(config: OpenAIStreamConfig) {
        self.config = config
    }

    public func cancel() {
        activeTask?.cancel()
        activeTask = nil
    }

    /// Starts streaming an OpenUI Lang 1.0 response for `userPrompt`.
    public func stream(
        userPrompt: String,
        systemPrompt: String = OpenUILoomLibrary.systemPrompt,
        onChunk: @escaping @MainActor (String) -> Void,
        onComplete: @escaping @MainActor (Error?) -> Void
    ) {
        cancel()
        let config = self.config
        activeTask = Task {
            do {
                let normalizedBase = config.baseURL.hasSuffix("/") ? String(config.baseURL.dropLast()) : config.baseURL
                guard let url = URL(string: "\(normalizedBase)/chat/completions") else {
                    throw URLError(.badURL)
                }

                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")

                let payload: [String: Any] = [
                    "model": config.model,
                    "stream": true,
                    "temperature": 0.2,
                    "messages": [
                        ["role": "system", "content": systemPrompt],
                        ["role": "user", "content": userPrompt],
                    ],
                ]
                request.httpBody = try JSONSerialization.data(withJSONObject: payload)

                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw NSError(
                        domain: "OpenAIStreamClient",
                        code: http.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) from \(url.absoluteString)"]
                    )
                }

                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard trimmed.hasPrefix("data:") else { continue }
                    let dataPart = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    if dataPart == "[DONE]" { break }
                    guard let jsonData = dataPart.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                          let choices = obj["choices"] as? [[String: Any]],
                          let delta = choices.first?["delta"] as? [String: Any],
                          let content = delta["content"] as? String,
                          !content.isEmpty else {
                        continue
                    }
                    await onChunk(content)
                }
                await onComplete(nil)
            } catch {
                if !Task.isCancelled {
                    await onComplete(error)
                }
            }
        }
    }
}
#endif
