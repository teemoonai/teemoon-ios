//
//  TCB.swift
//  SEVSNPVerifier
//
//  The firmware floor's types. The report's own signature, chain and revocation are near.ai's SDK's to check.
//

import Foundation

/// The lowest TCB accepted for one CPU, named as AMD's security bulletins name it.
public struct TCBRequirement: Equatable, Sendable {
    /// CPUID Fn0000_0001 EAX in lowercase hex, e.g. "00b00f21".
    public let cpuid: String
    public let minimum: SNPTCB

    public init(cpuid: String, minimum: SNPTCB) {
        self.cpuid = cpuid.lowercased(); self.minimum = minimum
    }
}

public enum TCBStatus: Equatable, Sendable {
    /// The reported, committed and launch TCBs all meet every requirement listed for the report's CPU.
    case upToDate
    case outOfDate
    /// No requirement names this CPU: nothing was judged. Never read this as a pass.
    case notJudged
}
