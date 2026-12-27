//
//  ComputerEngine.swift
//  teemoon
//
//  "what's running on it?" for connect a computer ( 2a): the pick fills the port. Never probe other ports or hosts
//  from this — teemoon only asks the address typed (2b's port probing is not picked). See ComputerSetupTests.
//

import Foundation

enum ComputerEngine: String, CaseIterable, Identifiable {
    case ollama, lmStudio, llamaCpp, other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ollama: return "ollama"
        case .lmStudio: return "lm studio"
        case .llamaCpp: return "llama.cpp"
        case .other: return "other"
        }
    }

    /// The engine's default port; nil for other.
    var port: Int? {
        switch self {
        case .ollama: return 11434
        case .lmStudio: return 1234
        case .llamaCpp: return 8080
        case .other: return nil
        }
    }

    /// The port typed in `host[:port][/path]`; nil when there is none (a bare "host:" is still being typed).
    static func port(in hostPath: String) -> Int? {
        let authority = hostPath.trimmingCharacters(in: .whitespaces).prefix { $0 != "/" }
        guard let colon = authority.lastIndex(of: ":") else { return nil }
        return Int(authority[authority.index(after: colon)...])
    }

    /// `host[/path]` with `port` in place of any port it had; nil takes the port away.
    static func adding(port: Int?, to hostPath: String) -> String {
        let slash = hostPath.firstIndex(of: "/") ?? hostPath.endIndex
        var authority = String(hostPath[..<slash])
        if let colon = authority.lastIndex(of: ":"), authority[authority.index(after: colon)...].allSatisfy(\.isNumber) {
            authority = String(authority[..<colon])
        }
        return authority + (port.map { ":\($0)" } ?? "") + hostPath[slash...]
    }
}

/// What to check when nothing answered at the typed address.
struct NothingAnswered: Equatable {
    var title: String
    var steps: [String]
}

/// The computer form's words. Approved 2026-12-26: the "no reply" title, its first two questions and Ollama's line; the rest is DRAFT.
enum ComputerSetupCopy {
    static let engineQuestion = "what's running on it?"
    static func hostPlaceholder(port: Int) -> String { "192.168.1.20:\(port)" }

    static func nothingAnswered(at address: String, engine: ComputerEngine) -> NothingAnswered {
        let name = switch engine {
        case .ollama: "Ollama"
        case .lmStudio: "LM Studio"
        case .llamaCpp: engine.label
        case .other: "the server"
        }
        var steps = ["is \(name) running?", "is this phone on the same Wi-Fi?"]
        switch engine {
        case .ollama: steps.append("Ollama needs OLLAMA_HOST=0.0.0.0 to answer other devices.")
        case .lmStudio: steps.append("lm studio also needs \"serve on local network\" turned on.")
        case .llamaCpp: steps.append("llama.cpp also needs --host 0.0.0.0 to answer other devices.")
        case .other: steps.append("does it listen on your network, not only on that computer?")
        }
        return NothingAnswered(title: "no reply from \(address)", steps: steps)
    }
}
