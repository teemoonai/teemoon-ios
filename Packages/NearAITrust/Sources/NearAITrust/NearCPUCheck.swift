import Foundation
import NearAIInferenceSDK
import NearAIVerifier
import Synchronization

/// The fields of one CPU's evidence as near.ai's module verified them. The SDK's own verifiers are the only source.
enum NearHardware: Sendable, Equatable {
    case tdx(reportData: Data, mrConfigID: Data)
    case snp(reportData: Data, hostData: Data, measurement: Data)

    init(_ result: QuoteVerificationResult) { self = .tdx(reportData: result.reportData, mrConfigID: result.mrConfigID) }
    init(_ result: SNPReportVerificationResult) { self = .snp(reportData: result.reportData, hostData: result.hostData, measurement: result.measurement) }
    /// nil for claims that are no SEV-SNP report's.
    init?(snp claims: HardwareClaims) {
        guard claims.kind == "sev-snp", let reportData = bytes(ofHex: claims.reportData), let hostData = claims.hostData.flatMap(bytes(ofHex:)),
              let measurement = claims.measurement.flatMap(bytes(ofHex:)) else { return nil }
        self = .snp(reportData: reportData, hostData: hostData, measurement: measurement)
    }
}

/// A report the SDK verified, and what its CPU's verifier returned for the report's own evidence. `hardware` nil: nothing was
/// seen, and that is never a pass.
struct NearVerified: Sendable {
    let report: VerifiedAttestation
    let hardware: NearHardware?
}

/// What a check's callbacks saw.
private final class Seen: Sendable {
    private let state = Mutex<NearHardware?>(nil)
    var hardware: NearHardware? { state.withLock { $0 } }
    func keep(_ hardware: NearHardware) { state.withLock { $0 = hardware } }
}

/// What the CPU's verifier throws that is no answer of the SDK's, a request that something other than this check cancelled among them: the
/// evidence couldn't be checked. This check's own cancel stays one.
func orCouldntCheck<T: Sendable>(_ ask: @Sendable () async throws -> T) async throws -> T {
    do { return try await ask() } catch let error as NearAIError { throw error } catch {
        if error is CancellationError { try Task.checkCancellation() }
        throw NearAIError.verifierFailure(.unavailable, cause: error)
    }
}

extension NearServices {
    /// `verify`, one report's check, with the SDK's own CPU verifiers behind callbacks that change nothing: each is called once
    /// and what it returned is returned. Intel's is called twice, at once and in no order, when there is a Compose Manager's
    /// quote: never keep that one's fields as the report's. The documents are checked here, around the CPU's verifier alone:
    /// around the whole report, a refused deployment would empty the files, and good ones would stay unwritten.
    func watched(_ report: AttestationReport, documents: [String: Set<String>], _ verify: @Sendable (CPUVerifiers) async throws -> VerifiedAttestation) async throws -> NearVerified {
        let seen = Seen(), intel = IntelCPUVerifier.default(environment: environment), amd = AMDCPUVerifier.default(environment: environment)
        let all = documents.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        let cpu = CPUVerifiers(
            intel: IntelCPUVerifier { quote in
                let result = try await orCouldntCheck { try await checked(documents[quote] ?? all) { try await intel(quote) } }
                if NearGPUEvidence.sameHex(quote, report.intelQuote) { seen.keep(NearHardware(result)) }
                return result
            },
            amd: AMDCPUVerifier { evidence in
                let result = try await orCouldntCheck { try await checked(all) { try await amd(evidence) } }
                seen.keep(NearHardware(result))
                return result
            })
        return NearVerified(report: try await verify(cpu), hardware: seen.hardware)
    }
}

extension NearSDK {
    /// What the SDK does to a quote inside a report's check, for a quote checked by itself: the SDK's verifier says what the
    /// quote says and refuses nothing. In the SDK's order and with its codes, so the outcome table reads them alike.
    static func accept(status: NearAIVerifier.TCBStatus, debug: Bool, reportData: Data, mrConfigID: Data, rtmr3: Data) throws {
        guard reportData.count == 64, mrConfigID.count == 48, rtmr3.count == 48, TCBPolicy.knownStatuses.contains(status) else { throw NearAIError.teemoons(.quoteInvalidResult) }
        guard !debug else { throw NearAIError.teemoons(.policyDebugEnabled) }
        guard acceptedTCB.contains(status) else { throw NearAIError.teemoons(.policyTCBStatusNotAllowed, details: ["actual": .string(status.rawValue)]) }
    }
}
