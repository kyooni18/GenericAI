import Foundation
import Testing
@testable import GenericAI

// MARK: - Mock HTTP

final class MockProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var body = ""
    nonisolated(unsafe) static var lastRequestBody: JSON?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if let stream = request.httpBodyStream {
            stream.open(); var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: 4096); if n <= 0 { break }; d.append(buf, count: n) }
            Self.lastRequestBody = try? JSONDecoder().decode(JSON.self, from: d)
        }
        let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func mockSession() -> URLSession {
    let c = URLSessionConfiguration.ephemeral
    c.protocolClasses = [MockProtocol.self]
    return URLSession(configuration: c)
}

func run(_ format: APIFormat, sse: String, messages: [Message] = ["hi"]) async throws -> ChatResponse {
    MockProtocol.body = sse
    let p = HTTPProvider(name: "test", baseURL: URL(string: "https://example.test/v1")!, format: format,
                         auth: .bearer("k"), session: mockSession())
    let tool = Tool("get_weather", "Weather", parameters: .object(["city": .string("City")])) { _ in "sunny" }
    return try await p.complete(ChatRequest(model: "m", messages: messages, tools: [tool]))
}

// MARK: - Tests (serialized: shared mock state)

@Suite(.serialized) struct GenericAITests {

    @Test func messageInitializers() {
        let img = Media.png(Data([1, 2, 3]))
        let a: Message = "hello"
        let b = Message("look", img)
        let c = Message(.assistant) { "x"; ToolCall(id: "1", name: "f") }
        #expect(a.role == .user && a.text == "hello")
        #expect(b.parts.count == 2 && b.media.count == 1)
        #expect(c.role == .assistant && c.toolCalls.count == 1)
    }

    @Test func chatCompletionsStream() async throws {
        let sse = """
        data: {"id":"x","choices":[{"index":0,"delta":{"reasoning_content":"think"}}]}

        data: {"choices":[{"index":0,"delta":{"content":"Hel"}}]}

        data: {"choices":[{"index":0,"delta":{"content":"lo"}}]}

        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"get_weather","arguments":"{\\"ci"}}]}}]}

        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ty\\":\\"Seoul\\"}"}}]},"finish_reason":"tool_calls"}]}

        data: {"choices":[],"usage":{"prompt_tokens":10,"completion_tokens":5}}

        data: [DONE]

        """
        let r = try await run(.openAIChat(), sse: sse)
        #expect(r.text == "Hello")
        #expect(r.reasoningText == "think")
        #expect(r.toolCalls.first?.arguments["city"]?.string == "Seoul")
        #expect(r.finishReason == .toolCalls)
        #expect(r.usage.totalTokens == 15)
    }

    @Test func responsesStream() async throws {
        let sse = """
        event: response.output_text.delta
        data: {"type":"response.output_text.delta","delta":"Hi"}

        event: response.output_item.done
        data: {"type":"response.output_item.done","item":{"type":"reasoning","id":"rs_1","encrypted_content":"ENC","summary":[]}}

        event: response.output_item.done
        data: {"type":"response.output_item.done","item":{"type":"function_call","call_id":"c1","name":"get_weather","arguments":"{\\"city\\":\\"Paris\\"}"}}

        event: response.completed
        data: {"type":"response.completed","response":{"id":"r1","status":"completed","usage":{"input_tokens":3,"output_tokens":4}}}

        """
        let r = try await run(.openAIResponses(), sse: sse)
        #expect(r.text == "Hi")
        #expect(r.toolCalls.first?.name == "get_weather")
        #expect(r.message.reasoning.first?.signature == "ENC")
        #expect(r.usage.outputTokens == 4)

        // Round trip: reasoning + call + result are sent back as Responses items.
        _ = try await run(.openAIResponses(), sse: sse,
                          messages: ["hi", r.message, .tool(ToolResult(call: r.toolCalls[0], "sunny"))])
        let types = MockProtocol.lastRequestBody?["input"]?.array?.compactMap { $0["type"]?.string }
        #expect(types == ["message", "reasoning", "function_call", "function_call_output"])
    }

    @Test func anthropicStream() async throws {
        let sse = """
        event: message_start
        data: {"type":"message_start","message":{"id":"m1","model":"claude","usage":{"input_tokens":7,"output_tokens":1}}}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"SIG"}}

        event: content_block_start
        data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Ok"}}

        event: content_block_start
        data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"t1","name":"get_weather"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\\"city\\":\\"Rome\\"}"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":2}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":20}}

        """
        let r = try await run(.anthropic(), sse: sse)
        #expect(r.text == "Ok")
        #expect(r.message.reasoning.first?.signature == "SIG")
        #expect(r.toolCalls.first?.arguments["city"]?.string == "Rome")
        #expect(r.finishReason == .toolCalls)

        // Round trip: thinking kept, tool result goes in a user message.
        _ = try await run(.anthropic(), sse: sse,
                          messages: [.system("sys"), "hi", r.message, .tool(ToolResult(call: r.toolCalls[0], "sunny"))])
        let body = MockProtocol.lastRequestBody
        #expect(body?["system"]?.string == "sys")
        let msgs = body?["messages"]?.array ?? []
        #expect(msgs.map { $0["role"]?.string } == ["user", "assistant", "user"])
        #expect(msgs[1]["content"]?[0]?["type"]?.string == "thinking")
        #expect(msgs[2]["content"]?[0]?["type"]?.string == "tool_result")
    }

    @Test func geminiStream() async throws {
        let sse = """
        data: {"candidates":[{"content":{"role":"model","parts":[{"text":"Sure"}]}}]}

        data: {"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"get_weather","args":{"city":"Oslo"}},"thoughtSignature":"TS"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":5,"candidatesTokenCount":6}}

        """
        let r = try await run(.gemini, sse: sse)
        #expect(r.text == "Sure")
        #expect(r.toolCalls.first?.signature == "TS")
        #expect(r.finishReason == .toolCalls)

        _ = try await run(.gemini, sse: sse, messages: ["hi", r.message, .tool(ToolResult(callID: r.toolCalls[0].id, "sunny"))])
        let contents = MockProtocol.lastRequestBody?["contents"]?.array ?? []
        #expect(contents.map { $0["role"]?.string } == ["user", "model", "user"])
        #expect(contents[2]["parts"]?[0]?["functionResponse"]?["name"]?.string == "get_weather")
        #expect(contents[1]["parts"]?[1]?["thoughtSignature"]?.string == "TS")
    }

    @Test func toolboxRunsCallsAndCatchesErrors() async {
        struct Args: Decodable { let a: Int; let b: Int }
        let add = Tool("add", parameters: .object(["a": .integer(), "b": .integer()])) { (x: Args) in "\(x.a + x.b)" }
        let box = Toolbox(add)
        let msg = await box.run([ToolCall(id: "1", name: "add", arguments: ["a": 2, "b": 3]),
                                 ToolCall(id: "2", name: "nope")])
        #expect(msg.role == .tool)
        #expect(msg.toolResults[0].text == "5")
        #expect(msg.toolResults[1].isError)
    }
}
