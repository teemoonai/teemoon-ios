// Ported from nearai/inference-sdk go/systemone.go and go/systemone_types.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

/// A System One question: noul, choice, score or box.
public enum SystemOneDecisionQuestion: Sendable, Hashable {
    case noul(instructions: JSONNode, yes: JSONNode? = nil, no: JSONNode? = nil)
    case choice(instructions: JSONNode, criteria: [String: JSONNode])
    case score(instructions: JSONNode, criteria: [JSONNode])
    case box(instructions: JSONNode)

    var type: String {
        switch self {
        case .noul: "noul"
        case .choice: "choice"
        case .score: "score"
        case .box: "box"
        }
    }

    var instructions: JSONNode {
        switch self {
        case .noul(let i, _, _), .choice(let i, _), .score(let i, _), .box(let i): i
        }
    }

    var json: [UInt8] {
        var out = Array(#"{"type":"\#(type)","instructions":"#.utf8) + [UInt8](instructions.data())
        switch self {
        case .noul(_, let yes, let no):
            if yes != nil || no != nil {
                var members: [[UInt8]] = []
                if let yes { members.append(Array(#""true":"#.utf8) + [UInt8](yes.data())) }
                if let no { members.append(Array(#""false":"#.utf8) + [UInt8](no.data())) }
                out += Array(#","criteria":{"#.utf8) + members.joined(separator: [UInt8(ascii: ",")]) + [UInt8(ascii: "}")]
            }
        case .choice(_, let criteria): out += Array(#","criteria":"#.utf8) + [UInt8](JSONNode.object(criteria).data())
        case .score(_, let criteria): out += Array(#","criteria":"#.utf8) + [UInt8](JSONNode.array(criteria).data())
        case .box: break
        }
        return out + [UInt8(ascii: "}")]
    }
}

public struct SystemOneImageAsset: Sendable, Hashable {
    public enum Format: String, Sendable, CaseIterable {
        case png, jpg, jpeg
    }

    public var format: Format
    public var dataBase64: String

    public init(format: Format, dataBase64: String) {
        self.format = format
        self.dataBase64 = dataBase64
    }

    public init(format: Format, data: Data) {
        self.init(format: format, dataBase64: data.base64EncodedString())
    }
}

public struct SystemOneDecisionBoxCoordinates: Sendable, Hashable {
    public let top: Double
    public let bottom: Double
    public let left: Double
    public let right: Double
}

public enum SystemOneDecisionAnswer: Sendable, Hashable {
    case noul(Double)
    case choice(choice: String, confidence: Double, probabilities: [String: Double])
    case score(score: Double, confidence: Double, probabilities: [String: Double], legend: [String: JSONNode])
    case box(SystemOneDecisionBoxCoordinates, confidence: Double?)

    public var type: String {
        switch self {
        case .noul: "noul"
        case .choice: "choice"
        case .score: "score"
        case .box: "box"
        }
    }
}

/// The named answers of a System One request and the ID of its receipt.
public struct SystemOneDecision: ReceiptIdentifiable, Sendable {
    public let model: String
    public let answers: [String: SystemOneDecisionAnswer]
    public let inputTokens: UInt64?
    public let outputTokens: UInt64?
    /// The ID to pass to `verifyResponse`.
    public let decisionID: String
    public let json: JSONNode
    public let data: Data

    public var receiptID: String? { decisionID }
}

enum SystemOneDecoding {
    struct Invalid: Error {}

    struct Response {
        var model = ""
        var answers: [String: SystemOneDecisionAnswer] = [:]
        var inputTokens: UInt64?
        var outputTokens: UInt64?
        var json = JSONNode.null
    }

    static let maxDepth = JSONNode.maxDepth + 4

    static func invalid() -> NearAIError { NearAIError.detail(.apiInvalidResponse, "resource", "systemone") }

    static func isContent(_ value: JSONValue?) -> Bool {
        switch value {
        case .string?, .object?, .array?: true
        default: false
        }
    }

    static func response(_ body: [UInt8]) throws -> Response {
        do {
            guard let fields = GoJSON.parseObject(body) else { throw Invalid() }
            var out = Response()
            if let id = fields["id"], !id.isNull, id.stringOrNil == nil { throw Invalid() }
            guard let model = fields["model"]?.stringOrNil, !model.isEmpty else { throw Invalid() }
            out.model = model
            guard let answers = fields["answers"]?.objectOrNil else { throw Invalid() }
            for (name, raw) in answers.fields { out.answers[String(decoding: name, as: UTF8.self)] = try answer(raw) }
            guard let usage = fields["usage"]?.objectOrNil else { throw Invalid() }
            out.inputTokens = try tokens(usage["input_tokens"])
            out.outputTokens = try tokens(usage["output_tokens"])
            guard let json = JSONNode(.object(fields), levels: maxDepth) else { throw Invalid() }
            out.json = json
            return out
        } catch is Invalid {
            throw invalid()
        }
    }

    private static func tokens(_ value: JSONValue?) throws -> UInt64? {
        guard let value else { throw Invalid() }
        if value.isNull { return nil }
        guard let n = E2EEv4.parseExactUint64(value) else { throw Invalid() }
        return n
    }

    private static func number(_ value: JSONValue?) throws -> Double {
        guard case .number(let text)? = value, let n = Double(text), n.isFinite else { throw Invalid() }
        return n
    }

    private static func probability(_ value: JSONValue?) throws -> Double {
        let p = try number(value)
        if p < 0 || p > 1 { throw Invalid() }
        return p
    }

    private static func answer(_ raw: JSONValue) throws -> SystemOneDecisionAnswer {
        guard let fields = raw.objectOrNil, let type = fields["type"]?.stringOrNil else { throw Invalid() }
        if sameBytes(type, "noul") { return .noul(try probability(fields["noul"])) }
        if sameBytes(type, "box") {
            guard let box = fields["box"]?.objectOrNil else { throw Invalid() }
            let coordinates = SystemOneDecisionBoxCoordinates(
                top: try number(box["top"]), bottom: try number(box["bottom"]), left: try number(box["left"]), right: try number(box["right"]))
            var confidence: Double?
            if let value = fields["confidence"], !value.isNull { confidence = try number(value) }
            return .box(coordinates, confidence: confidence)
        }
        guard sameBytes(type, "choice") || sameBytes(type, "score") else { throw Invalid() }
        let confidence = try probability(fields["confidence"])
        guard let rawProbabilities = fields["probabilities"]?.objectOrNil else { throw Invalid() }
        var probabilities: [String: Double] = [:]
        for (name, value) in rawProbabilities.fields { probabilities[String(decoding: name, as: UTF8.self)] = try probability(value) }
        if sameBytes(type, "choice") {
            guard let choice = fields["choice"]?.stringOrNil else { throw Invalid() }
            return .choice(choice: choice, confidence: confidence, probabilities: probabilities)
        }
        let score = try number(fields["score"])
        guard let rawLegend = fields["legend"]?.objectOrNil else { throw Invalid() }
        var legend: [String: JSONNode] = [:]
        for (name, value) in rawLegend.fields {
            guard isContent(value), let node = try? JSONNode(checked: value) else { throw Invalid() }
            legend[String(decoding: name, as: UTF8.self)] = node
        }
        return .score(score: score, confidence: confidence, probabilities: probabilities, legend: legend)
    }
}

extension InferenceEngine {
    static func validHeader(_ field: HTTPHeaders.Field) -> Bool {
        let token = Array("!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
        guard !field.name.isEmpty, field.name.utf8.allSatisfy({ token.contains($0) }) else { return false }
        return field.value.utf8.allSatisfy { ($0 >= 0x20 && $0 != 0x7f) || $0 == 0x09 }
    }

    func systemOne(
        model: String, state: JSONNode, questions: [String: SystemOneDecisionQuestion], assets: [String: SystemOneImageAsset], headers: HTTPHeaders,
        maxRetries: Int?
    ) async throws -> SystemOneDecision {
        let generation = responseCacheGeneration
        if config.e2ee || config.ohttp { throw NearAIError.detail(.apiInvalidInput, "resource", "systemone") }
        if model.isEmpty { throw NearAIError.detail(.apiInvalidInput, "resource", "systemone") }
        if !SystemOneDecoding.isContent(state.goValue) || questions.isEmpty {
            throw NearAIError.detail(.apiInvalidInput, "expected", "a state and at least one question")
        }
        for question in questions.values where !SystemOneDecoding.isContent(question.instructions.goValue) {
            throw NearAIError.detail(.apiInvalidInput, "expected", "named questions with a type and instructions")
        }
        for field in headers where !Self.validHeader(field) { throw NearAIError.detail(.apiInvalidInput, "field", "headers") }

        func named(_ entries: [(String, [UInt8])]) -> [UInt8] {
            let sorted = entries.sorted { $0.0.utf8.lexicographicallyPrecedes($1.0.utf8) }
            return [UInt8(ascii: "{")]
                + sorted.map { [UInt8](JSONNode.string($0.0).data()) + [UInt8(ascii: ":")] + $0.1 }.joined(separator: [UInt8(ascii: ",")])
                + [UInt8(ascii: "}")]
        }
        var body = Array(#"{"model":"#.utf8) + [UInt8](JSONNode.string(model).data())
        body += Array(#","state":"#.utf8) + [UInt8](state.data())
        body += Array(#","questions":"#.utf8) + named(questions.map { ($0.key, $0.value.json) })
        if !assets.isEmpty {
            body += Array(#","assets":"#.utf8)
                + named(
                    assets.map {
                        ($0.key, Array(#"{"format":"\#($0.value.format.rawValue)","data_base64":"#.utf8) + [UInt8](JSONNode.string($0.value.dataBase64).data()) + [UInt8(ascii: "}")])
                    })
        }
        body.append(UInt8(ascii: "}"))

        var h = api.headers
        var seen: [String] = []
        for field in headers {
            let name = AttestationClient.canonicalName(field.name)
            if !seen.contains(where: { sameBytes($0, name) }) {
                seen.append(name)
                h = h.without(name)
            }
            h = h.adding(name, field.value)
        }
        for name in ["Authorization", "Api-Key"] {
            h = h.without(name)
            for value in api.headers.values(name) { h = h.adding(name, value) }
        }
        for name in PreparedE2EEChatRequest.e2eeHeaders + PreparedE2EEChatRequest.bodyHeaders { h = h.without(name) }
        h = h.without("Host").with("Accept-Encoding", "identity").with("Content-Type", "application/json").with("Accept", "application/json")
            .with(PreparedE2EEChatRequest.noAliasingHeader, "true")
        guard let url = URL(string: api.base + "systemone") else { throw NearAIError(.apiInvalidInput) }
        let base = try TransportRequest(
            method: "POST", url: url, headers: h, body: Data(body), maxResponseBytes: config.maxResponseBytes, purpose: .inference)
        let count = maxRetries ?? config.maxRetries
        let sent = body

        return try await run {
            struct Attempt: Sendable {
                let response: TransportStreamingResponse
                let session: InferenceSession
            }
            let attempt: Attempt = try await self.retrying(count, head: { ($0.response.status, $0.response.headers) }, discard: { $0.response.close() }) {
                let session = try await self.session(model: model)
                var request = base
                if let key = session.selected?.signingPublicKey { request.headers = request.headers.with("X-Model-Pub-Key", key) }
                try self.ensureOpen()
                do {
                    return Attempt(response: try await session.transport.stream(request), session: session)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    let failure = NearAIError(.apiTransportFailed, details: ["resource": "systemone", "reason": "request"], cause: error)
                    if Self.classifySendError(error) is TransientSend { throw TransientSend(underlying: failure) }
                    throw failure
                }
            }
            let response = attempt.response
            defer { response.close() }
            if response.status < 200 || response.status >= 300 {
                var details: [String: DetailValue] = ["resource": "systemone", "status": .int(response.status)]
                var refusal: [UInt8] = []
                do {
                    for try await piece in response.body { refusal.append(contentsOf: piece) }
                    refusal = try AttestationClient.decoded(refusal, encoding: response.headers["Content-Encoding"])
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    refusal = []
                }
                try Task.checkCancellation()
                if !refusal.isEmpty { details["body"] = .string(String(decoding: refusal.prefix(64 << 10), as: UTF8.self)) }
                if case .after(let delay) = responseRetryDelay(status: response.status, headers: response.headers, now: self.environment.clock.now()) {
                    let c = delay.components
                    details["retryAfterMs"] = .int(Int(c.seconds) * 1000 + Int(c.attoseconds / 1_000_000_000_000_000))
                }
                throw NearAIError(.apiHTTPStatus, details: details)
            }
            guard let id = response.headers["X-Generation-Id"], !id.isEmpty else {
                throw NearAIError.detail(.apiInvalidResponse, "resource", "systemone.x-generation-id")
            }
            var wire: [UInt8] = []
            do {
                for try await piece in response.body { wire.append(contentsOf: piece) }
                try Task.checkCancellation()
                wire = try AttestationClient.decoded(wire, encoding: response.headers["Content-Encoding"])
            } catch let error as NearAIError where error.code != .apiInvalidResponse {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                throw NearAIError(.apiTransportFailed, details: ["resource": "systemone", "reason": "response_body"], cause: error)
            }
            let decoded = try SystemOneDecoding.response(wire)
            for (name, question) in questions {
                guard let answer = decoded.answers[name], answer.type == question.type else {
                    throw NearAIError.detail(.apiInvalidResponse, "resource", "systemone.answers")
                }
            }
            try self.register(id: id, request: sent, response: wire, session: attempt.session, gatewayOnly: false, generation: generation)
            return SystemOneDecision(
                model: decoded.model, answers: decoded.answers, inputTokens: decoded.inputTokens, outputTokens: decoded.outputTokens, decisionID: id,
                json: decoded.json, data: Data(wire))
        }
    }
}

extension InferenceClient {
    /// Sends one System One decision request.
    public func systemOne(
        model: String, state: JSONNode, questions: [String: SystemOneDecisionQuestion], assets: [String: SystemOneImageAsset] = [:],
        extraHeaders: HTTPHeaders = [:], maxRetries: Int? = nil
    ) async throws -> SystemOneDecision {
        try await engine.systemOne(model: model, state: state, questions: questions, assets: assets, headers: extraHeaders, maxRetries: maxRetries)
    }
}
