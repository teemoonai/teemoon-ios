//
//  NearAIServices.swift
//  teemoon
//
//  near.ai's shared SDK for the life of the app (Packages/NearAITrust): one set of services, so NVIDIA's keys and every
//  document of Intel's and AMD's are shared, over the SDK's own transport (no redirect, no cookie, no cache, nothing that
//  names the user), with public documents kept in a folder left out of backups.
//

import Foundation
import NearAITrust

enum NearAI {
    /// In the host of a unit-test run nothing is asked and nothing is kept: no test reads another run's documents.
    static let services = HostedTestRun.isActive ? NearServices(transport: NearOffline(), folder: nil)
        : NearServices.live(folder: URL.applicationSupportDirectory, sigstore: sigstoreKeys)

    /// Sigstore's current keys, asked for only when a build proof is about to be checked (`ProvenanceService`), so never at launch and never for another provider.
    /// Public data, in a file of the app's own beside its others: out of backups, and gone with the app.
    static let sigstoreKeys = HostedTestRun.isActive ? nil : SigstoreKeys.live(file: keysFile(ProtectedFile(url: URL.applicationSupportDirectory.appending(path: "sigstore-root.json"))))

    static func keysFile(_ file: ProtectedFile) -> SigstoreKeys.File {
        SigstoreKeys.File(name: file.url.path, read: {
            switch file.read() {
            case .absent: nil
            case .data(let data): data
            case .unreadable: throw CocoaError(.fileReadNoPermission)
            }
        }, write: file.write)
    }

    /// Fetches and checks near.ai's reports. One for the app's life: it remembers the gateway verified within the hour, the
    /// only one the API key goes to.
    static let reports = NearReports(services: services, appTakes: GatewayOwnCheck.takes)

    /// What a sealed message goes out on, and the fetch of its reply's signature.
    static let wire = HostedTestRun.isActive ? NearWire(NearOffline()) : NearWire.live()
}
