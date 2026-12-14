#if os(macOS)
import Foundation
import OpenUILoomCore

/// Configuration for streaming OpenUI Lang 1.0 from any OpenAI-compatible Chat Completions API.
///
/// Reads environment variables:
/// - `OPENAI_BASE_URL` (default: `https://api.openai.com/v1`)
/// - `OPENAI_API_KEY` (required for live model streaming)
/// - `OPENAI_MODEL` (default: `gpt-4o-mini`)
/// - `OPENAI_MAX_TOKENS` (default: `4096`)
public struct OpenAIStreamConfig: Sendable, Equatable {
    public let baseURL: String
    public let apiKey: String
    public let model: String
    public let maxTokens: Int

    public init(baseURL: String, apiKey: String, model: String, maxTokens: Int = 4096) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.maxTokens = max(1, maxTokens)
    }

    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> OpenAIStreamConfig? {
        guard let key = env["OPENAI_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            return nil
        }
        let base = env["OPENAI_BASE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = env["OPENAI_MODEL"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxTokens = env["OPENAI_MAX_TOKENS"]
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .map { max(1, $0) } ?? 4096
        return OpenAIStreamConfig(
            baseURL: (base?.isEmpty == false ? base! : "https://api.openai.com/v1"),
            apiKey: key,
            model: (model?.isEmpty == false ? model! : "gpt-4o-mini"),
            maxTokens: maxTokens
        )
    }
}

/// Parsed result of a single Server-Sent Events (SSE) line from a Chat Completions stream.
public enum OpenAISSELineAction: Equatable, Sendable {
    case ignore
    case chunk(String)
    case done
}

/// Lightweight, zero-dependency SSE client that streams OpenUI Lang 1.0 tokens from
/// any OpenAI-compatible `/chat/completions` endpoint directly into `OpenUILoomView`.
@MainActor
public final class OpenAIStreamClient {
    public let config: OpenAIStreamConfig
    private var activeTask: Task<Void, Never>?
    private var activeGeneration: UInt64 = 0

    /// Monotonically increasing request generation counter (useful for diagnostics and tests).
    public var currentGeneration: UInt64 {
        activeGeneration
    }

    public init(config: OpenAIStreamConfig) {
        self.config = config
    }

    public func cancel() {
        activeGeneration &+= 1
        activeTask?.cancel()
        activeTask = nil
    }

    /// Builds the JSON dictionary sent to `/chat/completions`.
    public static func buildRequestPayload(
        config: OpenAIStreamConfig,
        userPrompt: String,
        systemPrompt: String
    ) -> [String: Any] {
        [
            "model": config.model,
            "stream": true,
            "temperature": 0.2,
            "max_tokens": config.maxTokens,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt],
            ],
        ]
    }

    /// Parses a single SSE line into `.chunk`, `.done`, or `.ignore`.
    public nonisolated static func parseSSELine(_ line: String) -> OpenAISSELineAction {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return .ignore }
        let dataPart = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        if dataPart == "[DONE]" { return .done }
        guard let jsonData = dataPart.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let delta = choices.first?["delta"] as? [String: Any],
              let content = delta["content"] as? String,
              !content.isEmpty else {
            return .ignore
        }
        return .chunk(content)
    }

    /// Starts streaming an OpenUI Lang 1.0 response for `userPrompt`.
    public func stream(
        userPrompt: String,
        systemPrompt: String = OpenUILoomLibrary.systemPrompt,
        onChunk: @escaping @MainActor (String) -> Void,
        onComplete: @escaping @MainActor (Error?) -> Void
    ) {
        activeTask?.cancel()
        activeTask = nil
        activeGeneration &+= 1
        let gen = activeGeneration
        let config = self.config

        activeTask = Task { @MainActor [weak self] in
            var didComplete = false
            @MainActor
            func finishOnce(_ error: Error?) {
                guard !didComplete,
                      let self,
                      !Task.isCancelled,
                      self.activeGeneration == gen else {
                    return
                }
                didComplete = true
                self.activeTask = nil
                onComplete(error)
            }

            do {
                let normalizedBase = config.baseURL.hasSuffix("/") ? String(config.baseURL.dropLast()) : config.baseURL
                guard let url = URL(string: "\(normalizedBase)/chat/completions") else {
                    throw URLError(.badURL)
                }

                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")

                let payload = Self.buildRequestPayload(
                    config: config,
                    userPrompt: userPrompt,
                    systemPrompt: systemPrompt
                )
                request.httpBody = try JSONSerialization.data(withJSONObject: payload)

                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                if Task.isCancelled { return }
                guard self?.activeGeneration == gen else { return }

                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    var errBytes: [UInt8] = []
                    errBytes.reserveCapacity(512)
                    do {
                        for try await b in bytes {
                            if Task.isCancelled { return }
                            errBytes.append(b)
                            if errBytes.count >= 2048 { break }
                        }
                    } catch {
                        if Task.isCancelled { return }
                    }
                    let bodySnippet = String(decoding: errBytes, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let description: String
                    if bodySnippet.isEmpty {
                        description = "HTTP \(http.statusCode) from \(url.absoluteString)"
                    } else {
                        description = "HTTP \(http.statusCode) from \(url.absoluteString): \(bodySnippet)"
                    }
                    throw NSError(
                        domain: "OpenAIStreamClient",
                        code: http.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: description]
                    )
                }

                var receivedDone = false
                for try await line in bytes.lines {
                    if Task.isCancelled { return }
                    guard self?.activeGeneration == gen else { return }
                    switch Self.parseSSELine(line) {
                    case .ignore:
                        continue
                    case .done:
                        receivedDone = true
                    case let .chunk(content):
                        guard !Task.isCancelled, self?.activeGeneration == gen else { return }
                        onChunk(content)
                    }
                    if receivedDone { break }
                }
                guard !Task.isCancelled, self?.activeGeneration == gen else { return }
                finishOnce(nil)
            } catch {
                guard !Task.isCancelled else { return }
                finishOnce(error)
            }
        }
    }

    /// Streams pre-supplied SSE lines through the exact same generation-guarded SSE pipeline
    /// without performing network I/O (for deterministic cancellation and race testing).
    public func stream<Lines: AsyncSequence & Sendable>(
        lines: Lines,
        onChunk: @escaping @MainActor (String) -> Void,
        onComplete: @escaping @MainActor (Error?) -> Void
    ) where Lines.Element == String {
        activeTask?.cancel()
        activeTask = nil
        activeGeneration &+= 1
        let gen = activeGeneration

        activeTask = Task { @MainActor [weak self] in
            var didComplete = false
            @MainActor
            func finishOnce(_ error: Error?) {
                guard !didComplete,
                      let self,
                      !Task.isCancelled,
                      self.activeGeneration == gen else {
                    return
                }
                didComplete = true
                self.activeTask = nil
                onComplete(error)
            }

            do {
                var receivedDone = false
                for try await action in Self.parsedSSEActions(from: lines) {
                    if Task.isCancelled { return }
                    guard self?.activeGeneration == gen else { return }
                    switch action {
                    case .ignore:
                        continue
                    case .done:
                        receivedDone = true
                    case let .chunk(content):
                        guard !Task.isCancelled, self?.activeGeneration == gen else { return }
                        onChunk(content)
                    }
                    if receivedDone { break }
                }
                guard !Task.isCancelled, self?.activeGeneration == gen else { return }
                finishOnce(nil)
            } catch {
                guard !Task.isCancelled else { return }
                finishOnce(error)
            }
        }
    }

    private nonisolated static func parsedSSEActions<Lines: AsyncSequence & Sendable>(
        from lines: Lines
    ) -> AsyncThrowingStream<OpenAISSELineAction, Error> where Lines.Element == String {
        AsyncThrowingStream { continuation in
            let producer = Task {
                do {
                    for try await line in lines {
                        if Task.isCancelled { break }
                        let action = parseSSELine(line)
                        continuation.yield(action)
                        if action == .done { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                producer.cancel()
            }
        }
    }
}
#endif
