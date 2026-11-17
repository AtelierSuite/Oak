import Foundation

/// A streamed HTTP response: status, headers and the body as lines.
nonisolated struct StreamedResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let lines: AsyncThrowingStream<String, Error>

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// Sends a request and streams the response body line by line. Swappable for tests, which
/// replay recorded SSE fixtures instead of calling the network.
protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> StreamedResponse
}

nonisolated struct URLSessionTransport: HTTPTransport {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func send(_ request: URLRequest) async throws -> StreamedResponse {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.invalidResponse("not an HTTP response")
        }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let k = k as? String, let v = v as? String { headers[k] = v }
        }
        let lines = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return StreamedResponse(status: http.statusCode, headers: headers, lines: lines)
    }
}

/// JSON with embedded raw fragments, so opaque provider blocks (Claude `thinking`) are sent back
/// byte-for-byte. Objects keep their key order.
nonisolated indirect enum WireJSON: Sendable {
    case value(JSONValue)
    case raw(Data)
    case object([(String, WireJSON)])
    case array([WireJSON])

    static func string(_ s: String) -> WireJSON { .value(.string(s)) }
    static func bool(_ b: Bool) -> WireJSON { .value(.bool(b)) }
    static func int(_ i: Int) -> WireJSON { .value(.number(Double(i))) }

    func write(into out: inout Data) {
        switch self {
        case .value(let v): out.append((try? v.jsonData()) ?? Data("null".utf8))
        case .raw(let d): out.append(d)
        case .array(let items):
            out.append(UInt8(ascii: "["))
            for (i, item) in items.enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                item.write(into: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .object(let pairs):
            out.append(UInt8(ascii: "{"))
            for (i, (k, v)) in pairs.enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                out.append((try? JSONValue.string(k).jsonData()) ?? Data())
                out.append(UInt8(ascii: ":"))
                v.write(into: &out)
            }
            out.append(UInt8(ascii: "}"))
        }
    }

    var data: Data {
        var d = Data()
        write(into: &d)
        return d
    }
}
