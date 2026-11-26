import Foundation

/// A tool call requested by the model.
public struct ToolCall: Sendable, Hashable {
    public var id: String
    public var name: String
    public var arguments: JSON
    /// Provider-specific opaque token that must be echoed back (e.g. Gemini `thoughtSignature`).
    public var signature: String?

    public init(id: String, name: String, arguments: JSON = [:], signature: String? = nil) {
        self.id = id
        self.name = name
        self.arguments = arguments
        self.signature = signature
    }

    /// Decodes the arguments into your own `Decodable` type.
    public func decode<T: Decodable>(_ type: T.Type = T.self) throws -> T { try arguments.decode(T.self) }
}

/// The result of running a tool, sent back to the model.
public struct ToolResult: Sendable, Hashable {
    public var callID: String
    public var name: String?
    public var content: [Part]
    public var isError: Bool

    public init(callID: String, name: String? = nil, content: [Part], isError: Bool = false) {
        self.callID = callID
        self.name = name
        self.content = content
        self.isError = isError
    }

    public init(call: ToolCall, _ output: any ToolOutput, isError: Bool = false) {
        self.init(callID: call.id, name: call.name, content: output.toolContent, isError: isError)
    }

    public init(callID: String, name: String? = nil, _ output: any ToolOutput, isError: Bool = false) {
        self.init(callID: callID, name: name, content: output.toolContent, isError: isError)
    }

    /// Text of the result (non-text parts dropped).
    public var text: String {
        content.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined(separator: "\n")
    }
}

/// What a tool handler may return: `String`, `JSON`, `Media`, `Part`, `[Part]`, or any `Encodable` via `.json(...)`.
public protocol ToolOutput: Sendable {
    var toolContent: [Part] { get }
}
extension String: ToolOutput { public var toolContent: [Part] { [.text(self)] } }
extension JSON: ToolOutput { public var toolContent: [Part] { [.text(string ?? jsonString)] } }
extension Media: ToolOutput { public var toolContent: [Part] { [.media(self)] } }
extension Part: ToolOutput { public var toolContent: [Part] { [self] } }
extension Array: ToolOutput where Element == Part { public var toolContent: [Part] { self } }

/// A function the model can call. Works the same with every provider.
///
/// ```swift
/// let weather = Tool("get_weather", "Current weather for a city",
///                    parameters: .object(["city": .string("City name")])) { args in
///     "Sunny in \(args["city"]?.string ?? "?")"
/// }
///
/// struct Args: Decodable { let city: String }
/// let typed = Tool("get_weather", "…", parameters: .object(["city": .string()])) { (a: Args) in
///     "Sunny in \(a.city)"
/// }
/// ```
public struct Tool: Sendable {
    public typealias Handler = @Sendable (ToolCall) async throws -> any ToolOutput

    public var name: String
    public var description: String
    /// JSON Schema for the arguments object.
    public var parameters: JSON
    /// `nil` = declaration only (you execute calls yourself).
    public var handler: Handler?

    /// Declaration-only tool (no handler) — handle the calls yourself.
    public init(_ name: String, _ description: String = "", parameters: Schema = .object([:])) {
        self.name = name
        self.description = description
        self.parameters = parameters.json
    }

    public init(_ name: String, _ description: String = "", parameters: Schema = .object([:]),
                run: @escaping @Sendable (JSON) async throws -> any ToolOutput) {
        self.init(name, description, parameters: parameters)
        self.handler = { call in try await run(call.arguments) }
    }

    public init<Args: Decodable>(_ name: String, _ description: String = "", parameters: Schema,
                                 run: @escaping @Sendable (Args) async throws -> any ToolOutput) {
        self.init(name, description, parameters: parameters)
        self.handler = { call in try await run(call.decode(Args.self)) }
    }

    /// Runs the handler, converting thrown errors into an error result for the model.
    public func callAsFunction(_ call: ToolCall) async -> ToolResult {
        guard let handler else {
            return ToolResult(call: call, "Tool '\(name)' has no handler.", isError: true)
        }
        do { return ToolResult(call: call, try await handler(call)) }
        catch { return ToolResult(call: call, "Error: \(error)", isError: true) }
    }
}

/// A minimal JSON Schema builder. Use `.raw(json)` for anything it doesn't cover.
public indirect enum Schema: Sendable, Hashable {
    case string(_ description: String? = nil, enum: [String]? = nil)
    case integer(_ description: String? = nil)
    case number(_ description: String? = nil)
    case boolean(_ description: String? = nil)
    case array(of: Schema, _ description: String? = nil)
    /// `required: nil` marks every property required.
    case object(_ properties: [String: Schema], required: [String]? = nil, _ description: String? = nil)
    case optional(Schema)
    case raw(JSON)

    public var json: JSON {
        func base(_ type: String, _ d: String?) -> [String: JSON] {
            var o: [String: JSON] = ["type": .string(type)]
            if let d { o["description"] = .string(d) }
            return o
        }
        switch self {
        case .string(let d, let e):
            var o = base("string", d)
            if let e { o["enum"] = .array(e.map(JSON.string)) }
            return .object(o)
        case .integer(let d): return .object(base("integer", d))
        case .number(let d): return .object(base("number", d))
        case .boolean(let d): return .object(base("boolean", d))
        case .array(let item, let d):
            var o = base("array", d); o["items"] = item.json
            return .object(o)
        case .object(let props, let required, let d):
            var o = base("object", d)
            o["properties"] = .object(props.mapValues(\.json))
            let req = required ?? props.filter { if case .optional = $0.value { false } else { true } }.keys.sorted()
            o["required"] = .array(req.map(JSON.string))
            return .object(o)
        case .optional(let s): return s.json
        case .raw(let j): return j
        }
    }
}

/// A set of tools that can execute the calls in a model response.
public struct Toolbox: Sendable {
    public var tools: [Tool]

    public init(_ tools: [Tool]) { self.tools = tools }
    public init(_ tools: Tool...) { self.tools = tools }

    public subscript(name: String) -> Tool? { tools.first { $0.name == name } }

    public mutating func add(_ tools: [Tool]) {
        for t in tools {
            self.tools.removeAll { $0.name == t.name }
            self.tools.append(t)
        }
    }

    /// Executes one call. Unknown tools produce an error result (never throws).
    public func run(_ call: ToolCall) async -> ToolResult {
        guard let tool = self[call.name] else {
            return ToolResult(call: call, "Unknown tool '\(call.name)'.", isError: true)
        }
        return await tool(call)
    }

    /// Executes all calls concurrently and returns a `.tool` message with results in call order.
    public func run(_ calls: [ToolCall]) async -> Message {
        let results = await withTaskGroup(of: (Int, ToolResult).self) { group in
            for (i, call) in calls.enumerated() { group.addTask { (i, await run(call)) } }
            var out = [(Int, ToolResult)]()
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return .tool(results)
    }
}
