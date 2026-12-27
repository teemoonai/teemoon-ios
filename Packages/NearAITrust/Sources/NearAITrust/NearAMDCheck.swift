import Foundation
import NearAIInferenceSDK
import NearAIVerifier
import SEVSNPVerifier
// The SDK has a type of the same name; this is teemoon's own.
import struct SEVSNPVerifier.SNPReport

/// The couldn't-check reasons the app words apart from "AMD can't be reached".
public enum NearAMDWords {
    /// The start of the reason for documents AMD served that couldn't be used: never the enclave's fault.
    public static let unusable = "what amd's key server sent couldn't be used: "
    public static let outOfDate = "amd's revocation list is out of date"
}

/// One SEV-SNP enclave's verdict: near.ai's SDK checks the hardware (AMD's pinned root, the chip's certificate, the
/// report's signature, the revocation list) and the deployment; teemoon's policy (`SNPEnclavePolicy.judge`) runs on the
/// same bytes. `.verified` only when every step holds. Do not drop a teemoon check to make an entry pass.
enum NearAMDCheck {
    typealias Verdict = SNPEnclavePolicy.Verdict

    /// teemoon's own reading of one attestation, before anything is asked of AMD.
    struct Reading {
        let attestation: DstackSNPAttestation
        let report: SNPReport
        /// The certificates came with the report; else AMD's key server has them.
        var attached: Bool { attestation.certificateChain.count == 2 }
        /// The documents AMD is asked for: its list, and with no certificates attached the chip's and their chain. Read off
        /// teemoon's own path, which `unlikeTeemoons` holds the module's to.
        var documents: Set<String> {
            guard let vcek = teemoonVCEKPath(for: report) else { return [] }
            let product = "/" + vcek.split(separator: "/").prefix(3).joined(separator: "/")
            return KeptDocuments.ofAMD(attached ? SNPCollateralPaths(crlPath: product + "/crl")
                                           : SNPCollateralPaths(crlPath: product + "/crl", vcekPath: vcek, chainPath: product + "/cert_chain"))
        }
    }

    enum Read { case reading(Reading), refused(Verdict) }

    /// Only no certificates, or exactly ASK then VCEK: anything else is evidence, never half-read.
    static func read(_ data: Data) -> Read {
        do {
            let attestation = try DstackSNPAttestation(data)
            let report = try SNPReport(attestation.report)
            guard [0, 2].contains(attestation.certificateChain.count) else {
                return .refused(.evidence(.vcekNotThisReports("an attached certificate chain that is not the chip's and its issuer's")))
            }
            return .reading(Reading(attestation: attestation, report: report))
        } catch { return .refused(.evidence(.malformed("\(error)"))) }
    }

    /// near.ai's module reads the report teemoon reads, and names the AMD documents its fields name. nil when so.
    static func unlikeTeemoons(_ reading: Reading, prepared: PreparedAttestation) -> Verdict? {
        guard prepared.evidence.kind == "sev-snp", let paths = prepared.snpPaths else {
            return .evidence(.malformed("near.ai's verifier reads another kind of hardware"))
        }
        guard (paths.vcekPath == nil) == reading.attached else {
            return .evidence(.vcekNotThisReports("near.ai's verifier and teemoon disagree on which certificates sign this report"))
        }
        if let path = paths.vcekPath, path != teemoonVCEKPath(for: reading.report) {
            return .evidence(.vcekNotThisReports("near.ai's verifier names another chip or tcb"))
        }
        return nil
    }

    /// The claims the module signed off are the fields teemoon parsed, out of the very bytes it was handed.
    static func sameReport(_ reading: Reading, in data: Data, _ verified: NearHardware?) -> Bool {
        let report = reading.report
        guard case .snp(let reportData, let hostData, let measurement)? = verified, let slice = reportSlice(of: data), slice == reading.attestation.report else { return false }
        return reportData == report.reportData && measurement == report.measurement && hostData == report.hostData && reading.attestation.reportData == report.reportData
    }

    /// The SEV-SNP report inside a dstack attestation: version 0, variant 3, then a 1184-byte report (SCALE compact
    /// length 0x81 0x12). nil for any other envelope.
    static func reportSlice(of data: Data) -> Data? {
        let base = data.startIndex, header: [UInt8] = [0x00, 0x03, 0x81, 0x12]
        guard data.count >= header.count + SNPReport.length, Array(data[base..<base + 4]) == header else { return nil }
        return data.subdata(in: (base + 4)..<(base + 4 + SNPReport.length))
    }

    /// Where near.ai's deployment check names a value, it is the one teemoon's own recipe pinned.
    static func deployment(_ measured: RuntimeMeasurements, agreesWith launch: SNPLaunch, report: SNPReport) -> Verdict? {
        if let value = measured.snpLaunchMeasurement, value.lowercased() != lowerHex(report.measurement) {
            return .evidence(.launchNotThisImage("near.ai's deployment check measured another launch"))
        }
        if let value = measured.osImageHash, value.lowercased() != lowerHex(launch.osImageHash) {
            return .evidence(.launchNotThisImage("near.ai's deployment check names another os image"))
        }
        if let value = measured.composeHash, value.lowercased() != lowerHex(launch.mrConfig.composeHash) { return .evidence(.composeNotBound) }
        return nil
    }

    // MARK: What a refusal says

    /// Every one blocks. With certificates the phone fetched, only what can be the report's alone is evidence (its
    /// signature, a VLEK or masked report, a revoked chain): any other refusal may be about what AMD served.
    static func refused(_ error: NearAIError, attached: Bool) -> Verdict {
        if error.code == .quoteCollateralUnavailable {
            switch error.text("reason") {
            case "busy": return .keyServerBusy("amd's key server answered 429")
            case "body_too_large": return .couldntCheck(NearAMDWords.unusable + "too long")
            // The document's address is read off the report: one that is no address is the report's.
            case "invalid": return .evidence(.malformed("near.ai's verifier: \(error.words)"))
            case "http_status": return .couldntCheck("HTTP \(error.status) from amd's key server (\(error.text("collateral") ?? ""))")
            default: return .couldntCheck("amd's key server did not answer")
            }
        }
        if NearSDK.couldntRun(error) { return local(error) }
        if NearSDK.revocationUnchecked(error) { return .couldntCheck(NearAMDWords.outOfDate) }
        guard NearSDK.outcome(error, on: .hardware) == .hard else { return local(error) }
        switch error.rejectionCode {
        case .reportSignatureInvalid?: return .evidence(.reportSignature)
        case .vlekOrMaskedReport?: return .evidence(.guestPolicy(error.words))
        case .revoked?: return .evidence(.intermediateRevoked)
        case .vcekChipMismatch?, .vcekTCBMismatch?: return attached ? .evidence(.vcekNotThisReports(error.words)) : .couldntCheck(NearAMDWords.unusable + error.words)
        case _? where error.code == .quoteVerificationFailed: return attached ? .evidence(.chain(error.words)) : .couldntCheck(NearAMDWords.unusable + error.words)
        case nil where error.code == .quoteVerificationFailed:
            // No code: the module's words name the list it won't use, or the chain it was handed.
            return attached && !refusesTheList(error) ? .evidence(.chain(error.words)) : .couldntCheck(NearAMDWords.unusable + error.words)
        default: return .evidence(.malformed("near.ai's verifier: \(error.words)"))
        }
    }

    static func local(_ error: NearAIError) -> Verdict {
        .couldntCheckHere(NearSDK.modulesNotLoaded(error) ? ModuleLoadFailure(reason: error.words).description : "near.ai's verifier could not run here: \(error.words)")
    }

    /// The module's own words for a revocation list it will not use. The list is AMD's even when the certificates are attached.
    static let listRefusals = ["CRL missing next update", "duplicate revoked serial", "indirect AMD CRL", "invalid AMD CRL metadata",
                               "expected a complete AMD CRL", "invalid AMD CRL issuer or version"]

    static func refusesTheList(_ error: NearAIError) -> Bool {
        guard case .rejected(let message)? = error.cause as? VerifierError else { return false }
        return listRefusals.contains { message == $0 || message.hasPrefix($0 + ": ") }
    }

    static func unread(_ error: ChainFailure) -> Verdict {
        error.isLocal ? .couldntCheckHere("near.ai's verifier could not run here: \(error)") : .evidence(.malformed("near.ai's verifier: \(error)"))
    }

    static func deploymentRefused(_ error: ChainFailure) -> Verdict {
        if error.isLocal { return .couldntCheckHere("near.ai's deployment check could not run here: \(error)") }
        if case .verifier(.check(let code, let reason, _)) = error { return .evidence(.appNotBound([code, reason].compactMap { $0 }.joined(separator: ": "))) }
        return .evidence(.appNotBound("near.ai's deployment check: \(error)"))
    }
}

extension NearServices {
    /// One SEV-SNP report by itself (the direct node's, the TLS probe's). `key` and `nonce` are the 32 bytes each its
    /// REPORT_DATA must carry; `appCompose` the text the report was served with.
    public func amdReport(attestation data: Data, key: Data, nonce: Data, appCompose: String,
                          modules: Result<NearAIModules, ModuleLoadFailure> = NearAIModules.shared) async -> SNPEnclavePolicy.Verdict {
        let (verdict, error, said) = await amdVerdict(attestation: data, key: key, nonce: nonce, appCompose: appCompose, modules: modules)
        failures.note(.evidence(data), verdict.isVerified ? [] : NearFailure.all(verdict, error, said: said, on: .hardware))
        return verdict
    }

    /// The verdict, the SDK's error when it gave one, and what that error alone says.
    private func amdVerdict(attestation data: Data, key: Data, nonce: Data, appCompose: String,
                            modules: Result<NearAIModules, ModuleLoadFailure>) async -> (SNPEnclavePolicy.Verdict, NearAIError?, SNPEnclavePolicy.Verdict?) {
        let reading: NearAMDCheck.Reading
        switch NearAMDCheck.read(data) {
        case .reading(let read): reading = read
        case .refused(let verdict): return (verdict, nil, nil)
        }
        let loaded: NearAIModules
        switch modules {
        case .success(let modules): loaded = modules
        case .failure(let failure): return (.couldntCheckHere(failure.description), nil, nil)
        }
        let input = DstackAttestationInput(bytes: data)
        let prepared: PreparedAttestation
        switch await NearAIWorker.shared.run(cancelled: { .failure(ChainFailure.verifier(.cancelled)) }, { _ in
            Result { () throws(ChainFailure) in try DeploymentChain.prepare(input, modules: loaded) }
        }) {
        case .success(let value): prepared = value
        case .failure(let failure): return (NearAMDCheck.unread(failure), nil, nil)
        }
        if let verdict = NearAMDCheck.unlikeTeemoons(reading, prepared: prepared) { return (verdict, nil, nil) }
        // teemoon's own rules, on bytes AMD has not vouched for yet: their failure is evidence even when only AMD's
        // list is missing; their pass is worth nothing until the claims below are verified.
        let own = SNPEnclavePolicy.judge(reading.attestation, report: reading.report, key: key, nonce: nonce, appCompose: appCompose)
        let verified: VerifiedHardware
        do {
            verified = try await DeploymentChain.verifySNP(prepared, services: self)
        } catch let error as NearAIError {
            let refusal = NearAMDCheck.refused(error, attached: reading.attached)
            // The certificates were had and only the list wasn't: a report that breaks a rule the list plays no part in is evidence.
            let listOnly = NearSDK.revocationUnchecked(error) || NearAMDCheck.refusesTheList(error)
                || (error.code == .quoteCollateralUnavailable && error.text("collateral") == "crl")
            return (listOnly && refusal.isUnchecked && !own.isVerified ? own : refusal, error, refusal)
        } catch {
            return (.couldntCheckHere("near.ai's verifier could not run here: \(error)"), nil, nil)
        }
        guard NearAMDCheck.sameReport(reading, in: verified.input.bytes, NearHardware(snp: verified.claims)) else {
            return (.evidence(.malformed("near.ai's verifier and teemoon read different reports")), nil, nil)
        }
        guard case .verified(let launch) = own else { return (own, nil, nil) }
        switch await NearAIWorker.shared.run(cancelled: { .failure(ChainFailure.verifier(.cancelled)) }, { _ in
            Result { () throws(ChainFailure) in
                try DeploymentChain.verifyDeployment(verified, attestation: input, expectedReportData: key + nonce, appCompose: appCompose, modules: loaded)
            }
        }) {
        case .success(let measured): return (NearAMDCheck.deployment(measured, agreesWith: launch, report: reading.report) ?? own, nil, nil)
        case .failure(let failure): return (NearAMDCheck.deploymentRefused(failure), nil, nil)
        }
    }
}
