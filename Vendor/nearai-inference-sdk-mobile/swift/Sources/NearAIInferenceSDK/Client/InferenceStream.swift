import Foundation
import Synchronization

/// A reply whose receipt `verifyResponse` can fetch.
public protocol ReceiptIdentifiable: Sendable {
    var receiptID: String? { get }
}

public protocol InferenceStreamEvent: Sendable {
    init(json: JSONNode)
}

/// The events of one streamed reply. It has one reader.
public struct InferenceStream<Event: InferenceStreamEvent>: AsyncSequence, ReceiptIdentifiable, Sendable {
    public typealias Element = Event

    let source: StreamSource

    init(start: @escaping @Sendable () async throws -> InferenceReply) {
        source = StreamSource(start: start)
    }

    /// The reply's ID, set once the stream ended without an error.
    public var receiptID: String? { source.receiptID }

    public struct AsyncIterator: AsyncIteratorProtocol {
        let source: StreamSource

        public mutating func next() async throws -> Event? {
            while true {
                try Task.checkCancellation()
                guard let record = try await source.next() else { return nil }
                let data = SSE.fields([UInt8](record)).data
                if data.isEmpty || data == SSE.done { continue }
                guard let value = GoJSON.parse(data), let node = try? JSONNode(checked: value) else { throw NearAIError(.apiInvalidResponse) }
                return Event(json: node)
            }
        }
    }

    public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(source: source) }
}

final class StreamSource: Sendable {
    private enum Phase {
        case idle(@Sendable () async throws -> InferenceReply)
        case starting
        case reading(InferenceEventReader)
        case ended(String)
        case failed(any Error)
    }

    private let phase: Mutex<Phase>

    init(start: @escaping @Sendable () async throws -> InferenceReply) {
        phase = Mutex(.idle(start))
    }

    deinit {
        // Do not leave the connection open when the consumer stops early.
        if case .reading(let reader) = phase.withLock({ $0 }) { reader.close() }
    }

    var receiptID: String? {
        phase.withLock { if case .ended(let id) = $0 { id } else { nil } }
    }

    func next() async throws -> Data? {
        enum Step { case start(@Sendable () async throws -> InferenceReply), read(InferenceEventReader), done, fail(any Error), busy }
        let step: Step = phase.withLock { p in
            switch p {
            case .idle(let start):
                p = .starting
                return .start(start)
            case .starting: return .busy
            case .reading(let reader): return .read(reader)
            case .ended: return .done
            case .failed(let error): return .fail(error)
            }
        }
        let reader: InferenceEventReader
        switch step {
        case .busy: throw NearAIError(.apiInvalidInput, details: ["reason": "concurrent_iteration"])
        case .done: return nil
        case .fail(let error): throw error
        case .read(let r): reader = r
        case .start(let start):
            do {
                let reply = try await start()
                guard case .events(let r) = reply.body else {
                    throw NearAIError(.apiInvalidResponse, details: ["reason": "not_an_event_stream"])
                }
                reader = r
                phase.withLock { $0 = .reading(r) }
            } catch {
                phase.withLock { $0 = .failed(error) }
                throw error
            }
        }
        do {
            if let record = try await reader.next() { return record }
            phase.withLock { $0 = .ended(reader.receiptID) }
            return nil
        } catch {
            // A refused second reader must not end the first one's stream.
            if let sdk = error as? NearAIError, sdk.details["reason"] == "concurrent_iteration" { throw error }
            phase.withLock { $0 = .failed(error) }
            throw error
        }
    }
}

extension InferenceEngine {
    func post(_ endpoint: InferenceEndpoint, body: Data, headers: HTTPHeaders, maxRetries: Int?) async throws -> InferenceReply {
        guard let url = URL(string: api.base + endpoint.rawValue) else { throw NearAIError(.apiInvalidInput) }
        let request = try TransportRequest(method: "POST", url: url, headers: headers, body: body, purpose: .inference)
        return try await roundTrip(request, maxRetries: maxRetries)
    }

    func requireSuccess(_ reply: InferenceReply) throws {
        if reply.status >= 200 && reply.status < 300 { return }
        var details: [String: DetailValue] = ["status": .int(reply.status)]
        if case .complete(let body) = reply.body, !body.isEmpty {
            details["body"] = .string(String(decoding: body.prefix(64 << 10), as: UTF8.self))
        }
        if case .events(let reader) = reply.body { reader.close() }
        if case .after(let delay) = responseRetryDelay(status: reply.status, headers: reply.headers, now: environment.clock.now()) {
            let c = delay.components
            details["retryAfterMs"] = .int(Int(c.seconds) * 1000 + Int(c.attoseconds / 1_000_000_000_000_000))
        }
        // Not retryable: never suggest sending an inference request again.
        throw NearAIError(.apiHTTPStatus, details: details)
    }

    func create(_ endpoint: InferenceEndpoint, body: Data, headers: HTTPHeaders, maxRetries: Int?) async throws -> (json: JSONNode, data: Data) {
        let reply = try await post(endpoint, body: body, headers: headers, maxRetries: maxRetries)
        try requireSuccess(reply)
        switch reply.body {
        case .complete(let data):
            return (try JSONNode(data: data), data)
        case .events(let reader):
            reader.close()
            throw NearAIError(.apiInvalidInput, details: ["reason": "use stream for a streamed reply"])
        }
    }

    func events<Event: InferenceStreamEvent>(
        _ endpoint: InferenceEndpoint, body: Data, headers: HTTPHeaders, maxRetries: Int?
    ) -> InferenceStream<Event> {
        InferenceStream {
            let reply = try await self.post(endpoint, body: body, headers: headers, maxRetries: maxRetries)
            try self.requireSuccess(reply)
            return reply
        }
    }
}
