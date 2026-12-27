//
//  NginxPathTests.swift
//  teemoonTests
//
//  protects: a program teemoon names on a chat's path is where nginx sends the chat (the security review of 2026-12-23). A
//  configuration with `set $x "… location / { proxy_pass http://engine:8000; }";` before the real location was read as passing the
//  chat to `engine`, which dropped a review of the program that really got it. The spellings, and what nginx and Docker Compose did
//  with each, are in Fixtures/nginx, byte for byte Android's files: each is read as nginx reads it, or refused.
//

import CryptoKit
import Foundation
import Testing
@testable import teemoon

@Suite("A chat's path is read from nginx's configuration as nginx reads it")
struct NginxPathTests {
    private static let host = "a.near.ai"
    private static func table(_ name: String) throws -> [[String: Any]] {
        let root = try #require(try JSONSerialization.jsonObject(with: TestFixture.data("nginx/\(name)")) as? [String: Any])
        return try #require(root["cases"] as? [[String: Any]])
    }
    private static func said(_ conf: String) -> String {
        switch NginxText.read(conf, host: host) {
        case .notServed: "not served"
        case .to(let target): ChatPath.serviceName(fromURL: target) ?? "no program in \(target)"
        case .unread: "refused"
        }
    }
    private static let source = ActionLogReading.Source(commit: "c", file: "prod/a.yaml", fileSHA256: String(repeating: "ab", count: 32))
    /// The walk over `text` with every service of it running.
    private static func walk(_ text: String, host: String = host) -> ChatPath.Result {
        let rows = ActionLogReading.serviceNames(inCompose: text).map { ActionLogReading.RunningService(service: $0, source: source, tag: nil, since: nil) }
        return ChatPath.resolve(host: host, running: rows) { _ in text }
    }
    private static func programs(_ path: ChatPath.Result) -> String? {
        if case .path(let hops) = path { hops.map(\.service).joined(separator: " > ") } else { nil }
    }

    @Test func everySpellingIsReadAsNginxReadsItOrRefused() throws {
        let cases = try Self.table("paths.json")
        #expect(cases.count == 108)
        for c in cases {
            let name = try #require(c["name"] as? String), conf = try #require(c["conf"] as? String)
            #expect(Self.said(conf) == c["teemoon"] as? String, "\(name)")
        }
    }

    @Test func theConfigurationIsTheOneDockerGivesNginx() throws {
        let cases = try Self.table("compose-mounts.json")
        #expect(cases.count == 43)
        for c in cases {
            let name = try #require(c["name"] as? String), compose = try #require(c["compose"] as? String)
            #expect((Self.programs(Self.walk(compose)) ?? "refused") == c["teemoon"] as? String, "\(name)")
        }
    }

    /// What a wrong path did: the review of the program that got the chat was dropped as another service's, and the lock stayed green.
    @Test @MainActor func aReviewOfTheProgramThatGotTheChatStays() throws {
        let plain = try #require(try Self.table("compose-mounts.json").first?["compose"] as? String).replacingOccurrences(of: "http://proxy:8000", with: "http://engine:8000")
        let compose = plain.replacingOccurrences(of: "        location /", with: "        set $$x \"a location / { proxy_pass http://proxy:8000; }\";\n        location /")
        #expect(compose != plain, "the quoted text is in the file")
        let page = "manifests/nearai/cvm-compose-files/prod/a/sha256-\(Self.source.fileSHA256).md"
        let audit = AuditIndex(fixedIndex: AuditIndex.Index(
            schema: 1, images: [:], sources: nil, projects: nil, tagAudits: nil,
            manifests: ["\(ProvenanceService.modelComposeRepo)/\(Self.source.file)": [Self.source.fileSHA256]], measured: [], os: [], verdicts: nil,
            verdictClass: [page: "leaks"],
            exposure: [page: .init(summary: "the engine service logs every prompt.", scope_kind: "recipe", services: ["engine"])]))
        let path = Self.walk(compose)
        #expect(path.services == ["nginx", "engine", "model"])
        let counted = ModelNodeAudit.onPath([], trace: .traced(path), runningSources: [Self.source], audit: audit).map { audit.verdictClass(for: $0) }
        #expect(counted == [.leaks])
    }

    /// Swift's own traps, which the shared table can't have: CR LF is one `Character`, a mark joins the brace before it, and U+212A equals K.
    @Test func theTextIsComparedByteForByte() {
        func conf(_ name: String, _ more: String = "") -> String { "server { listen 443 ssl; server_name \(name); \(more)location / { proxy_pass http://proxy:8000; } }" }
        #expect(Self.said(conf("a.near.ai", "#\r\n")) == "proxy")
        #expect(Self.said(conf("a.near.ai", "add_header X y;\u{301} ")) == "refused", "a mark behind a semicolon starts a word")
        #expect(NginxText.read(conf("\u{212A}.near.ai"), host: "k.near.ai") == .notServed)
        #expect(NginxText.read(conf("caf\u{E9}.near.ai"), host: "cafe\u{301}.near.ai") == .notServed)
    }

    /// protects: the promise above, past the shared table. A value of Compose's can be a server wherever it stands, for any host.
    @Test func aVariableOfComposesIsUnreadWhereverItStands() {
        let filled = String(NginxText.filledIn) + "$X"
        for name in ["a.near.ai", "other.ai"] {
            let server = "server { listen 443 ssl; server_name \(name); location / { proxy_pass http://proxy:8000; } }"
            for before in ["map $a $b { x \(filled); }\n", "map $a $b { map $c $d { x \(filled); } }\n", "# \(filled)\n", "add_header X \"\(filled)\";\n"] {
                #expect(Self.said(before + server) == "refused", "\(before)")
            }
        }
    }

    /// protects: the same. What a service merges counts to its end: a comment or an empty line in the merged text ended it, so an
    /// alias behind one was missed.
    @Test func aCommentInMergedTextHidesNothing() throws {
        let plain = try #require(try Self.table("compose-mounts.json").first?["compose"] as? String)
        #expect(Self.programs(Self.walk(plain)) == "nginx > proxy > model")
        for gap in ["", "\n", "# a note at the start of the line\n", "        # a note\n"] {
            let net = "x-net: &net\n  networks:\n    default:\n      aliases:\n        - one\n\(gap)        - proxy\n"
            let merged = net + plain.replacingOccurrences(of: "  engine:\n", with: "  engine:\n    <<: *net\n")
            #expect(merged != net + plain && ComposeText.refusal(merged) == nil)
            #expect(Self.programs(Self.walk(merged)) == nil, "\(gap.debugDescription)")
        }
    }

    /// A file made to keep the phone busy is refused or read at once: a run of spaces or of one unfinished directive took minutes.
    @Test(.timeLimit(.minutes(1))) func aLongOrDeepFileEnds() {
        let server = "server { listen 443 ssl; server_name a.near.ai; location / { proxy_pass http://proxy:8000; } }"
        #expect(Self.said(String(repeating: "a { ", count: 100_000)) == "refused")
        #expect(Self.said("add_header X \"" + String(repeating: "{;", count: 150_000) + "\";\n" + server) == "proxy")
        #expect(Self.said("server { location" + String(repeating: " ", count: 300_000) + "x") == "refused")
        #expect(Self.said("server { " + String(repeating: "server_name ", count: 25_000)) == "refused")
        #expect(Self.said(server.replacingOccurrences(of: "a.near.ai", with: "~^" + String(repeating: "(a|a)?", count: 40) + "$")) == "refused")
        #expect(Self.said(server.replacingOccurrences(of: "a.near.ai", with: "~" + String(repeating: "a", count: 100_000))) == "refused")
        #expect(Self.said(String(repeating: "server { ", count: 30_000)) == "refused")
        let names = (0..<20_000).map { "n\($0).ai" }.joined(separator: " ")
        let listens = (1...10_000).map { "listen \($0); " }.joined()
        #expect(Self.said("server { \(listens)server_name \(names) a.near.ai; location / { proxy_pass http://proxy:8000; } }") == "proxy", "many ports, each with the same many names")
        let each = (1...200).map { "server { listen \($0); listen 9000; server_name \((0..<1_100).map { n in "n\(n).ai" }.joined(separator: " ")); }" }.joined()
        #expect(Self.said(each + server) == "refused", "more names than are asked about")
        let spaced = "services:\n  a:\n    image: x:1\n    environment:\n      - VLLM_BASE_URL=http://b:1" + String(repeating: " ", count: 60_000) + "x\n"
        #expect(ComposeText.file(spaced)?.service("a")?.backendURLs?.count == 1)
    }

    // MARK: near.ai's recorded files

    /// Every text with an nginx configuration in the recorded Compose files and reports.
    private static func composes() throws -> [String] {
        func strings(_ value: Any) -> [String] {
            switch value {
            case let o as [String: Any]: return o.values.flatMap(strings)
            case let a as [Any]: return a.flatMap(strings)
            case let s as String where s.contains("server_name"):
                return [s] + ((try? JSONSerialization.jsonObject(with: Data(s.utf8))).map(strings) ?? [])
            default: return []
            }
        }
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var out: [String] = []
        for folder in [tests.appendingPathComponent("Fixtures"), tests.deletingLastPathComponent().appendingPathComponent("conformance")] {
            let files = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
            for case let file as URL in files where ["json", "yaml"].contains(file.pathExtension) && file.deletingLastPathComponent().lastPathComponent != "nginx" {
                let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
                guard text.contains("server_name") else { continue }
                if file.pathExtension == "json" { out += strings(try JSONSerialization.jsonObject(with: Data(text.utf8))) } else { out.append(text) }
            }
        }
        out += strings(try JSONSerialization.jsonObject(with: TestFixture.gunzipped("nearai_live_20261222_answers.json.gz")))
        return Array(Set(out.filter { $0.contains("services:") }))
    }

    /// The names a configuration's servers have, a regular expression as a name it matches.
    private static func hosts(_ conf: String) -> Set<String> {
        let text = conf.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }.joined(separator: "\n")
        var out: Set<String> = ["nobody.completions.near.ai"]
        for part in text.components(separatedBy: "server_name").dropFirst() where part.first?.isWhitespace == true {
            for word in part.prefix(while: { $0 != ";" }).split(whereSeparator: \.isWhitespace) {
                var name = word.trimmingCharacters(in: ["\""])
                if name.hasPrefix("~") {
                    name = String(name.dropFirst(name.hasPrefix("~^") ? 2 : 0))
                    if name.hasSuffix("$") { name.removeLast() }
                    for (from, to) in [("\\d+", "3"), ("[0-9a-f]{12}", "0123456789ab"), ("(-stg)?", "-stg"), ("\\.", ".")] { name = name.replacingOccurrences(of: from, with: to) }
                }
                if name != "_" { out.insert(name) }
            }
        }
        return out
    }
    private static func short(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined().prefix(12).description }

    /// protects: the recorded near.ai configurations read as before. The two lists were written by the reader before this one on
    /// Android, over its fixtures; a stricter reader that refuses one of them turns a model's lock orange for no fault of near.ai's.
    /// A text with a value Compose fills in is refused for every host since 2026-12-24.
    /// A configuration only this app has recorded is held to one thing: none of its hosts is refused for another reason.
    @Test func everyRecordedFileKeepsItsPaths() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        func kept(_ name: String) throws -> [Substring: Set<String>] {
            Dictionary(grouping: try TestFixture.string("nginx/\(name)").split(separator: "\n"), by: { $0.prefix(12) }).mapValues { Set($0.map(String.init)) }
        }
        let programs = try kept("recorded.txt"), paths = try kept("recorded-paths.txt")
        var configs = Set<Substring>(), files = Set<Substring>()   // of the lists, by hash
        for text in try Self.composes() {
            let confs = (ComposeText.file(text)?.configs ?? []).map { ChatPath.filledIn($0.content.raw) }.filter { $0.contains("server_name") }
            for conf in confs {
                let sha = Self.short(conf.replacingOccurrences(of: String(NginxText.filledIn), with: ""))
                if configs.contains(Substring(sha)) { continue }
                let read = Self.hosts(conf).map { host in
                    switch NginxText.read(conf, host: host) {
                    case .notServed: "\(sha) \(host) -"
                    case .to(let target): "\(sha) \(host) \(target)"
                    case .unread: "\(sha) \(host) refused"
                    }
                }
                // near.ai's relay has a token there that Compose fills in: that text and no other.
                #expect(read.allSatisfy { $0.hasSuffix(" refused") == conf.unicodeScalars.contains(NginxText.filledIn) }, "\(read)")
                if let was = programs[Substring(sha)] { #expect(Set(read) == was); configs.insert(Substring(sha)) }
            }
            let sha = Self.short(text)
            if let was = paths[Substring(sha)] {
                let read = Set(confs.flatMap(Self.hosts)).map { "\(sha) \($0) \(Self.programs(Self.walk(text, host: $0)) ?? "-")" }
                #expect(Set(read) == was)
                files.insert(Substring(sha))
            }
        }
        #expect(configs == Set(programs.keys) && files == Set(paths.keys), "every line of the two lists was asked")
    }

    /// protects: the same, line by line: each of the 138 recorded answers of near.ai's servers, from the configuration as the parsed
    /// file hands it to nginx.
    @Test func eachOfThe138RecordedServerLinesIsReadAsBefore() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let lines = try TestFixture.string("nginx/recorded.txt").split(separator: "\n").map { $0.split(separator: " ", maxSplits: 2).map(String.init) }
        #expect(lines.count == 138 && lines.allSatisfy { $0.count == 3 })
        var confs: [String: String] = [:]
        for conf in try Self.composes().flatMap({ ComposeText.file($0)?.configs ?? [] }).map({ ChatPath.filledIn($0.content.raw) }) {
            confs[Self.short(conf.replacingOccurrences(of: String(NginxText.filledIn), with: ""))] = conf
        }
        for line in lines {
            let conf = try #require(confs[line[0]], "\(line[0]) is in no recorded file")
            let read = switch NginxText.read(conf, host: line[1]) { case .notServed: "-"; case .to(let target): target; case .unread: "refused" }
            #expect(read == line[2], "\(line[1])")
        }
    }
}
