import Foundation
internal import SigstoreBundleVerification

/// Keeps public data between launches. Nothing it returns is trusted without its signatures.
public protocol SigstoreRootStore: Sendable {
    /// Unique to this store in the process, such as its file's path.
    var name: String { get }
    func load() async throws -> Data?
    func save(_ state: Data) async throws
}

/// Asks Sigstore for its current keys at most once a week, when a build proof is about to be checked. Make one per process.
public final class SigstoreRootUpdates: Sendable {
    let keeper: TrustedRootKeeper

    public init(store: any SigstoreRootStore, transport: any HTTPTransport) {
        struct Kept: TrustedRootStore {
            let store: any SigstoreRootStore
            var name: String { store.name }
            func load() async throws -> Data? { try await store.load() }
            func save(_ state: Data) async throws { try await store.save(state) }
        }
        struct Connection: TrustedRootTransport {
            let download: SigstoreRootDownload
            func contents(of url: URL, limit: Int) async throws -> Data? { try await download.contents(of: url, limit: limit) }
        }
        keeper = TrustedRootKeeper(transport: Connection(download: SigstoreRootDownload(transport: transport)), store: Kept(store: store))
    }
}

/// Fetches one file from Sigstore's repository. No other host and no redirect is accepted.
public struct SigstoreRootDownload: Sendable {
    public static let host = "tuf-repo-cdn.sigstore.dev"
    static let headers: HTTPHeaders = ["User-Agent": "tuf", "Accept": "*/*", "Accept-Language": "*", "Accept-Encoding": "identity"]

    private let transport: any HTTPTransport

    public init(transport: any HTTPTransport) { self.transport = transport }

    public func contents(of url: URL, limit: Int) async throws -> Data? {
        guard url.absoluteString.hasPrefix("https://\(Self.host)/"), !url.absoluteString.contains(where: { "?#@\\".contains($0) }) else {
            throw NearAIError.detail(.apiInvalidInput, "field", "url")
        }
        let response = try await transport.send(try TransportRequest(method: "GET", url: url, headers: Self.headers, timeout: .seconds(15), maxResponseBytes: limit, purpose: .provenance))
        if response.status == 404 { return nil }
        guard response.status == 200 else {
            throw NearAIError(.apiHTTPStatus, details: ["status": .int(response.status)], isRetryable: response.status == 429 || response.status >= 500)
        }
        guard response.body.count <= limit else { throw NearAIError(.apiBodyTooLarge) }
        return response.body
    }
}

/// Which trusted root a build proof was checked under.
public enum SigstoreRootSource: String, Sendable, CaseIterable {
    case given
    case builtIn = "built_in"
    case updated
}
