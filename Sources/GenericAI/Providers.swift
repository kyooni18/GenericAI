import Foundation

@usableFromInline func env(_ name: String) -> String? {
    let v = ProcessInfo.processInfo.environment[name]
    return v?.isEmpty == false ? v : nil
}

@usableFromInline func url(_ s: String) -> URL { URL(string: s)! }

/// Built-in presets. API keys default to the usual environment variable.
public extension Provider where Self == HTTPProvider {

    // MARK: OpenAI

    /// OpenAI Responses API (recommended for OpenAI models).
    static func openAI(apiKey: String? = env("OPENAI_API_KEY"), baseURL: URL = url("https://api.openai.com/v1")) -> HTTPProvider {
        HTTPProvider(name: "openai", baseURL: baseURL, format: .openAIResponses(), auth: .bearer(apiKey))
    }

    /// OpenAI Chat Completions API.
    static func openAIChat(apiKey: String? = env("OPENAI_API_KEY"), baseURL: URL = url("https://api.openai.com/v1")) -> HTTPProvider {
        HTTPProvider(name: "openai", baseURL: baseURL,
                     format: .openAIChat(.init(maxTokensField: "max_completion_tokens")), auth: .bearer(apiKey))
    }

    /// Any OpenAI-compatible Chat Completions server (vLLM, LM Studio, Together, Groq, Fireworks, xAI, ...).
    static func openAICompatible(baseURL: URL, apiKey: String? = nil, name: String = "openai-compatible",
                                 options: ChatCompletionsOptions = .init()) -> HTTPProvider {
        HTTPProvider(name: name, baseURL: baseURL, format: .openAIChat(options), auth: apiKey.map { .bearer($0) } ?? .none)
    }

    /// ChatGPT subscription via the Codex CLI login (`codex login`). Reads/refreshes `~/.codex/auth.json`.
    static func codex(auth: CodexAuth = CodexAuth()) -> HTTPProvider {
        HTTPProvider(name: "codex", baseURL: url("https://chatgpt.com/backend-api/codex"),
                     format: .openAIResponses(.init(stateless: true, codex: true)),
                     auth: .dynamic { try await auth.headers() },
                     headers: ["originator": "codex_cli_rs"])
    }

    // MARK: Anthropic / Google

    static func anthropic(apiKey: String? = env("ANTHROPIC_API_KEY"), baseURL: URL = url("https://api.anthropic.com/v1"),
                          options: AnthropicOptions = .init()) -> HTTPProvider {
        HTTPProvider(name: "anthropic", baseURL: baseURL, format: .anthropic(options), auth: .header("x-api-key", apiKey))
    }

    static func gemini(apiKey: String? = env("GEMINI_API_KEY") ?? env("GOOGLE_API_KEY"),
                       baseURL: URL = url("https://generativelanguage.googleapis.com/v1beta")) -> HTTPProvider {
        HTTPProvider(name: "gemini", baseURL: baseURL, format: .gemini, auth: .header("x-goog-api-key", apiKey))
    }

    // MARK: Aggregators

    static func openRouter(apiKey: String? = env("OPENROUTER_API_KEY"), appName: String? = nil, appURL: String? = nil) -> HTTPProvider {
        var h: [String: String] = [:]
        if let appName { h["X-Title"] = appName }
        if let appURL { h["HTTP-Referer"] = appURL }
        return HTTPProvider(name: "openrouter", baseURL: url("https://openrouter.ai/api/v1"),
                            format: .openAIChat(.init(reasoningField: "reasoning")), auth: .bearer(apiKey), headers: h)
    }

    /// OpenCode Zen (OpenAI-compatible gateway). Use `baseURL` for OpenCode Go or a self-hosted gateway.
    static func openCode(apiKey: String? = env("OPENCODE_API_KEY"), baseURL: URL = url("https://opencode.ai/zen/v1")) -> HTTPProvider {
        HTTPProvider(name: "opencode", baseURL: baseURL, format: .openAIChat(), auth: .bearer(apiKey))
    }

    // MARK: Mistral

    static func mistral(apiKey: String? = env("MISTRAL_API_KEY")) -> HTTPProvider {
        HTTPProvider(name: "mistral", baseURL: url("https://api.mistral.ai/v1"),
                     format: .openAIChat(.init(streamUsage: false, reasoningField: nil, imageDetail: false)), auth: .bearer(apiKey))
    }

    // MARK: Chinese providers (OpenAI-compatible)

    static func deepSeek(apiKey: String? = env("DEEPSEEK_API_KEY")) -> HTTPProvider {
        HTTPProvider(name: "deepseek", baseURL: url("https://api.deepseek.com/v1"),
                     format: .openAIChat(.init(reasoningField: nil, echoReasoning: true, imageDetail: false)), auth: .bearer(apiKey))
    }

    /// Moonshot / Kimi. Use `baseURL: "https://api.moonshot.cn/v1"` in mainland China.
    static func moonshot(apiKey: String? = env("MOONSHOT_API_KEY"), baseURL: URL = url("https://api.moonshot.ai/v1")) -> HTTPProvider {
        HTTPProvider(name: "moonshot", baseURL: baseURL,
                     format: .openAIChat(.init(reasoningField: nil, echoReasoning: true, imageDetail: false)), auth: .bearer(apiKey))
    }

    /// Alibaba Qwen (DashScope compatible mode). China region: `https://dashscope.aliyuncs.com/compatible-mode/v1`.
    static func qwen(apiKey: String? = env("DASHSCOPE_API_KEY"),
                     baseURL: URL = url("https://dashscope-intl.aliyuncs.com/compatible-mode/v1")) -> HTTPProvider {
        HTTPProvider(name: "qwen", baseURL: baseURL, format: .openAIChat(.init(reasoningField: nil, imageDetail: false)), auth: .bearer(apiKey))
    }

    /// Zhipu GLM. International: `https://api.z.ai/api/paas/v4`.
    static func zhipu(apiKey: String? = env("ZHIPU_API_KEY") ?? env("ZAI_API_KEY"),
                      baseURL: URL = url("https://open.bigmodel.cn/api/paas/v4")) -> HTTPProvider {
        HTTPProvider(name: "zhipu", baseURL: baseURL, format: .openAIChat(.init(reasoningField: nil, imageDetail: false)), auth: .bearer(apiKey))
    }

    static func miniMax(apiKey: String? = env("MINIMAX_API_KEY"), baseURL: URL = url("https://api.minimax.io/v1")) -> HTTPProvider {
        HTTPProvider(name: "minimax", baseURL: baseURL, format: .openAIChat(.init(reasoningField: nil, imageDetail: false)), auth: .bearer(apiKey))
    }

    // MARK: Local

    static func ollama(baseURL: URL = url("http://localhost:11434/v1")) -> HTTPProvider {
        HTTPProvider(name: "ollama", baseURL: baseURL, format: .openAIChat(.init(reasoningField: nil, imageDetail: false)))
    }
}
