import Foundation
import Testing
@testable import Oak

struct JSONValueTests {
    @Test func roundTripsAllCases() throws {
        let value: JSONValue = [
            "null": nil, "bool": true, "int": 3, "double": 1.5, "string": "héllo \"q\" /",
            "array": [1, "two", false], "object": ["nested": ["deep": 1]],
        ]
        let data = try value.jsonData()
        #expect(try JSONValue.parse(data) == value)
    }

    @Test func integersEncodeWithoutFraction() throws {
        let value: JSONValue = ["n": 3, "x": 2.5]
        #expect(value.jsonString == #"{"n":3,"x":2.5}"#)
    }

    @Test func boolsAreNotNumbers() throws {
        #expect(try JSONValue.parse("[true, 1, 0]") == [true, 1, 0])
        #expect(JSONValue(foundation: NSNumber(value: true)) == .bool(true))
        #expect(JSONValue(foundation: NSNumber(value: 1)) == .number(1))
    }

    @Test func schemaEncodesAndValidates() throws {
        let schema = JSONSchema.object(properties: [
            .init("url", .string(description: "URL")),
            .init("mode", .string(enumValues: ["compact", "full"]), required: false),
            .init("timeout_s", .integer(minimum: 1, maximum: 60), required: false),
        ])
        #expect(try JSONSchema(jsonValue: schema.jsonValue).jsonValue == schema.jsonValue)
        try schema.validate(["url": "https://example.com", "mode": "full"])
        #expect(throws: JSONSchemaError.self) { try schema.validate(["mode": "full"]) }
        #expect(throws: JSONSchemaError.self) { try schema.validate(["url": "a", "mode": "huge"]) }
        #expect(throws: JSONSchemaError.self) { try schema.validate(["url": "a", "timeout_s": 61]) }
        #expect(throws: JSONSchemaError.self) { try schema.validate(["url": "a", "extra": 1]) }
    }
}
