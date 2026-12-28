//
//  StartScriptTests.swift
//  teemoonTests
//
//  protects: a start script in near.ai's measured manifest is said on the trust screen and in the copied report, and nothing
//  beside it claims more than the images; a manifest without one, or with an empty or blank one, reads exactly as before
//  (the maintainer's call, 2026-12-23). Android's StartScriptTest and StartScriptWordsTest hold the same.
//

import Foundation
import Testing
import TDXQuoteVerifier
@testable import teemoon

@MainActor
struct StartScriptTests {
    private static let compose = "services:\\n  a:\\n    image: nearaidev/a@sha256:\(String(repeating: "a", count: 64))\\n"

    /// A dstack manifest with `fields` (raw JSON members) beside its Compose file.
    private func manifest(_ fields: String...) -> String {
        "{" + ([#""runner":"docker-compose""#, "\"docker_compose_file\":\"\(Self.compose)\"", #""allowed_envs":["HF_TOKEN"]"#] + fields).joined(separator: ",") + "}"
    }
    private var script: String { manifest(#""pre_launch_script":"echo hi""#) }

    @Test func aManifestHasAScriptOnlyWhenItsTextIsNotBlank() {
        for f in [#""pre_launch_script":"echo hi""#, #""init_script":"echo hi""#, #""init_script":["","echo hi"]"#,
                  #""pre_launch_script":"","init_script":"echo hi""#, #""pre\u005flaunch_script":"echo hi""#,
                  #""pre_launch_script":["echo hi"]"#, #""pre_launch_script":{"a":1}"#, #""pre_launch_script":0"#] {
            #expect(StartScript.runs(in: manifest(f)), "\(f)")
        }
        for f in [#""pre_launch_script":"""#, #""pre_launch_script":" \n\t\r\n ""#, #""pre_launch_script":null"#, #""init_script":[]"#,
                  #""init_script":[""," "]"#, #""init_script":null"#, #""name":"pre_launch_script""#] {
            #expect(!StartScript.runs(in: manifest(f)), "\(f)")
        }
        #expect(!StartScript.runs(in: manifest()), "no such field")
        #expect(!StartScript.runs(in: "# \"pre_launch_script\"\nservices:\n  a:\n    image: b\n"), "a raw Compose file, a comment naming the field")
        #expect(!StartScript.runs(in: nil))
        #expect(!StartScript.runs(in: ""))
        #expect(StartScript.runs(in: #"{"pre_launch_script":"echo hi","#), "a manifest that doesn't parse isn't said to have none")
    }

    /// What near.ai could write so that the row stays away while a shell is still handed a text (the security review of 2026-12-23).
    @Test func aScriptIsNotHiddenByItsSpelling() {
        for f in [#""pre_launch_script":"\u00a0""#, #""init_script":["\u2028\u3000"]"#, #""pre_launch_script":"\u001f""#, #""pre_launch_script":"\u000b""#] {
            #expect(StartScript.runs(in: manifest(f)), "\(f)")
        }
        // Twice in one manifest: which one dstack runs is not teemoon's to guess.
        #expect(StartScript.runs(in: manifest(#""pre_launch_script":"echo hi","pre_launch_script":"""#)))
        #expect(StartScript.runs(in: manifest(#""pre_launch_script":"","pre_launch_script":"echo hi""#)))
        #expect(StartScript.runs(in: manifest(#""init_script":null,"init_script":["x"]"#)))
        #expect(StartScript.runs(in: manifest(#""pre\u005flaunch_script":"echo hi","pre_launch_script":"""#)), "the first one's name in an escape")
        // Not JSON to this reader: an escaped name in a manifest cut short, a second value behind the first, a byte order mark before it.
        #expect(StartScript.runs(in: #"{"pre\u005flaunch_script":"echo hi","#))
        #expect(StartScript.runs(in: manifest() + #"{"pre_launch_script":"echo hi"}"#))
        #expect(StartScript.runs(in: "\u{FEFF}" + script))
        #expect(!StartScript.runs(in: "\u{FEFF}" + manifest()))
        #expect(!StartScript.runs(in: String(manifest(#""name":"\u00e9""#).dropLast())), "a manifest cut short that names no script")
        #expect(!StartScript.runs(in: manifest(#""name":"pre_launch_script""#, #""note":"\u00e9\u003c""#)), "a name that is only a value, an escape elsewhere")
    }

    /// A quote whose MRCONFIGID commits to `manifest`.
    private func quote(_ manifest: String, verified: Bool = true) throws -> TDXVerificationResult {
        let zero48 = Data(count: 48)
        let body = TDXQuote.TDReportBody(
            teeTcbSvn: Data(count: 16), mrSeam: zero48, mrSignerSeam: zero48,
            seamAttributes: Data(count: 8), tdAttributes: Data(count: 8), xfam: Data(count: 8),
            mrtd: zero48, mrConfigID: try Data(hexString: "01" + ComposeDigest.sha256Hex(manifest)) + Data(count: 15), mrOwner: zero48, mrOwnerConfig: zero48,
            rtmr0: zero48, rtmr1: zero48, rtmr2: zero48, rtmr3: zero48, reportData: Data(count: 64))
        let quote = TDXQuote(
            header: TDXQuote.Header(version: 4, attestationKeyType: 2, teeType: 0x81, qeVendorID: Data(count: 16), userData: Data(count: 20)),
            body: body,
            signature: TDXQuote.SignatureData(ecdsaSignature: Data(count: 64), attestationPublicKey: Data(count: 64),
                                              certificateChainPEM: [], rawCertificationData: Data()))
        return TDXVerificationResult(quote: quote, measurements: TDXMeasurements(from: body), signatureValid: verified, certChainValid: verified,
                                     certChainError: verified ? nil : "chain invalid")
    }

    private static let fetched = Date(timeIntervalSince1970: 1_798_000_000)
    private func record(_ model: String, gateway: String? = nil, quoteOf: String? = nil, verified: Bool = true, quoted: Bool = true) throws -> AttestationRecord {
        let gateway = gateway ?? manifest()
        return AttestationRecord(
            composeHash: ComposeDigest.sha256Hex(gateway), mrtd: "", osImageHash: "", intelQuote: "",
            composeManifest: gateway, gpuArch: nil, gpuNodeComposeHash: String(repeating: "c", count: 64), gpuNodeComposeManifest: model,
            modelFileHash: nil, signingAddress: nil, gpuSigningAddress: nil, modelEd25519PubKey: nil,
            quoteVerification: try quote(gateway), gpuQuoteVerification: quoted ? try quote(quoteOf ?? model, verified: verified) : nil,
            modelQuoteVerification: nil, fetchedAt: Self.fetched, providerID: Provider.nearAI.id)
    }

    private let images = ProvenanceService.ManifestProvenance.allVerified(
        verified: [ProvenanceService.ImageRef(image: "nearaidev/a", digest: String(repeating: "a", count: 64), hosts: ["gateway", "model"])], thirdParty: [])
    private let inner = "services:\n  proxy:\n    image: nearaidev/vllm-proxy-rs@sha256:\(String(repeating: "b", count: 64))\n    environment:\n      - OHTTP_ENABLED=true\n"
    private let audit = AuditIndex(fixedIndex: AuditIndex.Index(schema: 1, images: [:], sources: nil, projects: nil, tagAudits: nil,
                                                                manifests: [:], measured: [], os: nil, verdicts: nil), loadedAt: Date())

    private func card(_ r: AttestationRecord, primary: Bool = true, inner: String?? = nil) throws -> EnclaveGroup {
        let groups = EnclaveGrouping(attestation: r, imageProvenance: images, modelLayerManifest: inner ?? self.inner,
                                     modelLayerVerification: .verified, audit: audit).groups()
        return try #require(groups.first { $0.primary == primary })
    }
    private func summary(_ r: AttestationRecord) -> AttestationSummary {
        AttestationSummary(attestation: r, state: .ok, timedOut: false, provider: nil, lastRequestUsedE2EE: true, lastE2EEFailReason: nil,
                           verifiedResponseCount: 0, mismatchedResponseCount: 0, attestationFetchFailed: false, imageProvenance: images)
    }

    @Test func theRowStandsOnTheMachineWhoseManifestHasTheScript() throws {
        func rows(_ r: AttestationRecord) throws -> [String?] { [try card(r).startScript, try card(r, primary: false).startScript] }
        let row = "near.ai also runs a start script on this machine. its text is part of what was attested, but teemoon doesn't check what it does."
        #expect(try rows(record(script)) == [row, nil])
        #expect(try rows(record(manifest(), gateway: script)) == [nil, row])
        #expect(try rows(record(manifest(#""pre_launch_script":" \n""#), gateway: manifest(#""pre_launch_script":"""#))) == [nil, nil])
    }

    @Test func onlyAVerifiedQuoteOverThisManifestMakesItsTextAttested() throws {
        let bare = "near.ai also runs a start script on this machine. teemoon doesn't check what it does."
        #expect(try record(script, quoteOf: manifest()).startScriptRow(model: true) == bare, "the quote commits to another manifest")
        #expect(try record(script, verified: false).startScriptRow(model: true) == bare, "the quote doesn't verify")
        #expect(try record(script, quoted: false).startScriptRow(model: true) == bare, "no quote")
    }

    @Test func theSentencesAroundTheListClaimTheImagesOnly() throws {
        let with = try card(record(script)), without = try card(record(manifest()))
        #expect(without.binding.contains("the images below. what really runs depends on the guest system"))
        #expect(with.binding.contains("its start script. what really runs depends on the guest system"))
        #expect(without.plaintextCaption == "images without a tag only handle encrypted data or content-free telemetry, per the attested compose.")
        #expect(with.plaintextCaption == without.plaintextCaption! + " this doesn't cover the start script.")
        #expect(with.measurementCaption == without.measurementCaption! + " this doesn't cover the start script.")
        #expect(with.images.map(\.id) == without.images.map(\.id), "the images are still listed, and still verified")
        let unknown = try #require(try card(record(script), inner: .some(nil)).plaintextCaption)
        #expect(unknown.hasPrefix("nothing is tagged, which isn't an all-clear.") && !unknown.contains("start script"), "an analysis gap says it already")
    }

    /// protects: an image that only the start script names is listed and says so, and never stands for one the Compose file names, whatever its
    /// name (2026-12-24): not the proxy, not the engine, not "published build".
    @Test func anImageOnlyTheScriptNamesIsNoneOfTheFiles() async throws {
        let digest = String(repeating: "5", count: 64), named = "nearaidev/vllm-proxy-rs@sha256:\(digest)"
        let outer = manifest(#""pre_launch_script":"docker run \#(named)""#)
        let refs = ProvenanceService.imageRefs(inManifests: [("gateway", manifest()), ("model", outer), ("model", inner)])
        #expect(refs.filter(\.isScriptOnly).map(\.digest) == [digest])
        func proxies(_ provenance: ProvenanceService.ManifestProvenance) throws -> [ImageEntry] {
            let groups = EnclaveGrouping(attestation: try record(outer), imageProvenance: provenance, modelLayerManifest: inner, modelLayerVerification: .verified, audit: audit).groups()
            return try #require(groups.first { $0.primary }).images.filter { $0.name.hasSuffix("vllm-proxy-rs") }
        }
        let rows = try proxies(.allVerified(verified: refs, thirdParty: []))
        let own = try #require(rows.first { $0.digestFull != "sha256:\(digest)" }), scripted = try #require(rows.first { $0.digestFull == "sha256:\(digest)" })
        #expect(own.plaintextRole == .e2eeTerminator && own.note == nil && own.isRecipe)
        #expect(scripted.plaintextRole == nil && scripted.capability == nil && scripted.configLines.isEmpty && !scripted.isRecipe)
        #expect(scripted.note == "named in the start script.")
        // A Compose file's name for it goes before the script's.
        let both = ProvenanceService.imageRefs(inManifests: [("model", outer), ("model", "services:\n  p:\n    image: \(named)\n")])
        #expect(both.first { $0.digest == digest }?.scriptOnly == [])
        // A file with no near.ai image isn't "published" by the script's.
        let bare = #"{"docker_compose_file":"services:\n  a:\n    image: x/y@sha256:\#(String(repeating: "6", count: 64))\n","pre_launch_script":"docker run \#(named)"}"#
        #expect(await !ProvenanceService().verifyManifest(bare).isFullyVerified)
    }

    /// The words above the cards and in the check run: the build and the images, not everything that runs.
    @Test func besideAScriptOnlyTheBuildAndTheImagesAreClaimed() throws {
        #expect(TrustVerdict.knownCodeCaption(model: "glm", startScript: false)
            == "this enclave reports glm's pinned, published build.")
        #expect(TrustVerdict.knownCodeCaption(model: "glm", startScript: true) == "the listed images are glm's pinned, published build.")
        let a = summary(try record(manifest())), b = summary(try record(script))
        #expect(a.tracedSourceStep.title == "near.ai's code matches its public builds")
        #expect(b.tracedSourceStep.title == "near.ai's listed images match their public builds")
        #expect(a.tracedSourceStep.detail.hasPrefix("each near.ai image this model runs matches its published build.")
                && b.tracedSourceStep.detail.hasPrefix("each near.ai image the launch files name matches its published build."))
        #expect(a.tracedSourceStep.detail.components(separatedBy: "\n").last == b.tracedSourceStep.detail.components(separatedBy: "\n").last, "the same evidence")
        func why(_ s: AttestationSummary) -> String? { s.verificationRun.first { $0.id == "provenance" }?.why }
        #expect(why(a)?.hasPrefix("proves the running images were built from near.ai’s public source") == true)
        #expect(why(b)?.hasPrefix("proves the images near.ai’s launch files name were built from near.ai’s public source") == true)
    }

    /// The everyday lines about the build and its review: the listed programs beside a script, unchanged without one; nothing else moves.
    @Test func theEverydayLinesSpeakOfTheListedProgramsOnly() {
        func claims(_ audit: EverydayAuditState, _ startScript: Bool) -> [TrustClaim] {
            TrustVerdict.make(.init(attestationState: .ok, modelName: "glm", e2eeKeyBound: true, listedEnclaves: .checked, provenanceState: .done,
                                    hasSigningAddress: true, auditState: audit, startScript: startScript)).everydayClaims
        }
        func detail(_ claims: [TrustClaim], _ id: String) -> String? { claims.first { $0.id == id }?.detail }
        for (audit, with, without, title, plainTitle) in [
            (EverydayAuditState.reviewed,
             "teemoon's AI-assisted fable miniaudit found none of the listed programs copying messages. this doesn't cover the start script.",
             "teemoon's AI-assisted fable miniaudit found nothing copying messages here.",
             "fable miniaudit of the listed programs done", "fable miniaudit done"),
            (.reviewedWithCaveat,
             "teemoon's AI-assisted fable miniaudit found none of the listed programs copying messages. near.ai operators could still change the setup. this doesn't cover the start script.",
             "teemoon's AI-assisted fable miniaudit found nothing copying messages here. near.ai operators could still change the setup.",
             "fable miniaudit of the listed programs done, with a catch", "fable miniaudit done, with a catch"),
        ] {
            let a = claims(audit, true), b = claims(audit, false)
            #expect(detail(a, "identity")?.hasPrefix("its setup file names pinned, published builds for the listed programs, ") == true)
            #expect(detail(b, "identity")?.hasPrefix("its setup file names the pinned, published build, ") == true)
            #expect(detail(a, "audit") == with)
            #expect(detail(b, "audit") == without)
            #expect(a.first { $0.id == "audit" }?.title == title && b.first { $0.id == "audit" }?.title == plainTitle)
            #expect(a.map(\.id) == b.map(\.id) && a.map(\.status) == b.map(\.status) && a.map(\.jumpTarget) == b.map(\.jumpTarget))
            #expect(a.filter { !["identity", "audit"].contains($0.id) } == b.filter { !["identity", "audit"].contains($0.id) })
        }
    }

    @Test func theCopiedReportNamesTheScriptsMachines() throws {
        func lines(_ r: AttestationRecord) -> [String] {
            summary(r).shareText(verdictOk: true, e2eeMessageCount: 0, verifiedResponseCount: 0, mismatchedResponseCount: 0).components(separatedBy: "\n")
        }
        func line(_ r: AttestationRecord) -> [String] { lines(r).filter { $0.hasPrefix("Start script") } }
        #expect(line(try record(script)) == ["Start script (model): present, not checked by teemoon"])
        #expect(line(try record(manifest(), gateway: script)) == ["Start script (gateway): present, not checked by teemoon"])
        #expect(line(try record(script, gateway: script)) == ["Start script (model and gateway): present, not checked by teemoon"])
        #expect(line(try record(manifest())) == [])
        #expect(lines(try record(script)).filter { !$0.hasPrefix("Start script") } == lines(try record(manifest())), "nothing else in it moves")
    }

    /// No colour, verdict or check count reads the script: the same record with and without one has the same summary.
    @Test func theVerdictDoesNotReadTheScript() throws {
        let a = summary(try record(manifest())), b = summary(try record(script))
        #expect(!a.hasStartScript && b.hasStartScript)
        func verdict(_ s: AttestationSummary) -> [String] {
            ["\(s.headerSeverity)", "\(String(describing: s.provenanceState))", "\(String(describing: s.codeIdentityValid))", "\(s.checksPassed)", "\(s.checksTotal)"]
                + s.verificationRun.map { "\($0.id) \($0.result)" }
        }
        #expect(verdict(a) == verdict(b))
    }

    /// near.ai's recorded fleet (2026-12-22): the row where the manifest has a script, and everything but the listed sentences as without one.
    @Test func theRecordedFleetReadsAsBeforeButForTheRow() throws {
        func compose(_ entry: Any?) -> String? {
            let info = (entry as? [String: Any])?["info"] as? [String: Any]
            let tcb = info?["tcb_info"] as? [String: Any]
                ?? (info?["tcb_info"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            return tcb?["app_compose"] as? String
        }
        let machines = Set(LiveFleet20261222.lists.flatMap(\.list).compactMap(compose))
        let gateways = Set(LiveFleet20261222.lists.compactMap { compose($0.json["gateway_attestation"]) })
        #expect(machines.count >= 3)
        let gateway = try #require(gateways.first)
        #expect(machines.allSatisfy { StartScript.runs(in: $0) }, "every recorded model machine has a script")
        #expect(!gateways.contains { StartScript.runs(in: $0) }, "no recorded gateway has one")
        for m in machines {
            var o = try #require(try JSONSerialization.jsonObject(with: Data(m.utf8)) as? [String: Any])
            o["pre_launch_script"] = ""
            let bare = String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self)
            #expect(!StartScript.runs(in: bare), "no recorded manifest has an init script")
            let a = try card(record(m, gateway: gateway)), b = try card(record(bare, gateway: gateway))
            #expect(a.startScript == StartScriptCopy.row(attested: true))
            #expect(b.startScript == nil)
            #expect(a.images.map(\.id) == b.images.map(\.id))
            #expect(a.quoteVerified == b.quoteVerified)
            #expect(try card(record(m, gateway: gateway), primary: false).binding == card(record(bare, gateway: gateway), primary: false).binding)
        }
    }
}
