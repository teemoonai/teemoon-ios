import Foundation
import NearAIInferenceSDK
import NearAIVerifier
import Synchronization

/// Intel's and AMD's documents, kept by the app between launches, under the SDK's transport.
///
/// The rule (the maintainer's call, 2026-12-22): a kept document is asked for again once it is an hour old (AMD's
/// certificates: thirty days); while its service can't be reached, doesn't answer in time or says 429, the kept copy stands
/// in, however old. "In time" is six seconds, once: then the service's other documents stand in at once for half a minute
/// (`quiet`). Nothing here decides whether a document is good: near.ai's module gets every one on every use and holds
/// it to its signature and its own end date at that moment.
///
/// Never write a document in `send`: only `checked` writes, after a check passed with it. Never clear anything when a check
/// begins: checks run at once and share documents.
final class KeptDocuments: NearAIInferenceSDK.HTTPTransport {
    enum Kind: Sendable {
        /// Intel's four documents and AMD's revocation list.
        case revocable
        /// AMD's certificates for one chip, and their chain.
        case certificate
        var askAgainAfter: TimeInterval { self == .revocable ? 3600 : 30 * 86_400 }
    }

    struct Kept: Sendable, Equatable {
        let headers: HTTPHeaders
        let body: Data
        let storedAt: Date
        func sameDocument(_ other: Kept) -> Bool { headers == other.headers && body == other.body }
    }

    /// The app's files. Untrusted: whatever is read from it is verified by the module before it counts.
    protocol Shelf: Sendable {
        func load(_ url: String) -> Kept?
        func save(_ url: String, _ kept: Kept)
        func remove(_ url: String)
    }

    /// `stoodIn`: the documents of this check that are, or may be, copies past their hour.
    struct Checked<T: Sendable>: Sendable {
        let value: T
        let stoodIn: Set<String>
    }

    private enum Came { case network, kept, stoodIn }

    /// What the SDK was last handed for one address. `documents`: how many different ones so far.
    private struct Handed {
        let kept: Kept, how: Came, at: Date, documents: Int, lastStoodIn: Date?, serial: Int
        /// A check that used it was refused, so no other check writes it.
        var refused = false
    }

    /// The service said "wait": until when, and how often in a row.
    private struct Hold { let until: Date, strikes: Int }

    /// How long a service may leave a request unanswered before the kept copy stands in. With no copy the SDK's own limit
    /// holds. A send waits 15 s for its key, and the reports and the modules need their share of that.
    static let patience: Duration = .seconds(6)
    /// Once a service left one request unanswered, its other documents that have a copy stand in at once for this long. The
    /// SDK asks for Intel's root list only after the others, and one check follows another: a wait for each held one check
    /// for 28 s (measured 2026-12-24). Never for a failure that came at once: the next try of a phone back online asks.
    static let quiet: Duration = .seconds(30)

    private struct State {
        var quietUntil: [Service: ContinuousClock.Instant] = [:]
        /// How many running checks use a document, and what arrived for one of them that no check has passed with yet.
        var inUse: [String: Int] = [:]
        var arrived: [String: Kept] = [:]
        var handed: [String: Handed] = [:]
        var holds: [String: Hold] = [:]
        var serial = 0
    }

    /// near.ai's verifiers remember a document for this long after a check passed with it, and then ask nobody.
    static let sdkMemory: TimeInterval = 30
    private let network: any NearAIInferenceSDK.HTTPTransport
    private let shelf: any Shelf
    private let now: @Sendable () -> Date
    private let patience: Duration
    private let state = Mutex(State())

    init(_ network: any NearAIInferenceSDK.HTTPTransport, shelf: any Shelf, patience: Duration = KeptDocuments.patience, now: @escaping @Sendable () -> Date) {
        self.network = network; self.shelf = shelf; self.patience = patience; self.now = now
    }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { try await network.stream(request) }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        guard request.method == "GET", let kind = Self.kind(of: request.url) else { return try await network.send(request) }
        let url = request.url.absoluteString, at = now()
        let wait = state.withLock { $0.holds[url] }.map { $0.until.timeIntervalSince(at) } ?? 0
        // A copy stored "in the future" is never used: the clock was set back, or somebody else wrote the file.
        guard let kept = shelf.load(url), kept.storedAt <= at else {
            // It came for another check that is still at its maths. The SDK joins requests only while one is out.
            if let came = state.withLock({ $0.arrived[url] }) { return hand(url, came, .network) }
            // Not asked before its time is over, copy or none: the SDK is told what the service said.
            if wait > 0 { return TransportResponse(status: 429, headers: ["Retry-After": "\(Int(wait.rounded(.up)))"]) }
            let answer = try await network.send(request)
            noteBusy(url, answer, at)
            // Another part of the same check may have got it while this one was refused. A new copy stands in for nothing.
            if answer.status == 429, let came = shelf.load(url) ?? state.withLock({ $0.arrived[url] }), came.storedAt <= now(),
               now().timeIntervalSince(came.storedAt) < kind.askAgainAfter { return hand(url, came, .kept) }
            return answered(url, at, answer)
        }
        if at.timeIntervalSince(kept.storedAt) < kind.askAgainAfter { return hand(url, kept, .kept) }
        if wait > 0 { return hand(url, kept, .stoodIn) }
        let service = Service(request.url), asked = ContinuousClock.now
        if let until = state.withLock({ $0.quietUntil[service] }), asked < until { return hand(url, kept, .stoodIn) }
        // The SDK gives a download up at the end of `request.timeout`: what stands in must be there before that.
        let limit = min(patience, request.timeout * 4 / 5)
        let answer: TransportResponse
        do {
            let network = network
            answer = try await NearReports.within(limit) { try await network.send(request) }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A caller that gave up is never answered with an old copy.
            try Task.checkCancellation()
            // An answer that can't be used (too long, a request that could not be built) is no outage.
            if let error = error as? NearAIError, error.code != .apiTransportFailed { throw error }
            let failed = ContinuousClock.now
            if failed - asked >= limit { state.withLock { $0.quietUntil[service] = failed + Self.quiet } }
            return hand(url, kept, .stoodIn)
        }
        noteBusy(url, answer, at)
        if answer.status == 429 { return hand(url, kept, .stoodIn) }
        // Any other answer is the service's: 403, 404 and 500 are no outage.
        return answered(url, at, answer)
    }

    /// The service's own wait, an hour at most; with none named 10 s, doubled for each 429 in a row up to two minutes.
    private func noteBusy(_ url: String, _ answer: TransportResponse, _ at: Date) {
        guard answer.status == 429 else { state.withLock { $0.holds[url] = nil }; return }
        let named = NearRetryAfter.read(milliseconds: answer.headers["Retry-After-Ms"], header: answer.headers["Retry-After"], now: at)
        state.withLock {
            let strikes = ($0.holds[url]?.strikes ?? 0) + 1
            let seconds = named.map { min(Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18, 3600) } ?? Double(min(10 << min(strikes - 1, 4), 120))
            $0.holds[url] = Hold(until: at.addingTimeInterval(seconds), strikes: strikes)
        }
    }

    private func answered(_ url: String, _ at: Date, _ answer: TransportResponse) -> TransportResponse {
        guard answer.status == 200 else { return answer }
        let chain = answer.headers.filter { $0.name.lowercased().hasSuffix("-issuer-chain") }.map { ($0.name, $0.value) }
        let kept = Kept(headers: HTTPHeaders(chain), body: answer.body, storedAt: at)
        state.withLock { if $0.inUse[url] != nil { $0.arrived[url] = kept } }
        record(url, kept, .network)
        return answer
    }

    private func hand(_ url: String, _ kept: Kept, _ how: Came) -> TransportResponse {
        record(url, kept, how)
        return TransportResponse(status: 200, headers: kept.headers, body: kept.body)
    }

    private func record(_ url: String, _ kept: Kept, _ how: Came) {
        let at = now()
        state.withLock {
            let before = $0.handed[url]
            $0.serial += 1
            $0.handed[url] = Handed(kept: kept, how: how, at: at, documents: (before?.documents ?? 0) + (before?.kept.sameDocument(kept) == true ? 0 : 1),
                                    lastStoodIn: how == .stoodIn ? at : before?.lastStoodIn, serial: $0.serial)
        }
    }

    /// One check whose documents are `urls`, read off the evidence before anything is asked. Passed: what arrived for it is
    /// written. Refused with a kept copy in play: the copies are removed and the check runs once more, which asks the
    /// services. A refusal of the evidence alone removes nothing and asks nobody (`mayBeTheDocuments`).
    func checked<T: Sendable>(_ urls: Set<String>, _ verify: @Sendable () async throws -> T) async throws -> Checked<T> {
        state.withLock { s in for url in urls { s.inUse[url, default: 0] += 1 } }
        defer {
            state.withLock { s in
                for url in urls {
                    s.inUse[url] = s.inUse[url].flatMap { $0 > 1 ? $0 - 1 : nil }
                    if s.inUse[url] == nil { s.arrived[url] = nil }
                }
            }
        }
        do { return try await tried(urls, verify) } catch {
            // Whatever failed, nobody is handed what it failed with.
            state.withLock { s in for url in urls { s.arrived[url] = nil } }
            throw error
        }
    }

    private func tried<T: Sendable>(_ urls: Set<String>, _ verify: @Sendable () async throws -> T) async throws -> Checked<T> {
        let before = snapshot(urls)
        do {
            return passed(urls, before, try await verify())
        } catch let error as NearAIError where Self.mayBeTheDocuments(error) {
            let used = snapshot(urls).filter { url, last in inPlay(last, before[url]) }
            state.withLock { s in for (url, last) in used where last.how == .network && s.handed[url]?.serial == last.serial { s.handed[url]?.refused = true } }
            let copies = used.filter { $0.value.how != .network }
            if copies.isEmpty { throw error }
            // Only the copy that was refused: another check may have fetched a new one meanwhile.
            for (url, last) in copies where shelf.load(url)?.storedAt == last.kept.storedAt { shelf.remove(url) }
            state.withLock { s in for url in used.keys { s.arrived[url] = nil } }
        } catch let error as NearAIError where Self.busy(error) && holds(urls) {
            // Refused here, and another check stored it meanwhile: this one is made once more, with what is held.
        }
        let again = snapshot(urls)
        return passed(urls, again, try await verify())
    }

    /// Every one of `urls` is held now: a check with them asks nobody for a document it lacks.
    func holds(_ urls: Set<String>) -> Bool {
        let at = now()
        return !urls.isEmpty && urls.allSatisfy { shelf.load($0).map { $0.storedAt <= at } ?? false }
    }

    /// The service said "wait" for a document. Nothing was decided about the evidence.
    static func busy(_ error: NearAIError) -> Bool { error.code == .quoteCollateralUnavailable && error.text("reason") == "busy" }

    private func snapshot(_ urls: Set<String>) -> [String: Handed] { state.withLock { $0.handed.filter { urls.contains($0.key) } } }

    /// Whether what was handed out last may be what this check used: handed out during it, or within the SDK's memory before.
    private func inPlay(_ last: Handed, _ before: Handed?) -> Bool { last.serial != before?.serial || now().timeIntervalSince(last.at) < Self.sdkMemory }

    private func passed<T>(_ urls: Set<String>, _ before: [String: Handed], _ value: T) -> Checked<T> {
        let last = snapshot(urls), at = now()
        for (url, it) in last where it.how == .network && !it.refused {
            // Two different documents during one check: it can't say which it passed with, so it writes neither.
            if it.documents - (before[url]?.documents ?? 0) <= 1, shelf.load(url)?.storedAt != it.kept.storedAt { shelf.save(url, it.kept) }
        }
        return Checked(value: value, stoodIn: Set(last.filter { url, it in
            it.lastStoodIn != nil && (it.lastStoodIn != before[url]?.lastStoodIn || it.how == .stoodIn && at.timeIntervalSince(it.at) < Self.sdkMemory)
        }.keys))
    }

    // MARK: Which documents

    /// Intel's two hosts are one service.
    private enum Service: Hashable {
        case intel, amd
        init(_ url: URL) { self = url.host == NearAIHosts.amdKDS.host ? .amd : .intel }
    }

    /// The requests that are for a document; any other goes through untouched.
    static func kind(of url: URL) -> Kind? {
        guard url.scheme == "https" else { return nil }
        switch url.host {
        case NearAIHosts.intelPCS.host, NearAIHosts.intelCertificates.host: return .revocable
        case NearAIHosts.amdKDS.host: return url.path.hasSuffix("/crl") ? .revocable : .certificate
        default: return nil
        }
    }

    /// What Intel is asked for one TDX quote that carries its own chain.
    static func ofIntel(fmspc: String, ca: String) -> Set<String> {
        let pcs = NearAIHosts.intelPCS.absoluteString
        return ["\(pcs)/sgx/certification/v4/pckcrl?ca=\(ca)&encoding=der", "\(pcs)/tdx/certification/v4/tcb?fmspc=\(fmspc.uppercased())",
                "\(pcs)/tdx/certification/v4/qe/identity?update=standard", "\(NearAIHosts.intelCertificates.absoluteString)/IntelSGXRootCA.der"]
    }

    static func ofAMD(_ paths: SNPCollateralPaths) -> Set<String> {
        Set([paths.crlPath, paths.vcekPath, paths.chainPath].compactMap { $0.map { NearAIHosts.amdKDS.absoluteString + $0 } })
    }

    // MARK: Whose fault a refusal is

    /// Whether the kept documents may be at fault, so that asking again could change the answer: the SDK's own rule for its
    /// store. Never yes for a refusal of the evidence alone: whoever shows the app one bad report would empty its files.
    /// Words it doesn't know: yes, because the files are untrusted. A document nobody could read, or one that is too long, never reached
    /// the module: the SDK says "unavailable" and names the piece. With no piece named it is the quote's own fields.
    static func mayBeTheDocuments(_ error: NearAIError) -> Bool {
        if error.code == .quoteCollateralUnavailable {
            return error.text("reason") == "body_too_large" || error.text("reason") == "invalid" && error.text("collateral") != nil
        }
        guard error.code == .quoteVerificationFailed, let cause = error.cause as? VerifierError else { return false }
        switch cause {
        case .inputTooLarge, .check, .invalidInput: return true
        case .rejected(let words):
            return error.rejectionCode != .reportSignatureInvalid && !ofTheQuoteAlone.contains { words == $0 || words.hasPrefix($0 + ": ") }
        default: return false
        }
    }

    /// The module's words for a quote no document can save. For quotes that carry their own chain, the only ones checked here.
    /// NearKeptTests holds each to the text of the module that ships.
    static let ofTheQuoteAlone = [
        "Failed to decode quote", "Unsupported DCAP quote version", "Unknown QE vendor ID", "Unsupported TEE type",
        "SGX TEE quote must have version 3", "TDX TEE quote must have version 4 or 5", "Unsupported DCAP attestation key type",
        "Invalid QE auth data length", "QE report hash mismatch", "ISV enclave report signature is invalid",
        "Debug mode is enabled", "TD profiling is enabled", "Reserved bits in TD attributes are set", "TD migration is enabled",
        "SERVTD_EXT is enabled", "SEPT_VE_DISABLE is not enabled", "Invalid MR service TD",
        "Signature is invalid for qe_report in quote", "Failed to decode QE report",
    ]
}

/// The shelf when there is no folder: this launch's memory.
final class KeptInMemory: KeptDocuments.Shelf {
    private let all = Mutex<[String: KeptDocuments.Kept]>([:])
    func load(_ url: String) -> KeptDocuments.Kept? { all.withLock { $0[url] } }
    func save(_ url: String, _ kept: KeptDocuments.Kept) { all.withLock { $0[url] = kept } }
    func remove(_ url: String) { all.withLock { $0[url] = nil } }
}

/// One file per address, its SHA-256 as the name. A write that fails costs a download, nothing else.
struct KeptInFolder: KeptDocuments.Shelf {
    let folder: URL
    static let maxBytes = 16 << 20

    private struct File: Codable {
        struct Header: Codable { let name: String, value: String }
        let url: String, storedAt: Double, headers: [Header], body: Data
    }

    private func file(_ url: String) -> URL { folder.appendingPathComponent(lowerHex(sha256(Data(url.utf8)))) }

    func load(_ url: String) -> KeptDocuments.Kept? {
        let path = file(url)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path.path))?[.size] as? NSNumber, size.intValue <= Self.maxBytes,
              let data = try? Data(contentsOf: path), let read = try? PropertyListDecoder().decode(File.self, from: data), read.url == url else { return nil }
        return KeptDocuments.Kept(headers: HTTPHeaders(read.headers.map { ($0.name, $0.value) }), body: read.body, storedAt: Date(timeIntervalSinceReferenceDate: read.storedAt))
    }

    func save(_ url: String, _ kept: KeptDocuments.Kept) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let file = File(url: url, storedAt: kept.storedAt.timeIntervalSinceReferenceDate, headers: kept.headers.map { .init(name: $0.name, value: $0.value) }, body: kept.body)
        guard let data = try? encoder.encode(file), data.count <= Self.maxBytes else { return }
        // Atomic: a temporary file, renamed.
        try? data.write(to: self.file(url), options: .atomic)
    }

    func remove(_ url: String) { try? FileManager.default.removeItem(at: file(url)) }
}
