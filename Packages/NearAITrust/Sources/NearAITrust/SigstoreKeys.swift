import Foundation
import NearAIInferenceSDK
internal import SigstoreBundleVerification

/// Sigstore's current keys for the checks of build proofs (the maintainer allowed the fetch, 2026-12-24). Make one, over a file of the app's own, and keep it for
/// the life of the process: it is the only thing here that contacts Sigstore, at `SigstoreRootDownload.host` alone.
///
/// It does nothing until a proof is about to be checked (`BuildProof.check`). When to ask, how long a check waits, which root counts and what is refused is the
/// SDK's to say: once a week after a success, once a day while it fails, and never more than eight seconds of a check.
public final class SigstoreKeys: Sendable {
    /// Where the keys are kept between launches: one value, public data, nothing in it believed. `name` is the file's path: whatever keeps the same file asks as one.
    public struct File: SigstoreRootStore {
        public let name: String
        private let read: @Sendable () throws -> Data?, write: @Sendable (Data) throws -> Void
        /// `read`: nil when there is no file, thrown when it can't be read now, as while the phone is locked.
        public init(name: String, read: @escaping @Sendable () throws -> Data?, write: @escaping @Sendable (Data) throws -> Void) {
            (self.name, self.read, self.write) = (name, read, write)
        }
        public func load() async throws -> Data? { try read() }
        public func save(_ state: Data) async throws { try write(state) }
    }

    /// For the SDK's own checks of images (`SDKEnvironment.sigstoreRootUpdates`). The app asks for none today.
    let updates: SigstoreRootUpdates
    /// For `BuildProof`, over the same file and name.
    let keeper: TrustedRootKeeper

    public init(file: File, transport: any NearAIInferenceSDK.HTTPTransport) {
        struct Kept: TrustedRootStore {
            let file: File
            var name: String { file.name }
            func load() async throws -> Data? { try await file.load() }
            func save(_ state: Data) async throws { try await file.save(state) }
        }
        struct Connection: TrustedRootTransport {
            let download: SigstoreRootDownload
            func contents(of url: URL, limit: Int) async throws -> Data? { try await download.contents(of: url, limit: limit) }
        }
        updates = SigstoreRootUpdates(store: file, transport: transport)
        keeper = TrustedRootKeeper(transport: Connection(download: SigstoreRootDownload(transport: transport)), store: Kept(file: file))
    }

    /// Over the SDK's own connection: no cookie, no cache, no redirect, and no header that names the app, the device or a user.
    public static func live(file: File) -> SigstoreKeys { SigstoreKeys(file: file, transport: NearKeyGuard(URLSessionTransport())) }
}
