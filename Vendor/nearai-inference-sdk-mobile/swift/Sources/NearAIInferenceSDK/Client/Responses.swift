import Foundation

/// A complete Responses reply.
public struct ModelResponse: ReceiptIdentifiable, Sendable {
    public struct Usage: Sendable {
        public let inputTokens: Int?
        public let outputTokens: Int?
        public let totalTokens: Int?
        public let json: JSONNode
    }

    public let id: String
    public let object: String?
    public let createdAt: Int?
    public let status: String?
    public let model: String?
    public let output: [JSONNode]
    public let usage: Usage?
    public let json: JSONNode
    public let data: Data

    public var receiptID: String? { id }

    init(json: JSONNode, data: Data) {
        self.json = json
        self.data = data
        id = json.string("id") ?? ""
        object = json.string("object")
        createdAt = json.int("created_at")
        status = json.string("status")
        model = json.string("model")
        output = json.list("output")
        usage = json["usage"].flatMap { u in
            u.objectValue == nil
                ? nil : Usage(inputTokens: u.int("input_tokens"), outputTokens: u.int("output_tokens"), totalTokens: u.int("total_tokens"), json: u)
        }
    }

    /// The joined text of every `output_text` part.
    public var outputText: String {
        output.filter { $0.string("type") == "message" }.flatMap { $0.list("content") }.filter { $0.string("type") == "output_text" }
            .compactMap { $0.string("text") }.joined()
    }
}

/// One event of a streamed Responses reply.
public struct ResponseStreamEvent: InferenceStreamEvent, Sendable {
    public let type: String
    public let sequenceNumber: Int?
    public let delta: String?
    public let response: ModelResponse?
    public let json: JSONNode

    public init(json: JSONNode) {
        self.json = json
        type = json.string("type") ?? ""
        sequenceNumber = json.int("sequence_number")
        delta = json.string("delta")
        response = json["response"].flatMap { $0.objectValue == nil ? nil : ModelResponse(json: $0, data: Data()) }
    }
}

public struct Responses: Sendable {
    let engine: InferenceEngine

    private static func body(
        model: String, input: JSONNode, instructions: String?, maxOutputTokens: Int?, temperature: Double?, topP: Double?, tools: [JSONNode]?,
        toolChoice: JSONNode?, store: Bool?, previousResponseID: String?, stream: Bool
    ) -> RequestBody {
        var body = RequestBody()
        body.set("model", model)
        body.set("input", input)
        body.set("instructions", instructions)
        body.set("max_output_tokens", maxOutputTokens)
        body.set("temperature", temperature)
        body.set("top_p", topP)
        body.set("tools", tools)
        body.set("tool_choice", toolChoice)
        body.set("store", store)
        body.set("previous_response_id", previousResponseID)
        if stream { body.set("stream", true) }
        return body
    }

    public func create(
        model: String, input: JSONNode, instructions: String? = nil, maxOutputTokens: Int? = nil, temperature: Double? = nil, topP: Double? = nil,
        tools: [JSONNode]? = nil, toolChoice: JSONNode? = nil, store: Bool? = nil, previousResponseID: String? = nil,
        extraBody: [String: JSONNode] = [:], extraHeaders: HTTPHeaders = [:], maxRetries: Int? = nil
    ) async throws -> ModelResponse {
        let body = Self.body(
            model: model, input: input, instructions: instructions, maxOutputTokens: maxOutputTokens, temperature: temperature, topP: topP, tools: tools,
            toolChoice: toolChoice, store: store, previousResponseID: previousResponseID, stream: false)
        return try await create(json: body.data(extra: extraBody), extraHeaders: extraHeaders, maxRetries: maxRetries)
    }

    public func create(json: Data, extraHeaders: HTTPHeaders = [:], maxRetries: Int? = nil) async throws -> ModelResponse {
        let reply = try await engine.create(.responses, body: json, headers: extraHeaders, maxRetries: maxRetries)
        return ModelResponse(json: reply.json, data: reply.data)
    }

    public func stream(
        model: String, input: JSONNode, instructions: String? = nil, maxOutputTokens: Int? = nil, temperature: Double? = nil, topP: Double? = nil,
        tools: [JSONNode]? = nil, toolChoice: JSONNode? = nil, store: Bool? = nil, previousResponseID: String? = nil,
        extraBody: [String: JSONNode] = [:], extraHeaders: HTTPHeaders = [:], maxRetries: Int? = nil
    ) -> InferenceStream<ResponseStreamEvent> {
        let body = Self.body(
            model: model, input: input, instructions: instructions, maxOutputTokens: maxOutputTokens, temperature: temperature, topP: topP, tools: tools,
            toolChoice: toolChoice, store: store, previousResponseID: previousResponseID, stream: true)
        return stream(json: body.data(extra: extraBody), extraHeaders: extraHeaders, maxRetries: maxRetries)
    }

    public func stream(json: Data, extraHeaders: HTTPHeaders = [:], maxRetries: Int? = nil) -> InferenceStream<ResponseStreamEvent> {
        engine.events(.responses, body: json, headers: extraHeaders, maxRetries: maxRetries)
    }
}
