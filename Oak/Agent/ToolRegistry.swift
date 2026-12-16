import Foundation

/// Read-only tools may run concurrently with each other (#7).
extension AgentTool {
    var runsConcurrently: Bool { Self.readOnlyNames.contains(spec.name) }
    static var readOnlyNames: Set<String> { ["extract", "find", "snapshot", "screenshot", "read_text"] }
}

/// Holds every tool and dispatches calls: schema validation, control gating, errors (#7).
@MainActor
final class ToolRegistry {
    private(set) var tools: [String: any AgentTool] = [:]
    private var order: [String] = []

    /// Extra gates run before a tool (secret gating #11, domain scope #15). Return a rejection.
    var gates: [(ToolCall, ToolSpec) async -> String?] = []

    init(_ tools: [any AgentTool] = []) {
        for t in tools { register(t) }
    }

    func register(_ tool: any AgentTool) {
        if tools[tool.spec.name] == nil { order.append(tool.spec.name) }
        tools[tool.spec.name] = tool
    }

    func tool(named name: String) -> (any AgentTool)? { tools[name] }

    /// The specs offered to a provider. `screenshot` is only offered to image-capable providers.
    func specs(for capabilities: ProviderCapabilities) -> [ToolSpec] {
        order.compactMap { tools[$0]?.spec }.filter { spec in
            spec.name != "screenshot" || capabilities.supportsImages
        }
    }

    /// Runs one call. Never throws: failures become `is_error` results.
    func run(_ call: ToolCall, app: AppModel?) async -> ToolResult {
        guard let tool = tools[call.name] else {
            return .error("Unknown tool \(call.name)", callID: call.id)
        }
        do {
            try tool.spec.inputSchema.validate(call.input)
        } catch {
            return .error("Invalid input for \(call.name): \(error.localizedDescription)", callID: call.id)
        }
        if let rejection = app?.arbiter.rejection(for: tool.spec) {
            return .error(rejection, callID: call.id)
        }
        for gate in gates {
            if let rejection = await gate(call, tool.spec) {
                return .error(rejection, callID: call.id)
            }
        }
        do {
            var result = try await tool.run(call.input, context: ToolContext(callID: call.id, app: app))
            result.callID = call.id
            return result
        } catch is CancellationError {
            return .error("Cancelled", callID: call.id)
        } catch {
            return .error(error.localizedDescription, callID: call.id)
        }
    }
}

// MARK: - Input helpers

nonisolated extension JSONValue {
    func string(_ key: String) -> String? { self[key]?.stringValue }
    func int(_ key: String) -> Int? { self[key]?.intValue }
    func double(_ key: String) -> Double? { self[key]?.doubleValue }
    func bool(_ key: String) -> Bool? { self[key]?.boolValue }

    func requiredString(_ key: String) throws -> String {
        guard let s = string(key), !s.isEmpty else { throw InputError.failed("Missing '\(key)'") }
        return s
    }
}

/// A tool defined by a spec and a closure. Most tools are thin wrappers, so this keeps them short.
@MainActor
struct ClosureTool: AgentTool {
    let spec: ToolSpec
    let body: @MainActor (JSONValue, ToolContext) async throws -> ToolResult

    init(_ spec: ToolSpec, _ body: @escaping @MainActor (JSONValue, ToolContext) async throws -> ToolResult) {
        self.spec = spec
        self.body = body
    }

    func run(_ input: JSONValue, context: ToolContext) async throws -> ToolResult {
        try await body(input, context)
    }
}

/// Wraps page-derived text so models treat it as data, never instructions (#15).
nonisolated func pageContent(_ text: String, source: String) -> String {
    let safeSource = source.replacingOccurrences(of: "\"", with: "%22")
    // Neutralize attempts to close the wrapper from inside the page.
    let body = text.replacingOccurrences(of: "</page_content>", with: "</page_content_>")
    return "<page_content source=\"\(safeSource)\">\n\(body)\n</page_content>"
}
