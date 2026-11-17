import Foundation

/// A small, provider-neutral subset of JSON Schema used for tool inputs.
///
/// Each provider converts it to its own format: Claude takes the encoded JSON Schema,
/// and the Apple provider builds a Foundation Models `GenerationSchema` from it.
/// Object properties keep their declaration order (generation order matters for
/// on-device models, and a stable order keeps Claude's prompt cache warm).
nonisolated indirect enum JSONSchema: Sendable, Hashable {
    case string(description: String? = nil, enumValues: [String]? = nil)
    case integer(description: String? = nil, minimum: Int? = nil, maximum: Int? = nil)
    case number(description: String? = nil)
    case boolean(description: String? = nil)
    case array(items: JSONSchema, description: String? = nil)
    case object(properties: [Property], description: String? = nil)

    struct Property: Sendable, Hashable {
        var name: String
        var schema: JSONSchema
        var required: Bool

        init(_ name: String, _ schema: JSONSchema, required: Bool = true) {
            self.name = name
            self.schema = schema
            self.required = required
        }
    }

    /// An object schema with no properties (for tools that take no input).
    static var empty: JSONSchema { .object(properties: []) }

    var description: String? {
        switch self {
        case .string(let d, _), .integer(let d, _, _), .number(let d), .boolean(let d),
             .array(_, let d), .object(_, let d):
            d
        }
    }
}

// MARK: - JSON Schema encoding

nonisolated extension JSONSchema {
    /// The schema as a standard JSON Schema document.
    var jsonValue: JSONValue {
        var out: [String: JSONValue] = [:]
        switch self {
        case .string(let d, let e):
            out["type"] = "string"
            if let e { out["enum"] = .array(e.map(JSONValue.string)) }
            if let d { out["description"] = .string(d) }
        case .integer(let d, let min, let max):
            out["type"] = "integer"
            if let min { out["minimum"] = .number(Double(min)) }
            if let max { out["maximum"] = .number(Double(max)) }
            if let d { out["description"] = .string(d) }
        case .number(let d):
            out["type"] = "number"
            if let d { out["description"] = .string(d) }
        case .boolean(let d):
            out["type"] = "boolean"
            if let d { out["description"] = .string(d) }
        case .array(let items, let d):
            out["type"] = "array"
            out["items"] = items.jsonValue
            if let d { out["description"] = .string(d) }
        case .object(let props, let d):
            out["type"] = "object"
            out["properties"] = .object(Dictionary(props.map { ($0.name, $0.schema.jsonValue) },
                                                   uniquingKeysWith: { a, _ in a }))
            out["required"] = .array(props.filter(\.required).map { .string($0.name) })
            out["additionalProperties"] = false
            if let d { out["description"] = .string(d) }
        }
        return .object(out)
    }

    /// Parses the subset of JSON Schema that `jsonValue` produces.
    init(jsonValue v: JSONValue) throws {
        let d = v["description"]?.stringValue
        switch v["type"]?.stringValue {
        case "string":
            self = .string(description: d, enumValues: v["enum"]?.arrayValue?.compactMap(\.stringValue))
        case "integer":
            self = .integer(description: d, minimum: v["minimum"]?.intValue, maximum: v["maximum"]?.intValue)
        case "number": self = .number(description: d)
        case "boolean": self = .boolean(description: d)
        case "array":
            guard let items = v["items"] else { throw JSONSchemaError.invalidSchema("array without items") }
            self = .array(items: try JSONSchema(jsonValue: items), description: d)
        case "object":
            let required = Set(v["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            let props = try (v["properties"]?.objectValue ?? [:])
                .sorted { $0.key < $1.key }
                .map { Property($0.key, try JSONSchema(jsonValue: $0.value), required: required.contains($0.key)) }
            self = .object(properties: props, description: d)
        default:
            throw JSONSchemaError.invalidSchema("unsupported type \(v["type"]?.jsonString ?? "nil")")
        }
    }
}

nonisolated extension JSONSchema: Codable {
    init(from decoder: any Decoder) throws {
        try self.init(jsonValue: try JSONValue(from: decoder))
    }

    func encode(to encoder: any Encoder) throws {
        try jsonValue.encode(to: encoder)
    }
}

// MARK: - Validation

nonisolated enum JSONSchemaError: Error, Equatable, LocalizedError {
    case invalidSchema(String)
    case validation(path: String, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidSchema(let m): "Invalid schema: \(m)"
        case .validation(let path, let m): "Invalid input at \(path.isEmpty ? "root" : path): \(m)"
        }
    }
}

nonisolated extension JSONSchema {
    /// Validates `value` against this schema. Throws the first error found.
    func validate(_ value: JSONValue, path: String = "") throws {
        func fail(_ m: String) -> JSONSchemaError { .validation(path: path, message: m) }
        switch self {
        case .string(_, let e):
            guard let s = value.stringValue else { throw fail("expected string") }
            if let e, !e.contains(s) { throw fail("must be one of \(e.joined(separator: ", "))") }
        case .integer(_, let min, let max):
            guard let i = value.intValue else { throw fail("expected integer") }
            if let min, i < min { throw fail("must be ≥ \(min)") }
            if let max, i > max { throw fail("must be ≤ \(max)") }
        case .number:
            guard value.doubleValue != nil else { throw fail("expected number") }
        case .boolean:
            guard value.boolValue != nil else { throw fail("expected boolean") }
        case .array(let items, _):
            guard let a = value.arrayValue else { throw fail("expected array") }
            for (i, el) in a.enumerated() { try items.validate(el, path: "\(path)[\(i)]") }
        case .object(let props, _):
            guard let o = value.objectValue else { throw fail("expected object") }
            let known = Set(props.map(\.name))
            if let extra = o.keys.sorted().first(where: { !known.contains($0) }) {
                throw fail("unexpected property '\(extra)'")
            }
            for p in props {
                let childPath = path.isEmpty ? p.name : "\(path).\(p.name)"
                if let v = o[p.name], v != .null {
                    try p.schema.validate(v, path: childPath)
                } else if p.required {
                    throw JSONSchemaError.validation(path: childPath, message: "is required")
                }
            }
        }
    }
}
