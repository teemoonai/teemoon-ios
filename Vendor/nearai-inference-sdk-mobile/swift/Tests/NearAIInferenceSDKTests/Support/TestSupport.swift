import Foundation
import NearAIInferenceSDKTestSupport
import NearAIVerifier
import Synchronization
import Testing

@testable import NearAIInferenceSDK

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum Repo {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static func bytes(_ path: String) -> [UInt8] {
        do {
            return [UInt8](try Data(contentsOf: root.appendingPathComponent(path)))
        } catch {
            fatalError("missing fixture \(path): \(error)")
        }
    }

    static func text(_ path: String) -> String {
        String(decoding: bytes(path), as: UTF8.self)
    }
}

func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
    bytes.map { String(format: "%02x", $0) }.joined()
}

final class FixedEntropy: Entropy {
    private let stream: [UInt8]
    private let position = Mutex(0)
    init(_ stream: [UInt8]) { self.stream = stream }
    var used: Int { position.withLock { $0 } }

    func bytes(_ count: Int) -> [UInt8] {
        position.withLock { at in
            precondition(at + count <= stream.count, "the fixed entropy ran out")
            defer { at += count }
            return Array(stream[at..<(at + count)])
        }
    }
}

struct ClosureEntropy: Entropy {
    let draw: @Sendable (Int) -> [UInt8]
    func bytes(_ count: Int) -> [UInt8] { draw(count) }
}

struct ClockAt: SDKClock {
    let seconds: Int64
    func now() -> Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }
    func monotonic() -> ContinuousClock.Instant { ContinuousClock.now }
    func sleep(for duration: Duration) async throws {}
}

@discardableResult
func expectCode(_ code: ErrorCode, _ comment: String = "", sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void) -> NearAIError? {
    do {
        try body()
        Issue.record("expected \(code.rawValue), nothing was thrown \(comment)", sourceLocation: sourceLocation)
    } catch let error as NearAIError {
        #expect(error.code == code, "\(comment)", sourceLocation: sourceLocation)
        return error
    } catch {
        Issue.record("expected \(code.rawValue), got \(error) \(comment)", sourceLocation: sourceLocation)
    }
    return nil
}

@discardableResult
func expectCodeAsync(_ code: ErrorCode, _ comment: String = "", sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void) async -> NearAIError? {
    do {
        try await body()
        Issue.record("expected \(code.rawValue), nothing was thrown \(comment)", sourceLocation: sourceLocation)
    } catch let error as NearAIError {
        #expect(error.code == code, "\(comment)", sourceLocation: sourceLocation)
        return error
    } catch {
        Issue.record("expected \(code.rawValue), got \(error) \(comment)", sourceLocation: sourceLocation)
    }
    return nil
}

func unhex(_ s: String) -> [UInt8] { s.isEmpty ? [] : Hex.decode(s)! }

func utf8(_ s: String) -> [UInt8] { Array(s.utf8) }

func text(_ b: [UInt8]) -> String { String(decoding: b, as: UTF8.self) }

func chatRequest(_ body: String, url: String = "https://example.test/v1/chat/completions", headers: HTTPHeaders = [:]) -> TransportRequest {
    try! TransportRequest(method: "POST", url: URL(string: url)!, headers: headers, body: Data(body.utf8), purpose: .inference)
}

func json(_ s: String) -> JSONObject { GoJSON.parseObject(Array(s.utf8))! }

func chunks(_ wire: [UInt8], _ size: Int) -> [[UInt8]] {
    if wire.isEmpty { return [] }
    let step = max(1, min(size, wire.count))
    return stride(from: 0, to: wire.count, by: step).map { Array(wire[$0..<min($0 + step, wire.count)]) }
}

func bodyStream(_ pieces: [[UInt8]]) -> HTTPBodyStream {
    AsyncThrowingStream { continuation in
        for p in pieces { continuation.yield(Data(p)) }
        continuation.finish()
    }
}

extension PreparedE2EEChatRequest {
    func decryptSSEAll(_ wire: [UInt8], chunk: Int = Int.max) async throws -> [UInt8] {
        var out: [UInt8] = []
        for try await piece in decryptSSE(bodyStream(chunks(wire, chunk))) { out += piece }
        return out
    }
}

enum PeakMemory {
    static var measured: Bool { ProcessInfo.processInfo.environment["NEARAI_MEASURE_MEMORY"] != nil }

    #if os(Linux)
    static func reset() { try? "5".write(toFile: "/proc/self/clear_refs", atomically: false, encoding: .utf8) }
    static func peak() -> Int {
        let status = (try? String(contentsOfFile: "/proc/self/status", encoding: .utf8)) ?? ""
        for line in status.split(separator: "\n") where line.hasPrefix("VmHWM:") {
            return (Int(line.split(separator: " ").dropFirst().first ?? "") ?? 0) * 1024
        }
        return 0
    }
    #else
    static func reset() {}
    static func peak() -> Int { 0 }
    #endif

    static func growth(_ name: String, _ body: () async throws -> Void) async rethrows -> Int {
        reset()
        let before = peak()
        try await body()
        let grew = peak() - before
        print("memory cost: \(name): peak resident memory grew by \(grew >> 20) MiB")
        return grew
    }
}

func fixture(_ path: String) -> Any { try! JSONSerialization.jsonObject(with: Data(Repo.bytes(path))) }

extension Dictionary where Key == String, Value == Any {
    func str(_ name: String) -> String { self[name] as! String }
    func hex(_ name: String) -> [UInt8] { unhex(self[name] as! String) }
    func obj(_ name: String) -> [String: Any] { self[name] as! [String: Any] }
    func list(_ name: String) -> [[String: Any]] { self[name] as! [[String: Any]] }
    func int(_ name: String) -> Int { (self[name] as! NSNumber).intValue }
    func bool(_ name: String) -> Bool { (self[name] as! NSNumber).boolValue }
}

func goFixture(_ path: String) -> JSONObject { GoJSON.parseObject(Repo.bytes(path))! }

extension JSONObject {
    func member(_ name: String) -> JSONObject { self[name]!.objectOrNil! }
    func members(_ name: String) -> [JSONObject] { self[name]!.arrayOrNil!.items.map { $0.objectOrNil! } }
}

enum ModelSide {
    static func key(_ algo: SigningAlgorithm, secretHex: String, publicHex: String) -> E2EEKey {
        let raw = unhex(secretHex)
        return algo == .ecdsa ? E2EEKey(algo: algo, public: publicHex, secret: raw) : E2EEKey(algo: algo, public: publicHex, secret: Ed25519.x25519Secret(seed: raw))
    }

    struct RequestFrame {
        let unixSeconds: UInt64
        let nonce: [UInt8]
        let inner: [UInt8]
    }

    static func decodeRequestFrame(_ frame: [UInt8]) throws -> RequestFrame {
        if frame.count < E2EEv4.requestHeaderLength || frame[0] != E2EEv4.frameVersion { throw e2eeDecryptionFailed() }
        var seconds: UInt64 = 0
        for i in 1...8 { seconds = seconds << 8 | UInt64(frame[i]) }
        var length = 0
        for i in 25...28 { length = length << 8 | Int(frame[i]) }
        if length == 0 || E2EEv4.requestHeaderLength + length > frame.count { throw e2eeDecryptionFailed() }
        let end = E2EEv4.requestHeaderLength + length
        if frame.count != E2EEv4.paddedFrameLen(end, minBlock: E2EEv4.requestMinPadBlock) { throw e2eeDecryptionFailed() }
        if frame[end...].contains(where: { $0 != 0 }) { throw e2eeDecryptionFailed() }
        return RequestFrame(unixSeconds: seconds, nonce: Array(frame[9..<25]), inner: Array(frame[E2EEv4.requestHeaderLength..<end]))
    }

    static func encodeResponseFrame(_ inner: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: E2EEv4.paddedFrameLen(E2EEv4.responseHeaderLength + inner.count, minBlock: E2EEv4.responseMinPadBlock))
        for i in 0..<4 { out[i] = UInt8(truncatingIfNeeded: inner.count >> (8 * (3 - i))) }
        out.replaceSubrange(4..<(4 + inner.count), with: inner)
        return out
    }

    static func sealFrame(
        _ frame: [UInt8], _ algo: SigningAlgorithm, reply: String, shared: [UInt8], requestNonce: [UInt8], salt: [UInt8],
        endpoint: String, outerStream: Bool, kind: UInt8, seq: UInt64, isFinal: Bool
    ) -> String {
        let key = try! E2EEv4.deriveResponseKey(sharedSecret: shared, responseSalt: salt, algo: algo, replyPublic: reply, requestNonce: requestNonce)
        let aad = try! E2EEv4.responseAAD(
            algo, replyPublic: reply, requestNonce: requestNonce, responseSalt: salt, endpointPath: endpoint, outerStream: outerStream,
            frameKind: kind, chunkSeq: seq, isFinal: isFinal)
        let aead = try! E2EECipher.symmetricAEAD(algo, key: key)
        let nonce = SystemEntropy().bytes(aead.nonceSize)
        return Hex.encode(salt + nonce + (try! aead.seal(nonce: nonce, plaintext: frame, aad: aad)))
    }

    static func seal(
        _ payload: String, _ algo: SigningAlgorithm, reply: String, shared: [UInt8], requestNonce: [UInt8], salt: [UInt8],
        endpoint: String, outerStream: Bool, kind: UInt8, seq: UInt64, isFinal: Bool
    ) -> String {
        sealFrame(
            encodeResponseFrame(GoJSON.encode(.object(json(payload)))), algo, reply: reply, shared: shared, requestNonce: requestNonce, salt: salt,
            endpoint: endpoint, outerStream: outerStream, kind: kind, seq: seq, isFinal: isFinal)
    }
}

extension VerifiedAttestation {
    static func forTest(signer: SigningIdentity, signingPublicKey: String? = nil, isGateway: Bool = false, instanceID: String = "") -> VerifiedAttestation {
        VerifiedAttestation(
            bootMeasurements: nil, report: AttestationReport(signer: signer), signer: signer, tcbStatus: .upToDate, advisoryIDs: [],
            deployment: MeasuredDeployment(
                composeManager: nil, composeManagerEvidence: .notProvided, appCompose: "",
                runtimeMeasurements: RuntimeMeasurements(snpLaunchMeasurement: nil, osImageHash: nil, composeHash: nil)),
            deploymentProvenance: .notChecked, gpuEvidence: nil, signingPublicKey: signingPublicKey, spkiFingerprint: nil, modelName: "",
            instanceID: instanceID, isGateway: isGateway)
    }
}

@Suite(.serialized) enum RealNetworkTests {}

extension CollateralLoader {
    func run<R: Sendable>(
        _ requests: [CollateralRequest], evictOn: @Sendable (any Error) -> Set<Int> = { _ in [] },
        verify: @Sendable ([Entry]) async throws -> R
    ) async throws -> R {
        do {
            return try await verifyWith(requests, evictOn: evictOn, verify: verify)
        } catch let failure as VerifyFailure {
            throw failure.underlying
        }
    }
}

enum Turin {
    static let detached = "verifier-fixtures/rs/src/dstack/fixtures/turin.scale"
    static let embedded = "test-fixtures/turin-with-chain.scale"
    static let milan = "test-fixtures/milan.scale"
    static let crl = Repo.bytes("verifier-fixtures/rs/src/dstack/fixtures/turin.crl")
    static let vcek = Repo.bytes("verifier-fixtures/rs/src/dstack/fixtures/turin-vcek.pem")
    static let chain = Repo.bytes("verifier-fixtures/rs/src/snp/turin-ask.der")
    static let now = Date(timeIntervalSince1970: 1_797_292_800)
    static let crlNextUpdate = Date(timeIntervalSince1970: 1_799_456_400)
    static let kds = "https://kdsintf.amd.com"
    static let limits = VerifierLimits(deadline: .seconds(600))
    static let detachedReport: (report: SNPReport, paths: SNPCollateralPaths) = read(detached)
    static let embeddedReport: (report: SNPReport, paths: SNPCollateralPaths) = read(embedded)

    private static func read(_ fixture: String) -> (report: SNPReport, paths: SNPCollateralPaths) {
        do {
            let verifier = try SNPTDXVerifier(limits: limits)
            let report = try verifier.prepare(attestation: hex(Repo.bytes(fixture))).snpReport!
            return (report, try verifier.snpCollateralPaths(report: report))
        } catch {
            fatalError("fixture \(fixture): \(error)")
        }
    }

    static var crlURL: String { kds + detachedReport.paths.crlPath }
    static var vcekURL: String { kds + detachedReport.paths.vcekPath! }
    static var chainURL: String { kds + detachedReport.paths.chainPath! }

    static func ok(_ url: String, _ body: [UInt8], times: Int = 1) -> FixtureTransport.Exchange {
        FixtureTransport.Exchange("GET", URL(string: url)!, Array(repeating: .response(status: 200, body: Data(body)), count: times))
    }
}

struct KDSWorld {
    let clock: FixedClock
    let caches: VerifiedCaches

    init(at start: Date = Turin.now) {
        clock = FixedClock(start: start)
        caches = VerifiedCaches(clock: clock)
    }

    func environment(_ transport: any HTTPTransport) -> SDKEnvironment {
        SDKEnvironment(transport: transport, clock: clock, caches: caches, verifierLimits: Turin.limits)
    }

    func verifier(_ transport: any HTTPTransport) -> AMDCPUVerifier {
        AMDCPUVerifier.default(environment: environment(transport))
    }

    func fetch(_ transport: any HTTPTransport, _ url: String = Turin.crlURL, verified: Bool = true) async throws -> [UInt8] {
        struct NotVerified: Error {}
        let env = environment(transport)
        let client = SNPCollateralClient(environment: env)
        let request = CollateralRequest(key: url) { try await client.download(URL(string: url)!, key: url, piece: "crl") }
        let loader = CollateralLoader(cache: caches.amdKDS)
        let got = Mutex<[UInt8]>([])
        do {
            _ = try await loader.run([request]) { entries in
                got.withLock { $0 = entries[0].value }
                if !verified { throw NotVerified() }
            }
        } catch is NotVerified {}
        return got.withLock { $0 }
    }
}

extension NearAIError {
    var couldNotCheck: Bool {
        if code == .quoteVerificationFailed { return details[NearAIError.verifierDetailKey] != nil }
        return code == .verifierEngineUnavailable || code == .quoteCollateralUnavailable || code == .gpuNRASRequestFailed
    }
}

func nearAIError(_ body: () async throws -> some Any, sourceLocation: SourceLocation = #_sourceLocation) async -> NearAIError? {
    do {
        _ = try await body()
        Issue.record("expected an error, got a result", sourceLocation: sourceLocation)
    } catch let error as NearAIError {
        return error
    } catch {
        Issue.record("expected a NearAIError, got \(error)", sourceLocation: sourceLocation)
    }
    return nil
}

func until(_ condition: @Sendable () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(600)
    while await !condition() {
        if ContinuousClock.now > deadline { throw CancellationError() }
        try await Task.sleep(for: .milliseconds(1))
    }
}

extension KDSWorld {
    static func shared(_ world: KDSWorld, clock: any SDKClock) -> SlowWorld { SlowWorld(world: world, clock: clock) }
}

struct SlowWorld {
    let world: KDSWorld
    let clock: any SDKClock

    func fetch(_ transport: any HTTPTransport, _ url: String, verified: Bool = true) async throws -> [UInt8] {
        struct NotVerified: Error {}
        let env = SDKEnvironment(transport: transport, clock: clock, caches: world.caches, verifierLimits: Turin.limits)
        let client = SNPCollateralClient(environment: env)
        let request = CollateralRequest(key: url) { try await client.download(URL(string: url)!, key: url, piece: "crl") }
        let loader = CollateralLoader(cache: world.caches.amdKDS)
        let got = Mutex<[UInt8]>([])
        do {
            _ = try await loader.run([request]) { entries in
                got.withLock { $0 = entries[0].value }
                if !verified { throw NotVerified() }
            }
        } catch is NotVerified {}
        return got.withLock { $0 }
    }
}

func writeCrossCheck(_ name: String, _ results: [[String: Any]]) throws {
    guard let out = ProcessInfo.processInfo.environment["CROSS_CHECK_HIGH_LEVEL_OUT"] else { return }
    let dir = URL(fileURLWithPath: out).appendingPathComponent("swift")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let data = try JSONSerialization.data(withJSONObject: ["name": name, "results": results], options: [.prettyPrinted, .sortedKeys])
    try data.write(to: dir.appendingPathComponent("\(name).json"))
}

func withoutDeclaredExtras(_ id: String, ours: [String], expected: [String], mayAlsoAsk: [String]) -> [String] {
    var missing = expected
    var kept: [String] = []
    var left: [String] = []
    for request in ours {
        if let at = missing.firstIndex(of: request) {
            missing.remove(at: at)
            kept.append(request)
        } else if mayAlsoAsk.contains(request) {
            left.append(request)
        } else {
            kept.append(request)
        }
    }
    if !left.isEmpty { print("cross-check, \(id): asked beside upstream's requests, as declared: \(left)") }
    return kept.sorted() == expected.sorted() ? expected : kept
}

func mayAlsoAsk(_ c: [String: Any]) -> [String] { c["may_also_ask"] as? [String] ?? [] }

func undeclared(_ id: String, unscripted: [TransportRequest], mayAlsoAsk: [String]) -> [String] {
    let asked = unscripted.map { "\($0.method) \($0.url.absoluteString)" }
    if !asked.isEmpty { print("cross-check, \(id): asked without a scripted reply: \(asked)") }
    return asked.filter { !mayAlsoAsk.contains($0) }
}

func canonicalJSON(_ value: Any) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
}

final class LockedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.withLock { stored } }
    func set(_ value: T) { lock.withLock { stored = value } }
}

func expectThrows(_ code: ErrorCode, sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void) async {
    do {
        try await body()
        Issue.record("expected \(code), and nothing was thrown", sourceLocation: sourceLocation)
    } catch let error as NearAIError {
        #expect(error.code == code, sourceLocation: sourceLocation)
    } catch {
        Issue.record("expected \(code), got \(error)", sourceLocation: sourceLocation)
    }
}

final class Counter: Sendable {
    private let count = Synchronization.Mutex(0)
    @discardableResult func increment() -> Int { count.withLock { $0 += 1; return $0 } }
    var value: Int { count.withLock { $0 } }
}

final class Recorder<T: Sendable>: Sendable {
    private let items = Synchronization.Mutex<[T]>([])
    @discardableResult func append(_ item: T) -> Int { items.withLock { $0.append(item); return $0.count } }
    var values: [T] { items.withLock { $0 } }
}
