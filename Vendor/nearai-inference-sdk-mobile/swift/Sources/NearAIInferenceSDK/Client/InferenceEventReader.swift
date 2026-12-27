// Ported from nearai/inference-sdk go/client.go (the stream half of sendCompletion) and go/stream.go
// (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import Synchronization

final class InferenceStreamRules {
    private let endpoint: InferenceEndpoint
    private let decrypt: (([UInt8]) throws -> [UInt8]?)?
    private let decryptFinish: (() throws -> Void)?
    private let authenticatedID: (() -> String)?
    let strictTail: Bool

    private var id = ""
    private var messageStarted = false
    private(set) var terminalSeen = false
    private(set) var pendingError: NearAIError?

    init(endpoint: InferenceEndpoint, prepared: PreparedE2EEChatRequest?) {
        self.endpoint = endpoint
        let parts = prepared?.sseParts()
        decrypt = parts?.decrypt
        decryptFinish = parts?.finish
        authenticatedID = parts?.streamID
        strictTail = prepared?.isV4 ?? false
    }

    var streamID: String { authenticatedID?() ?? id }

    func record(_ record: [UInt8]) throws -> [UInt8]? {
        if let pendingError { throw pendingError }
        if authenticatedID == nil { try observe(record) }
        guard let decrypt else { return record }
        return try decrypt(record)
    }

    func finish() throws -> String {
        if let pendingError { throw pendingError }
        if authenticatedID != nil {
            try decryptFinish?()
            let id = streamID
            if id.isEmpty { throw NearAIError(.apiInvalidResponse) }
            return id
        }
        if id.isEmpty || (endpoint == .messages && !terminalSeen) { throw NearAIError(.apiInvalidResponse) }
        return id
    }

    private static let errorName = Array("error".utf8)

    private func observe(_ record: [UInt8]) throws {
        let fields = SSE.fields(record)
        let done = fields.data == SSE.done
        if endpoint == .messages && (!Self.isComplete(record) || done) { throw NearAIError(.apiInvalidResponse) }
        if done && id.isEmpty { throw NearAIError(.apiInvalidResponse) }
        let errorEvent = fields.event == Self.errorName
        guard errorEvent || (!fields.data.isEmpty && !done) else { return }
        guard var object = GoJSON.parseObject(fields.data) else { throw NearAIError(.apiInvalidResponse) }
        if errorEvent || object["type"] == .string("error") || object.has("error") {
            pendingError = NearAIError(.apiInvalidResponse)
            return
        }
        var subject: JSONObject? = object
        if endpoint == .messages {
            let kind = object["type"]?.stringOrNil ?? ""
            if kind.isEmpty || (fields.hasEvent && fields.event != Array(kind.utf8)) { throw NearAIError(.apiInvalidResponse) }
            if sameBytes(kind, "message_stop") { terminalSeen = true }
            if sameBytes(kind, "message_start") {
                if messageStarted { throw NearAIError(.apiInvalidResponse) }
                messageStarted = true
                subject = object["message"]?.objectOrNil
            } else {
                subject = nil
            }
        }
        if endpoint == .responses {
            // Output item IDs are not response IDs. Lifecycle events carry the receipt ID inside their response object.
            if let type = object["type"]?.stringOrNil,
                sameBytes(type, "response.completed") || sameBytes(type, "response.incomplete") || sameBytes(type, "response.failed")
            {
                terminalSeen = true
            }
            let response = object["response"]
            if response == nil && !terminalSeen { return }
            subject = response?.objectOrNil
        } else if subject?["id"] == nil {
            return
        }
        object = subject ?? JSONObject()
        let candidate = object["id"]?.stringOrNil ?? ""
        if candidate.isEmpty || (!id.isEmpty && !sameBytes(candidate, id)) { throw NearAIError(.apiInvalidResponse) }
        id = candidate
    }

    static func isComplete(_ record: [UInt8]) -> Bool {
        var end = record.count
        for _ in 0..<2 {
            if end >= 2, record[end - 2] == 0x0d, record[end - 1] == 0x0a {
                end -= 2
            } else if end >= 1, record[end - 1] == 0x0a || record[end - 1] == 0x0d {
                end -= 1
            } else {
                return false
            }
        }
        return true
    }
}

final class InferenceEventReader: @unchecked Sendable {
    private let response: TransportStreamingResponse
    private var iterator: HTTPBodyStream.AsyncIterator
    private let rules: InferenceStreamRules
    private let core: SSEDecryptCore
    private let invalid: @Sendable (String) -> Void
    private var ready = ReadyRecords()
    private var ended = false
    private var failed: (any Error)?
    private var invalidRemembered = false
    private let reading = Mutex(false)
    private let aborted = Mutex<NearAIError?>(nil)
    private let ending = Mutex<(@Sendable () -> Void)?>(nil)

    var onEnd: (@Sendable () -> Void)? {
        get { ending.withLock { $0 } }
        set { ending.withLock { $0 = newValue } }
    }

    init(
        response: TransportStreamingResponse, rules: InferenceStreamRules, finished: @escaping @Sendable (String, [UInt8]) throws -> Void,
        invalid: @escaping @Sendable (String) -> Void
    ) {
        self.response = response
        self.iterator = response.body.makeAsyncIterator()
        self.rules = rules
        self.invalid = invalid
        let box = CaptureBox()
        self.box = box
        core = SSEDecryptCore(
            decrypt: { try rules.record($0) },
            finish: {
                let id = try rules.finish()
                try finished(id, box.bytes)
                box.id = id
            }, strictTail: rules.strictTail, terminal: { rules.terminalSeen })
    }

    private final class CaptureBox {
        var bytes: [UInt8] = []
        var id = ""
    }

    var receiptID: String { box.id }
    private let box: CaptureBox

    deinit {
        response.close()
        ending.withLock { $0 }?()
    }

    func next() async throws -> Data? {
        let entered = reading.withLock { inside -> Bool in
            if inside { return false }
            inside = true
            return true
        }
        guard entered else { throw NearAIError(.apiInvalidInput, details: ["reason": "concurrent_iteration"]) }
        defer { reading.withLock { $0 = false } }
        if let failed { throw failed }
        do {
            return try await nextRecord()
        } catch {
            var typed = error
            if !(error is NearAIError) && !(error is CancellationError) {
                typed = Task.isCancelled ? CancellationError() : NearAIError(.apiTransportFailed, isRetryable: true, cause: error)
            } else if error is CancellationError, !Task.isCancelled {
                // The transport cancelled itself, not the reader.
                typed = NearAIError(.apiTransportFailed, details: ["reason": "cancelled"], isRetryable: true, cause: error)
            }
            fail(typed)
            throw typed
        }
    }

    private func nextRecord() async throws -> Data? {
        while true {
            if let record = ready.next() { return Data(record) }
            if let closed = aborted.withLock({ $0 }) { throw closed }
            if let pending = rules.pendingError {
                // Deliver the provider event before reporting the stream error.
                if !invalidRemembered {
                    invalidRemembered = true
                    let id = rules.streamID
                    if !id.isEmpty { invalid(id) }
                }
                throw pending
            }
            if ended {
                try core.throwIfFailed()
                finishConnection()
                return nil
            }
            try Task.checkCancellation()
            var it = iterator
            let chunk: Data?
            do {
                chunk = try await it.next()
                iterator = it
            } catch {
                iterator = it
                if let closed = aborted.withLock({ $0 }) { throw closed }
                throw error
            }
            if let closed = aborted.withLock({ $0 }) { throw closed }
            ready.load([])
            if let chunk {
                box.bytes.append(contentsOf: chunk)
                ready.load(try core.feed([UInt8](chunk)))
                if rules.pendingError != nil {
                    // Drop the captured bytes as soon as the stream is known to be invalid.
                    response.close()
                    box.bytes = []
                }
            } else {
                // A cancelled source ends without an error. That is not the end of the stream.
                try Task.checkCancellation()
                ended = true
                ready.load(try core.end())
            }
        }
    }

    private func fail(_ error: any Error) {
        if failed != nil { return }
        failed = error
        if !invalidRemembered, let sdk = error as? NearAIError, sdk.code == .apiInvalidResponse {
            invalidRemembered = true
            let id = rules.streamID
            if !id.isEmpty { invalid(id) }
        }
        box.bytes = []
        finishConnection()
    }

    private func finishConnection() {
        response.close()
        let end = ending.withLock { e -> (@Sendable () -> Void)? in
            defer { e = nil }
            return e
        }
        end?()
    }

    func close() {
        abort(NearAIError(.apiStreamAborted, details: ["reason": "closed"]))
    }

    func abort(_ error: NearAIError) {
        aborted.withLock { if $0 == nil { $0 = error } }
        finishConnection()
    }
}
