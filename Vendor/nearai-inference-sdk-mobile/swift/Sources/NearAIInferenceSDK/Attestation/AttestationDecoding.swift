// Ported from nearai/inference-sdk go/api.go, decodeAttestation (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

enum AttestationDecoding {
    static func invalid(_ cause: (any Error)? = nil) -> NearAIError { NearAIError(.apiInvalidResponse, cause: cause) }

    static func hexSize(_ text: String, _ size: Int) -> [UInt8]? {
        guard let bytes = Hex.decode(text), bytes.count == size else { return nil }
        return bytes
    }

    static func signingBytes(algo: String, address: String) -> (SigningAlgorithm, [UInt8])? {
        guard let algorithm = SigningAlgorithm.allCases.first(where: { sameBytes($0.rawValue, algo) }),
            let bytes = hexSize(address, algorithm == .ed25519 ? 32 : 20)
        else { return nil }
        return (algorithm, bytes)
    }

    private struct Manager {
        var actions: [ComposeManagerAction]?
        var actionsHash = ""
        var nonce = ""
        var quote = ""
        var eventLog: RawJSON?
        var reportData = ""

        mutating func decode(_ raw: RawJSON) throws {
            try GoStruct.decode(raw, fields: ["actions", "actions_hash", "nonce", "quote", "event_log", "report_data"]) { field, value in
                switch field {
                case "actions":
                    if value.isNull {
                        actions = nil
                    } else {
                        guard let elements = value.elements() else { throw GoStruct.Mismatch() }
                        actions = try elements.map { element in
                            guard let action = ComposeManagerAction.decode(element) else { throw GoStruct.Mismatch("an action is not well formed") }
                            return action
                        }
                    }
                case "actions_hash": try GoStruct.string(value, &actionsHash)
                case "nonce": try GoStruct.string(value, &nonce)
                case "quote": try GoStruct.string(value, &quote)
                case "event_log": eventLog = value
                default: try GoStruct.string(value, &reportData)
                }
            }
        }
    }

    private static let reportFields = [
        "request_nonce", "signing_algo", "signing_address", "dstack_attestation", "intel_quote", "event_log", "info",
        "compose_manager_attestation", "report_data", "signing_public_key", "nvidia_payload", "tls_cert_fingerprint", "model_name", "key_mode",
    ]

    static func decode(_ data: RawJSON?, model: Bool) throws -> AttestationReport {
        var nonce = "", algo = "", address = "", quote = "", report = "", publicKey = "", fingerprint = "", modelName = "", keyMode = ""
        var dstackRaw: RawJSON?, eventLog: RawJSON?, tcbRaw: RawJSON?, vmConfigRaw: RawJSON?
        var instanceID = ""
        var gpu: String?
        var manager: Manager?
        do {
            try GoStruct.decode(data, fields: reportFields) { field, value in
                switch field {
                case "request_nonce": try GoStruct.string(value, &nonce)
                case "signing_algo": try GoStruct.string(value, &algo)
                case "signing_address": try GoStruct.string(value, &address)
                case "dstack_attestation": dstackRaw = value
                case "intel_quote": try GoStruct.string(value, &quote)
                case "event_log": eventLog = value
                case "info":
                    try GoStruct.decode(value, fields: ["vm_config", "tcb_info", "instance_id"]) { inner, innerValue in
                        switch inner {
                        case "vm_config":
                            if innerValue.holdsNumberOutsideFloat64 { throw GoStruct.Mismatch() }
                            vmConfigRaw = innerValue
                        case "tcb_info": tcbRaw = innerValue
                        default: try GoStruct.string(innerValue, &instanceID)
                        }
                    }
                case "compose_manager_attestation":
                    if value.isNull {
                        manager = nil
                    } else {
                        var current = manager ?? Manager()
                        try current.decode(value)
                        manager = current
                    }
                case "report_data": try GoStruct.string(value, &report)
                case "signing_public_key": try GoStruct.string(value, &publicKey)
                case "nvidia_payload": try GoStruct.optionalString(value, &gpu)
                case "tls_cert_fingerprint": try GoStruct.string(value, &fingerprint)
                case "model_name": try GoStruct.string(value, &modelName)
                default: try GoStruct.string(value, &keyMode)
                }
            }
        } catch {
            throw invalid(error)
        }
        if let manager, manager.actions == nil || manager.nonce.isEmpty || manager.quote.isEmpty || manager.eventLog == nil || manager.actionsHash.isEmpty {
            throw invalid()
        }
        var tcb = tcbRaw
        if let text = tcb?.string { tcb = GoJSON.read(Array(text.utf8)) } else if let given = tcb, given.isNull { tcb = nil }
        var compose: String?
        do {
            try GoStruct.decode(tcb, fields: ["app_compose"]) { _, value in try GoStruct.optionalString(value, &compose) }
        } catch {
            throw invalid(error)
        }
        guard let compose else { throw invalid() }
        let vmConfig = vmConfigRaw?.string ?? ""
        var dstack = ""
        if model, let dstackRaw {
            guard let text = dstackRaw.string, !text.isEmpty else { throw invalid() }
            dstack = text
            if eventLog == nil { eventLog = GoJSON.read(Array("[]".utf8)) }
        } else if quote.isEmpty || eventLog == nil {
            throw invalid()
        }
        guard hexSize(nonce, 32) != nil else { throw invalid() }
        guard let (algorithm, _) = signingBytes(algo: algo, address: address) else { throw invalid() }
        return AttestationReport(
            vmConfig: vmConfig,
            composeManagerAttestation: manager.map {
                ComposeManagerAttestation(
                    actions: $0.actions, actionsHash: $0.actionsHash, nonce: $0.nonce, intelQuote: $0.quote,
                    eventLog: $0.eventLog.map { EventLog(json: $0) }, reportedQuoteData: $0.reportData)
            },
            nonce: nonce, signer: SigningIdentity(signingAlgorithm: algorithm, signingAddress: address), dstackAttestation: dstack, intelQuote: quote,
            eventLog: eventLog.map { EventLog(json: $0) }, appCompose: compose, reportedQuoteData: report, signingPublicKey: publicKey,
            nvidiaPayload: gpu, spkiFingerprint: fingerprint, modelName: modelName, keyMode: keyMode, instanceID: instanceID)
    }

    struct OHTTPFields {
        var algo = "", key = "", config = "", signature = ""

        var attestation: OHTTPAttestation {
            OHTTPAttestation(
                signingAlgorithm: SigningAlgorithm.allCases.first { sameBytes($0.rawValue, algo) }, signingKey: key, keyConfig: config, signature: signature)
        }
    }

    static func ohttp(_ raw: RawJSON, into current: inout OHTTPFields?) throws {
        if raw.isNull {
            current = nil
            return
        }
        var fields = current ?? OHTTPFields()
        try GoStruct.decode(raw, fields: ["signing_algo", "signing_key", "key_config", "signature"]) { field, value in
            switch field {
            case "signing_algo": try GoStruct.string(value, &fields.algo)
            case "signing_key": try GoStruct.string(value, &fields.key)
            case "key_config": try GoStruct.string(value, &fields.config)
            default: try GoStruct.string(value, &fields.signature)
            }
        }
        current = fields
    }
}
