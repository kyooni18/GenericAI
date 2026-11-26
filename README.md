# GenericAI

A small Swift library for talking to LLMs. You can build a harness on top of it, but it isn't one.

- **One `Message` type** for text, images, files, tool calls, tool results and reasoning.
- **One `Tool` type** that works with every provider, plus MCP servers loaded as plain `Tool`s.
- **Four wire formats** cover the major APIs: OpenAI Responses, OpenAI Chat Completions, Anthropic Messages and Gemini.
- Streaming everywhere, with no dependencies.

```swift
.package(path: "../GenericAI")   // or your git URL
```

## Providers

| Preset | API | Key env var |
|---|---|---|
| `.openAI()` | OpenAI Responses | `OPENAI_API_KEY` |
| `.openAIChat()` | OpenAI Chat Completions | `OPENAI_API_KEY` |
| `.codex()` | ChatGPT subscription via Codex CLI login (`~/.codex/auth.json`, auto-refresh) | — |
| `.anthropic()` | Claude Messages | `ANTHROPIC_API_KEY` |
| `.gemini()` | Gemini | `GEMINI_API_KEY` / `GOOGLE_API_KEY` |
| `.openRouter()` | OpenRouter | `OPENROUTER_API_KEY` |
| `.openCode()` | OpenCode Zen | `OPENCODE_API_KEY` |
| `.mistral()` | Mistral | `MISTRAL_API_KEY` |
| `.deepSeek()` | DeepSeek | `DEEPSEEK_API_KEY` |
| `.moonshot()` | Kimi / Moonshot | `MOONSHOT_API_KEY` |
| `.qwen()` | Qwen (DashScope) | `DASHSCOPE_API_KEY` |
| `.zhipu()` | GLM (Zhipu / Z.ai) | `ZHIPU_API_KEY` / `ZAI_API_KEY` |
| `.miniMax()` | MiniMax | `MINIMAX_API_KEY` |
| `.ollama()` | Local Ollama | — |
| `.openAICompatible(baseURL:apiKey:)` | Any OpenAI-compatible server | — |

Every preset accepts `apiKey:` explicitly. For a custom endpoint, build an `HTTPProvider(name:baseURL:format:auth:)` directly.

## Quick start

```swift
import GenericAI

let llm = LLM(.anthropic(), model: "claude-opus-5-5")
print(try await llm.ask("Say hi in Korean"))
```

The same code works on any provider:

```swift
let llm = LLM(.gemini(), model: "gemini-3-pro")
let llm = LLM(.codex(), model: "gpt-6-astra", reasoning: .medium)
let llm = LLM(.openRouter(), model: "deepseek/deepseek-v4")
```

## Messages

```swift
let a: Message = "Hello"                          // user text
let b = Message.system("You are terse.")
let c = Message("What's in this?", Media.png(data))   // user, multimodal
let d = Message(.user, "Compare", try Media(contentsOf: fileURL), Media.url(imageURL))
let e = Message(.user) {                          // builder
    "Here are the pages:"
    for p in pages { Media.pdf(p) }
}
let f = Message.tool(ToolResult(call: call, "42"))

msg.text; msg.media; msg.toolCalls; msg.toolResults; msg.reasoning
```

A conversation is just `[Message]`. Append `response.message` exactly as it comes back: reasoning signatures are kept, so multi-turn thinking works on Anthropic, OpenAI and Gemini.

## Tools

```swift
let weather = Tool("get_weather", "Current weather for a city",
                   parameters: .object(["city": .string("City name"),
                                        "unit": .optional(.string(enum: ["c", "f"]))])) { args in
    "Sunny in \(args["city"]?.string ?? "?")"
}

// Typed arguments
struct AddArgs: Decodable { let a: Int; let b: Int }
let add = Tool("add", parameters: .object(["a": .integer(), "b": .integer()])) { (x: AddArgs) in
    "\(x.a + x.b)"
}
```

A handler can return a `String`, `JSON`, `Media` or `[Part]`. If it throws, the error goes back to the model as an error result. For a JSON Schema the builder doesn't cover, use `.raw(json)`.

### Automatic tool loop

```swift
var history: [Message] = [.system("Be brief."), "Weather in Seoul?"]
let final = try await llm.run(&history, tools: [weather, add]) { event in
    if case .text(let t) = event { print(t, terminator: "") }
}
// history now contains every assistant turn and tool result.
```

### Your own loop (approvals, logging, persistence…)

```swift
let box = Toolbox(weather, add)
while true {
    let r = try await llm.respond(to: history, tools: box.tools)
    history.append(r.message)
    guard !r.toolCalls.isEmpty else { break }
    // inspect / approve r.toolCalls here
    history.append(await box.run(r.toolCalls))     // runs calls concurrently
}
```

## MCP

```swift
let fs  = try await MCPClient.stdio("npx", ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"])
let web = try await MCPClient.http(URL(string: "https://example.com/mcp")!, headers: ["Authorization": "Bearer …"])

let tools = try await fs.tools() + web.tools(prefix: "web_")
try await llm.run(&history, tools: tools)
```

## Streaming

```swift
for try await event in llm.stream(history, tools: tools) {
    switch event {
    case .text(let t):      print(t, terminator: "")
    case .reasoning(let t): print("💭", t)
    case .toolCall(let c):  print("→", c.name, c.arguments)
    case .done(let r):      history.append(r.message); print(r.usage)
    }
}
```

## Image quality

```swift
Message("Describe", Media.png(data).detail(.low))      // per image
var llm = LLM(.anthropic(), model: "claude-opus-5-5", imageDetail: .medium)   // default for all images
llm.maxImageDimension = 1568                           // hard cap on the longest edge, any provider
let small = try Media(contentsOf: url).resized(maxDimension: 800)   // manual
```

| API | What `ImageDetail` does |
|---|---|
| OpenAI Responses / Chat | sends `detail: low / high / auto` (`medium` → `auto`) |
| Gemini | sends `generationConfig.mediaResolution` (highest detail in the request) |
| Anthropic, Mistral, DeepSeek, Kimi, Qwen, GLM, MiniMax | no API setting, so images are **downscaled client-side**: `low` → 512px, `medium` → 1024px, `high`/`auto` → original |

To make an OpenAI-compatible endpoint behave the same way, pass `ChatCompletionsOptions(imageDetail: false)`. Resizing uses ImageIO, so it only runs on Apple platforms; elsewhere images are sent unchanged.

## Tokens, cache and usage

Every `ChatResponse.usage` is normalized across providers:

```swift
let u = response.usage
u.inputTokens          // total prompt tokens, including cached and cache-write tokens
u.cachedInputTokens    // read from cache
u.cacheWriteTokens     // written to cache (Anthropic, OpenRouter)
u.uncachedInputTokens  // billed at the full rate
u.outputTokens         // includes reasoning
u.reasoningTokens
u.answerTokens         // output minus reasoning
u.cacheHitRate         // 0...1
u.reasoningRatio       // 0...1
print(u)               // "in 1200 (cached 900, 75%) · out 310 (reasoning 180)"
```

Track usage across calls and price it:

```swift
let tracker = UsageTracker()
var llm = LLM(.anthropic(), model: "claude-opus-5-5", tracker: tracker)
// ...calls...
let total = await tracker.total            // Usage, including request count
let perModel = await tracker.byModel
let dollars = await tracker.cost(["claude-opus-5-5": ModelPricing(input: 4, output: 20, cachedInput: 0.2, cacheWrite: 5)])
```

Count tokens before sending:

```swift
let n = try await llm.countTokens(history, tools: tools)
n.inputTokens; n.isEstimate
```

The count is exact on Anthropic (`/messages/count_tokens`), Gemini (`:countTokens`) and OpenAI Responses (`/responses/input_tokens`). Other providers get a local estimate from `TokenEstimator`.

## Reasoning effort

`ReasoningEffort` is an open type. The built-in levels are `.none .minimal .low .medium .high .xhigh .max .ultra`, and any other string works too (`"turbo"`).

```swift
var llm = LLM(.openAI(), model: "gpt-5.5", reasoning: .medium)   // default
llm.reasoning = .high                                         // change it
let deep = llm.reasoning(.xhigh)                              // copy with a new effort
try await llm.respond(to: history, reasoning: .low)           // per-call override (also ask/stream/run)
llm.reasoningBudget = 8192                                    // budget-based models (Gemini 2.5, older Claude)

// Fetch from the provider
let levels = try await llm.supportedReasoningEfforts()   // e.g. [.low, .medium, .high, .xhigh, .max]
let def    = try await llm.defaultReasoningEffort()
let safe   = try await llm.reasoningClamped(.ultra)      // snaps to the nearest supported level
let info   = try await llm.modelInfo()                   // context window, max output, vision, levels, raw entry
let all    = try await llm.models()

response.reasoningEffort   // the effort the call ran with (as reported by the API, if it reports one)
```

| Source | Where the reasoning levels come from |
|---|---|
| Codex | `/models`: `supported_reasoning_levels` and `default_reasoning_level` (exact, per model) |
| Anthropic | `/v1/models`: `capabilities.effort.*` (exact) |
| Gemini | `/models` only reports whether a model thinks; levels come from the documented `thinkingLevel` values |
| OpenRouter | `supported_parameters` includes `reasoning`; levels are OpenRouter's normalized set |
| OpenAI API, other Chat Completions APIs | not reported (`nil`) |

How each effort is sent:

| API | Request fields |
|---|---|
| Anthropic | adaptive `thinking` + `output_config.effort` (`none`/`minimal` → low effort with no thinking block, `ultra` → `max`) |
| OpenAI / Codex | `reasoning.effort` (the value is passed through as-is) |
| Gemini | `thinkingConfig.thinkingLevel` (`thinkingBudget` when `reasoningBudget` is set) |
| Chat-compatible | `reasoning_effort` (OpenRouter: `reasoning.effort` / `max_tokens`) |

## Options and escape hatches

```swift
var llm = LLM(.openAI(), model: "gpt-5.5", maxTokens: 4000, reasoning: .high)
llm.extra = ["service_tier": "flex"]     // deep-merged into the request body

// Per provider
let claude = HTTPProvider.anthropic(options: .init(defaultMaxTokens: 64_000, autoCache: true))
let custom = HTTPProvider(name: "groq", baseURL: URL(string: "https://api.groq.com/openai/v1")!,
                          format: .openAIChat(), auth: .bearer(key))

// Debug: see the exact HTTP request
let req = try await custom.urlRequest(for: llm.request(history))
```

To add a backend that isn't HTTP/SSE, conform to `Provider`: `stream(_:)` is required, while `models()` and `countTokens(_:)` have default implementations.
