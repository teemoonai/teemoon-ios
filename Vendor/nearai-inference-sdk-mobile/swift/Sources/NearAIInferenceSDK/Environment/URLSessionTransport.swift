import Foundation
import Synchronization

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security)
import Security
#endif

/// Uses URLSession, and Network.framework for pinned requests.
public final class URLSessionTransport: HTTPTransport, Sendable {
    /// Fixed and without a version.
    public static let userAgent = "inference-sdk-mobile"

    static let connectLimit: Double = 15

    static let fixedHeaders: [(String, String)] = [
        ("User-Agent", userAgent),
        ("Accept", "*/*"),
        ("Accept-Language", "*"),
        ("Accept-Encoding", "identity"),
    ]

    private let trustAnchorsDER: [Data]?
    private let beforeFirstByte: (@Sendable (TransportRequest) async throws -> Void)?

    public init() {
        trustAnchorsDER = nil
        beforeFirstByte = nil
    }

    private init(trustAnchorsDER: [Data]?, beforeFirstByte: @escaping @Sendable (TransportRequest) async throws -> Void) {
        self.trustAnchorsDER = trustAnchorsDER
        self.beforeFirstByte = beforeFirstByte
    }

    @_spi(BeforeFirstByte) public func lookingBeforeFirstByte(
        _ look: @escaping @Sendable (TransportRequest) async throws -> Void
    ) -> URLSessionTransport {
        URLSessionTransport(trustAnchorsDER: trustAnchorsDER, beforeFirstByte: look)
    }

    var trustsTheSystemsRoots: Bool { trustAnchorsDER == nil }

    init(trustAnchorsDER: [Data]) {
        self.trustAnchorsDER = trustAnchorsDER
        beforeFirstByte = nil
    }

    #if canImport(Security)
    public init(trustAnchors: [SecCertificate]) {
        trustAnchorsDER = trustAnchors.map { SecCertificateCopyData($0) as Data }
        beforeFirstByte = nil
    }
    #endif

    public func send(_ request: TransportRequest) async throws -> TransportResponse {
        let response = try await stream(request)
        var body = Data()
        for try await chunk in response.body { body.append(chunk) }
        // A cancelled body stream ends without an error. Never return part of a body.
        try Task.checkCancellation()
        return TransportResponse(status: response.status, headers: response.headers, body: body, peerSPKISHA256: response.peerSPKISHA256)
    }

    public func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        try Task.checkCancellation()
        guard let scheme = request.url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw NearAIError.detail(.apiInvalidInput, "field", "url")
        }
        if request.pinnedSPKISHA256 != nil && scheme != "https" {
            throw NearAIError.detail(.apiInvalidInput, "field", "pinnedSPKISHA256")
        }
        // Refuse invalid header names and control characters before connecting.
        guard request.headers.allSatisfy({ InferenceEngine.validHeader($0) }) else { throw NearAIError.detail(.apiInvalidInput, "field", "headers") }
        if beforeFirstByte != nil, request.pinnedSPKISHA256 == nil, [.inference, .ohttpRelay, .signature].contains(request.purpose) {
            throw NearAIError(.apiInvalidInput, details: ["reason": "before_first_byte_unsupported"])
        }
        #if canImport(Network)
        if let pin = request.pinnedSPKISHA256 {
            let look = beforeFirstByte.map { look -> @Sendable () async throws -> Void in { try await look(request) } }
            return try await PinnedConnection.stream(request, pin: [UInt8](pin), trustAnchorsDER: trustAnchorsDER, beforeFirstByte: look)
        }
        #else
        if request.pinnedSPKISHA256 != nil {
            throw NearAIError(.apiInvalidInput, details: ["reason": "spki_pinning_unsupported"])
        }
        #endif
        // Unpinned from here on. The checks below remain as a second line.
        let delegate = SessionDelegate(trustAnchorsDER: trustAnchorsDER)
        let session = URLSession(configuration: URLSessionTransport.configuration(), delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: urlRequest(request))
        let state = TaskState(pin: request.pinnedSPKISHA256.map { [UInt8]($0) }, limit: request.maxResponseBytes)
        delegate.tasks.register(task, state)
        #if canImport(Security)
        if scheme == "https" {
            let seconds = request.timeout.components
            state.limitConnecting(to: min(Self.connectLimit, Double(seconds.seconds) + Double(seconds.attoseconds) / 1e18)) { task.cancel() }
        }
        #endif
        session.finishTasksAndInvalidate()
        let head: HTTPURLResponse = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.setHead(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        // Report only the key this handshake observed, never the pin.
        let peer = state.observed
        if let pin = request.pinnedSPKISHA256, peer.map({ !constantTimeEqual([UInt8](pin), $0) }) ?? true {
            task.cancel()
            throw NearAIError(.bindingSPKIFingerprintMismatch)
        }
        var fields: [(String, String)] = []
        for (name, value) in head.allHeaderFields {
            fields.append(("\(name)", "\(value)"))
        }
        // URLSession decoded the body, so drop the headers that describe the encoded one.
        let decodedByTheSession = ["gzip", "x-gzip", "deflate", "br"]
        if let encoding = fields.first(where: { $0.0.lowercased() == "content-encoding" })?.1.trimmingCharacters(in: .whitespaces).lowercased(),
            decodedByTheSession.contains(encoding)
        {
            fields.removeAll { ["content-encoding", "content-length"].contains($0.0.lowercased()) }
        }
        return TransportStreamingResponse(
            status: head.statusCode, headers: HTTPHeaders(fields), body: state.body(task), peerSPKISHA256: peer.map { Data($0) },
            onClose: { task.cancel() })
    }

    private static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        // The remote-cache variant adds a Cache-Control header on macOS.
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return configuration
    }

    private func urlRequest(_ request: TransportRequest) -> URLRequest {
        var r = URLRequest(url: request.url)
        r.httpMethod = request.method
        r.httpBody = request.body
        r.httpShouldHandleCookies = false
        r.cachePolicy = .reloadIgnoringLocalCacheData
        let seconds = request.timeout.components
        r.timeoutInterval = max(0.001, Double(seconds.seconds) + Double(seconds.attoseconds) / 1e18)
        for field in request.headers { r.addValue(field.value, forHTTPHeaderField: field.name) }
        // Replace the platform's own values, which identify the device.
        for (name, value) in URLSessionTransport.fixedHeaders where request.headers[name] == nil {
            r.setValue(value, forHTTPHeaderField: name)
        }
        return r
    }
}

final class TaskState: Sendable {
    private struct Inner {
        var head: CheckedContinuation<HTTPURLResponse, any Error>?
        var headDone = false
        var stream: HTTPBodyStream.Continuation?
        var buffered: [Data] = []
        var finished: (any Error)??
        var received = 0
        var observed: [UInt8]?
        // Two different keys leave no single peer to report.
        var observedConflict = false
        var pinMismatch = false
        var trustFailed = false
        var tooLarge = false
        // This head may come from a proxy. Hold it until the next event tells.
        var held: HTTPURLResponse?
        var connecting = Connecting.unlimited
        var requestStarted = false
        var proxyHead = false
    }

    private enum Connecting {
        case unlimited, running(expired: @Sendable () -> Void), ready, expired
    }
    private static let connectQueue = DispatchQueue(label: "inference-sdk-mobile.connect-limit")

    let pin: [UInt8]?
    let limit: Int
    private let inner = Mutex(Inner())

    init(pin: [UInt8]?, limit: Int) {
        self.pin = pin
        self.limit = limit
    }

    var observed: [UInt8]? { inner.withLock { $0.observedConflict ? nil : $0.observed } }

    func setHead(_ continuation: CheckedContinuation<HTTPURLResponse, any Error>) {
        let finished: (any Error)?? = inner.withLock { s in
            guard let finished = s.finished else {
                s.head = continuation
                return nil
            }
            s.headDone = true
            return .some(finished)
        }
        if let finished {
            continuation.resume(throwing: finished ?? NearAIError(.apiTransportFailed, details: ["reason": "no_response"]))
        }
    }

    func limitConnecting(to seconds: Double, expired: @escaping @Sendable () -> Void) {
        inner.withLock { $0.connecting = .running(expired: expired) }
        Self.connectQueue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            let run = self?.inner.withLock { s -> (@Sendable () -> Void)? in
                guard case .running(let expired) = s.connecting else { return nil }
                s.connecting = .expired
                return expired
            }
            if let run { run() }
        }
    }

    @discardableResult
    func connected() -> Bool {
        inner.withLock { s in
            if case .expired = s.connecting { return false }
            if case .running = s.connecting { s.connecting = .ready }
            return true
        }
    }

    func markRequestStarted() { inner.withLock { $0.requestStarted = true } }

    func observe(_ spki: [UInt8]) {
        inner.withLock { s in
            if let earlier = s.observed, earlier != spki { s.observedConflict = true }
            s.observed = spki
        }
    }
    func markPinMismatch() { inner.withLock { $0.pinMismatch = true } }
    func markTrustFailed() { inner.withLock { $0.trustFailed = true } }

    func received(response: HTTPURLResponse) -> Bool {
        connected()
        var allow = true
        let continuation: CheckedContinuation<HTTPURLResponse, any Error>? = inner.withLock { s in
            #if canImport(FoundationNetworking)
            if s.headDone {
                s.proxyHead = true
                allow = false
                return nil
            }
            if s.held == nil, response.statusCode == 200, response.allHeaderFields.isEmpty {
                s.held = response
                return nil
            }
            s.held = nil
            #endif
            guard !s.headDone else { return nil }
            s.headDone = true
            defer { s.head = nil }
            return s.head
        }
        continuation?.resume(returning: response)
        return allow
    }

    private func release(_ s: inout Inner) -> (CheckedContinuation<HTTPURLResponse, any Error>, HTTPURLResponse)? {
        guard let held = s.held else { return nil }
        s.held = nil
        guard !s.headDone, let head = s.head else { return nil }
        s.headDone = true
        s.head = nil
        return (head, held)
    }

    func received(data: Data) -> Bool {
        var released: (CheckedContinuation<HTTPURLResponse, any Error>, HTTPURLResponse)?
        let within: Bool = inner.withLock { s in
            released = release(&s)
            s.received += data.count
            if s.received > limit {
                s.tooLarge = true
                return false
            }
            if let stream = s.stream { stream.yield(data) } else { s.buffered.append(data) }
            return true
        }
        if let (head, response) = released { head.resume(returning: response) }
        return within
    }

    func completed(error: (any Error)?) {
        var released: (CheckedContinuation<HTTPURLResponse, any Error>, HTTPURLResponse)?
        let (head, stream, failure): (CheckedContinuation<HTTPURLResponse, any Error>?, HTTPBodyStream.Continuation?, (any Error)?) = inner.withLock { s in
            if error == nil { released = release(&s) }
            var failure: (any Error)? = error
            var connectExpired = false
            if case .expired = s.connecting { connectExpired = true }
            if case .running = s.connecting { s.connecting = .ready }
            if s.proxyHead {
                failure = NearAIError(.apiTransportFailed, details: ["reason": "proxy_reply_head"])
            } else if s.pinMismatch {
                failure = NearAIError(.bindingSPKIFingerprintMismatch)
            } else if s.trustFailed {
                failure = NearAIError(.apiTransportFailed, details: ["reason": "tls"], cause: error)
            } else if s.tooLarge {
                failure = NearAIError(.apiBodyTooLarge, details: ["limit": .int(limit)])
            } else if connectExpired {
                let timedOut = URLError(.timedOut)
                failure = s.requestStarted ? timedOut : connectTimeout(cause: timedOut)
            } else if let urlError = error as? URLError, urlError.code == .cancelled {
                failure = CancellationError()
            }
            s.finished = .some(failure)
            let head = s.headDone ? nil : s.head
            s.headDone = true
            s.head = nil
            return (head, s.stream, failure)
        }
        if let (kept, response) = released { kept.resume(returning: response) }
        if let head {
            head.resume(throwing: failure ?? NearAIError(.apiTransportFailed, details: ["reason": "no_response"]))
        }
        if let stream {
            if let failure { stream.finish(throwing: failure) } else { stream.finish() }
        }
    }

    func body(_ task: URLSessionDataTask) -> HTTPBodyStream {
        HTTPBodyStream { continuation in
            let done: (any Error)?? = inner.withLock { s in
                for chunk in s.buffered { continuation.yield(chunk) }
                s.buffered.removeAll()
                if s.finished == nil { s.stream = continuation }
                return s.finished
            }
            if let done {
                if let failure = done { continuation.finish(throwing: failure) } else { continuation.finish() }
            }
            continuation.onTermination = { termination in
                if case .cancelled = termination { task.cancel() }
            }
        }
    }
}

final class TaskTable: Sendable {
    private let tasks = Mutex<[Int: TaskState]>([:])

    func register(_ task: URLSessionTask, _ state: TaskState) {
        tasks.withLock { $0[task.taskIdentifier] = state }
    }

    func state(_ task: URLSessionTask) -> TaskState? {
        tasks.withLock { $0[task.taskIdentifier] }
    }

    func remove(_ task: URLSessionTask) -> TaskState? {
        tasks.withLock { $0.removeValue(forKey: task.taskIdentifier) }
    }
}

final class SessionDelegate: NSObject, URLSessionDataDelegate, Sendable {
    let tasks = TaskTable()
    let trustAnchorsDER: [Data]?

    init(trustAnchorsDER: [Data]?) {
        self.trustAnchorsDER = trustAnchorsDER
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        #if canImport(Security)
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            // Fail closed: never leave an unknown trust challenge to the default handling.
            guard let state = tasks.state(task), let trust = challenge.protectionSpace.serverTrust else {
                tasks.state(task)?.markTrustFailed()
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            guard let spki = evaluatedLeafSPKI(trust, host: challenge.protectionSpace.host, anchorsDER: trustAnchorsDER) else {
                state.markTrustFailed()
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            guard state.connected() else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            state.observe(spki)
            if let pin = state.pin, !constantTimeEqual(pin, spki) {
                state.markPinMismatch()
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        #endif
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse, let state = tasks.state(dataTask) else {
            completionHandler(.cancel)
            return
        }
        completionHandler(state.received(response: http) ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let state = tasks.state(dataTask) else { return }
        if !state.received(data: data) { dataTask.cancel() }
    }

    #if canImport(Security)
    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        tasks.state(task)?.connected()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        if metrics.transactionMetrics.contains(where: { $0.requestStartDate != nil }) { tasks.state(task)?.markRequestStarted() }
    }
    #endif

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        tasks.remove(task)?.completed(error: error)
    }
}

#if canImport(Security)
func evaluatedLeafSPKI(_ trust: SecTrust, host: String, anchorsDER: [Data]?) -> [UInt8]? {
    var configured = SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == errSecSuccess
    if configured, let anchorsDER {
        let anchors = anchorsDER.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        configured = anchors.count == anchorsDER.count
            && SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess
            && SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess
    }
    guard configured, SecTrustEvaluateWithError(trust, nil),
        let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first
    else {
        return nil
    }
    return (try? SPKI.sha256(certificateDER: SecCertificateCopyData(leaf) as Data)).map { [UInt8]($0) }
}
#endif
