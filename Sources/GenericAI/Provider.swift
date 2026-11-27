import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Anything that can answer a `ChatRequest`. Implement this to plug in your own backend.
public protocol Provider: Sendable {
    func stream(_ request: ChatRequest) -> AsyncThrowingStream<StreamEvent, Error>
    /// Lists models with their capabilities (context, reasoning levels, vision).
    func models() async throws -> [ModelInfo]
    /// Counts prompt tokens for a request (exact where the API offers it).
    func countTokens(_ request: ChatRequest) async throws -> TokenCount
}

public extension Provider {
    /// Non-streaming convenience: collects the stream into the final response.
    func complete(_ request: ChatRequest) async throws -> ChatResponse {
        for try await event in stream(request) {
            if case .done(let r) = event { return r }
        }
        throw GenericAIError.noResponse
    }
}

/// The wire protocol a provider speaks. Every supported service maps onto one of these.
public enum APIFormat: Sendable {
    case openAIChat(ChatCompletionsOptions = .init())
    case openAIResponses(ResponsesOptions = .init())
    case anthropic(AnthropicOptions = .init())
    case gemini

    var wire: any WireFormat {
        switch self {
        case .openAIChat(let o): ChatCompletionsFormat(options: o)
        case .openAIResponses(let o): ResponsesFormat(options: o)
        case .anthropic(let o): AnthropicFormat(options: o)
        case .gemini: GeminiFormat()
        }
    }
}

/// How requests are authenticated.
public enum Auth: Sendable {
    case none
    /// `Authorization: Bearer <key>`. `nil` key → `missingAPIKey` error at request time.
    case bearer(String?)
    /// Custom header, e.g. `x-api-key`.
    case header(String, String?)
    /// Computed per request (OAuth refresh etc.). Returns headers to add.
    case dynamic(@Sendable () async throws -> [String: String])

    func headers(provider: String) async throws -> [String: String] {
        switch self {
        case .none: return [:]
        case .bearer(let k):
            guard let k, !k.isEmpty else { throw GenericAIError.missingAPIKey(provider) }
            return ["Authorization": "Bearer \(k)"]
        case .header(let name, let k):
            guard let k, !k.isEmpty else { throw GenericAIError.missingAPIKey(provider) }
            return [name: k]
        case .dynamic(let f): return try await f()
        }
    }
}

/// A provider that talks HTTP + SSE in one of the supported `APIFormat`s.
/// All built-in providers (`.openAI`, `.anthropic`, `.gemini`, `.openRouter`, ...) are presets of this.
public struct HTTPProvider: Provider {
    public var name: String
    public var baseURL: URL
    public var format: APIFormat
    public var auth: Auth
    public var headers: [String: String]
    /// Fields deep-merged into every request body (before `ChatRequest.extra`).
    public var body: [String: JSON]
    public var maxRetries: Int
    public var session: URLSession

    public init(name: String, baseURL: URL, format: APIFormat, auth: Auth = .none,
                headers: [String: String] = [:], body: [String: JSON] = [:],
                maxRetries: Int = 2, session: URLSession = .shared) {
        self.name = name
        self.baseURL = baseURL
        self.format = format
        self.auth = auth
        self.headers = headers
        self.body = body
        self.maxRetries = maxRetries
        self.session = session
    }

    public func stream(_ request: ChatRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(request) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The exact URLRequest that would be sent (useful for debugging).
    public func urlRequest(for request: ChatRequest) async throws -> URLRequest {
        let wire = format.wire
        let request = request.preparingImages(nativeDetail: wire.nativeImageDetail)
        var json = try wire.body(request)
        json.deepMerge(body)
        json.deepMerge(request.extra)

        var req = URLRequest(url: wire.url(base: baseURL, model: request.model))
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        for (k, v) in wire.headers { req.setValue(v, forHTTPHeaderField: k) }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        for (k, v) in try await auth.headers(provider: name) { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSON.object(json).data()
        return req
    }

    /// Sends a request and returns its status with the body as lines. On Darwin the body streams;
    /// elsewhere `URLSession.bytes(for:)` is unavailable, so the body is buffered and replayed as lines.
    private func openStream(_ req: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, Error>) {
        #if canImport(Darwin)
        let (bytes, response) = try await session.bytes(for: req)
        let lines = AsyncThrowingStream<String, Error> { continuation in
            let pump = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in pump.cancel() }
        }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, lines)
        #else
        let (data, response) = try await session.data(for: req)
        let text = String(decoding: data, as: UTF8.self)
        let lines = AsyncThrowingStream<String, Error> { continuation in
            for line in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
                continuation.yield(String(line))
            }
            continuation.finish()
        }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, lines)
        #endif
    }

    private func run(_ request: ChatRequest, emit: (StreamEvent) -> Void) async throws {
        let req = try await urlRequest(for: request)
        var parser = format.wire.makeParser()
        var builder = ResponseBuilder()
        builder.reasoningEffort = request.reasoning

        var attempt = 0
        let lines: AsyncThrowingStream<String, Error>
        while true {
            let (status, stream) = try await openStream(req)
            if (200..<300).contains(status) { lines = stream; break }
            var body = ""
            for try await line in stream { body += line + "\n"; if body.count > 20_000 { break } }
            let retryable = status == 429 || status >= 500
            if retryable, attempt < maxRetries {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 500_000_000))
                continue
            }
            throw GenericAIError.http(status: status, body: body)
        }

        var event: String?
        var data: [String] = []
        func dispatch() throws {
            defer { event = nil; data = [] }
            guard !data.isEmpty else { return }
            let payload = data.joined(separator: "\n")
            if payload == "[DONE]" { return }
            try parser.handle(event: event, data: payload, &builder, emit: emit)
        }

        // Note: AsyncLineSequence skips empty lines, so we dispatch whenever a new
        // `event:` starts or a `data:` line follows a complete JSON payload.
        for try await rawLine in lines {
            try Task.checkCancellation()
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.isEmpty { try dispatch(); continue }
            if line.hasPrefix(":") { continue }
            let (field, value) = Self.splitField(line)
            switch field {
            case "event":
                try dispatch()
                event = value
            case "data":
                if !data.isEmpty, Self.isComplete(data.joined(separator: "\n")) {
                    let e = event
                    try dispatch()
                    event = e
                }
                data.append(value)
            default:
                break
            }
        }
        // A cancelled AsyncThrowingStream ends quietly; surface the cancellation instead of finishing.
        try Task.checkCancellation()
        try dispatch()
        try parser.finish(&builder, emit: emit)
        emit(.done(builder.build()))
    }

    static func splitField(_ line: String) -> (String, String) {
        guard let i = line.firstIndex(of: ":") else { return (line, "") }
        var v = line[line.index(after: i)...]
        if v.first == " " { v = v.dropFirst() }
        return (String(line[..<i]), String(v))
    }

    static func isComplete(_ s: String) -> Bool { s == "[DONE]" || JSON(parsing: s) != nil }
}

// MARK: - Wire format plumbing

protocol WireFormat: Sendable {
    var headers: [String: String] { get }
    /// API has its own image-fidelity control (else images are downscaled client-side).
    var nativeImageDetail: Bool { get }
    func url(base: URL, model: String) -> URL
    func body(_ request: ChatRequest) throws -> [String: JSON]
    func makeParser() -> any StreamParser
    func modelsURL(base: URL) -> URL
    func parseModels(_ json: JSON) -> ([ModelInfo], URLQueryItem?)
    func countTokensURL(base: URL, model: String) -> URL?
    func countTokensBody(_ body: [String: JSON], model: String) -> [String: JSON]
    func parseTokenCount(_ json: JSON) -> Int?
}

protocol StreamParser {
    mutating func handle(event: String?, data: String, _ b: inout ResponseBuilder, emit: (StreamEvent) -> Void) throws
    mutating func finish(_ b: inout ResponseBuilder, emit: (StreamEvent) -> Void) throws
}

extension StreamParser {
    mutating func finish(_ b: inout ResponseBuilder, emit: (StreamEvent) -> Void) throws {}
}

extension Array where Element == Message {
    /// Splits leading/inline system messages from the rest.
    var systemText: String? {
        let s = filter { $0.role == .system }.map(\.text).joined(separator: "\n\n")
        return s.isEmpty ? nil : s
    }
    var nonSystem: [Message] { filter { $0.role != .system } }

    /// Maps tool call ids → tool names (some APIs need the name on results).
    var toolNamesByID: [String: String] {
        var m: [String: String] = [:]
        for msg in self { for c in msg.toolCalls { m[c.id] = c.name } }
        return m
    }
}
