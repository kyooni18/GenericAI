import Foundation

public enum Role: String, Sendable, Hashable, Codable {
    case system, user, assistant, tool
}

/// Image / document / audio payload attached to a message.
public struct Media: Sendable, Hashable {
    public enum Source: Sendable, Hashable {
        case data(Data)
        case url(URL)
    }

    public var source: Source
    public var mimeType: String
    public var filename: String?
    /// Image fidelity for this image (overrides `ChatRequest.imageDetail`).
    public var detail: ImageDetail?

    public init(_ source: Source, mimeType: String, filename: String? = nil, detail: ImageDetail? = nil) {
        self.source = source
        self.mimeType = mimeType
        self.filename = filename
        self.detail = detail
    }

    /// Copy with a different fidelity: `Media.png(data).detail(.low)`.
    public func detail(_ detail: ImageDetail?) -> Media {
        var m = self; m.detail = detail; return m
    }

    public static func png(_ data: Data) -> Media { Media(.data(data), mimeType: "image/png") }
    public static func jpeg(_ data: Data) -> Media { Media(.data(data), mimeType: "image/jpeg") }
    public static func pdf(_ data: Data, filename: String? = nil) -> Media {
        Media(.data(data), mimeType: "application/pdf", filename: filename)
    }
    /// Remote image by URL (mime type guessed from the extension).
    public static func url(_ url: URL, mimeType: String? = nil) -> Media {
        Media(.url(url), mimeType: mimeType ?? Media.guessMimeType(url.pathExtension))
    }

    /// Loads a local file; mime type is guessed from the extension.
    public init(contentsOf fileURL: URL, mimeType: String? = nil) throws {
        self.init(.data(try Data(contentsOf: fileURL)),
                  mimeType: mimeType ?? Media.guessMimeType(fileURL.pathExtension),
                  filename: fileURL.lastPathComponent)
    }

    public var isImage: Bool { mimeType.hasPrefix("image/") }

    /// `data:` URL (for data) or the remote URL string.
    public var urlString: String {
        switch source {
        case .url(let u): return u.absoluteString
        case .data(let d): return "data:\(mimeType);base64,\(d.base64EncodedString())"
        }
    }

    public var base64: String? {
        if case .data(let d) = source { return d.base64EncodedString() }
        return nil
    }

    static func guessMimeType(_ ext: String) -> String {
        switch ext.lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "heic": "image/heic"
        case "pdf": "application/pdf"
        case "txt", "md": "text/plain"
        case "mp3": "audio/mpeg"
        case "wav": "audio/wav"
        default: "application/octet-stream"
        }
    }
}

/// Model "thinking" content. `signature` is the opaque provider token needed to
/// replay reasoning back to the same provider (Anthropic signature, OpenAI
/// encrypted_content, ...). `format` records which wire format produced it so it
/// is only echoed back to a compatible API.
public struct Reasoning: Sendable, Hashable {
    public var text: String
    public var signature: String?
    public var format: String?
    public var id: String?

    public init(_ text: String, signature: String? = nil, format: String? = nil, id: String? = nil) {
        self.text = text
        self.signature = signature
        self.format = format
        self.id = id
    }
}

/// One piece of message content.
public enum Part: Sendable, Hashable {
    case text(String)
    case media(Media)
    case toolCall(ToolCall)
    case toolResult(ToolResult)
    case reasoning(Reasoning)
}

/// Anything that can become message content: `String`, `Media`, `ToolCall`, `ToolResult`, `Part`...
public protocol PartConvertible: Sendable {
    var parts: [Part] { get }
}

extension Part: PartConvertible { public var parts: [Part] { [self] } }
extension String: PartConvertible { public var parts: [Part] { [.text(self)] } }
extension Media: PartConvertible { public var parts: [Part] { [.media(self)] } }
extension ToolCall: PartConvertible { public var parts: [Part] { [.toolCall(self)] } }
extension ToolResult: PartConvertible { public var parts: [Part] { [.toolResult(self)] } }
extension Reasoning: PartConvertible { public var parts: [Part] { [.reasoning(self)] } }
extension Array: PartConvertible where Element: PartConvertible { public var parts: [Part] { flatMap(\.parts) } }

@resultBuilder
public enum PartsBuilder {
    public static func buildExpression(_ e: any PartConvertible) -> [Part] { e.parts }
    public static func buildBlock(_ parts: [Part]...) -> [Part] { parts.flatMap { $0 } }
    public static func buildOptional(_ parts: [Part]?) -> [Part] { parts ?? [] }
    public static func buildEither(first: [Part]) -> [Part] { first }
    public static func buildEither(second: [Part]) -> [Part] { second }
    public static func buildArray(_ parts: [[Part]]) -> [Part] { parts.flatMap { $0 } }
}

/// A single conversation message. One struct for everything: text, images,
/// files, tool calls, tool results and reasoning are all `parts`.
///
/// ```swift
/// let a: Message = "Hello"                                  // user text
/// let b = Message(.system, "You are terse.")
/// let c = Message("What is this?", Media.png(data))         // user, multimodal
/// let d = Message(.assistant, parts: response.message.parts)
/// let e = Message.tool(ToolResult(call: call, "42"))
/// let f = Message(.user) { "Compare:"; imageA; imageB }
/// ```
public struct Message: Sendable, Hashable {
    public var role: Role
    public var parts: [Part]

    public init(_ role: Role, parts: [Part]) {
        self.role = role
        self.parts = parts
    }

    public init(_ role: Role, _ content: any PartConvertible...) {
        self.init(role, parts: content.flatMap(\.parts))
    }

    /// User message from any mix of content.
    public init(_ content: any PartConvertible...) {
        self.init(.user, parts: content.flatMap(\.parts))
    }

    public init(_ role: Role = .user, @PartsBuilder _ build: () -> [Part]) {
        self.init(role, parts: build())
    }

    public static func system(_ text: String) -> Message { Message(.system, text) }
    public static func user(_ content: any PartConvertible...) -> Message { Message(.user, parts: content.flatMap(\.parts)) }
    public static func assistant(_ content: any PartConvertible...) -> Message { Message(.assistant, parts: content.flatMap(\.parts)) }
    public static func tool(_ results: ToolResult...) -> Message { Message(.tool, parts: results.map(Part.toolResult)) }
    public static func tool(_ results: [ToolResult]) -> Message { Message(.tool, parts: results.map(Part.toolResult)) }

    /// All text parts joined.
    public var text: String {
        parts.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined()
    }
    public var media: [Media] { parts.compactMap { if case .media(let m) = $0 { m } else { nil } } }
    public var toolCalls: [ToolCall] { parts.compactMap { if case .toolCall(let c) = $0 { c } else { nil } } }
    public var toolResults: [ToolResult] { parts.compactMap { if case .toolResult(let r) = $0 { r } else { nil } } }
    public var reasoning: [Reasoning] { parts.compactMap { if case .reasoning(let r) = $0 { r } else { nil } } }
}

extension Message: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self.init(.user, parts: [.text(value)]) }
}
