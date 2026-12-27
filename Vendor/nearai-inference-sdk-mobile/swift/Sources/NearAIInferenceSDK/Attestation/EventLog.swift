// Ported from nearai/inference-sdk go/verification.go, replayEvents (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import NearAIVerifier

/// The RTMR3 event log of a report.
public struct EventLog: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var imr: UInt32?
        public var eventType: UInt32
        public var event: String
        public var eventPayload: String
        /// Hex. Empty for a dstack runtime event, whose digest is computed.
        public var digest: String?

        public init(imr: UInt32? = nil, eventType: UInt32 = 0, event: String = "", eventPayload: String = "", digest: String? = nil) {
            self.imr = imr
            self.eventType = eventType
            self.event = event
            self.eventPayload = eventPayload
            self.digest = digest
        }
    }

    public let entries: [Entry]?

    public init(entries: [Entry]) {
        self.entries = entries
    }

    public init(json: Data) {
        entries = GoJSON.read([UInt8](json)).flatMap(EventLog.decode)
    }

    init(json: RawJSON) {
        entries = EventLog.decode(json)
    }

    static func decode(_ json: RawJSON) -> [Entry]? {
        let raw = json.string.map { GoJSON.read(Array($0.utf8)) } ?? json
        guard let elements = raw?.elements() else { return nil }
        var entries: [Entry] = []
        entries.reserveCapacity(elements.count)
        do {
            for element in elements {
                var entry = Entry()
                try GoStruct.decode(element, fields: ["imr", "event_type", "event", "event_payload", "digest"]) { field, value in
                    switch field {
                    case "imr": try GoStruct.optionalUInt32(value, &entry.imr)
                    case "event_type": try GoStruct.uint32(value, &entry.eventType)
                    case "event": try GoStruct.string(value, &entry.event)
                    case "event_payload": try GoStruct.string(value, &entry.eventPayload)
                    default: try GoStruct.optionalString(value, &entry.digest)
                    }
                }
                entries.append(entry)
            }
        } catch {
            return nil
        }
        return entries
    }

    static let runtimeEventType: UInt32 = 0x0800_0001

    /// The replayed register 3 must equal the authenticated RTMR3.
    static func replay(_ log: EventLog?, expected: [UInt8], composeHash: [UInt8]) throws -> RuntimeMeasurements {
        let invalid = NearAIError(.measurementEventLogInvalid)
        func mismatch(_ reason: String) -> NearAIError { .detail(.measurementRTMR3Mismatch, "reason", .string(reason)) }
        guard let entries = log?.entries else { throw invalid }
        // Compare bytes: Swift strings also equate canonically equal text.
        let read = ["instance-id", "mr-kms", "app-id", "os-image-hash", "compose-hash"].map { [UInt8]($0.utf8) }
        var named: [[UInt8]: String] = [:]
        var replayed = [UInt8](repeating: 0, count: 48)
        var hasEvents = false
        var boot = true
        for entry in entries {
            guard let imr = entry.imr, let stated = entry.digest else { throw invalid }
            if imr != 3 { continue }
            hasEvents = true
            let name = [UInt8](entry.event.utf8)
            guard entry.eventType == runtimeEventType, !name.contains(UInt8(ascii: ":")) else { throw invalid }
            guard let payload = Hex.decodePlain(Hex.withoutPrefix(entry.eventPayload)) else { throw invalid }
            let colon = UInt8(ascii: ":")
            let digest = Bytes.sha384([0x01, 0x00, 0x00, 0x08, colon] + name + [colon] + payload)
            if !stated.isEmpty && !Hex.same(stated, Hex.encode(digest)) { throw invalid }
            replayed = Bytes.sha384(replayed + digest)
            if !boot { continue }
            if name == [UInt8]("system-ready".utf8) {
                boot = false
            } else if read.contains(name) {
                if named.updateValue(entry.eventPayload, forKey: name) != nil { throw invalid }
            }
        }
        if !hasEvents { throw mismatch("no_events") }
        if boot { throw mismatch("missing_system_ready") }
        if replayed != expected { throw mismatch("replay_mismatch") }
        func value(_ name: String) -> String? { named[[UInt8](name.utf8)] }
        if let compose = value("compose-hash"), !Hex.same(compose, Hex.encode(composeHash)) { throw NearAIError(.measurementAppComposeMRConfigIDMismatch) }
        // An instance ID that is not 20 bytes counts as absent.
        let instance = value("instance-id").flatMap { Hex.decode($0) }.flatMap { $0.count == 20 ? Hex.encode($0) : nil }
        return RuntimeMeasurements(
            appID: value("app-id"), mrKMS: value("mr-kms"), instanceID: instance, snpLaunchMeasurement: nil, osImageHash: value("os-image-hash"),
            composeHash: value("compose-hash"))
    }
}

extension RuntimeMeasurements {
    var absentAsNil: RuntimeMeasurements {
        func present(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
        return RuntimeMeasurements(
            appID: present(appID), mrKMS: present(mrKMS), instanceID: present(instanceID), snpLaunchMeasurement: present(snpLaunchMeasurement),
            osImageHash: present(osImageHash), composeHash: present(composeHash))
    }
}
