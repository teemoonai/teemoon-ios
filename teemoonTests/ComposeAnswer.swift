//
//  ComposeAnswer.swift
//  teemoonTests
//
//  What the reader of Compose files makes of one, as JSON: for `ComposeLibraryTests` and for the trial (`tools/compose-trial`), whose
//  judge writes the same fields. Android writes the same text for the same file.
//

import Foundation
#if canImport(teemoon)
@testable import teemoon
#endif

private func quoted(_ text: String) -> String {
    var out = "\""
    for c in text.utf16 {
        if c < 0x20 || c > 0x7E || c == 0x22 || c == 0x5C { out += String(format: "\\u%04x", Int(c)) } else { out.unicodeScalars.append(Unicode.Scalar(UInt8(c))) }
    }
    return out + "\""
}
private func list(_ items: [String]) -> String { "[" + items.joined(separator: ",") + "]" }
private func object(_ pairs: [(String, String)]) -> String { "{" + pairs.map { quoted($0.0) + ":" + $0.1 }.joined(separator: ",") + "}" }
private func json(_ said: Said?) -> String { said.map { $0.text.map(quoted) ?? "{\"unknown\":1}" } ?? "null" }
private func json(_ said: [Said]?) -> String { said.map { list($0.map(json)) } ?? "null" }
private func json(_ mounts: [ComposeFile.Mount]) -> String { list(mounts.map { list([json($0.source), json($0.target)]) }) }
private func json(_ variables: ComposeFile.Variables) -> String { object(variables.map { ($0.name, json($0.value)) }) }

private func json(_ s: ComposeFile.Service) -> String {
    var hosts: [(String, [String])] = []
    for (name, address) in s.hosts {
        if let at = hosts.firstIndex(where: { $0.0.isExactly(name) }) { hosts[at].1.append(json(address)) } else { hosts.append((name, [json(address)])) }
    }
    let all: [(String, String)] = [
        ("raw_image", s.image.map { quoted($0.raw) } ?? "null"), ("image", json(s.image)), ("build", "\(s.isBuilt)"), ("dockerfile", json(s.dockerfile)),
        ("pull_policy", json(s.pullPolicy)), ("container_name", json(s.containerName)), ("network_mode", json(s.networkMode)),
        ("pid", json(s.pid)), ("runtime", json(s.runtime)), ("privileged", "\(s.isPrivileged)"), ("devices", "\(s.hasDevices)"), ("cap_add", json(s.capabilities)),
        ("command", json(s.command)), ("entrypoint", json(s.entrypoint)), ("environment", json(s.environment)), ("labels", json(s.labels)),
        ("ports", "\(s.hasPorts)"), ("env_file", "\(s.hasEnvFile)"), ("volumes", json(s.volumes)), ("tmpfs", json(s.tmpfs)),
        ("configs", json(s.configs)), ("secrets", json(s.secrets)), ("links", json(s.links)),
        ("extra_hosts", object(hosts.map { ($0.0, list($0.1)) })), ("networks", object(s.networks.map { ($0.name, json($0.aliases)) })),
    ]
    return object(all.filter { !["null", "false", "[]", "{}"].contains($0.1) })
}

/// What the reader makes of a file: `{"refused": why}`, or its services, configs and networks, each without what it doesn't say.
/// `app` is why the app doesn't take a file the reader reads.
func composeAnswer(_ text: String) -> String {
    do {
        let file = try ComposeFile(text)
        var all = [("services", object(file.services.map { ($0.name, json($0)) }))]
        if !file.configs.isEmpty { all.append(("configs", object(file.configs.map { ($0.name, json($0.content)) }))) }
        if !file.internalNetworks.isEmpty { all.append(("internal", list(file.internalNetworks.map(quoted)))) }
        if let why = ComposeText.refusal(text) { all.append(("app", quoted(why))) }
        return object(all)
    } catch { return object([("refused", quoted((error as? ComposeUnread)?.why ?? "\(error)"))]) }
}
