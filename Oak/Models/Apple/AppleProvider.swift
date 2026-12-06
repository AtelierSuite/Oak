import CoreGraphics
import Foundation
import FoundationModels
import ImageIO

/// Apple Intelligence via the Foundation Models framework (#9).
///
/// Foundation Models runs the tool-calling loop inside `LanguageModelSession`, so this provider
/// implements `ToolExecutingProvider`: every framework `Tool.call` is bridged to the agent's
/// executor, which runs it through `ToolRegistry` (control gating, redaction, transcript, budgets,
/// no-progress detection). Nothing bypasses the agent-core pipeline.
///
/// The session's transcript grows with every tool call, so `AppleCompaction` keeps it inside the
/// model's context window: it caps tool outputs and, when the window fills up, restarts the
/// session from a compacted recap instead of escalating.
nonisolated final class AppleProvider: ToolExecutingProvider {
    enum Variant: Sendable { case onDevice, privateCloud }

    let variant: Variant
    let capabilities: ProviderCapabilities

    var id: ProviderID { variant == .onDevice ? .apple(.onDevice) : .apple(.privateCloud) }

    private init(variant: Variant, capabilities: ProviderCapabilities) {
        self.variant = variant
        self.capabilities = capabilities
    }

    /// Creates a provider and reads its capabilities from the model.
    static func make(_ variant: Variant) async -> AppleProvider {
        var context = 4096
        var vision = false
        switch variant {
        case .onDevice:
            let model = SystemLanguageModel.default
            context = model.contextSize
            vision = model.capabilities.contains(.vision)
        case .privateCloud:
            let model = PrivateCloudComputeLanguageModel()
            context = (try? await model.contextSize) ?? 32_000
            vision = model.capabilities.contains(.vision)
        }
        return AppleProvider(variant: variant, capabilities: ProviderCapabilities(
            supportsImages: vision, contextTokens: context, supportsEffort: false,
            prefersCompactSnapshots: variant == .onDevice))
    }

    // MARK: Availability

    func isAvailable() async -> Availability {
        Self.availability(variant)
    }

    static func availability(_ variant: Variant) -> Availability {
        switch variant {
        case .onDevice:
            switch SystemLanguageModel.default.availability {
            case .available: return .available
            case .unavailable(.deviceNotEligible): return .unavailable(reason: "This device doesn't support Apple Intelligence.")
            case .unavailable(.appleIntelligenceNotEnabled): return .unavailable(reason: "Apple Intelligence is turned off in Settings.")
            case .unavailable(.modelNotReady): return .unavailable(reason: "The Apple Intelligence model is still downloading.")
            case .unavailable: return .unavailable(reason: "Apple Intelligence is unavailable.")
            }
        case .privateCloud:
            #if targetEnvironment(simulator)
            return .unavailable(reason: "Private Cloud Compute isn't available on the iOS Simulator.")
            #else
            // Using the PCC model without the com.apple.developer.private-cloud-compute
            // entitlement is a fatal error inside the framework (even though `availability`
            // reports `.available`). Builds that have the entitlement define OAK_PCC.
            guard hasPrivateCloudEntitlement else {
                return .unavailable(reason: "This build of Oak doesn't have the Private Cloud Compute entitlement (it requires App Store Small Business Program eligibility).")
            }
            switch PrivateCloudComputeLanguageModel().availability {
            case .available: return .available
            case .unavailable(.deviceNotEligible):
                return .unavailable(reason: "Private Cloud Compute isn't available to this app or device (requires App Store Small Business Program eligibility).")
            case .unavailable(.systemNotReady): return .unavailable(reason: "Private Cloud Compute isn't ready yet.")
            case .unavailable: return .unavailable(reason: "Private Cloud Compute is unavailable.")
            }
            #endif
        }
    }

    #if OAK_PCC
    static let hasPrivateCloudEntitlement = true
    #else
    static let hasPrivateCloudEntitlement = false
    #endif

    // MARK: Responding

    func respond(to conversation: AgentConversation, tools: [ToolSpec], system: String) -> AsyncThrowingStream<ProviderEvent, Error> {
        // Without an executor tools can't run; offer none.
        respond(to: conversation, tools: [], system: system, executor: { _ in .error("No tool executor") })
    }

    func respond(to conversation: AgentConversation, tools: [ToolSpec], system: String,
                 executor: @escaping ToolExecutor) -> AsyncThrowingStream<ProviderEvent, Error> {
        let variant = self.variant
        let contextTokens = capabilities.contextTokens
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let probe = try tools.map { try BridgedTool(spec: $0, executor: executor) }
                    let instructions = system.replacingOccurrences(of: ClaudeRequestBuilder.systemSectionBreak, with: "\n\n")
                    let fixed = await Self.fixedTokens(variant: variant, instructions: instructions, tools: probe)
                    let compactor = AppleContextCompactor(contextTokens: contextTokens, fixedTokens: fixed)
                    let (taskText, history) = AppleCompaction.history(from: conversation)
                    try await AppleCompaction.run(
                        task: taskText, history: history, compactor: compactor, executor: executor,
                        countTokens: { prompt in
                            guard variant == .onDevice else { return nil }
                            return try? await SystemLanguageModel.default.tokenCount(for: prompt)
                        },
                        isContextOverflow: { Self.map($0) as? ProviderError == .contextOverflow },
                        onCompact: { _ in
                            continuation.yield(.notice("Compacted the task history to fit Apple Intelligence's context window."))
                        },
                        session: { prompt, executor in
                            try await Self.runSession(variant: variant, prompt: prompt, instructions: instructions,
                                                      tools: tools, executor: executor, continuation: continuation)
                        })
                    continuation.yield(.turnEnded(.endTurn))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.map(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Runs one `LanguageModelSession` to completion, streaming its text. Errors thrown by our
    /// executor (compaction, budget, stop) are unwrapped from the framework's `ToolCallError`.
    private static func runSession(variant: Variant, prompt: String, instructions: String, tools: [ToolSpec],
                                   executor: @escaping ToolExecutor,
                                   continuation: AsyncThrowingStream<ProviderEvent, Error>.Continuation) async throws {
        let bridged = try tools.map { try BridgedTool(spec: $0, executor: executor) }
        let session: LanguageModelSession = switch variant {
        case .onDevice: LanguageModelSession(model: SystemLanguageModel.default, tools: bridged, instructions: instructions)
        case .privateCloud: LanguageModelSession(model: PrivateCloudComputeLanguageModel(), tools: bridged, instructions: instructions)
        }
        var emitted = ""
        var usage = TokenUsage()
        defer { continuation.yield(.usage(usage)) }
        do {
            for try await snapshot in session.streamResponse(to: prompt) {
                let text = snapshot.content
                if text.hasPrefix(emitted), text.count > emitted.count {
                    continuation.yield(.textDelta(String(text.dropFirst(emitted.count))))
                } else if !text.hasPrefix(emitted) {
                    // The framework restarted the text after a tool call; emit the new text.
                    continuation.yield(.textDelta(text))
                }
                emitted = text
                usage = TokenUsage(inputTokens: snapshot.usage.input.totalTokenCount,
                                   outputTokens: snapshot.usage.output.totalTokenCount,
                                   cacheReadInputTokens: snapshot.usage.input.cachedTokenCount)
            }
        } catch let e as LanguageModelSession.ToolCallError {
            throw e.underlyingError
        }
    }

    /// Tokens taken by the instructions and tool definitions in every session.
    static func fixedTokens(variant: Variant, instructions: String, tools: [BridgedTool]) async -> Int {
        if variant == .onDevice,
           let i = try? await SystemLanguageModel.default.tokenCount(for: Instructions(instructions)),
           let t = try? await SystemLanguageModel.default.tokenCount(for: tools as [any Tool]) {
            return i + t
        }
        let schemas = tools.map { $0.name.count + $0.description.count + 200 }.reduce(0, +)
        return AppleContextCompactor.estimateTokens(instructions) + schemas / 3
    }

    // MARK: Errors

    static func map(_ error: any Error) -> any Error {
        if let e = error as? LanguageModelSession.ToolCallError {
            // Errors our executor throws (budget, no progress, stop) come back wrapped.
            return map(e.underlyingError)
        }
        if error is CancellationError || error is ProviderError || error is AgentAbort { return error }
        if let e = error as? LanguageModelError {
            switch e {
            case .contextSizeExceeded: return ProviderError.contextOverflow
            case .guardrailViolation: return ProviderError.guardrailViolation("Apple's model declined this content.")
            case .refusal: return ProviderError.refusal(category: "apple")
            case .rateLimited(let r): return ProviderError.rateLimited(retryAfter: r.resetDate.map { $0.timeIntervalSinceNow })
            case .unsupportedLanguageOrLocale: return ProviderError.unsupportedLanguage
            case .timeout: return ProviderError.network("Apple's model timed out.")
            default: return ProviderError.server(status: 0, message: e.localizedDescription)
            }
        }
        if let e = error as? LanguageModelSession.GenerationError {
            switch e {
            case .exceededContextWindowSize: return ProviderError.contextOverflow
            case .guardrailViolation: return ProviderError.guardrailViolation("Apple's model declined this content.")
            case .unsupportedLanguageOrLocale: return ProviderError.unsupportedLanguage
            case .rateLimited: return ProviderError.rateLimited(retryAfter: nil)
            case .refusal: return ProviderError.refusal(category: "apple")
            default: return ProviderError.server(status: 0, message: e.localizedDescription)
            }
        }
        if let e = error as? PrivateCloudComputeLanguageModel.Error {
            switch e {
            case .quotaLimitReached: return ProviderError.rateLimited(retryAfter: nil)
            case .networkFailure: return ProviderError.network(e.localizedDescription)
            case .serviceUnavailable: return ProviderError.unavailable(e.localizedDescription)
            @unknown default: return ProviderError.unavailable(e.localizedDescription)
            }
        }
        return ProviderError.server(status: 0, message: error.localizedDescription)
    }
}

// MARK: - Tools

/// A Foundation Models tool backed by a `ToolSpec`, with a dynamic `GenerationSchema` built from
/// our `JSONSchema` so tools aren't written twice.
nonisolated struct BridgedTool: Tool {
    typealias Arguments = GeneratedContent
    typealias Output = Prompt

    let name: String
    let description: String
    let parameters: GenerationSchema
    let executor: ToolExecutor

    init(spec: ToolSpec, executor: @escaping ToolExecutor) throws {
        name = spec.name
        description = spec.description
        parameters = try AppleSchema.generationSchema(for: spec)
        self.executor = executor
    }

    func call(arguments: GeneratedContent) async throws -> Prompt {
        let input = (try? JSONValue.parse(arguments.jsonString)) ?? .object([:])
        let result = try await executor(ToolCall(id: "fm_" + UUID().uuidString.prefix(8), name: name, input: input))
        let text = (result.isError ? "Error: " : "") + result.joinedText
        let images = result.content.compactMap { c -> CGImage? in
            guard case .image(let png) = c, let src = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        if let image = images.first {
            return Prompt {
                text
                Attachment(image)
            }
        }
        return Prompt(text)
    }
}

/// `JSONSchema` → Foundation Models `GenerationSchema` (#9).
nonisolated enum AppleSchema {
    static func generationSchema(for spec: ToolSpec) throws -> GenerationSchema {
        try GenerationSchema(root: dynamic(spec.inputSchema, name: spec.name + "_input"), dependencies: [])
    }

    static func dynamic(_ schema: JSONSchema, name: String) -> DynamicGenerationSchema {
        switch schema {
        case .string(let d, let e):
            if let e, !e.isEmpty { return DynamicGenerationSchema(name: name, description: d, anyOf: e) }
            return DynamicGenerationSchema(type: String.self)
        case .integer:
            return DynamicGenerationSchema(type: Int.self)
        case .number:
            return DynamicGenerationSchema(type: Double.self)
        case .boolean:
            return DynamicGenerationSchema(type: Bool.self)
        case .array(let items, _):
            return DynamicGenerationSchema(arrayOf: dynamic(items, name: name + "_item"))
        case .object(let props, let d):
            return DynamicGenerationSchema(name: name, description: d, properties: props.map { p in
                DynamicGenerationSchema.Property(name: p.name, description: p.schema.description,
                                                 schema: dynamic(p.schema, name: name + "_" + p.name),
                                                 isOptional: !p.required)
            })
        }
    }
}
