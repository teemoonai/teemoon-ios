import Foundation
import NearAIInferenceSDKTestSupport
import Testing

@testable import NearAIInferenceSDK

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

@Suite struct ReceiptsTests {
    let vectors = fixture("test-fixtures/response-signatures.json") as! [String: Any]

    func identity(_ o: [String: Any]) -> SigningIdentity {
        SigningIdentity(signingAlgorithm: SigningAlgorithm(rawValue: o.str("signingAlgo"))!, signingAddress: o.str("signingAddress"))
    }

    func signature(_ s: [String: Any]) -> CompletionSignature {
        CompletionSignature(kind: .init(rawValue: s.str("kind")), signedText: s.str("signedText"), signature: s.str("signature"), signer: identity(s.obj("signer")))
    }

    func with(_ sig: CompletionSignature, _ change: (inout CompletionSignature) -> Void) -> CompletionSignature {
        var copy = sig
        change(&copy)
        return copy
    }

    typealias Verify = (Data, Data, CompletionSignature, VerifiedAttestation) throws -> Void

    @Test func signaturesBindExactBytesAndKind() throws {
        let request = Data(vectors.str("request").utf8)
        let response = Data(vectors.str("response").utf8)
        let signatures = vectors.list("signatures")
        #expect(signatures.map { $0.str("kind") + "/" + $0.obj("signer").str("signingAlgo") } == ["gateway/ed25519", "provider_tee/ed25519", "gateway/ecdsa", "provider_tee/ecdsa"])
        for s in signatures {
            let sig = signature(s)
            let algo = sig.signer.signingAlgorithm
            let evidence = VerifiedAttestation.forTest(signer: sig.signer)
            let verify: Verify =
                sig.kind == "provider_tee"
                ? { try $3.verifyModelResponse(request: $0, response: $1, signature: $2) }
                : { try $3.verifyGatewayResponse(request: $0, response: $1, signature: $2) }
            try verify(request, response, sig, evidence)
            let address = sig.signer.signingAddress.hasPrefix("0x") ? String(sig.signer.signingAddress.dropFirst(2)) : sig.signer.signingAddress
            let normalized = with(sig) {
                $0.signer = SigningIdentity(signingAlgorithm: algo, signingAddress: "0X" + address.uppercased())
                $0.signature = "0X" + sig.signature.uppercased()
            }
            try verify(request, response, normalized, evidence)
            if sig.kind == "provider_tee" {
                let invalid = vectors.list("invalidModelRequests")
                #expect(invalid.count == 6)
                for c in invalid {
                    let e = expectCode(.signaturePayloadMismatch, c.str("request")) { try verify(Data(c.str("request").utf8), response, sig, evidence) }
                    #expect(e?.details == ["source": "request_model", "reason": .string(c.str("reason"))], "\(c.str("request"))")
                }
            }
            let signerCases = vectors.list("signerCases")
            #expect(signerCases.count == 6)
            for c in signerCases {
                let replacement = identity(c.obj(algo.rawValue))
                let code = ErrorCode(c.str("code"))
                switch c.str("target") {
                case "receipt": expectCode(code, c.str("name")) { try verify(request, response, with(sig) { $0.signer = replacement }, evidence) }
                case "attestation": expectCode(code, c.str("name")) { try verify(request, response, sig, VerifiedAttestation.forTest(signer: replacement)) }
                default: Issue.record("unknown signer target")
                }
            }
            let raw = unhex(sig.signature)
            if algo == .ecdsa {
                let original = Int(raw[64])
                let variants = vectors.list("ecdsaRecoveryBytes")
                #expect(variants.count == 15)
                for v in variants {
                    var changedRaw = raw
                    changedRaw[64] = UInt8(v.int("value"))
                    let changed = with(sig) { $0.signature = Hex.encode(changedRaw) }
                    if (v["equivalentTo"] as? NSNumber)?.intValue == original {
                        try verify(request, response, changed, evidence)
                    } else {
                        expectCode(.signatureInvalid, "v \(v.int("value"))") { try verify(request, response, changed, evidence) }
                    }
                }
            }
            expectCode(.signaturePayloadMismatch) { try verify(request, response + Data([0x20]), sig, evidence) }
            expectCode(.signaturePayloadMismatch) { try verify(request + Data([0x20]), response, sig, evidence) }
            expectCode(.signatureKindMismatch) { try verify(request, response, with(sig) { $0.kind = sig.kind == "gateway" ? "provider_tee" : "gateway" }, evidence) }
            expectCode(.signaturePayloadMismatch) { try verify(request, response, with(sig) { $0.signedText += "x" }, evidence) }
            let malformed = expectCode(.signatureFormatInvalid) { try verify(request, response, with(sig) { $0.signature = "gg" }, evidence) }
            #expect(malformed?.details == ["field": "signature", "reason": "invalid_hex"])
            let short = expectCode(.signatureFormatInvalid) { try verify(request, response, with(sig) { $0.signature = "00" }, evidence) }
            #expect(short?.details == ["field": "signature", "reason": "wrong_length", "expectedBytes": .int(algo == .ecdsa ? 65 : 64), "actualBytes": 1])
            for i in 0..<64 {
                var flippedRaw = raw
                flippedRaw[i] ^= 1
                expectCode(.signatureInvalid, "byte \(i)") { try verify(request, response, with(sig) { $0.signature = Hex.encode(flippedRaw) }, evidence) }
            }
        }
    }

    @Test func checksRunInUpstreamsOrder() {
        let sig = signature(vectors.list("signatures")[0])
        let request = Data(vectors.str("request").utf8)
        let response = Data(vectors.str("response").utf8)
        let other = VerifiedAttestation.forTest(signer: SigningIdentity(signingAlgorithm: .ed25519, signingAddress: String(repeating: "11", count: 32)))
        let bogus = SigningIdentity(signingAlgorithm: .ed25519, signingAddress: "gg")
        let everythingWrong = CompletionSignature(kind: "provider_tee", signedText: "x", signature: "gg", signer: bogus)
        expectCode(.signatureKindMismatch) { try other.verifyGatewayResponse(request: request, response: response, signature: everythingWrong) }
        expectCode(.signaturePayloadMismatch) {
            try other.verifyGatewayResponse(request: request, response: response, signature: with(sig) { $0.signedText = "x"; $0.signature = "gg" })
        }
        let address = expectCode(.signatureFormatInvalid) {
            try other.verifyGatewayResponse(request: request, response: response, signature: with(sig) { $0.signature = "gg"; $0.signer = bogus })
        }
        #expect(address?.details["field"] == "signer.signingAddress")
        expectCode(.signatureInvalid) {
            try other.verifyGatewayResponse(request: request, response: response, signature: with(sig) { $0.signature = String(repeating: "00", count: 64) })
        }
        expectCode(.signatureSignerMismatch) { try other.verifyGatewayResponse(request: request, response: response, signature: sig) }
        let modelSig = signature(vectors.list("signatures")[1])
        expectCode(.signatureKindMismatch) {
            try VerifiedAttestation.forTest(signer: modelSig.signer).verifyGatewayResponse(request: request, response: response, signature: modelSig)
        }
        expectCode(.signatureKindMismatch) {
            try VerifiedAttestation.forTest(signer: sig.signer).verifyModelResponse(request: request, response: response, signature: sig)
        }
    }

    @Test func theModelIsReadAsGoReadsIt() {
        let sig = signature(vectors.list("signatures")[1])
        let evidence = VerifiedAttestation.forTest(signer: sig.signer)
        let response = Data(vectors.str("response").utf8)
        func reason(_ request: String) -> DetailValue? {
            expectCode(.signaturePayloadMismatch, request) {
                try evidence.verifyModelResponse(request: Data(request.utf8), response: response, signature: sig)
            }?.details["reason"]
        }
        #expect(reason("null") == "missing_model")
        #expect(reason(#"{"model":null}"#) == "missing_model")
        #expect(reason(#"{"model":["canonical-model"]}"#) == "missing_model")
        #expect(reason("\"canonical-model\"") == "missing_model")
        #expect(reason(#"{"model":"canonical-model"} x"#) == "invalid_json")
        #expect(reason("") == "invalid_json")
        #expect(reason(#"{"model":"canonical-model","model":"other"}"#) == nil)
        #expect(reason(#"{"model": "canonical-model"}"#) == nil)
        #expect(reason(#"{"model":"other","model":"canonical-model"}"#) == nil)
    }
}

@Suite struct AppSeamsTests {
    static func table(_ name: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/high-level/bindings/\(name).json"))) as! [String: Any]
    }

    static func reason(_ error: NearAIError?) -> String? {
        guard let error, error.code == .gpuJWTVerificationFailed, case .string(let reason)? = error.details["reason"] else { return nil }
        return reason
    }

    static func sha256(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }

    struct Answer: Equatable {
        var code: String
        var details: [String: DetailValue]
    }

    static func answer(_ check: () throws -> Void) -> Answer? {
        do {
            try check()
            return nil
        } catch let error as NearAIError {
            return Answer(code: error.code.rawValue, details: error.details)
        } catch {
            return Answer(code: "\(error)", details: [:])
        }
    }

    static var vectors: [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(Repo.bytes("test-fixtures/response-signatures.json"))) as! [String: Any]
    }

    static func identity(_ o: [String: Any]) -> SigningIdentity {
        SigningIdentity(signingAlgorithm: SigningAlgorithm(rawValue: o["signingAlgo"] as! String)!, signingAddress: o["signingAddress"] as! String)
    }

    static func receipt(_ kind: String, _ text: String, _ signature: String, _ signer: SigningIdentity) -> CompletionSignature {
        CompletionSignature(kind: .init(rawValue: kind), signedText: text, signature: signature, signer: signer)
    }

    @Test func aReceiptCheckedFromDigestsAnswersAsFromBytes() throws {
        let request = Data((Self.vectors["request"] as! String).utf8)
        let response = Data((Self.vectors["response"] as! String).utf8)
        let model = "canonical-model"
        #expect(String(decoding: request, as: UTF8.self).contains("\"model\":\"\(model)\""))
        var compared = 0
        for s in Self.vectors["signatures"] as! [[String: Any]] {
            let signer = Self.identity(s["signer"] as! [String: Any])
            let kind = s["kind"] as! String, text = s["signedText"] as! String, signature = s["signature"] as! String
            let good = Self.receipt(kind, text, signature, signer)
            let others = (Self.vectors["signerCases"] as! [[String: Any]]).map { Self.identity($0[signer.signingAlgorithm.rawValue] as! [String: Any]) }
            let hexLength = (signature.hasPrefix("0x") ? signature.count - 2 : signature.count) / 2
            let receipts =
                [
                    good, Self.receipt(kind == "gateway" ? "provider_tee" : "gateway", text, signature, signer), Self.receipt(kind, text + " ", signature, signer),
                    Self.receipt(kind, text, String(signature.dropLast(2)), signer), Self.receipt(kind, text, String(signature.dropLast(2)) + "zz", signer),
                    Self.receipt(kind, text, String(repeating: "00", count: hexLength), signer),
                ] + others.map { Self.receipt(kind, text, signature, $0) }
            let attestations = [VerifiedAttestation.forTest(signer: signer)] + others.map { VerifiedAttestation.forTest(signer: $0) }
            let bodies = [(request, response), (request + [0x20], response), (request, response + [0x0a])]
            for receipt in receipts {
                for attestation in attestations {
                    for (req, res) in bodies {
                        let label = "\(kind)/\(signer.signingAlgorithm.rawValue) #\(compared)"
                        #expect(
                            Self.answer { try attestation.verifyModelResponse(request: req, response: res, signature: receipt) }
                                == Self.answer {
                                    try attestation.verifyModelResponse(
                                        model: model, requestSHA256: Self.sha256(req), responseSHA256: Self.sha256(res), signature: receipt)
                                }, "model, \(label)")
                        #expect(
                            Self.answer { try attestation.verifyGatewayResponse(request: req, response: res, signature: receipt) }
                                == Self.answer {
                                    try attestation.verifyGatewayResponse(requestSHA256: Self.sha256(req), responseSHA256: Self.sha256(res), signature: receipt)
                                }, "gateway, \(label)")
                        compared += 1
                    }
                }
            }
            let attestation = attestations[0]
            let (q, r) = (Self.sha256(request), Self.sha256(response))
            if kind == "provider_tee" {
                #expect(Self.answer { try attestation.verifyModelResponse(model: model, requestSHA256: q, responseSHA256: r, signature: good) } == nil)
                #expect(
                    Self.answer { try attestation.verifyModelResponse(model: model + "-2", requestSHA256: q, responseSHA256: r, signature: good) }?.code
                        == "signature.payload_mismatch")
                #expect(
                    Self.answer { try attestation.verifyModelResponse(model: "", requestSHA256: q, responseSHA256: r, signature: good) }
                        == Answer(code: "signature.payload_mismatch", details: ["source": "request_model", "reason": "missing_model"]))
                #expect(
                    Self.answer { try attestation.verifyModelResponse(model: model, requestSHA256: r, responseSHA256: q, signature: good) }?.code
                        == "signature.payload_mismatch")
            } else {
                #expect(Self.answer { try attestation.verifyGatewayResponse(requestSHA256: q, responseSHA256: r, signature: good) } == nil)
                #expect(Self.answer { try attestation.verifyGatewayResponse(requestSHA256: r, responseSHA256: q, signature: good) }?.code == "signature.payload_mismatch")
            }
        }
        #expect(compared == 4 * 12 * 7 * 3)
    }

    @Test func aDigestIsExactly32BytesOrInputInvalid() throws {
        let request = Data((Self.vectors["request"] as! String).utf8)
        let response = Data((Self.vectors["response"] as! String).utf8)
        let good = Self.sha256(request)
        for s in Self.vectors["signatures"] as! [[String: Any]] {
            let signer = Self.identity(s["signer"] as! [String: Any])
            let receipt = Self.receipt(s["kind"] as! String, s["signedText"] as! String, s["signature"] as! String, signer)
            let attestation = VerifiedAttestation.forTest(signer: signer)
            for size in [0, 1, 20, 31, 33, 48, 64] {
                let wrong = Data(repeating: 7, count: size)
                for kind in [receipt, Self.receipt("other", "", "", signer)] {
                    let checks: [(String, () throws -> Void)] = [
                        ("requestSHA256", { try attestation.verifyModelResponse(model: "m", requestSHA256: wrong, responseSHA256: good, signature: kind) }),
                        ("responseSHA256", { try attestation.verifyModelResponse(model: "", requestSHA256: good, responseSHA256: wrong, signature: kind) }),
                        ("requestSHA256", { try attestation.verifyGatewayResponse(requestSHA256: wrong, responseSHA256: good, signature: kind) }),
                        ("responseSHA256", { try attestation.verifyGatewayResponse(requestSHA256: good, responseSHA256: wrong, signature: kind) }),
                        ("requestSHA256", { try attestation.verifyGatewayResponse(requestSHA256: wrong, responseSHA256: wrong, signature: kind) }),
                    ]
                    for (field, check) in checks {
                        #expect(
                            Self.answer(check)
                                == Answer(
                                    code: "input.invalid",
                                    details: ["field": .string(field), "reason": "wrong_length", "expectedBytes": 32, "actualBytes": .int(size)]),
                            "\(size) bytes, \(field)")
                    }
                }
            }
            let hexText = Data(Hex.encode([UInt8](good)).utf8)
            #expect(Self.answer { try attestation.verifyGatewayResponse(requestSHA256: hexText, responseSHA256: Self.sha256(response), signature: receipt) }?.code == "input.invalid")
            #expect(Self.answer { try attestation.verifyGatewayResponse(requestSHA256: request, responseSHA256: response, signature: receipt) }?.code == "input.invalid")
        }
        #expect(Bytes.sha256([UInt8](request)) == [UInt8](good))
    }
}
