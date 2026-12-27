#if canImport(Network) && (os(macOS) || os(iOS))
import Foundation
import NearAIInferenceSDK
import Network
import Security

/// The conformance server on Network.framework.
public final class NetworkConformanceServer: ConformanceServer, @unchecked Sendable {
    public let keyA: ConformanceKey
    public let keyB: ConformanceKey
    public let wrongName: ConformanceKey
    private let identities: [String: SecIdentity]

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    public init(workDirectory: URL, premadeKeys: URL? = nil) throws {
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        var identities: [String: SecIdentity] = [:]
        func make(_ name: String, _ subjectAltNames: String) throws -> ConformanceKey {
            let (key, identity): (ConformanceKey, SecIdentity)
            if let premadeKeys {
                let p12 = premadeKeys.appendingPathComponent("\(name).p12")
                guard let bytes = FileManager.default.contents(atPath: p12.path) else {
                    throw Failure(description: "no premade key at \(p12.path): run ci/make-apple-conformance-keys.sh")
                }
                (key, identity) = try NetworkConformanceServer.importIdentity(bytes, name: name, note: "premade")
            } else {
                #if os(macOS)
                    (key, identity) = try NetworkConformanceServer.generate(workDirectory, name, subjectAltNames)
                #else
                    throw Failure(description: "iOS cannot make keys at test time: pass premadeKeys")
                #endif
            }
            identities[name] = identity
            return key
        }
        keyA = try make("a", "DNS:localhost,IP:127.0.0.1")
        keyB = try make("b", "DNS:localhost,IP:127.0.0.1")
        wrongName = try make("c", "DNS:example.invalid")
        self.identities = identities
    }

    public func identity(_ key: ConformanceKey) -> SecIdentity? { identities[key.name] }

    public func handshakes(_ endpoint: any ConformanceEndpoint) async -> [ConformanceHandshake]? {
        (endpoint as? NetworkConformanceEndpoint)?.handshakes()
    }

    public func keySwitchProblems(_ endpoint: any ConformanceEndpoint) async -> [String]? {
        (endpoint as? NetworkConformanceEndpoint)?.keySwitchProblems()
    }

    public static func certificate(_ key: ConformanceKey) -> SecCertificate? {
        SecCertificateCreateWithData(nil, key.certificateDER as CFData)
    }

    public func start(key: ConformanceKey?, nextKey: ConformanceKey?, keepSessionTicketsAcrossKeySwitch: Bool) async throws -> any ConformanceEndpoint {
        try await start(key: key, nextKey: nextKey, keepSessionTicketsAcrossKeySwitch: keepSessionTicketsAcrossKeySwitch, sessionVersion: .tls13)
    }

    public enum SessionVersion: String, Sendable, CaseIterable {
        case tls13 = "TLS 1.3"
        case tls12 = "TLS 1.2"
    }

    public func start(
        key: ConformanceKey?, nextKey: ConformanceKey?, keepSessionTicketsAcrossKeySwitch: Bool, sessionVersion: SessionVersion
    ) async throws -> any ConformanceEndpoint {
        func identity(_ key: ConformanceKey) throws -> SecIdentity {
            guard let identity = identities[key.name] else { throw Failure(description: "unknown key \(key.name)") }
            return identity
        }
        let endpoint = NetworkConformanceEndpoint(
            current: try key.map { ($0, try identity($0)) }, next: try nextKey.map { ($0, try identity($0)) },
            keepSessionTickets: keepSessionTicketsAcrossKeySwitch, sessionVersion: sessionVersion)
        try await endpoint.start()
        return endpoint
    }

    #if os(macOS)
    private static func generate(_ directory: URL, _ name: String, _ subjectAltNames: String) throws -> (ConformanceKey, SecIdentity) {
        let key = directory.appendingPathComponent("\(name).key.pem").path
        let certificate = directory.appendingPathComponent("\(name).cert.pem").path
        let config = directory.appendingPathComponent("\(name).cnf")
        let p12 = directory.appendingPathComponent("\(name).p12")
        let password = "test-only"
        try """
        [req]
        distinguished_name = dn
        x509_extensions = v3
        prompt = no
        [dn]
        CN = localhost
        [v3]
        subjectAltName = \(subjectAltNames)
        basicConstraints = CA:FALSE
        keyUsage = critical, digitalSignature
        extendedKeyUsage = serverAuth

        """.write(to: config, atomically: true, encoding: .utf8)
        var scalar: [UInt8]?
        for attempt in 1...16 {
            try openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key])
            scalar = Self.sec1PrivateScalar(pem: try String(contentsOfFile: key, encoding: .utf8))
            guard let s = scalar, s.count != 32 || s[0] == 0 else { break }
            if attempt == 16 { throw Failure(description: "16 keys in a row had a short private scalar") }
        }
        try openssl(["req", "-new", "-x509", "-sha256", "-days", "2", "-key", key, "-out", certificate, "-config", config.path])
        let partial = directory.appendingPathComponent("\(name).p12.\(UUID().uuidString).partial")
        try openssl(["pkcs12", "-export", "-inkey", key, "-in", certificate, "-out", partial.path, "-passout", "pass:\(password)", "-name", name])
        try? FileManager.default.removeItem(at: p12)
        try FileManager.default.moveItem(at: partial, to: p12)

        let bytes = try Data(contentsOf: p12)
        let scalarNote: String
        if let scalar, let first = scalar.first {
            scalarNote = "private scalar \(scalar.count) bytes, first byte \(first == 0 ? "zero" : "non-zero")"
        } else {
            scalarNote = "private scalar unread"
        }
        return try importIdentity(bytes, name: name, note: scalarNote)
    }
    #endif

    private static func importIdentity(_ bytes: Data, name: String, note scalarNote: String) throws -> (ConformanceKey, SecIdentity) {
        let password = "test-only"
        var items: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: password, kSecImportToMemoryOnly as String: true]
        let status = SecPKCS12Import(bytes as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess else {
            throw Failure(description: "SecPKCS12Import failed with status \(status) (\(name).p12, \(bytes.count) bytes, \(scalarNote))")
        }
        guard let entries = items as? [[String: Any]], !entries.isEmpty else {
            throw Failure(description: "SecPKCS12Import returned status 0 and no items (\(name).p12, \(bytes.count) bytes, \(scalarNote))")
        }
        guard let found = entries.first?[kSecImportItemIdentity as String] else {
            throw Failure(description: """
                SecPKCS12Import returned status 0 and no identity: \(entries.count) item(s) with keys \(entries.map { $0.keys.sorted() }) \
                (\(name).p12, \(bytes.count) bytes, \(scalarNote))
                """)
        }
        let identity = found as! SecIdentity
        var leaf: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &leaf) == errSecSuccess, let leaf else {
            throw Failure(description: "no certificate in the identity")
        }
        let der = SecCertificateCopyData(leaf) as Data
        return (ConformanceKey(name: name, spkiSHA256: try SPKI.sha256(certificateDER: der), certificateDER: der), identity)
    }

    static func sec1PrivateScalar(pem: String) -> [UInt8]? {
        let body = pem.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-----") }.joined()
        guard pem.contains("BEGIN EC PRIVATE KEY"), let der = Data(base64Encoded: body).map({ [UInt8]($0) }) else { return nil }
        guard der.count > 2, der[0] == 0x30 else { return nil }
        let i = der[1] == 0x81 ? 3 : (der[1] < 0x80 ? 2 : -1)
        guard i > 0, der.count > i + 5, der[i] == 0x02, der[i + 1] == 0x01, der[i + 2] == 0x01, der[i + 3] == 0x04 else { return nil }
        let length = Int(der[i + 4])
        guard length < 0x80, der.count >= i + 5 + length else { return nil }
        return Array(der[(i + 5)..<(i + 5 + length)])
    }

    #if os(macOS)
    private static func openssl(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(description: "openssl \(arguments.first ?? "") failed: \(text)")
        }
    }
    #endif
}

public struct ConformanceHandshake: Sendable, CustomStringConvertible {
    public let index: Int
    public let afterSwitch: Bool
    public let offeredSession: Bool?
    public let clientHello: String?
    public let listenerKey: Data
    public let resumed: Bool?
    public let tls13: Bool?
    public let ticketIssued: Bool?
    public let clientRecords: String
    public let serverRecords: String

    public var presented: Data? { resumed == false ? listenerKey : nil }

    public var description: String {
        let offer = offeredSession.map { $0 ? "offered" : "not offered" } ?? "unknown (unreadable ClientHello)"
        return "#\(index) \(afterSwitch ? "after" : "before") the switch, session \(offer), "
            + (resumed.map { $0 ? "resumed" : "full handshake" } ?? "no ServerHello")
    }

    public var diagnostics: String {
        let version = tls13.map { $0 ? "TLS 1.3" : "TLS 1.2" } ?? "version unknown"
        let ticket = ticketIssued.map { $0 ? "ticket issued" : "no ticket issued" } ?? (tls13 == true ? "ticket not observable (encrypted)" : "ticket unknown")
        return "\(description); \(version), \(ticket); ClientHello \(clientHello ?? "unreadable"); client records \(clientRecords); server records \(serverRecords)"
    }
}

private final class Once: @unchecked Sendable {
    private var done = false
    func run(_ body: () -> Void) {
        guard !done else { return }
        done = true
        body()
    }
}

package enum LoopbackListener {
    static func isTaken(_ error: any Error) -> Bool {
        if let error = error as? NWError, case .posix(.EADDRINUSE) = error { return true }
        return false
    }

    package static func start(
        _ parameters: NWParameters, queue: DispatchQueue, onConnection: @escaping @Sendable (NWConnection) -> Void
    ) async throws -> (NWListener, NWEndpoint.Port) {
        for _ in 0..<9 {
            do { return try await startOnce(parameters, queue: queue, onConnection: onConnection) } catch where isTaken(error) {}
        }
        return try await startOnce(parameters, queue: queue, onConnection: onConnection)
    }

    private static func startOnce(
        _ parameters: NWParameters, queue: DispatchQueue, onConnection: @escaping @Sendable (NWConnection) -> Void
    ) async throws -> (NWListener, NWEndpoint.Port) {
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let port: NWEndpoint.Port = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            queue.async {
                listener.newConnectionHandler = onConnection
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        once.run {
                            if let port = listener.port { continuation.resume(returning: port) } else {
                                continuation.resume(throwing: NetworkConformanceServer.Failure(description: "the listener has no port"))
                            }
                        }
                    case .failed(let error): once.run { continuation.resume(throwing: error) }
                    case .cancelled: once.run { continuation.resume(throwing: NetworkConformanceServer.Failure(description: "listener cancelled")) }
                    default: break
                    }
                }
                listener.start(queue: queue)
            }
        }
        return (listener, port)
    }
}

final class NetworkConformanceEndpoint: ConformanceEndpoint, @unchecked Sendable {
    private final class Connection: @unchecked Sendable {
        let index: Int
        let connection: NWConnection
        var buffer = Data()
        var onConnection = 0
        var hanging = false
        var closing = false
        var closed = false
        init(index: Int, connection: NWConnection) {
            self.index = index
            self.connection = connection
        }
    }

    private let queue = DispatchQueue(label: "conformance-endpoint")
    private let scheme: String
    private var current: (key: ConformanceKey, identity: SecIdentity)?
    private let next: (key: ConformanceKey, identity: SecIdentity)?
    private var listener: NWListener?
    private var port: NWEndpoint.Port = .any
    private var keys: [Data?] = []
    private var bytes: [Int] = []
    private var open: [Connection] = []
    private var received: [ConformanceRequest] = []
    private var hangClosed = false
    private let keepSessionTickets: Bool
    private let sessionVersion: NetworkConformanceServer.SessionVersion
    private let firstKey: ConformanceKey?
    private var front: KeySwitchFront?
    private var probing = false
    private var probes: [NWConnection] = []

    init(
        current: (ConformanceKey, SecIdentity)?, next: (ConformanceKey, SecIdentity)?, keepSessionTickets: Bool = false,
        sessionVersion: NetworkConformanceServer.SessionVersion = .tls13
    ) {
        self.sessionVersion = sessionVersion
        self.scheme = current == nil ? "http" : "https"
        self.current = current.map { (key: $0.0, identity: $0.1) }
        self.next = next.map { (key: $0.0, identity: $0.1) }
        self.keepSessionTickets = keepSessionTickets && current != nil && next != nil
        self.firstKey = current?.0
    }

    func url(_ path: String) -> URL {
        let port = queue.sync { self.port.rawValue }
        return URL(string: "\(scheme)://127.0.0.1:\(port)\(path)")!
    }

    func connections() async -> Int { queue.sync { keys.count } }

    func connectionRecords() async -> [ConformanceConnection] {
        queue.sync { keys.indices.map { ConformanceConnection(index: $0 + 1, spkiSHA256: keys[$0], applicationBytes: bytes[$0]) } }
    }

    func requests() async -> [ConformanceRequest] { queue.sync { received } }

    func handshakes() -> [ConformanceHandshake]? { queue.sync { front?.handshakes() } }

    func keySwitchProblems() -> [String]? {
        queue.sync {
            guard let front, let firstKey, let next else { return nil }
            func name(_ key: Data) -> String { key == firstKey.spkiSHA256 ? firstKey.name : key == next.key.spkiSHA256 ? next.key.name : "unknown" }
            let all = front.handshakes()
            if all.isEmpty { return ["the front saw no TLS handshake"] }
            return all.flatMap { h -> [String] in
                var problems: [String] = []
                if h.offeredSession == nil {
                    problems.append("connection \(h.index) through the front: the ClientHello could not be read, so whether it offered a session is unknown")
                }
                guard let resumed = h.resumed else {
                    return problems + [
                    "connection \(h.index) through the front: no ServerHello was read, so what the server presented is unknown"]
                }
                let intended = h.afterSwitch ? next.key : firstKey
                if !resumed && h.listenerKey != intended.spkiSHA256 {
                    problems.append(
                        "connection \(h.index): a full handshake \(h.afterSwitch ? "after" : "before") the switch presented key \(name(h.listenerKey)), not key \(intended.name)")
                }
                return problems
            }
        }
    }

    func awaitHangClosed(seconds: Double) async -> Bool {
        for _ in 0..<Int(seconds * 100) {
            if queue.sync(execute: { hangClosed }) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    func close() async {
        queue.sync {
            listener?.cancel()
            listener = nil
            front?.close()
            front = nil
            for c in open { c.connection.cancel() }
            open.removeAll()
        }
    }

    func start() async throws {
        if keepSessionTickets, let first = current, let next {
            try await startKeySwitching(first: first, next: next)
            return
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async {
                do {
                    try self.listen(on: .any) { result in continuation.resume(with: result) }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func startKeySwitching(first: (key: ConformanceKey, identity: SecIdentity), next: (key: ConformanceKey, identity: SecIdentity)) async throws {
        queue.sync { probing = true }
        let accept: @Sendable (NWConnection) -> Void = { [weak self] connection in self?.accept(connection) }
        let firstListener = try await LoopbackListener.start(
            try Self.tlsParameters(first.identity, sessions: true, version: sessionVersion), queue: queue, onConnection: accept)
        let nextListener: (NWListener, NWEndpoint.Port)
        do {
            nextListener = try await LoopbackListener.start(
                try Self.tlsParameters(next.identity, sessions: false, version: sessionVersion), queue: queue, onConnection: accept)
        } catch {
            firstListener.0.cancel()
            throw error
        }
        let front = KeySwitchFront(queue: queue, first: (first.key, firstListener.1), next: (next.key, nextListener.1))
        queue.sync { front.listeners = [firstListener.0, nextListener.0] }
        do {
            try await probe(firstListener.1, presents: first.key)
            try await probe(nextListener.1, presents: next.key)
            let (frontListener, port) = try await LoopbackListener.start(NWParameters(tls: nil, tcp: NWProtocolTCP.Options()), queue: queue) { [weak front] connection in
                front?.accept(connection)
            }
            queue.sync {
                front.listeners.append(frontListener)
                for c in probes { c.cancel() }
                probes.removeAll()
                probing = false
                self.port = port
                self.front = front
            }
        } catch {
            queue.sync { front.close() }
            throw error
        }
    }

    private func probe(_ port: NWEndpoint.Port, presents key: ConformanceKey) async throws {
        let seen = Box<Data?>(nil)
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_resumption_enabled(tls.securityProtocolOptions, false)
        sec_protocol_options_set_tls_tickets_enabled(tls.securityProtocolOptions, false)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            seen.value = chain?.first.flatMap { try? SPKI.sha256(certificateDER: SecCertificateCopyData($0) as Data) }
            complete(true)
        }, queue)
        let connection = NWConnection(host: "127.0.0.1", port: port, using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let once = Once()
            queue.async {
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: once.run { continuation.resume() }
                    case .failed(let error), .waiting(let error): once.run { continuation.resume(throwing: error) }
                    default: break
                    }
                }
                connection.start(queue: self.queue)
                self.queue.asyncAfter(deadline: .now() + 10) {
                    once.run { continuation.resume(throwing: NetworkConformanceServer.Failure(description: "the self-check handshake timed out")) }
                }
            }
        }
        connection.cancel()
        let presented = queue.sync { seen.value }
        guard presented == key.spkiSHA256 else {
            throw NetworkConformanceServer.Failure(
                description: "the listener for key \(key.name) presented \(presented == nil ? "no key" : "another key") in a full handshake")
        }
    }

    private static func tlsParameters(_ identity: SecIdentity, sessions: Bool, version: NetworkConformanceServer.SessionVersion?) throws -> NWParameters {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_tickets_enabled(tls.securityProtocolOptions, sessions)
        sec_protocol_options_set_tls_resumption_enabled(tls.securityProtocolOptions, sessions)
        switch version {
        case .tls13:
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        case .tls12:
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        case nil:
            break
        }
        guard let secIdentity = sec_identity_create(identity) else {
            throw NetworkConformanceServer.Failure(description: "sec_identity_create failed")
        }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
        return NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    }

    private func listen(on port: NWEndpoint.Port, tries: Int = 40, ready: @escaping @Sendable (Result<Void, any Error>) -> Void) throws {
        let tcp = NWProtocolTCP.Options()
        let parameters: NWParameters
        if let identity = current?.identity {
            parameters = try Self.tlsParameters(identity, sessions: false, version: nil)
        } else {
            parameters = NWParameters(tls: nil, tcp: tcp)
        }
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        let listener = try NWListener(using: parameters)
        let reported = Once()
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let assigned = self.listener?.port { self.port = assigned }
                reported.run { ready(.success(())) }
            case .failed(let error):
                guard tries > 1, LoopbackListener.isTaken(error) else { return reported.run { ready(.failure(error)) } }
                reported.run {
                    self.queue.asyncAfter(deadline: .now() + .milliseconds(50)) {
                        do { try self.listen(on: port, tries: tries - 1, ready: ready) } catch { ready(.failure(error)) }
                    }
                }
            case .cancelled:
                reported.run { ready(.failure(NetworkConformanceServer.Failure(description: "listener cancelled"))) }
            default:
                break
            }
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    private func switchKey(then done: @escaping @Sendable ((any Error)?) -> Void) {
        if keepSessionTickets, let next, let front {
            current = next
            front.switched = true
            done(nil)
            return
        }
        guard let next, let old = listener else {
            done(next == nil ? nil : NetworkConformanceServer.Failure(description: "no listener"))
            return
        }
        current = next
        let port = self.port
        old.stateUpdateHandler = { [weak self] state in
            guard let self, case .cancelled = state else { return }
            do {
                try self.listen(on: port) { result in
                    if case .failure(let error) = result { done(error) } else { done(nil) }
                }
            } catch {
                done(error)
            }
        }
        old.newConnectionHandler = nil
        old.cancel()
    }

    private func accept(_ nw: NWConnection) {
        if probing {
            probes.append(nw)
            nw.start(queue: queue)
            return
        }
        let c = Connection(index: keys.count + 1, connection: nw)
        keys.append(current?.key.spkiSHA256)
        bytes.append(0)
        open.append(c)
        nw.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                if c.hanging { self?.hangClosed = true }
                c.closed = true
            default:
                break
            }
        }
        nw.start(queue: queue)
        receive(c)
    }

    private func receive(_ c: Connection) {
        c.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.bytes[c.index - 1] += data.count
                c.buffer.append(data)
                self.process(c)
            }
            if isComplete || error != nil {
                if c.hanging { self.hangClosed = true }
                c.closed = true
                c.connection.cancel()
                return
            }
            if !c.closed { self.receive(c) }
        }
    }

    private func process(_ c: Connection) {
        let separator = Data("\r\n\r\n".utf8)
        while !c.hanging && !c.closing && !c.closed {
            guard let end = c.buffer.range(of: separator) else { return }
            let head = String(decoding: c.buffer[c.buffer.startIndex..<end.lowerBound], as: UTF8.self)
            let lines = head.components(separatedBy: "\r\n")
            let requestLine = lines[0].split(separator: " ")
            guard requestLine.count >= 2 else {
                closeConnection(c)
                return
            }
            var fields: [(String, String)] = []
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                fields.append((line[..<colon].trimmingCharacters(in: .whitespaces), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
            }
            let length = Int(fields.first { $0.0.lowercased() == "content-length" }?.1 ?? "0") ?? 0
            guard c.buffer.distance(from: end.upperBound, to: c.buffer.endIndex) >= length else { return }
            c.buffer = Data(c.buffer[c.buffer.index(end.upperBound, offsetBy: length)...])
            c.onConnection += 1
            let request = ConformanceRequest(connection: c.index, method: String(requestLine[0]), path: String(requestLine[1]), headers: HTTPHeaders(fields))
            received.append(request)
            handle(request, c)
        }
    }

    private func handle(_ request: ConformanceRequest, _ c: Connection) {
        let path = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path
        let query = request.path.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        let ok = Data("ok".utf8)
        switch path {
        case "/ok", "/target":
            respond(c, 200, "OK", ok)
        case "/redirect":
            respond(c, 302, "Found", headers: ["Location: \(scheme)://127.0.0.1:\(port.rawValue)/target"])
        case "/redirect/301", "/redirect/302", "/redirect/303", "/redirect/307", "/redirect/308":
            respond(c, Int(path.suffix(3)) ?? 302, "Redirect", headers: ["Location: \(scheme)://127.0.0.1:\(port.rawValue)/target"])
        case "/gzip":
            respond(c, 200, "OK", ConformanceBodies.gzipOk, headers: ["Content-Encoding: gzip"])
        case "/big":
            let n = Int(query.replacingOccurrences(of: "n=", with: "")) ?? 0
            respond(c, 200, "OK", Data(repeating: UInt8(ascii: "x"), count: n))
        case "/cookie":
            respond(c, 200, "OK", ok, headers: ["Set-Cookie: session=secret; Path=/"])
        case "/echo-headers":
            respond(c, 200, "OK", Data(request.headers.map { "\($0.name): \($0.value)" }.joined(separator: "\n").utf8))
        case "/hang":
            c.hanging = true
        case "/head-then-hang":
            c.connection.send(content: Data((ConformanceHead.headThenHang + ConformanceHead.headThenHangFirstChunk).utf8),
                              completion: .contentProcessed { _ in })
            c.hanging = true
        case "/die-on-reuse":
            if c.onConnection == 1 { respond(c, 200, "OK", ok) } else { closeConnection(c) }
        case "/close":
            c.closing = true
            respond(c, 200, "OK", ok, headers: ["Connection: close"], close: true)
        case "/switch-key", "/switch-key-and-close":
            let close = path == "/switch-key-and-close"
            switchKey { [weak self] error in
                if let error {
                    self?.respond(c, 500, "Internal Server Error", Data("rebind failed: \(error)".utf8), close: close)
                } else {
                    self?.respond(c, 200, "OK", ok, headers: close ? ["Connection: close"] : [], close: close)
                }
            }
            if close { c.closing = true }
        default:
            respond(c, 404, "Not Found")
        }
    }

    private func respond(_ c: Connection, _ status: Int, _ reason: String, _ body: Data = Data(), headers: [String] = [], close: Bool = false) {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        for header in headers { head += header + "\r\n" }
        head += "Content-Length: \(body.count)\r\n\r\n"
        guard close else {
            c.connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in })
            return
        }
        c.connection.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true,
                          completion: .contentProcessed { [weak self] _ in self?.closeConnection(c) })
    }

    private func closeConnection(_ c: Connection) {
        c.closed = true
        c.connection.cancel()
    }
}
private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

private final class KeySwitchFront: @unchecked Sendable {
    private final class Tap: @unchecked Sendable {
        let index: Int
        let client: NWConnection
        var listener: NWConnection?
        var fromClient: [UInt8] = []
        var fromServer: [UInt8] = []
        var afterSwitch = false
        var hello: TLSWire.ClientHelloInfo?
        var offeredSession: Bool?
        var listenerKey = Data()
        var routed = false
        var serverHello: TLSWire.ServerHelloInfo?
        var serverHelloRead = false
        var clientLog = TLSWire.RecordLog()
        var serverLog = TLSWire.RecordLog()
        var ended = false
        init(index: Int, client: NWConnection) {
            self.index = index
            self.client = client
        }
    }

    private let queue: DispatchQueue
    private let first: (key: ConformanceKey, port: NWEndpoint.Port)
    private let next: (key: ConformanceKey, port: NWEndpoint.Port)
    var listeners: [NWListener] = []
    var switched = false
    private var taps: [Tap] = []
    private var issuedSessionIDs: Set<[UInt8]> = []

    init(queue: DispatchQueue, first: (ConformanceKey, NWEndpoint.Port), next: (ConformanceKey, NWEndpoint.Port)) {
        self.queue = queue
        self.first = (first.0, first.1)
        self.next = (next.0, next.1)
    }

    func handshakes() -> [ConformanceHandshake] {
        taps.filter(\.routed).map { t in
            let tls13 = t.serverHello?.tls13
            return ConformanceHandshake(
                index: t.index, afterSwitch: t.afterSwitch, offeredSession: t.offeredSession, clientHello: t.hello?.summary,
                listenerKey: t.listenerKey, resumed: t.serverHello?.resumed, tls13: tls13,
                ticketIssued: tls13 == false ? t.serverLog.handshakeTypes.contains(4) : nil,
                clientRecords: t.clientLog.description, serverRecords: t.serverLog.description)
        }
    }

    func close() {
        for l in listeners { l.cancel() }
        listeners.removeAll()
        for t in taps { end(t) }
    }

    func accept(_ client: NWConnection) {
        let t = Tap(index: taps.count + 1, client: client)
        taps.append(t)
        client.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.end(t) }
        }
        client.start(queue: queue)
        readClientHello(t)
    }

    private func readClientHello(_ t: Tap) {
        t.client.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, !t.ended else { return }
            if let data { t.fromClient += data }
            switch TLSWire.clientHello(t.fromClient) {
            case .found(let hello):
                t.hello = hello
                self.route(t, offersSession: hello.offersSession(issuedSessionIDs: self.issuedSessionIDs))
            case .unreadable:
                self.route(t, offersSession: nil)
            case .incomplete:
                if isComplete || error != nil { self.end(t) } else { self.readClientHello(t) }
            }
        }
    }

    private func route(_ t: Tap, offersSession: Bool?) {
        let target = !switched || offersSession == true ? first : next
        t.routed = true
        t.afterSwitch = switched
        t.offeredSession = offersSession
        t.listenerKey = target.key.spkiSHA256
        let listener = NWConnection(host: "127.0.0.1", port: target.port, using: NWParameters(tls: nil, tcp: NWProtocolTCP.Options()))
        t.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.end(t) }
        }
        listener.start(queue: queue)
        listener.send(content: Data(t.fromClient), completion: .contentProcessed { _ in })
        t.clientLog.feed(t.fromClient)
        t.fromClient = []
        toListener(t)
        toClient(t)
    }

    private func toListener(_ t: Tap) {
        t.client.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, !t.ended else { return }
            if let data, !data.isEmpty {
                t.clientLog.feed([UInt8](data))
                t.listener?.send(content: data, completion: .contentProcessed { _ in })
            }
            if isComplete || error != nil { self.end(t) } else { self.toListener(t) }
        }
    }

    private func toClient(_ t: Tap) {
        t.listener?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, !t.ended else { return }
            if let data, !data.isEmpty {
                t.serverLog.feed([UInt8](data))
                if !t.serverHelloRead {
                    t.fromServer += data
                    switch TLSWire.serverHello(t.fromServer) {
                    case .found(let hello):
                        t.serverHello = hello
                        t.serverHelloRead = true
                        t.fromServer = []
                        if !hello.tls13 && !hello.resumed && !hello.sessionID.isEmpty && t.listenerKey == self.first.key.spkiSHA256 {
                            self.issuedSessionIDs.insert(hello.sessionID)
                        }
                    case .unreadable:
                        t.serverHelloRead = true
                        t.fromServer = []
                    case .incomplete:
                        break
                    }
                }
                t.client.send(content: data, completion: .contentProcessed { _ in })
            }
            if isComplete || error != nil {
                t.client.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
                    self?.end(t)
                })
            } else {
                self.toClient(t)
            }
        }
    }

    private func end(_ t: Tap) {
        guard !t.ended else { return }
        t.ended = true
        t.client.cancel()
        t.listener?.cancel()
    }
}
#endif

/// Reads the plaintext parts of a handshake to tell a resumed session from a full one.
enum TLSWire {
    static let serverName: UInt16 = 0
    static let sessionTicket: UInt16 = 35
    static let preSharedKey: UInt16 = 41
    static let supportedVersions: UInt16 = 43

    static let helloRetryRandom: [UInt8] = [
        0xCF, 0x21, 0xAD, 0x74, 0xE5, 0x9A, 0x61, 0x11, 0xBE, 0x1D, 0x8C, 0x02, 0x1E, 0x65, 0xB8, 0x91,
        0xC2, 0xA2, 0x11, 0x16, 0x7A, 0xBB, 0x8C, 0x5E, 0x07, 0x9E, 0x09, 0xE2, 0xC8, 0xA8, 0x33, 0x9C,
    ]

    struct ClientHelloInfo: Equatable, Sendable {
        var extensionTypes: [UInt16]
        var sessionID: [UInt8]
        var ticketLength: Int?
        var offersTLS13: Bool

        var offersPreSharedKey: Bool { extensionTypes.contains(TLSWire.preSharedKey) }

        func offersSession(issuedSessionIDs: Set<[UInt8]>) -> Bool {
            offersPreSharedKey || (ticketLength ?? 0) > 0 || (!sessionID.isEmpty && issuedSessionIDs.contains(sessionID))
        }

        var summary: String {
            "extensions \(extensionTypes), session ID \(sessionID.count) bytes, ticket "
                + (ticketLength.map { "\($0) bytes" } ?? "absent") + (offersTLS13 ? ", offers TLS 1.3" : ", TLS 1.2 at most")
        }
    }

    enum ClientHello: Equatable {
        case incomplete
        case unreadable
        case found(ClientHelloInfo)
    }

    struct ServerHelloInfo: Equatable, Sendable {
        var tls13: Bool
        var resumed: Bool
        var sessionID: [UInt8]
    }

    enum ServerHello: Equatable {
        case incomplete
        case unreadable
        case found(ServerHelloInfo)
    }

    static func clientHello(_ bytes: [UInt8]) -> ClientHello {
        let (messages, stopped) = handshakeMessages(bytes)
        guard let first = messages.first else { return stopped ? .unreadable : .incomplete }
        guard first.type == 1, let hello = parseHello(first.body, serverHello: false) else { return .unreadable }
        let versions = hello.extensions.first { $0.type == supportedVersions }?.data ?? []
        let offersTLS13 = stride(from: 1, to: versions.count - 1, by: 2).contains { versions[$0] == 3 && versions[$0 + 1] == 4 }
        return .found(ClientHelloInfo(
            extensionTypes: hello.extensions.map(\.type), sessionID: hello.sessionID,
            ticketLength: hello.extensions.first { $0.type == sessionTicket }?.data.count, offersTLS13: offersTLS13))
    }

    static func serverHello(_ bytes: [UInt8]) -> ServerHello {
        let (messages, stopped) = handshakeMessages(bytes)
        for (n, message) in messages.enumerated() {
            guard message.type == 2, let hello = parseHello(message.body, serverHello: true) else { return .unreadable }
            if Array(message.body[2..<34]) == helloRetryRandom { continue }
            let version = hello.extensions.first { $0.type == supportedVersions }?.data
            if version == [3, 4] {
                return .found(ServerHelloInfo(tls13: true, resumed: hello.extensions.contains { $0.type == preSharedKey }, sessionID: hello.sessionID))
            }
            if n + 1 < messages.count, messages[n + 1].changeCipherSpecsBefore == message.changeCipherSpecsBefore {
                return .found(ServerHelloInfo(tls13: false, resumed: messages[n + 1].type != 11, sessionID: hello.sessionID))
            }
            if changeCipherSpecs(bytes) > message.changeCipherSpecsBefore {
                return .found(ServerHelloInfo(tls13: false, resumed: true, sessionID: hello.sessionID))
            }
            return stopped ? .unreadable : .incomplete
        }
        return stopped ? .unreadable : .incomplete
    }

    private static func handshakeMessages(_ bytes: [UInt8]) -> (messages: [(type: UInt8, body: [UInt8], changeCipherSpecsBefore: Int)], stopped: Bool) {
        var handshake: [UInt8] = []
        var starts: [(offset: Int, changeCipherSpecs: Int)] = []
        var stopped = false
        var changeCipherSpecs = 0
        var i = 0
        while i < bytes.count {
            let type = bytes[i]
            guard type == 22 || type == 20 else {
                stopped = true
                break
            }
            guard i + 5 <= bytes.count else { break }
            let length = Int(bytes[i + 3]) << 8 | Int(bytes[i + 4])
            guard i + 5 + length <= bytes.count else { break }
            if type == 22 {
                starts.append((handshake.count, changeCipherSpecs))
                handshake += bytes[(i + 5)..<(i + 5 + length)]
            } else {
                changeCipherSpecs += 1
            }
            i += 5 + length
        }
        var messages: [(type: UInt8, body: [UInt8], changeCipherSpecsBefore: Int)] = []
        var j = 0
        while j + 4 <= handshake.count {
            let length = Int(handshake[j + 1]) << 16 | Int(handshake[j + 2]) << 8 | Int(handshake[j + 3])
            guard j + 4 + length <= handshake.count else { break }
            let before = starts.last { $0.offset <= j }?.changeCipherSpecs ?? 0
            messages.append((handshake[j], Array(handshake[(j + 4)..<(j + 4 + length)]), before))
            j += 4 + length
        }
        return (messages, stopped)
    }

    private static func changeCipherSpecs(_ bytes: [UInt8]) -> Int {
        var count = 0
        var i = 0
        while i + 5 <= bytes.count, bytes[i] == 22 || bytes[i] == 20 {
            let length = Int(bytes[i + 3]) << 8 | Int(bytes[i + 4])
            guard i + 5 + length <= bytes.count else { break }
            if bytes[i] == 20 { count += 1 }
            i += 5 + length
        }
        return count
    }

    private static func parseHello(_ body: [UInt8], serverHello: Bool) -> (sessionID: [UInt8], extensions: [(type: UInt16, data: [UInt8])])? {
        func u16(_ at: Int) -> Int? { at + 2 <= body.count ? Int(body[at]) << 8 | Int(body[at + 1]) : nil }
        var i = 2 + 32
        guard i < body.count else { return nil }
        let idLength = Int(body[i])
        guard i + 1 + idLength <= body.count else { return nil }
        let sessionID = Array(body[(i + 1)..<(i + 1 + idLength)])
        i += 1 + idLength
        if serverHello {
            i += 2 + 1
        } else {
            guard let suites = u16(i) else { return nil }
            i += 2 + suites
            guard i < body.count else { return nil }
            i += 1 + Int(body[i])
        }
        if i == body.count { return (sessionID, []) }
        guard let total = u16(i) else { return nil }
        i += 2
        let end = i + total
        guard end <= body.count else { return nil }
        var extensions: [(type: UInt16, data: [UInt8])] = []
        while i < end {
            guard i + 4 <= end, let type = u16(i), let length = u16(i + 2), i + 4 + length <= end else { return nil }
            extensions.append((UInt16(type), Array(body[(i + 4)..<(i + 4 + length)])))
            i += 4 + length
        }
        return (sessionID, extensions)
    }

    struct RecordLog: Sendable {
        private(set) var entries: [String] = []
        private(set) var handshakeTypes: [UInt8] = []
        private var pending: [UInt8] = []
        private var handshake: [UInt8] = []
        private var afterChangeCipherSpec = false
        private var dropped = 0
        let limit: Int

        init(limit: Int = 24) { self.limit = limit }

        var description: String { (entries + (dropped > 0 ? ["+\(dropped) more"] : [])).joined(separator: " ") }

        mutating func feed(_ bytes: [UInt8]) {
            pending += bytes
            var i = 0
            while i + 5 <= pending.count {
                let type = pending[i]
                let length = Int(pending[i + 3]) << 8 | Int(pending[i + 4])
                guard i + 5 + length <= pending.count else { break }
                var entry = "\(type):\(length)"
                if type == 22 && !afterChangeCipherSpec {
                    handshake += pending[(i + 5)..<(i + 5 + length)]
                    var types: [UInt8] = []
                    while handshake.count >= 4 {
                        let n = Int(handshake[1]) << 16 | Int(handshake[2]) << 8 | Int(handshake[3])
                        guard handshake.count >= 4 + n else { break }
                        types.append(handshake[0])
                        handshake.removeFirst(4 + n)
                    }
                    handshakeTypes += types
                    entry += "[\(types.map(String.init).joined(separator: ","))]"
                } else if type == 22 {
                    entry += "*"
                }
                if type == 20 { afterChangeCipherSpec = true }
                if entries.count < limit { entries.append(entry) } else { dropped += 1 }
                i += 5 + length
            }
            pending.removeFirst(i)
            if pending.count > 1 << 18 { pending.removeAll() }
        }
    }
}
