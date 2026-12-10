//
//  OfflineTrustFixtures.swift
//  teemoonTests
//
//  A fully verified near.ai session built from static fixtures, with no network.
//

import Foundation
@testable import teemoon

@MainActor
enum OfflineTrustFixtures {
    /// A fully-verified session populated from static preview fixtures,
    /// built WITHOUT triggering the live attestation pipeline: the session is
    /// created before the provider becomes active, so `refreshAttestation()`
    /// in init no-ops (no active provider → no network task).
    static func offlineVerifiedSession() -> (ConfidentialSession, ProviderStore) {
        let store = ProviderStore(inMemory: true)
        let provider = Provider.nearAI
        store.addProvider(provider)
        let session = ConfidentialSession(providers: store)
        // Activate after init; the onActiveProviderChanged hook is unset in
        // tests, so no refresh (and no network) fires.
        store.currentProviderID = provider.id.uuidString
        session.attestation = .preview
        var dcap = RecordDCAPVerification()
        dcap.gateway = .verified(tcbStatus: .upToDate, mrConfigIdHex: "01", reportDataHex: "")
        dcap.model = .verified(tcbStatus: .upToDate, mrConfigIdHex: "01", reportDataHex: "")
        session.dcapVerification = dcap
        session.gpuAttestation = .verified
        session.tlsAttestation = .verified
        let cloudAPI = ProvenanceService.ImageRef(
            image: "nearaidev/cloud-api", digest: String(repeating: "a", count: 64),
            sourceRepo: "https://github.com/nearai/private-ml-sdk",
            sourceRef: "refs/tags/v0.5.1",
            sourceCommit: "84367f0253fa94aa6816d64210e5812215ee2622",
            hosts: ["gateway"])
        let mesh = ProvenanceService.ImageRef(
            image: "nearaidev/dstack-vpc", digest: String(repeating: "c", count: 64),
            sourceRepo: "https://github.com/nearai/dstack-vpc",
            sourceRef: "refs/heads/main",
            sourceCommit: "1234abc9253fa94aa6816d64210e5812215ee262",
            hosts: ["gateway", "model"])
        let sidecar = ProvenanceService.ImageRef(
            image: "datadog/agent", digest: String(repeating: "b", count: 64))
        session.imageProvenance = .allVerified(verified: [cloudAPI, mesh], thirdParty: [sidecar])
        session.modelLayerVerification = .verified
        session.modelArtifact = ModelArtifact(
            modelPath: "QuantTrio/GLM-5.1-AWQ",
            revision: "8f60817aa28023f2607850d1a1e51d21aa34817a",
            servedName: "zai-org/GLM-5.1-FP8",
            quant: "AWQ")
        session.verifiedResponseCount = 3
        // THE INNER COMPOSE, AT THE SIZE THE SERVICE ACTUALLY SERVES IT.
        //
        // Without this the fixture's `exposure` is nil, the recipe
        // classification loop in `enclaveGroup` never runs, and these
        // benchmarks measure a version of the screen that does not exist in
        // production. That omission is why they reported 33 ms for a sheet
        // that took FIVE SECONDS to open on device (2026-08-22, main-thread
        // stacks in hangstacks.log): the cost is per-image regex over this
        // document, and there was no document.
        session.modelLayerManifest = Self.realisticInnerCompose()
        return (session, store)
    }

    /// ~16 KB over ten digest-pinned services, with the label noise near.ai's
    /// real compose carries \u{2014} sized against a live
    /// `glm-5-2.completions.near.ai` report: 16,168 characters.
    static func realisticInnerCompose() -> String {
        var yaml = "services:\n"
        for i in 0..<10 {
            let digest = String(format: "%064x", i &* 0x9E3779B9 &+ 0xABCDEF)
            yaml += "  service-\(i):\n"
            yaml += "    image: nearaidev/component-\(i)@sha256:\(digest)\n"
            yaml += "    container_name: component-\(i)\n"
            yaml += "    command: [\"--config=/etc/component-\(i)/config.yaml\"]\n"
            yaml += "    labels:\n"
            // The labels are the point: the real document is saturated with
            // them, which is why classification may never be a name substring.
            for j in 0..<14 {
                yaml += "      nearai.otel.attribute.\(j): \"service-\(i)-value-\(j)-padding-pad\"\n"
                yaml += "      com.datadoghq.tags.\(j): \"env:prod,service:component-\(i),v:\(j)\"\n"
            }
        }
        return yaml
    }
}
