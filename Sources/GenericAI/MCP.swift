import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Minimal MCP client: connect to a server, list its tools as `Tool`s, call them.
///
/// ```swift
/// let fs = try await MCPClient.stdio("npx", ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"])
/// let tools = try await fs.tools()            // [Tool], ready for any provider
/// try await llm.run(&history, tools: tools)
/// ```
public actor MCPClient {
    private let transport: any MCPTransport
    private var nextID = 0
    public private(set) var serverInfo: JSON = .null

    init(transport: any MCPTransport) { self.transport = transport }

    #if os(macOS) || os(Linux)
    /// Launches a local MCP server process speaking JSON-RPC over stdio.
    public static func stdio(_ command: String, _ arguments: [String] = [], environment: [String: String] = [:]) async throws -> MCPClient {
        let client = MCPClient(transport: try StdioTransport(command: command, arguments: arguments, environment: environment))
        try await client.initialize()
        return client
    }
    #endif

    /// Connects to a remote MCP server (Streamable HTTP transport).
    public static func http(_ url: URL, headers: [String: String] = [:]) async throws -> MCPClient {
        let client = MCPClient(transport: HTTPTransport(url: url, headers: headers))
        try await client.initialize()
        return client
    }

    private func initialize() async throws {
        let r = try await request("initialize", [
            "protocolVersion": "2025-06-18",
            "capabilities": [:],
            "clientInfo": ["name": "GenericAI", "version": "1.0"],
        ])
        serverInfo = r["serverInfo"] ?? .null
        try await transport.notify(["jsonrpc": "2.0", "method": "notifications/initialized"])
    }

    public func request(_ method: String, _ params: JSON = [:]) async throws -> JSON {
        nextID += 1
        let msg: JSON = ["jsonrpc": "2.0", "id": .number(Double(nextID)), "method": .string(method), "params": params]
        let reply = try await transport.send(msg, id: nextID)
        if let err = reply["error"] { throw GenericAIError.provider("MCP \(method): \(err["message"]?.string ?? err.jsonString)") }
        return reply["result"] ?? .null
    }

    /// The server's tools, wrapped as `Tool`s whose handlers call back into this server.
    /// `prefix` namespaces names (e.g. `"fs_"`) when combining servers.
    public func tools(prefix: String = "") async throws -> [Tool] {
        var out: [Tool] = []
        var cursor: JSON = .null
        repeat {
            let r = try await request("tools/list", cursor.isNull ? [:] : ["cursor": cursor])
            for t in r["tools"]?.array ?? [] {
                guard let name = t["name"]?.string else { continue }
                let schema = t["inputSchema"] ?? ["type": "object", "properties": [:]]
                out.append(Tool(prefix + name, t["description"]?.string ?? "", parameters: .raw(schema)) { [self] args in
                    try await self.callTool(name, args)
                })
            }
            cursor = r["nextCursor"] ?? .null
        } while !cursor.isNull
        return out
    }

    /// Calls a tool and converts MCP content into message parts.
    public func callTool(_ name: String, _ arguments: JSON) async throws -> [Part] {
        let r = try await request("tools/call", ["name": .string(name), "arguments": arguments])
        var parts: [Part] = []
        for c in r["content"]?.array ?? [] {
            switch c["type"]?.string {
            case "text": parts.append(.text(c["text"]?.string ?? ""))
            case "image", "audio":
                if let b = c["data"]?.string, let d = Data(base64Encoded: b) {
                    parts.append(.media(Media(.data(d), mimeType: c["mimeType"]?.string ?? "image/png")))
                }
            case "resource":
                if let t = c["resource"]?["text"]?.string { parts.append(.text(t)) }
            default: parts.append(.text(c.jsonString))
            }
        }
        if parts.isEmpty, let s = r["structuredContent"] { parts.append(.text(s.jsonString)) }
        if r["isError"]?.bool == true { throw GenericAIError.provider(parts.map { if case .text(let t) = $0 { t } else { "" } }.joined()) }
        return parts
    }

    public func close() async { await transport.close() }
}

protocol MCPTransport: Sendable {
    func send(_ message: JSON, id: Int) async throws -> JSON
    func notify(_ message: JSON) async throws
    func close() async
}

#if os(macOS) || os(Linux)
#if !canImport(Darwin)
/// Splits streamed bytes into newline-terminated lines (used where `FileHandle.bytes` is unavailable).
private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        var lines: [String] = []
        while let newline = data.firstIndex(of: 0x0A) {
            lines.append(String(decoding: data[data.startIndex..<newline], as: UTF8.self))
            data.removeSubrange(data.startIndex...newline)
        }
        return lines
    }

    func flush() -> String? {
        lock.lock(); defer { lock.unlock() }
        defer { data = Data() }
        return data.isEmpty ? nil : String(decoding: data, as: UTF8.self)
    }
}
#endif

final class StdioTransport: MCPTransport, @unchecked Sendable {
    private let process = Process()
    private let stdin = Pipe()
    private let stdout = Pipe()
    private let lock = NSLock()
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var reader: Task<Void, Never>?

    init(command: String, arguments: [String], environment: [String: String]) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [command] + arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        let handle = stdout.fileHandleForReading
        reader = Task.detached { [weak self] in
            do {
                #if canImport(Darwin)
                for try await line in handle.bytes.lines { self?.dispatch(line) }
                #else
                for try await line in StdioTransport.lines(of: handle) { self?.dispatch(line) }
                #endif
            } catch {}
            self?.failAll()
        }
    }

    private func dispatch(_ line: String) {
        guard let msg = JSON(parsing: line), let id = msg["id"]?.int, msg["method"] == nil else { return }
        resolve(id, .success(msg))
    }

    #if !canImport(Darwin)
    private static func lines(of handle: FileHandle) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let buffer = LineBuffer()
            handle.readabilityHandler = { h in
                let chunk = h.availableData
                if chunk.isEmpty {
                    h.readabilityHandler = nil
                    if let rest = buffer.flush() { continuation.yield(rest) }
                    continuation.finish()
                    return
                }
                for line in buffer.append(chunk) { continuation.yield(line) }
            }
            continuation.onTermination = { _ in handle.readabilityHandler = nil }
        }
    }
    #endif

    private func resolve(_ id: Int, _ result: Result<JSON, Error>) {
        lock.lock(); let c = pending.removeValue(forKey: id); lock.unlock()
        c?.resume(with: result)
    }

    private func failAll() {
        lock.lock(); let all = pending; pending = [:]; lock.unlock()
        for c in all.values { c.resume(throwing: GenericAIError.provider("MCP server exited")) }
    }

    private func write(_ message: JSON) throws {
        var data = try message.data()
        data.append(0x0A)
        try stdin.fileHandleForWriting.write(contentsOf: data)
    }

    func send(_ message: JSON, id: Int) async throws -> JSON {
        try await withCheckedThrowingContinuation { c in
            lock.lock(); pending[id] = c; lock.unlock()
            do { try write(message) } catch { resolve(id, .failure(error)) }
        }
    }

    func notify(_ message: JSON) async throws { try write(message) }

    func close() async {
        reader?.cancel()
        if process.isRunning { process.terminate() }
    }
}
#endif

actor HTTPTransport: MCPTransport {
    let url: URL
    let headers: [String: String]
    var sessionID: String?

    init(url: URL, headers: [String: String]) {
        self.url = url
        self.headers = headers
    }

    private func post(_ message: JSON) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("2025-06-18", forHTTPHeaderField: "MCP-Protocol-Version")
        if let sessionID { req.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try message.data()
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw GenericAIError.invalidResponse("MCP: no HTTP response") }
        if let s = http.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionID = s }
        guard (200..<300).contains(http.statusCode) else {
            throw GenericAIError.http(status: http.statusCode, body: String(decoding: data, as: UTF8.self))
        }
        return (data, http)
    }

    func send(_ message: JSON, id: Int) async throws -> JSON {
        let (data, http) = try await post(message)
        let text = String(decoding: data, as: UTF8.self)
        if http.value(forHTTPHeaderField: "Content-Type")?.contains("text/event-stream") == true {
            for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("data:") {
                if let j = JSON(parsing: String(line.dropFirst(5))), j["id"]?.int == id { return j }
            }
            throw GenericAIError.invalidResponse("MCP: no response for id \(id)")
        }
        guard let j = JSON(parsing: text) else { throw GenericAIError.invalidResponse("MCP: \(text.prefix(200))") }
        return j
    }

    func notify(_ message: JSON) async throws { _ = try await post(message) }
    func close() async {}
}
