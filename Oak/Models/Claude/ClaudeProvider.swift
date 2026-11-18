import Foundation
import os

/// Where provider debug lines go. Tests capture them to prove the API key is never logged.
protocol ProviderLogSink: Sendable {
    func log(_ line: String)
}

nonisolated struct OSLogSink: ProviderLogSink {
    private static let logger = Logger(subsystem: "com.tsubuzaki.Oak", category: "claude")
    func log(_ line: String) { Self.logger.debug("\(line, privacy: .public)") }
}

/// Claude via the Messages API over raw HTTPS + SSE (#8). No SDK.
nonisolated final class ClaudeProvider: AgentModelProvider {
    let config: ClaudeConfig
    let transport: any HTTPTransport
    let log: any ProviderLogSink
    /// Backoff before retry n (1-based). Tests shorten it.
    let backoff: @Sendable (Int, TimeInterval?) -> TimeInterval
    static let maxRetries = 3

    var id: ProviderID { .claude }
    var capabilities: ProviderCapabilities {
        ProviderCapabilities(supportsImages: true, contextTokens: 1_000_000, supportsEffort: true,
                             prefersCompactSnapshots: false, managesContextServerSide: true)
    }

    init(config: ClaudeConfig, transport: any HTTPTransport = URLSessionTransport(),
         log: any ProviderLogSink = OSLogSink(),
         backoff: @escaping @Sendable (Int, TimeInterval?) -> TimeInterval = ClaudeProvider.defaultBackoff) {
        self.config = config
        self.transport = transport
        self.log = log
        self.backoff = backoff
    }

    static func defaultBackoff(attempt: Int, retryAfter: TimeInterval?) -> TimeInterval {
        if let retryAfter { return min(retryAfter, 60) }
        return min(pow(2, Double(attempt - 1)) * 1.5 + Double.random(in: 0...0.5), 20)
    }

    func isAvailable() async -> Availability {
        config.apiKey.trimmingCharacters(in: .whitespaces).isEmpty
            ? .unavailable(reason: "Add a Claude API key in Settings.") : .available
    }

    func respond(to conversation: AgentConversation, tools: [ToolSpec], system: String) -> AsyncThrowingStream<ProviderEvent, Error> {
        let request = ClaudeRequestBuilder.request(config: config, conversation: conversation, tools: tools, system: system)
        let turnIndex = conversation.messages.filter { $0.role == .assistant }.count
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.run(request, turnIndex: turnIndex, continuation: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Request with retries

    private func run(_ request: URLRequest, turnIndex: Int,
                     continuation: AsyncThrowingStream<ProviderEvent, Error>.Continuation) async throws {
        var attempt = 0
        while true {
            attempt += 1
            try Task.checkCancellation()
            log.log("POST \(request.url?.absoluteString ?? "") model=\(config.model) effort=\(config.effort) attempt=\(attempt) body=\(request.httpBody?.count ?? 0)B")
            var parser = ClaudeStreamParser()
            do {
                let response: StreamedResponse
                do {
                    response = try await transport.send(request)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let e as URLError where e.code == .cancelled {
                    throw CancellationError()
                } catch {
                    throw RetryableError.network(error.localizedDescription)
                }
                guard (200..<300).contains(response.status) else {
                    var body = ""
                    for try await line in response.lines { body += line + "\n"; if body.count > 20_000 { break } }
                    throw Self.httpError(status: response.status, body: body, retryAfter: response.header("retry-after"))
                }
                for try await line in response.lines {
                    try Task.checkCancellation()
                    switch try parser.consume(line: line) {
                    case .events(let events):
                        for e in events { continuation.yield(e) }
                    case .finished:
                        break
                    }
                }
                guard parser.isComplete else {
                    throw parser.emittedContent ? ProviderError.network("The response ended early.")
                                                : RetryableError.network("The response ended early.")
                }
                logUsage(parser, turnIndex: turnIndex)
                if parser.stopReason == .refusal {
                    throw ProviderError.refusal(category: parser.stopCategory)
                }
                return
            } catch let e as ClaudeStreamParser.StreamError {
                // An `error` event mid-stream (e.g. overloaded_error).
                let retryable = ["overloaded_error", "api_error", "rate_limit_error"].contains(e.type)
                if retryable, !parser.emittedContent, attempt <= Self.maxRetries {
                    try await sleep(backoff(attempt, nil), reason: e.type)
                    continue
                }
                throw ProviderError.server(status: 0, message: "\(e.type): \(e.message)")
            } catch let e as RetryableError {
                guard attempt <= Self.maxRetries else { throw e.providerError }
                try await sleep(backoff(attempt, e.retryAfter), reason: e.description)
            }
        }
    }

    private func sleep(_ seconds: TimeInterval, reason: String) async throws {
        log.log("retrying after \(String(format: "%.1f", seconds))s (\(reason))")
        try await Task.sleep(for: .seconds(seconds))
    }

    private func logUsage(_ parser: ClaudeStreamParser, turnIndex: Int) {
        let u = parser.usage
        log.log("usage input=\(u.inputTokens) output=\(u.outputTokens) cache_read=\(u.cacheReadInputTokens) cache_write=\(u.cacheCreationInputTokens) model=\(parser.model ?? "?")")
        if turnIndex > 0, u.cacheReadInputTokens == 0 {
            log.log("warning: no prompt cache read on turn \(turnIndex + 1); check for a changing prefix")
        }
        if !parser.appliedContextEdits.isEmpty {
            log.log("context editing applied: \(parser.appliedContextEdits.map(\.jsonString).joined(separator: ", "))")
        }
    }

    // MARK: Errors

    enum RetryableError: Error, CustomStringConvertible {
        case status(Int, String, retryAfter: TimeInterval?)
        case network(String)

        var retryAfter: TimeInterval? { if case .status(_, _, let r) = self { r } else { nil } }
        var description: String {
            switch self {
            case .status(let s, _, _): "HTTP \(s)"
            case .network(let m): "network: \(m)"
            }
        }
        var providerError: ProviderError {
            switch self {
            case .status(429, _, let r): .rateLimited(retryAfter: r)
            case .status(let s, let m, _): .server(status: s, message: m)
            case .network(let m): .network(m)
            }
        }
    }

    /// 429/529/5xx are retried; 400 shows the API's message verbatim; 401/403 point at the key.
    static func httpError(status: Int, body: String, retryAfter: String?) -> Error {
        let message = (try? JSONValue.parse(body))?["error"]?["message"]?.stringValue
            ?? body.trimmingCharacters(in: .whitespacesAndNewlines)
        switch status {
        case 429, 529, 500...599:
            return RetryableError.status(status, message, retryAfter: retryAfter.flatMap(TimeInterval.init))
        case 400, 404, 413, 422:
            return ProviderError.badRequest(message.isEmpty ? "Bad request (HTTP \(status))" : message)
        case 401, 403:
            return ProviderError.authentication(message)
        default:
            return ProviderError.server(status: status, message: message)
        }
    }

    // MARK: Test connection (#14)

    /// Sends a tiny request (small max_tokens, low effort) and returns the error message, if any.
    func testConnection() async -> String? {
        var c = config
        c.maxTokens = 64
        c.effort = "low"
        let probe = ClaudeProvider(config: c, transport: transport, log: log, backoff: { _, _ in 0.5 })
        var conversation = AgentConversation()
        conversation.appendUser("Reply with the single word: ok")
        do {
            for try await _ in probe.respond(to: conversation, tools: [], system: "Connection test.") {}
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
