//
//  SigstoreKeysWiringTests.swift
//  teemoonTests
//
//  Sigstore's current keys in the app (the maintainer allowed the fetch, 2026-12-24): asked for with a build proof in hand and never else, no part of
//  the check or of a send, and one quiet line in the expert view when newer ones couldn't be had. The package's half is SigstoreKeysTests (NearAITrust).
//

import Foundation
@testable import NearAIInferenceSDK
import NearAITrust
import SwiftData
import Synchronization
import Testing
@testable import teemoon

/// GitHub's build attestations: the recorded one, or what the test says.
private final class BuildProofHost: URLProtocol {
    static let answer = Mutex<(status: Int, body: Data)>((404, Data()))
    static let asked = Mutex(0)
    static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BuildProofHost.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.asked.withLock { $0 += 1 }
        let (status, body) = Self.answer.withLock { $0 }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// A Sigstore that takes the connection and never answers.
private final class SilentSigstore: NearAIInferenceSDK.HTTPTransport {
    let asked = Mutex<[URL]>([])
    func send(_ request: TransportRequest) async throws -> TransportResponse {
        asked.withLock { $0.append(request.url) }
        try await Task.sleep(for: .seconds(3600))
        throw URLError(.timedOut)
    }
    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw URLError(.unsupportedURL) }
    var keys: SigstoreKeys { SigstoreKeys(file: .init(name: UUID().uuidString, read: { nil }, write: { _ in }), transport: self) }
}

/// A Sigstore nobody can reach.
private final class DeadSigstore: NearAIInferenceSDK.HTTPTransport {
    let asked = Mutex(0)
    func send(_ request: TransportRequest) async throws -> TransportResponse {
        asked.withLock { $0 += 1 }
        throw URLError(.notConnectedToInternet)
    }
    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw URLError(.unsupportedURL) }
    var keys: SigstoreKeys { SigstoreKeys(file: .init(name: UUID().uuidString, read: { nil }, write: { _ in }), transport: self) }
}

@Suite("Sigstore's current keys", .serialized)
@MainActor struct SigstoreKeysWiringTests {
    private static func defaults() -> UserDefaults { UserDefaults(suiteName: "sigstore-keys-\(UUID().uuidString)")! }
    private static func folder() -> KeptRecipes {
        KeptRecipes(folder: FileManager.default.temporaryDirectory.appending(path: "build-proofs-\(UUID().uuidString)", directoryHint: .isDirectory), most: ProvenanceService.mostVerified)
    }

    /// protects: Sigstore takes the connection and never answers: the check is over and a message leaves while the build proofs still wait. No send rule and no
    /// part of the check reads them.
    @Test func aSilentSigstoreHoldsNeitherTheCheckNorAMessage() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in try await Self.silence() }
    }
    private static func silence() async throws {
        let proof = try TestFixture.data("nearai_cloudapi_attestation.json")
        BuildProofHost.answer.withLock { $0 = (200, proof) }
        let silent = SilentSigstore()
        var provider = Provider.nearAI
        provider.model = AttestationRecord.preview.model ?? provider.model
        provider.requiresAPIKey = false
        let store = ProviderStore(inMemory: true)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let session = ConfidentialSession(providers: store, provenanceService: ProvenanceService(session: BuildProofHost.session, defaults: defaults(), sigstoreKeys: silent.keys))
        session.attestationTask?.cancel()
        #expect(silent.asked.withLock { $0.isEmpty }, "asked without a proof")
        session.attestation = .preview
        // The images are this record's, checked beside the session's own: one, since the stub has one proof (the preview's gateway file names others).
        let images = AttestationRecord(
            composeHash: "", mrtd: "", osImageHash: "", intelQuote: "", composeManifest: nil, gpuArch: nil, gpuNodeComposeHash: nil,
            gpuNodeComposeManifest: "services:\n  a:\n    image: nearaidev/cloud-api@sha256:\(ImageProvenanceTests.fixtureDigest)\n",
            modelFileHash: nil, signingAddress: nil, gpuSigningAddress: nil, modelEd25519PubKey: nil, quoteVerification: nil, gpuQuoteVerification: nil,
            modelQuoteVerification: nil, fetchedAt: Date(), providerID: provider.id)
        session.lastRequestUsedE2EE = true
        let ok = DCAPVerification.verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")
        var dcap = RecordDCAPVerification()
        dcap.gateway = ok; dcap.model = ok
        session.dcapVerification = dcap
        session.gpuAttestation = .verified
        session.trustScope = TrustScope(binding: .bound, boot: .matches)
        session.tlsAttestation = .verified
        session.verifyImageProvenance(for: images)
        #expect(try await EnclaveListAskTests.until { silent.asked.withLock { $0.count == 1 } }, "precondition: a proof is in hand and Sigstore is asked")

        #expect(!session.provenanceSettled && session.imageProvenance == nil, "precondition: the proofs wait")
        #expect(!session.sendPending && session.sendPolicy == .allow && session.checkedClean && session.attestationState == .ok, "the check waits for Sigstore")
        let container = try TestStore.inMemory()
        let llm = ChatGeneration(), vm = ChatViewModel()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: SentBeforeConfirmedWiringTests.SealedAnswer(), priorMessages: prior, events: events)
        }
        vm.makeTitleTransport = { _, _, _ in nil }
        vm.prompt = "hello"
        var thread: ChatThread?
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(), providers: store, session: session, llm: llm)
        for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(thread?.sortedMessages.last { $0.role == .assistant }?.content == "sealed answer" && vm.raisedAsks.isEmpty)
        #expect(!session.provenanceSettled, "the message waited for the proofs")

        // Its own answer comes too, in the SDK's eight seconds, under the root the app carries, and says nothing of older keys: none are known to be behind.
        #expect(try await EnclaveListAskTests.until(15) { session.provenanceSettled })
        guard case .allVerified(let checked, _)? = session.imageProvenance else { Issue.record("\(String(describing: session.imageProvenance))"); return }
        #expect(checked.map(\.usedOlderKeys) == [false])
        #expect(silent.asked.withLock { $0.allSatisfy { $0.host == "tuf-repo-cdn.sigstore.dev" } })
        session.clearDerivedState(resetCounts: true)
    }

    /// protects: no proof, no question: an image with no published attestation, one kept from before whose proof can't be had, and a service on a session of its own ask Sigstore nothing.
    @Test func nobodyIsAskedWithoutAProof() async throws {
        let silent = SilentSigstore(), defaults = Self.defaults(), digest = ImageProvenanceTests.fixtureDigest
        let service = ProvenanceService(session: BuildProofHost.session, defaults: defaults, sigstoreKeys: silent.keys)
        BuildProofHost.answer.withLock { $0 = (403, Data()) }
        #expect(await service.verifyManifest("services:\n  a:\n    image: nearaidev/cloud-api@sha256:\(digest)\n").isInconclusive)
        let held = ImageProvenance.verified(repositoryURL: "https://github.com/nearai/cloud-api", workflowIdentity: "w", sourceRef: "r", sourceCommit: "c")
        ProvenanceService.cacheVerification(digest: digest, outcome: held, defaults: defaults)
        #expect(await service.checked(.init(image: "nearaidev/cloud-api", digest: digest)) == (held, false))
        #expect(silent.asked.withLock { $0.isEmpty })
        #expect(ProvenanceService(session: BuildProofHost.session).sigstoreKeys == nil && teemoon.NearAI.sigstoreKeys == nil, "a test run has none")
    }

    /// protects: a kept verdict is no verdict for ever (2026-12-24: a key Sigstore withdrew went on counting). Its proof is kept beside it and checked again, once a
    /// day, under the keys in use then, and that asks GitHub nothing.
    @Test func aKeptProofIsCheckedAgainWithoutGitHub() async throws {
        let kept = Self.folder(), defaults = Self.defaults(), image = ProvenanceService.ImageRef(image: "nearaidev/cloud-api", digest: ImageProvenanceTests.fixtureDigest)
        func service(_ sigstore: DeadSigstore) -> ProvenanceService {
            ProvenanceService(session: BuildProofHost.session, defaults: defaults, proofs: kept, sigstoreKeys: sigstore.keys)
        }
        let proof = try TestFixture.data("nearai_cloudapi_attestation.json")
        BuildProofHost.answer.withLock { $0 = (200, proof) }
        let first = await service(DeadSigstore()).checked(image)
        #expect(first.outcome.isVerified)
        let entry = try #require(ProvenanceService.keptProof(digest: image.digest, defaults: defaults))
        #expect(entry == .init(sha256: KeptRecipes.digest(proof), asked: image.digest, usedUpdate: false))

        BuildProofHost.answer.withLock { $0 = (403, Data()) }
        let asked = BuildProofHost.asked.withLock { $0 }, sigstore = DeadSigstore(), again = service(sigstore)
        #expect(await again.checked(image) == first)
        #expect(sigstore.asked.withLock { $0 } == 1, "the kept proof wasn't checked: nobody asked for the keys to do it with")
        #expect(await again.checked(image) == first)
        #expect(sigstore.asked.withLock { $0 } == 1 && BuildProofHost.asked.withLock { $0 } == asked)
    }

    /// protects: a kept proof the keys in use refuse takes its verdict back; GitHub is asked once for another. Keys that came with the app take nothing back that
    /// held under later ones. (Another image's proof stands in for one whose key was withdrawn: nobody can sign as Sigstore.)
    @Test func aKeptProofThatNoLongerHoldsTakesItsVerdictBack() async throws {
        let held = ImageProvenance.verified(repositoryURL: "https://github.com/nearai/cloud-api", workflowIdentity: "w", sourceRef: "r", sourceCommit: "c")
        let proof = try TestFixture.data("nearai_cloudapi_attestation.json"), sha = KeptRecipes.digest(proof)
        for (usedUpdate, status) in [(false, 403), (false, 200), (true, 200)] {
            let kept = Self.folder(), defaults = Self.defaults(), digest = String(repeating: "3c", count: 32)
            kept.keep(proof, commit: digest, path: "", sha256: sha)
            ProvenanceService.cacheVerification(digest: digest, outcome: held, proof: .init(sha256: sha, asked: digest, usedUpdate: usedUpdate), defaults: defaults)
            BuildProofHost.answer.withLock { $0 = (status, proof) }
            let service = ProvenanceService(session: BuildProofHost.session, defaults: defaults, proofs: kept, sigstoreKeys: DeadSigstore().keys)
            let asked = BuildProofHost.asked.withLock { $0 }
            let now = await service.checked(.init(image: "nearaidev/cloud-api", digest: digest))
            let stays = ProvenanceService.cachedVerification(digest: digest, defaults: defaults) == held
            if usedUpdate {
                // It stands, and is said to have been checked with older keys: now, at the next look, and in a next launch.
                #expect(now == (held, true) && stays && BuildProofHost.asked.withLock { $0 } == asked)
                #expect(await service.checked(.init(image: "nearaidev/cloud-api", digest: digest)) == (held, true))
                #expect(ProvenanceService.cachedWithOlderKeys(digest: digest, defaults: defaults))
                #expect(ProvenanceService.keptProof(digest: digest, defaults: defaults) == .init(sha256: sha, asked: digest, usedUpdate: true), "the next look would believe the app's own keys")
            } else {
                guard case .unverified(.digestMismatch) = now.outcome else { Issue.record("\(status): \(now.outcome)"); continue }
                #expect(!stays && BuildProofHost.asked.withLock { $0 } == asked + 1, "\(status)")
            }
        }
    }

    /// protects: GitHub's sixty an hour: verdicts without a kept proof (1.2.1's, or a caches folder the system emptied) ask for theirs ten a launch, each once,
    /// and no answer changes nothing.
    @Test func verdictsWithoutAProofAskGitHubSparingly() async throws {
        let held = ImageProvenance.verified(repositoryURL: "https://github.com/nearai/cloud-api", workflowIdentity: "w", sourceRef: "r", sourceCommit: "c")
        let defaults = Self.defaults(), service = ProvenanceService(session: BuildProofHost.session, defaults: defaults, proofs: Self.folder(), sigstoreKeys: DeadSigstore().keys)
        BuildProofHost.answer.withLock { $0 = (500, Data()) }
        let digests = (0..<25).map { String(format: "%064x", $0) }, asked = BuildProofHost.asked.withLock { $0 }
        for digest in digests { ProvenanceService.cacheVerification(digest: digest, outcome: held, defaults: defaults) }
        for _ in 0..<2 {
            for digest in digests { #expect(await service.checked(.init(image: "nearaidev/cloud-api", digest: digest)) == (held, false)) }
        }
        #expect(BuildProofHost.asked.withLock { $0 } == asked + ProofLooks.mostRequests)
        let looks = ProofLooks(), day = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(looks.begin("a", asksGitHub: false, now: day) && !looks.begin("a", asksGitHub: false, now: day.addingTimeInterval(80_000)))
        #expect(looks.begin("a", asksGitHub: false, now: day.addingTimeInterval(90_000)), "never looked at again in a long run")
        looks.undo("a")
        #expect(looks.begin("a", asksGitHub: false, now: day.addingTimeInterval(90_001)))
    }

    /// protects: a proof checked with older keys is kept as that, and looked at again once a launch. No answer changes nothing; newer keys' word counts, a refusal too.
    @Test func aProofKeptWithOlderKeysIsLookedAtAgain() async throws {
        let held = ImageProvenance.verified(repositoryURL: "https://github.com/nearai/cloud-api", workflowIdentity: "w", sourceRef: "r", sourceCommit: "c")
        func kept(_ digest: String, _ status: Int, _ body: Data) async -> (ProvenanceService.Checked, UserDefaults, ProvenanceService) {
            let defaults = Self.defaults()
            ProvenanceService.cacheVerification(digest: digest, outcome: held, usedOlderKeys: true, defaults: defaults)
            BuildProofHost.answer.withLock { $0 = (status, body) }
            let service = ProvenanceService(session: BuildProofHost.session, defaults: defaults)
            return (await service.checked(.init(image: "nearaidev/cloud-api", digest: digest)), defaults, service)
        }
        let unheard = String(repeating: "1a", count: 32)
        let (same, _, service) = await kept(unheard, 403, Data())
        #expect(same == (held, true))
        let asked = BuildProofHost.asked.withLock { $0 }
        #expect(await service.checked(.init(image: "nearaidev/cloud-api", digest: unheard)) == (held, true))
        #expect(BuildProofHost.asked.withLock { $0 } == asked, "asked GitHub again in one launch")

        let proof = try TestFixture.data("nearai_cloudapi_attestation.json")
        let (fresh, defaults, _) = await kept(ImageProvenanceTests.fixtureDigest, 200, proof)
        #expect(fresh.outcome.isVerified && !fresh.usedOlderKeys && !ProvenanceService.cachedWithOlderKeys(digest: ImageProvenanceTests.fixtureDigest, defaults: defaults))

        let another = String(repeating: "2b", count: 32)
        let (refused, after, _) = await kept(another, 200, proof)
        guard case .unverified(.digestMismatch) = refused.outcome else { Issue.record("\(refused.outcome)"); return }
        #expect(ProvenanceService.cachedVerification(digest: another, defaults: after) == nil, "the refused proof is still kept")
    }

    /// protects: the line stands under the image's row in the expert view alone, for a proof that held and for one that didn't, and moves no tier, kind or note.
    @Test func olderKeysAreOneQuietLineInTheExpertView() {
        var image = ProvenanceService.ImageRef(image: "nearaidev/cloud-api", digest: String(repeating: "a", count: 64))
        let before = (EnclaveGrouping.registryEntry(image), EnclaveGrouping.unverifiedEntry(.init(ref: image, reason: .unverified(.signatureInvalid))))
        #expect(ImageRowPresentation.keysNote(before.0, rung: .expert) == nil)
        image.usedOlderKeys = true
        let after = (EnclaveGrouping.registryEntry(image), EnclaveGrouping.unverifiedEntry(.init(ref: image, reason: .unverified(.signatureInvalid))))
        for (a, b) in [(before.0, after.0), (before.1, after.1)] {
            #expect(ImageRowPresentation.keysNote(b, rung: .expert) == "checked with older sigstore keys; the newest couldn't be fetched.")
            #expect(ImageRowPresentation.keysNote(b, rung: .everyday) == nil)
            #expect(a.kind == b.kind && a.note == b.note && ImageRowPresentation.tier(a) == ImageRowPresentation.tier(b) && EnclaveGrouping.band(a) == EnclaveGrouping.band(b))
        }
    }

    /// protects: the keys' file is the app's own, out of backups, and its path is the store's name.
    @Test func theKeysFileStaysOutOfBackups() async throws {
        let file = ProtectedFile(url: FileManager.default.temporaryDirectory.appending(path: "sigstore-root-\(UUID().uuidString).json"))
        defer { file.remove() }
        let keys = teemoon.NearAI.keysFile(file)
        #expect(keys.name == file.url.path)
        #expect(try await keys.load() == nil)
        try await keys.save(Data("x".utf8))
        #expect(try await keys.load() == Data("x".utf8))
        #expect(try file.url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }
}
