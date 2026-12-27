import Foundation

public struct Chat: Sendable {
    let engine: InferenceEngine
    public var completions: ChatCompletions { ChatCompletions(engine: engine) }
}

/// One message of a Chat Completions request.
public struct ChatMessage: Sendable, Hashable {
    public struct Role: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(stringLiteral value: String) { rawValue = value }
        public static let system: Role = "system"
        public static let developer: Role = "developer"
        public static let user: Role = "user"
        public static let assistant: Role = "assistant"
        public static let tool: Role = "tool"
    }

    public var role: Role
    /// Text, or content parts as the API defines them.
    public var content: JSONNode?
    /// The call a `tool` message answers.
    public var toolCallID: String?
    public var toolCalls: [JSONNode]?
    /// Any other member of the message object.
    public var extra: [String: JSONNode]

    public init(role: Role, content: JSONNode?, toolCallID: String? = nil, toolCalls: [JSONNode]? = nil, extra: [String: JSONNode] = [:]) {
        self.role = role
        self.content = content
        self.toolCallID = toolCallID
        self.toolCalls = toolCalls
        self.extra = extra
    }

    public static func system(_ text: String) -> ChatMessage { ChatMessage(role: .system, content: .string(text)) }
    public static func user(_ text: String) -> ChatMessage { ChatMessage(role: .user, content: .string(text)) }
    public static func assistant(_ text: String) -> ChatMessage { ChatMessage(role: .assistant, content: .string(text)) }
    public static func tool(_ text: String, toolCallID: String) -> ChatMessage {
        ChatMessage(role: .tool, content: .string(text), toolCallID: toolCallID)
    }

    var json: JSONNode {
        var members = extra
        members["role"] = .string(role.rawValue)
        if let content { members["content"] = content }
        if let toolCallID { members["tool_call_id"] = .string(toolCallID) }
        if let toolCalls { members["tool_calls"] = .array(toolCalls) }
        return .object(members)
    }
}

public struct ChatCompletion: ReceiptIdentifiable, Sendable {
    public struct Message: Sendable {
        public let role: String?
        public let content: String?
        public let reasoningContent: String?
        public let refusal: String?
        public let toolCalls: [ToolCall]
        public let json: JSONNode
    }

    public struct ToolCall: Sendable {
        public let id: String?
        public let type: String?
        public let name: String?
        public let arguments: String?
        public let json: JSONNode
    }

    public struct Choice: Sendable {
        public let index: Int?
        public let message: Message
        public let finishReason: String?
        public let json: JSONNode
    }

    public struct Usage: Sendable {
        public let promptTokens: Int?
        public let completionTokens: Int?
        public let totalTokens: Int?
        public let json: JSONNode
    }

    public let id: String
    public let object: String?
    public let created: Int?
    public let model: String?
    public let choices: [Choice]
    public let usage: Usage?
    /// The whole reply, with members the typed ones leave out.
    public let json: JSONNode
    public let data: Data

    public var receiptID: String? { id }

    init(json: JSONNode, data: Data) {
        self.json = json
        self.data = data
        id = json.string("id") ?? ""
        object = json.string("object")
        created = json.int("created")
        model = json.string("model")
        choices = json.list("choices").map { choice in
            Choice(index: choice.int("index"), message: Self.message(choice["message"] ?? .null), finishReason: choice.string("finish_reason"), json: choice)
        }
        usage = json["usage"].flatMap { $0.objectValue == nil ? nil : Self.usage($0) }
    }

    static func message(_ m: JSONNode) -> Message {
        Message(
            role: m.string("role"), content: m.string("content"), reasoningContent: m.string("reasoning_content"), refusal: m.string("refusal"),
            toolCalls: m.list("tool_calls").map(toolCall), json: m)
    }

    static func toolCall(_ call: JSONNode) -> ToolCall {
        ToolCall(
            id: call.string("id"), type: call.string("type"), name: call["function"]?.string("name"), arguments: call["function"]?.string("arguments"),
            json: call)
    }

    static func usage(_ u: JSONNode) -> Usage {
        Usage(promptTokens: u.int("prompt_tokens"), completionTokens: u.int("completion_tokens"), totalTokens: u.int("total_tokens"), json: u)
    }
}

/// One event of a streamed Chat Completions reply.
public struct ChatCompletionChunk: InferenceStreamEvent, Sendable {
    public struct Delta: Sendable {
        public let role: String?
        public let content: String?
        public let reasoningContent: String?
        public let toolCalls: [JSONNode]
        public let json: JSONNode
    }

    public struct Choice: Sendable {
        public let index: Int?
        public let delta: Delta
        public let finishReason: String?
        public let json: JSONNode
    }

    public let id: String?
    public let model: String?
    public let created: Int?
    public let choices: [Choice]
    /// Present on the last chunk when the request asked for usage.
    public let usage: ChatCompletion.Usage?
    public let json: JSONNode

    public init(json: JSONNode) {
        self.json = json
        id = json.string("id")
        model = json.string("model")
        created = json.int("created")
        choices = json.list("choices").map { choice in
            let d = choice["delta"] ?? .null
            return Choice(
                index: choice.int("index"),
                delta: Delta(
                    role: d.string("role"), content: d.string("content"), reasoningContent: d.string("reasoning_content"), toolCalls: d.list("tool_calls"),
                    json: d), finishReason: choice.string("finish_reason"), json: choice)
        }
        usage = json["usage"].flatMap { $0.objectValue == nil ? nil : ChatCompletion.usage($0) }
    }

    public var text: String { choices.first?.delta.content ?? "" }
}

public struct ChatCompletions: Sendable {
    let engine: InferenceEngine

    private static func body(
        model: String, messages: [ChatMessage], temperature: Double?, topP: Double?, maxTokens: Int?, maxCompletionTokens: Int?, stop: [String]?,
        seed: Int?, tools: [JSONNode]?, toolChoice: JSONNode?, responseFormat: JSONNode?, stream: Bool
    ) -> RequestBody {
        var body = RequestBody()
        body.set("model", model)
        body.set("messages", messages.map(\.json))
        body.set("temperature", temperature)
        body.set("top_p", topP)
        body.set("max_tokens", maxTokens)
        body.set("max_completion_tokens", maxCompletionTokens)
        body.set("stop", stop)
        body.set("seed", seed)
        body.set("tools", tools)
        body.set("tool_choice", toolChoice)
        body.set("response_format", responseFormat)
        if stream { body.set("stream", true) }
        return body
    }

    public func create(
        model: String, messages: [ChatMessage], temperature: Double? = nil, topP: Double? = nil, maxTokens: Int? = nil,
        maxCompletionTokens: Int? = nil, stop: [String]? = nil, seed: Int? = nil, tools: [JSONNode]? = nil, toolChoice: JSONNode? = nil,
        responseFormat: JSONNode? = nil, extraBody: [String: JSONNode] = [:], extraHeaders: HTTPHeaders = [:], maxRetries: Int? = nil
    ) async throws -> ChatCompletion {
        let body = Self.body(
            model: model, messages: messages, temperature: temperature, topP: topP, maxTokens: maxTokens, maxCompletionTokens: maxCompletionTokens,
            stop: stop, seed: seed, tools: tools, toolChoice: toolChoice, responseFormat: responseFormat, stream: false)
        return try await create(json: body.data(extra: extraBody), extraHeaders: extraHeaders, maxRetries: maxRetries)
    }

    public func create(json: Data, extraHeaders: HTTPHeaders = [:], maxRetries: Int? = nil) async throws -> ChatCompletion {
        let reply = try await engine.create(.chatCompletions, body: json, headers: extraHeaders, maxRetries: maxRetries)
        return ChatCompletion(json: reply.json, data: reply.data)
    }

    public func stream(
        model: String, messages: [ChatMessage], temperature: Double? = nil, topP: Double? = nil, maxTokens: Int? = nil,
        maxCompletionTokens: Int? = nil, stop: [String]? = nil, seed: Int? = nil, tools: [JSONNode]? = nil, toolChoice: JSONNode? = nil,
        responseFormat: JSONNode? = nil, extraBody: [String: JSONNode] = [:], extraHeaders: HTTPHeaders = [:], maxRetries: Int? = nil
    ) -> InferenceStream<ChatCompletionChunk> {
        let body = Self.body(
            model: model, messages: messages, temperature: temperature, topP: topP, maxTokens: maxTokens, maxCompletionTokens: maxCompletionTokens,
            stop: stop, seed: seed, tools: tools, toolChoice: toolChoice, responseFormat: responseFormat, stream: true)
        return stream(json: body.data(extra: extraBody), extraHeaders: extraHeaders, maxRetries: maxRetries)
    }

    public func stream(json: Data, extraHeaders: HTTPHeaders = [:], maxRetries: Int? = nil) -> InferenceStream<ChatCompletionChunk> {
        engine.events(.chatCompletions, body: json, headers: extraHeaders, maxRetries: maxRetries)
    }
}
