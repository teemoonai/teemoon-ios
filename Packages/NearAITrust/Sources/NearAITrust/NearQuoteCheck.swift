import Foundation
import NearAIInferenceSDK

/// One Intel TDX quote's verdict. Only `verified` is a pass.
public enum NearQuoteVerdict: Sendable, Equatable {
    /// Hex is lowercase. The app still holds these fields to its own reading of the quote.
    case verified(tcbStatus: String, mrConfigIDHex: String, reportDataHex: String)
    /// Genuine and signed, at a status teemoon doesn't accept. Hard.
    case statusNotAccepted(String)
    /// Evidence against the quote. Hard.
    case failed(String)
    /// Intel couldn't be reached and nothing usable is kept. `blocks`: no "send anyway" either.
    case unreachable(String, blocks: Bool)
    /// Intel's revocation list is outside its window: this phone's clock, or an old list served. Never evidence, never a send.
    case revocationUnchecked(String)
    /// This phone couldn't finish the check. Never evidence, never a send.
    case notCheckedHere(String, modulesNotLoaded: Bool)

    public var isVerified: Bool { if case .verified = self { true } else { false } }

    /// The answer in the words a debug TD already has (`QuoteChecks.debugTD` in the app).
    static let debugTD = "Debug mode is enabled"

    /// What the SDK's refusal of a quote says. `NearSDK.outcome` is the verdict; this only finds its words.
    static func refused(_ error: NearAIError, on leg: NearSDK.Leg) -> NearQuoteVerdict {
        switch NearSDK.outcome(error, on: leg) {
        case .hard:
            switch error.code {
            case .policyDebugEnabled: return .failed(debugTD)
            case .policyTCBStatusNotAllowed: return .statusNotAccepted(error.text("actual") ?? "")
            case .quoteCollateralUnavailable: return .failed("collateral: \(outage(error))")
            default: return .failed(error.words)
            }
        case .soft: return .unreachable("collateral: \(outage(error))", blocks: false)
        default:
            if error.code == .quoteCollateralUnavailable, error.text("reason") != "body_too_large" {
                return .unreachable("collateral: \(outage(error))", blocks: true)
            }
            if NearSDK.revocationUnchecked(error) { return .revocationUnchecked(error.words) }
            return .notCheckedHere(error.words, modulesNotLoaded: NearSDK.modulesNotLoaded(error))
        }
    }

    private static func outage(_ error: NearAIError) -> String {
        let piece = error.text("collateral").map { " (\($0))" } ?? ""
        switch error.text("reason") {
        case "http_status": return "HTTP \(error.status) from intel\(piece)"
        case "busy": return "intel is busy\(piece)"
        case let reason?: return "\(reason)\(piece): \(error.words)"
        case nil: return "\(error.words)\(piece)"
        }
    }
}

extension NearServices {
    /// One quote by itself: Intel's documents, near.ai's dcap module, the debug bit and `NearSDK.acceptedTCB`, at this
    /// phone's clock. A cancelled caller gets `notCheckedHere`, never a pass.
    public func quote(_ quote: Data) async -> NearQuoteVerdict { await self.quote(quote, by: IntelCPUVerifier.default(environment: environment)) }

    /// Tests stand in what the module says about a quote.
    func quote(_ quote: Data, by intel: IntelCPUVerifier) async -> NearQuoteVerdict {
        do {
            // teemoon's rule before any request: the quote carries its own PCK chain. The SDK would look one up by an
            // encrypted id the quote names.
            let lookup = try await AttestationVerifier(environment: environment).intelCollateralParams(quoteHex: lowerHex(quote))
            do {
                let result = try await checked(KeptDocuments.ofIntel(fmspc: lookup.fmspc, ca: lookup.ca)) { try await intel(lowerHex(quote)) }
                // The verifier applies no policy: a debug TD and any status come back as what the quote says.
                try NearSDK.accept(status: result.tcbStatus, debug: result.debugEnabled, reportData: result.reportData, mrConfigID: result.mrConfigID, rtmr3: result.rtmr3)
                failures.note(.evidence(quote), [], notices: result.advisoryIDs)
                return .verified(tcbStatus: result.tcbStatus.rawValue, mrConfigIDHex: lowerHex(result.mrConfigID), reportDataHex: lowerHex(result.reportData))
            } catch let error as NearAIError {
                return noted(try await quotesOwnFault(error, fmspc: lookup.fmspc) ?? error, quote)
            }
        } catch let error as NearAIError {
            return noted(error, quote)
        } catch {
            failures.note(.evidence(quote), [NearFailure(teemoons: "the check broke off on this phone", sentence: .quoteHere, maker: .intel, isUnfinished: true)])
            return .notCheckedHere("\(error)", modulesNotLoaded: false)
        }
    }

    private func noted(_ error: NearAIError, _ quote: Data) -> NearQuoteVerdict {
        failures.note(.evidence(quote), [NearFailure(error, on: .hardware)])
        return .refused(error, on: .hardware)
    }

    /// The SDK names the first document that failed, the revocation list before the TCB info. A TCB info Intel answers
    /// 404, 400 or 422 for is evidence whatever else is down: never let the list's outage turn that block into an ask.
    private func quotesOwnFault(_ error: NearAIError, fmspc: String) async throws -> NearAIError? {
        guard NearSDK.outcome(error, on: .hardware) == .soft, error.text("collateral") == "pck_crl",
              let url = URL(string: "\(NearAIHosts.intelPCS.absoluteString)/tdx/certification/v4/tcb?fmspc=\(fmspc.uppercased())") else { return nil }
        let request = try TransportRequest(method: "GET", url: url, timeout: environment.timeouts.intelPCS, purpose: .intelPCS)
        guard let answer = try? await environment.transport.send(request) else { return nil }
        var details = error.details
        details["reason"] = "http_status"
        details["collateral"] = "tcb_info"
        details["status"] = .int(answer.status)
        let own = NearAIError(error.code, details: details, isRetryable: error.isRetryable, cause: error.cause)
        return !(200..<300).contains(answer.status) && NearSDK.outcome(own, on: .hardware) == .hard ? own : nil
    }
}
