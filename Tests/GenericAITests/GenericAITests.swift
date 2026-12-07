import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif
@testable import GenericAI

// MARK: - Mock HTTP

final class MockProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var body = ""
    nonisolated(unsafe) static var lastRequestBody: JSON?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // URLSession hands the body over as httpBody on some platforms and as a stream on others.
        var d = request.httpBody ?? Data()
        if d.isEmpty, let stream = request.httpBodyStream {
            stream.open(); var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: 4096); if n <= 0 { break }; d.append(buf, count: n) }
        }
        if !d.isEmpty { Self.lastRequestBody = try? JSONDecoder().decode(JSON.self, from: d) }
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

func provider(_ format: APIFormat) -> HTTPProvider {
    HTTPProvider(name: "test", baseURL: URL(string: "https://example.test/v1")!, format: format,
                 auth: .bearer("k"), session: mockSession())
}

func run(_ format: APIFormat, sse: String, messages: [Message] = ["hi"]) async throws -> ChatResponse {
    MockProtocol.body = sse
    let tool = Tool("get_weather", "Weather", parameters: .object(["city": .string("City")])) { _ in "sunny" }
    return try await provider(format).complete(ChatRequest(model: "m", messages: messages, tools: [tool]))
}

func body(_ format: APIFormat, _ request: ChatRequest) async throws -> JSON {
    let req = try await provider(format).urlRequest(for: request)
    return try JSONDecoder().decode(JSON.self, from: req.httpBody!)
}

#if canImport(ImageIO)
func makePNG(width: Int, height: Int) -> Data {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}
#endif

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

    @Test func chatCompletionsArrayContent() async throws {
        // Some providers return `content` as an array of content parts rather than a plain string.
        // Reading only `.string` dropped the whole reply and surfaced as an empty turn.
        let sse = """
        data: {"id":"x","choices":[{"index":0,"message":{"reasoning":[{"type":"text","text":"mull"}],"content":[{"type":"text","text":"Hel"},{"type":"text","text":"lo"}]},"finish_reason":"stop"}]}

        data: {"choices":[],"usage":{"prompt_tokens":4,"completion_tokens":2}}

        data: [DONE]

        """
        let r = try await run(.openAIChat(), sse: sse)
        #expect(r.text == "Hello")
        #expect(r.reasoningText == "mull")
        #expect(r.finishReason == .stop)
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
        data: {"type":"message_start","message":{"id":"m1","model":"claude","usage":{"input_tokens":10,"cache_read_input_tokens":80,"cache_creation_input_tokens":10,"output_tokens":1}}}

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
        #expect(r.usage.inputTokens == 100 && r.usage.cachedInputTokens == 80 && r.usage.cacheWriteTokens == 10)
        #expect(r.usage.cacheHitRate == 0.8 && r.usage.uncachedInputTokens == 10)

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

    @Test func anthropicReplaysThinkingOnlyForCurrentToolChain() async throws {
        let call = ToolCall(id: "c", name: "f", arguments: [:])
        let history: [Message] = [
            "first",
            Message(.assistant, parts: [.reasoning(Reasoning("t", signature: "OLD", format: "anthropic")), .text("done")]),
            "second",
            Message(.assistant, parts: [.reasoning(Reasoning("t", signature: "NEW", format: "anthropic")), .toolCall(call)]),
            .tool(ToolResult(call: call, "ok")),
        ]
        let b = try await body(.anthropic(), ChatRequest(model: "m", messages: history))
        let msgs = b["messages"]?.array ?? []
        // A finished turn's thinking is dropped so its signature cannot go stale; the current chain keeps it.
        #expect(msgs[1]["content"]?.array?.map { $0["type"]?.string } == ["text"])
        #expect(msgs[3]["content"]?[0]?["type"]?.string == "thinking")
        #expect(msgs[3]["content"]?[0]?["signature"]?.string == "NEW")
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

    @Test func reasoningAndImageDetailMapping() async throws {
        let img = Media.url(URL(string: "https://x.test/a.png")!).detail(.low)
        var r = ChatRequest(model: "m", messages: [Message("see", img)], reasoning: .ultra)

        let anthropic = try await body(.anthropic(), r)
        #expect(anthropic["output_config"]?["effort"]?.string == "max")
        #expect(anthropic["thinking"]?["type"]?.string == "adaptive")
        #expect(anthropic["thinking"]?["block_binding"]?["prefix_mismatch_behavior"]?.string == "drop_block")

        let responses = try await body(.openAIResponses(), r)
        #expect(responses["reasoning"]?["effort"]?.string == "ultra")
        #expect(responses["input"]?[0]?["content"]?[1]?["detail"]?.string == "low")

        let gemini = try await body(.gemini, r)
        #expect(gemini["generationConfig"]?["mediaResolution"]?.string == "MEDIA_RESOLUTION_LOW")
        #expect(gemini["generationConfig"]?["thinkingConfig"]?["thinkingLevel"]?.string == "high")

        r.reasoning = ReasoningEffort.none
        let off = try await body(.anthropic(), r)
        #expect(off["thinking"] == nil && off["output_config"]?["effort"]?.string == "low")

        #expect(ReasoningEffort.xhigh.clamped(to: [.low, .medium, .high]) == .high)
        #expect(ReasoningEffort.minimal.clamped(to: [.low, .high]) == .low)
    }

    #if canImport(ImageIO)
    @Test func imagesDownscaleWhenAPIHasNoDetailControl() async throws {
        let big = Media.png(makePNG(width: 2000, height: 1000))
        #expect(big.pixelSize?.width == 2000)
        let req = ChatRequest(model: "m", messages: [Message("see", big)], imageDetail: .low)

        // Anthropic has no detail knob → resized to 512 on the long edge.
        let a = try await body(.anthropic(), req)
        let b64 = a["messages"]?[0]?["content"]?[1]?["source"]?["data"]?.string ?? ""
        #expect(Media.png(Data(base64Encoded: b64)!).pixelSize?.width == 512)

        // OpenAI keeps the original pixels and sends detail instead.
        let o = try await body(.openAIChat(), req)
        let url = o["messages"]?[0]?["content"]?[1]?["image_url"]
        #expect(url?["detail"]?.string == "low")
        #expect((url?["url"]?.string?.count ?? 0) > b64.count)

        // Explicit cap applies everywhere.
        let capped = Media.png(makePNG(width: 3000, height: 3000)).resized(maxDimension: 1000)
        #expect(capped.pixelSize?.width == 1000)
    }
    #endif

    @Test func codexModelCatalog() async throws {
        MockProtocol.body = """
        {"models":[{"slug":"gpt-x","display_name":"GPT-X","default_reasoning_level":"medium",
          "supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"ultra"}]}]}
        """
        let models = try await provider(.openAIResponses(.init(codex: true))).models()
        #expect(models.first?.id == "gpt-x")
        #expect(models.first?.reasoningEfforts == [.low, .medium, .ultra])
        #expect(models.first?.defaultReasoningEffort == .medium)
    }
}
