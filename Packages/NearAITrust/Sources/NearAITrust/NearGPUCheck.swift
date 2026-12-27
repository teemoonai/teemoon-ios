import Foundation
import NearAIInferenceSDK

/// NVIDIA's verdict on one report's GPU evidence, in the shapes the app's rows already have.
public enum NearGPUVerdict: Sendable, Equatable {
    case verified
    /// NVIDIA answered, and the answer or its token says no. Hard.
    case rejected(Rejection)
    /// The token's times don't fit this phone's clock, past the two minutes of leeway. Blocks; never NVIDIA's "no".
    case clock
    /// NVIDIA couldn't be asked, or is changing its keys. Soft.
    case unreachable(String)
    /// This phone couldn't finish the check. Blocks.
    case notChecked(String)

    public enum Rejection: Sendable, Equatable { case verdict, signature, token, response }

    static func refused(_ error: NearAIError) -> NearGPUVerdict {
        switch NearSDK.outcome(error, on: .nvidia) {
        case .soft: return .unreachable(NearSDK.unknownNVIDIAKey(error) ? "nvidia's keys don't hold the one its token names" : error.words)
        case .hard:
            if error.code == .gpuAttestationRejected { return .rejected(.verdict) }
            guard error.code == .gpuJWTVerificationFailed else { return .rejected(.response) }
            return .rejected(error.text("reason") == "invalid_signature" ? .signature : .token)
        default: return error.code == .gpuJWTVerificationFailed ? .clock : .notChecked(error.words)
        }
    }
}

/// A listed report goes to the SDK without its GPU evidence: NVIDIA out of reach must not cost the verified key, and the app
/// asks NVIDIA itself (`NRASService`). Nothing in the SDK then stops a send before NVIDIA answered: the app's send gate must.
/// Never hand the SDK a GPU callback that returns before NVIDIA did: its result would say "verified" about a GPU nobody checked.
public enum NearGPUEvidence {
    /// `report` without its evidence, once that evidence names the nonce of this request: a replayed one is refused here,
    /// before anything is asked. Evidence that is absent is teemoon's own line.
    static func takenOut(of report: AttestationReport, asked nonce: String) throws -> AttestationReport {
        guard let payload = report.nvidiaPayload else { return report }
        guard let named = Self.nonce(of: payload), sameHex(named, nonce) else { throw NearAIError.teemoons(.bindingNonceMismatch) }
        var shown = report
        shown.nvidiaPayload = nil
        return shown
    }

    /// The SDK never vouches for a GPU it was not shown.
    static func unvouched(_ verified: VerifiedAttestation) throws -> VerifiedAttestation {
        guard verified.gpuEvidence == .notProvided else { throw NearAIError.teemoons(.gpuAttestationRejected) }
        return verified
    }

    /// The nonce the evidence names. Named twice, in any case, it names none: two readers would each take another one.
    public static func nonce(of payload: String) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { return nil }
        let named = memberNames(payload).filter { $0.lowercased() == "nonce" }
        return named.count == 1 ? object[named[0]] as? String : nil
    }

    /// The names of a JSON object's own members as written, each time one is; what is inside a member is not read.
    private static func memberNames(_ json: String) -> [String] {
        let bytes = Array(json.utf8)
        var names: [String] = [], depth = 0, i = 0
        while i < bytes.count {
            switch bytes[i] {
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
            case UInt8(ascii: "\""):
                let start = i
                i += 1
                while i < bytes.count, bytes[i] != UInt8(ascii: "\"") { i += bytes[i] == UInt8(ascii: "\\") ? 2 : 1 }
                guard depth == 1, i < bytes.count else { break }
                if bytes[(i + 1)...].first(where: { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }) == UInt8(ascii: ":"),
                   let name = (try? JSONSerialization.jsonObject(with: Data(bytes[start...i]), options: .fragmentsAllowed)) as? String { names.append(name) }
            default: break
            }
            i += 1
        }
        return names
    }

    /// An optional 0x, then the same bytes.
    public static func sameHex(_ a: String, _ b: String) -> Bool {
        func read(_ text: String) -> Data? { bytes(ofHex: ["0x", "0X"].contains(text.prefix(2)) ? String(text.dropFirst(2)) : text).flatMap { $0.isEmpty ? nil : $0 } }
        return read(a) != nil && read(a) == read(b)
    }
}

extension NearServices {
    /// `payload` exactly as near.ai served it. Whose nonce it answers is the app's own check, before this. Throws only
    /// `CancellationError`: a check the caller gave up is no answer of NVIDIA's.
    public func gpuEvidence(_ payload: String) async throws -> NearGPUVerdict {
        do {
            try await gpu.verify(payload: payload)
            failures.note(.gpu(payload), [])
            return .verified
        } catch let error as NearAIError {
            failures.note(.gpu(payload), [NearFailure(error, on: .nvidia)])
            return .refused(error)
        } catch {
            try Task.checkCancellation()
            return .unreachable("\(error)")
        }
    }
}
