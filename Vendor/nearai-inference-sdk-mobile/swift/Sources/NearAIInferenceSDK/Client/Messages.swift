import Foundation

/// One message of a Messages request.
public struct MessageParam: Sendable, Hashable {
    public var role: String
    public var content: JSONNode

    public init(role: String, content: JSONNode) {
        self.role = role
        self.content = content
    }

    public static func user(_ text: String) -> MessageParam { MessageParam(role: "user", content: .string(text)) }
    public static func assistant(_ text: String) -> MessageParam { MessageParam(role: "assistant", content: .string(text)) }

    var json: JSONNode { ["role": .string(role), "content": content] }
}

/// A complete Messages reply.
public struct AssistantMessage: ReceiptIdentifiable, Sendable {
    public struct ContentBlock: Sendable {
        public let type: String
        public let text: String?
        public let id: String?
        public let name: String?
        public let input: JSONNode?
        public let json: JSONNode

        init(json: JSONNode) {
            self.json = json
            type = json.string("type") ?? ""
            text = json.string("text")
            id = json.string("id")
            name = json.string("name")
            input = json["input"]
        }
    }

    public struct Usage: Sendable {
        public let inputTokens: Int?
        public let outputTokens: Int?
        public let json: JSONNode
    }

    public let id: String
    public let type: String?
    public let role: String?
    public let model: String?
    public let content: [ContentBlock]
    public let stopReason: String?
    public let stopSequence: String?
    public let usage: Usage?
    public let json: JSONNode
    public let data: Data

    public var receiptID: String? { id }

    init(json: JSONNode, data: Data) {
        self.json = json
        self.data = data
        id = json.string("id") ?? ""
        type = json.string("type")
        role = json.string("role")
        model = json.string("model")
        content = json.list("content").map(ContentBlock.init)
        stopReason = json.string("stop_reason")
        stopSequence = json.string("stop_sequence")
        usage = json["usage"].flatMap { u in
            u.objectValue == nil ? nil : Usage(inputTokens: u.int("input_tokens"), outputTokens: u.int("output_tokens"), json: u)
        }
    }

    public var text: String { content.compactMap { $0.type == "text" ? $0.text : nil }.joined() }
}

/// One event of a streamed Messages reply.
public struct MessageStreamEvent: InferenceStreamEvent, Sendable {
    public let type: String
    public let index: Int?
    public let message: AssistantMessage?
    public let contentBlock: AssistantMessage.ContentBlock?
    public let delta: JSONNode?
    public let json: JSONNode

    public init(json: JSONNode) {
        self.json = json
        type = json.string("type") ?? ""
        index = json.int("index")
        message = json["message"].flatMap { $0.objectValue == nil ? nil : AssistantMessage(json: $0, data: Data()) }
        contentBlock = json["content_block"].flatMap { $0.objectValue == nil ? nil : AssistantMessage.ContentBlock(json: $0) }
        delta = json["delta"]
    }

    public var text: String { delta?.string("type") == "text_delta" ? delta?.string("text") ?? "" : "" }
}

public struct Messages: Sendable {
    let engine: InferenceEngine

    private static func body(
        model: String, maxTokens: Int, messages: [MessageParam], system: String?, temperature: Double?, topP: Double?, topK: Int?,
        stopSequences: [String]?, tools: [JSONNode]?, toolChoice: JSONNode?, stream: Bool
    ) -> RequestBody {
        var body = RequestBody()
        body.set("model", model)
        body.set("max_tokens", maxTokens)
        body.set("messages", messages.map(\.json))
        body.set("system", system)
        body.set("temperature", temperature)
        body.set("top_p", topP)
        body.set("top_k", topK)
        body.set("stop_sequences", stopSequences)
        body.set("tools", tools)
        body.set("tool_choice", toolChoice)
        if stream { body.set("stream", true) }
        return body
    }

    public func create(
        model: String, maxTokens: Int, messages: [MessageParam], system: String? = nil, temperature: Double? = nil, topP: Double? = nil,
        topK: Int? = nil, stopSequences: [String]? = nil, tools: [JSONNode]? = nil, toolChoice: JSONNode? = nil,
        extraBody: [String: JSONNode] = [:], extraHeaders: HTTPHeaders = [:], maxRetries: Int? = nil
    ) async throws -> AssistantMessage {
        let body = Self.body(
            model: model, maxTokens: maxTokens, messages: messages, system: system, temperature: temperature, topP: topP, topK: topK,
            stopSequences: stopSequences, tools: tools, toolChoice: toolChoice, stream: false)
        return try await create(json: body.data(extra: extraBody), extraHeaders: extraHeaders, maxRetries: maxRetries)
    }

    public func create(json: Data, extraHeaders: HTTPHeaders = [:], maxRetries: Int? = nil) async throws -> AssistantMessage {
        let reply = try await engine.create(.messages, body: json, headers: extraHeaders, maxRetries: maxRetries)
        return AssistantMessage(json: reply.json, data: reply.data)
    }

    public func stream(
        model: String, maxTokens: Int, messages: [MessageParam], system: String? = nil, temperature: Double? = nil, topP: Double? = nil,
        topK: Int? = nil, stopSequences: [String]? = nil, tools: [JSONNode]? = nil, toolChoice: JSONNode? = nil,
        extraBody: [String: JSONNode] = [:], extraHeaders: HTTPHeaders = [:], maxRetries: Int? = nil
    ) -> InferenceStream<MessageStreamEvent> {
        let body = Self.body(
            model: model, maxTokens: maxTokens, messages: messages, system: system, temperature: temperature, topP: topP, topK: topK,
            stopSequences: stopSequences, tools: tools, toolChoice: toolChoice, stream: true)
        return stream(json: body.data(extra: extraBody), extraHeaders: extraHeaders, maxRetries: maxRetries)
    }

    public func stream(json: Data, extraHeaders: HTTPHeaders = [:], maxRetries: Int? = nil) -> InferenceStream<MessageStreamEvent> {
        engine.events(.messages, body: json, headers: extraHeaders, maxRetries: maxRetries)
    }
}
