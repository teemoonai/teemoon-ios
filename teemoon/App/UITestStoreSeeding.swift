//
//  UITestStoreSeeding.swift
//  teemoon
//
//  DEBUG-only fixture seeding for UI tests and capture runs, called from the
//  in-memory --uitesting branch of TeemoonApp.sharedModelContainer. Moved out
//  of teemoonApp.swift unchanged.
//

import Foundation
import SQLite3
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

#if DEBUG
enum UITestStoreSeeding {
    /// Deterministic conversation fixtures for capture runs, into TeemoonApp's
    /// in-memory `--uitesting` store and nowhere else.
    ///
    /// The Mac design baseline needs a chat window that LOOKS like a chat window
    /// — a populated sidebar, a real exchange, wrapped paragraphs — and the only
    /// previous source of that was the developer's own history, which cannot be
    /// published. Fixed text and fixed timestamps so a capture diff shows design
    /// drift rather than today's date.
    ///
    /// Set `UITEST_SEED_THREADS=1`. Off by default, because most tests want the
    /// empty state.
    /// `UITEST_ORPHANED_STORE=1`: an on-disk store opened through the migration plan, as the app opens its own, holding
    /// a few searchable chats and one message whose thread row is gone (an interrupted application-level delete). The
    /// shape of the maintainer's store that crashed the chats search on 2026-12-08; in-memory fixtures can never hold it.
    static func orphanedStoreIfRequested() -> ModelContainer? {
        guard ProcessInfo.processInfo.environment["UITEST_ORPHANED_STORE"] == "1" else { return nil }
        let dir = FileManager.default.temporaryDirectory.appending(path: "uitest-orphaned-store")
        try? FileManager.default.removeItem(at: dir)
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return nil }
        let url = dir.appending(path: "default.store")
        func open() throws -> ModelContainer {
            try ModelContainer(for: Schema(versionedSchema: TeemoonSchemaV4.self), migrationPlan: TeemoonMigrationPlan.self,
                               configurations: ModelConfiguration(url: url))
        }
        let gone = Thread()
        do {
            let ctx = ModelContext(try open())
            let chats = [("lease renewal questions", "does the lease renew on its own?"),
                         ("lisbon weekend", "two days in lisbon?"),
                         ("iron levels", "symptoms of iron deficiency")]
            for (n, (title, ask)) in chats.enumerated() {
                let thread = Thread()
                thread.title = title
                ctx.insert(thread)
                let message = Message(role: .user, content: ask, thread: thread)
                message.timestamp = Date(timeIntervalSinceNow: Double(n - 10) * 3600)
                ctx.insert(message)
            }
            ctx.insert(gone)
            ctx.insert(Message(role: .user, content: "orphaned lease question", thread: gone))
            try ctx.save()
        } catch { return nil }
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { return nil }
        let hex = withUnsafeBytes(of: gone.id.uuid) { $0.map { String(format: "%02X", $0) }.joined() }
        _ = sqlite3_exec(db, "DELETE FROM ZTHREAD WHERE ZID = x'\(hex)'", nil, nil, nil)
        sqlite3_close(db)
        return try? open()
    }

    static func seedFixtureThreadsIfRequested(into container: ModelContainer) {
        if seedsIncident { seedIncidentChats(into: container) }
        // `UITEST_SEED_LONG_THREAD=<n>` seeds ONE thread of n turns and nothing
        // else — the fixture for the scroll-performance work, where the whole
        // question is what a transcript costs at length. Kept separate from the
        // design fixtures below because those are chosen for how they LOOK and
        // this one is chosen for how much of it there is.
        if ProcessInfo.processInfo.environment["UITEST_SEED_UNSENT_PHOTO"] == "1" {
            seedUnsentPhoto(into: container)
        }
        if ProcessInfo.processInfo.environment["UITEST_SEED_HEAVY_DELETE"] == "1" {
            seedHeavyDeleteChats(into: container)
            return
        }
        if ProcessInfo.processInfo.environment["UITEST_SEED_LINK_THREAD"] == "1" {
            seedLinkThread(into: container)
            return
        }
        if let raw = ProcessInfo.processInfo.environment["UITEST_SEED_LONG_THREAD"],
           let count = Int(raw), count > 0 {
            seedLongThread(turns: count, into: container)
            return
        }
        // `UITEST_SEED_SHAPED_THREAD` rebuilds threads from real threads'
        // measured STRUCTURE (char/markdown counts only — no content; the
        // numbers ship in the bundle, the env var is just the switch, because
        // a large launch-env payload never survives the device transport).
        // Structure is the fidelity that hand-guessed fixtures lacked.
        if ProcessInfo.processInfo.environment["UITEST_SEED_SHAPED_THREAD"] == "bundled",
           let url = Bundle.main.url(forResource: "thread_shapes", withExtension: "json"),
           let data = try? Data(contentsOf: url) {
            seedShapedThreads(data, into: container)
            return
        }
        guard ProcessInfo.processInfo.environment["UITEST_SEED_THREADS"] == "1" else { return }
        let context = ModelContext(container)

        // Fixed reference date, so captures are byte-comparable across days.
        let base = Date(timeIntervalSince1970: 1_770_000_000)

        func thread(_ title: String, daysAgo: Int, turns: [(Role, String)]) {
            // `title` labels the fixture only: chats teemoon creates have none (imports do), and the list shows it.
            let thread = Thread()
            thread.timestamp = base.addingTimeInterval(TimeInterval(-daysAgo * 86_400))
            context.insert(thread)
            for (offset, turn) in turns.enumerated() {
                let message = Message(role: turn.0, content: turn.1, thread: thread)
                message.timestamp = thread.timestamp.addingTimeInterval(TimeInterval(offset * 30))
                context.insert(message)
            }
        }

        thread("what attestation actually proves", daysAgo: 0, turns: [
            (.user, "if the server is attested, what exactly am I trusting?"),
            (.assistant, """
             You're trusting three things, and it's worth separating them.

             The hardware vendor, that the TEE does what it claims. The measurement, \
             that the code hashed into the quote is the code you think it is. And the \
             chain from that measurement back to source you can read.

             Attestation proves the second one cleanly. The first is an assumption you \
             inherit. The third is only as good as the build being reproducible.
             """),
        ])

        // Deliberately long opening line: the window title is derived from it,
        // and an untruncated title is only visibly wrong past a certain length.
        thread("a long opening question", daysAgo: 1, turns: [
            (.user, "when a provider says the model runs in a secure enclave, which specific claims can I check myself and which ones am I taking on faith from the vendor?"),
            (.assistant, "Check the quote and the measurement. Take the silicon on faith."),
        ])

        thread("a shorter one", daysAgo: 2, turns: [
            (.user, "does this run offline?"),
            (.assistant, "On-device models do. Cloud providers don't, by definition."),
        ])

        thread("weekend reading", daysAgo: 9, turns: [
            (.user, "summarise the confidential computing landscape"),
            (.assistant, "The short version: three vendors, two threat models, and a lot of overloaded words."),
        ])

        try? context.save()
    }

    /// One long conversation, deterministic, with the content mix that decides
    /// what a transcript costs: mostly inline markdown (MessageView's fast
    /// path), every fifth reply carrying a fenced code block so Textual's
    /// block renderer — the expensive one — is represented at roughly the rate
    /// real chats hit it, and one reasoning block per ten turns.
    ///
    /// No randomness: two runs of the same `n` produce byte-identical text, so
    /// a before/after scroll comparison is comparing the same transcript.
    /// See the call site: rebuilds threads whose messages match measured
    /// structural shapes. Deterministic, content-free.
    static func seedShapedThreads(_ json: Data, into container: ModelContainer) {
        struct Shape: Decodable {
            let role: String?, chars: Int, paragraphs: Int, tableRows: Int
            let headings: Int, links: Int, codeFences: Int, listItems: Int, boldRuns: Int
        }
        struct ThreadShape: Decodable { let messages: [Shape] }
        let context = ModelContext(container)
        guard let shapes = try? JSONDecoder().decode([ThreadShape].self, from: json) else {
            // LOUD failure: a silently-empty seed reads as "thread not found"
            // in the test, which diagnoses as anything but the real cause.
            let marker = Thread()
            marker.title = "SHAPE DECODE FAILED"
            context.insert(marker)
            try? context.save()
            return
        }
        let base = Date(timeIntervalSince1970: 1_770_000_000)
        let words = ["attestation", "marinade", "quantisation", "simmer", "provenance",
                     "cardamom", "verifier", "skillet", "manifest", "reduction",
                     "registry", "tempering", "custody", "coriander", "envelope"]
        var w = 0
        func word() -> String { defer { w += 1 }; return words[w % words.count] + "-\(w)" }
        func sentence(_ n: Int) -> String { (0..<n).map { _ in word() }.joined(separator: " ") + "." }

        for (t, threadShape) in shapes.enumerated() {
            let thread = Thread()
            thread.timestamp = base.addingTimeInterval(TimeInterval(-t * 3600))
            context.insert(thread)
            for (i, s) in threadShape.messages.enumerated() {
                var blocks: [String] = []
                // The chat list shows message previews, not titles — give the
                // first message a deterministic marker a test can match.
                if i == 0 { blocks.append("shaped-\(t) opening") }
                for h in 0..<s.headings { blocks.append("## \(word()) heading \(t)-\(i)-\(h)") }
                if s.tableRows > 0 {
                    var rows = ["| \(word()) | \(word()) | \(word()) |", "|---|---|---|"]
                    for _ in 0..<max(0, s.tableRows - 2) { rows.append("| \(word()) | \(word()) | \(word()) |") }
                    blocks.append(rows.joined(separator: "\n"))
                }
                for _ in 0..<s.codeFences { blocks.append("```swift\nlet \(word()) = \(word())\n```") }
                if s.listItems > 0 {
                    blocks.append((0..<s.listItems).map { _ in "- \(word()) \(sentence(4))" }.joined(separator: "\n"))
                }
                for l in 0..<s.links { blocks.append("\(sentence(5)) [\(word())](https://example.com/\(t)/\(i)/\(l)) \(sentence(3))") }
                for _ in 0..<s.boldRuns { blocks.append("\(sentence(3)) **\(word())** \(sentence(3))") }
                while blocks.count < s.paragraphs { blocks.append(sentence(10)) }
                var content = blocks.joined(separator: "\n\n")
                while content.count < s.chars { content += "\n\n" + sentence(12) }
                let role: Role = (s.role?.lowercased().contains("user") == true || i.isMultiple(of: 2)) ? .user : .assistant
                let message = Message(role: role, content: String(content.prefix(max(s.chars, content.count))), thread: thread)
                message.timestamp = thread.timestamp.addingTimeInterval(TimeInterval(i * 30))
                context.insert(message)
            }
        }
        try? context.save()
    }

    /// `UITEST_SEED_LINK_THREAD=1`: one chat whose replies carry a link in every line or two, so a still of the strip
    /// under the composer has links in it (BottomStripStillsUITests). Fixed text, fake URLs.
    static func seedLinkThread(into container: ModelContainer) {
        let context = ModelContext(container)
        let thread = Thread()
        thread.timestamp = Date(timeIntervalSince1970: 1_770_000_000)
        context.insert(thread)
        let paragraph = "start in alfama, then [walk down to the river](https://example.com/river) and take the "
            + "[28 tram](https://example.com/tram) up to the [castle](https://example.com/castle); lunch at the "
            + "[time out market](https://example.com/market), then [belém](https://example.com/belem) by the water."
        for i in 0..<6 {
            let turn: [(Role, String)] = [(.user, "links \(i): two days in lisbon?"),
                                          (.assistant, Array(repeating: paragraph, count: 6).joined(separator: "\n\n"))]
            for (j, t) in turn.enumerated() {
                let message = Message(role: t.0, content: t.1, thread: thread)
                message.timestamp = thread.timestamp.addingTimeInterval(TimeInterval((i * 2 + j) * 30))
                context.insert(message)
            }
        }
        try? context.save()
    }

    /// `UITEST_SEED_HEAVY_DELETE=1`: the chat to delete (400 messages, 80 images of 256 KB) and a bystander chat,
    /// under fixed ids so the test finds each row by identifier (ChatListDeleteUITests).
    static let heavyDeleteID = UUID(uuidString: "0000DE1E-0000-4000-8000-000000000001")!
    static let bystanderID = UUID(uuidString: "0000DE1E-0000-4000-8000-000000000002")!

    static func seedHeavyDeleteChats(into container: ModelContainer) {
        let context = ModelContext(container)
        let base = Date(timeIntervalSince1970: 1_770_000_000)
        let image = Data(repeating: 0xA5, count: 256 * 1024)
        for (id, turns, offset) in [(heavyDeleteID, 200, 0.0), (bystanderID, 2, -86_400.0)] {
            let thread = Thread()
            thread.id = id
            thread.timestamp = base.addingTimeInterval(offset)
            context.insert(thread)
            for i in 0..<(turns * 2) {
                let message = Message(role: i.isMultiple(of: 2) ? .user : .assistant,
                                      content: "turn \(i / 2) of \(id.uuidString.suffix(1)): what does this photo show?",
                                      thread: thread)
                message.timestamp = thread.timestamp.addingTimeInterval(TimeInterval(i * 30))
                context.insert(message)
                guard i % 10 == 0 else { continue }
                for n in 0..<2 {
                    context.insert(ImageAttachment(id: UUID(), messageID: message.id, index: n, mimeType: "image/jpeg",
                                                   width: 1024, height: 768, data: image, thumbnail: image.prefix(8 * 1024)))
                }
            }
        }
        try? context.save()
    }

    /// `UITEST_SEED_UNSENT_PHOTO=1`: a chat whose one question is a drawn picture without text that never left: the picture wears the
    /// retry's ring (FailedTurnRetryUITests).
    static func seedUnsentPhoto(into container: ModelContainer) {
        #if os(iOS)
        let context = ModelContext(container), thread = Thread()
        thread.id = UUID(uuidString: "0000DE1E-0000-4000-8000-000000000003")!
        thread.timestamp = Date(timeIntervalSince1970: 1_770_000_000)
        context.insert(thread)
        let question = Message(role: .user, content: "", thread: thread)
        question.timestamp = thread.timestamp
        context.insert(question)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 600), format: format).jpegData(withCompressionQuality: 0.85) {
            UIColor.systemTeal.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
            UIColor.systemYellow.setFill(); $0.cgContext.fillEllipse(in: CGRect(x: 500, y: 120, width: 140, height: 140))
        }
        context.insert(ImageAttachment(id: UUID(), messageID: question.id, index: 0, mimeType: "image/jpeg", width: 800, height: 600,
                                       data: picture, thumbnail: picture))
        try? context.save()
        #endif
    }

    static func seedLongThread(turns: Int, into container: ModelContainer) {
        let context = ModelContext(container)
        let base = Date(timeIntervalSince1970: 1_770_000_000)

        // A second, trivial thread exists so a test can measure OPENING the long
        // one repeatedly: selecting the thread already on screen is a no-op, so
        // a cold re-open needs somewhere else to go first. Seeded older than the
        // long thread so it never takes the first row.
        let scratch = Thread()
        scratch.timestamp = base.addingTimeInterval(-86_400)
        context.insert(scratch)
        for (offset, turn) in [(Role.user, "scratch"), (.assistant, "scratch reply")].enumerated() {
            let message = Message(role: turn.0, content: turn.1, thread: scratch)
            message.timestamp = scratch.timestamp.addingTimeInterval(TimeInterval(offset * 30))
            context.insert(message)
        }

        let thread = Thread()
        thread.timestamp = base
        context.insert(thread)

        for i in 0..<turns {
            let content: String
            if i.isMultiple(of: 2) {
                content = "question \(i): what does this actually prove, and how would I check it myself?"
            } else if i % 10 == 1 {
                content = """
                <think>
                Turn \(i). The user is asking about verification, so the useful split is \
                what the quote covers versus what it does not.
                </think>
                Reply \(i). \(String(repeating: "The measurement binds the code, not the intent behind it. ", count: 6))
                """
            } else if i % 5 == 1 {
                content = """
                Reply \(i), with a block that needs the structured renderer:

                ```swift
                let quote = try TDXQuote(parsing: report)
                guard quote.mrConfigID == expected else { throw Err.mismatch }
                ```

                \(String(repeating: "Followed by prose that wraps across several lines. ", count: 5))
                """
            } else if i % 7 == 3 {
                // TABLES, deliberately. The 2026-08-06 device freeze was upward
                // realization of table-bearing history while a reply streamed:
                // Textual's TableLayout re-measures through TextKit on every
                // ScrollView size re-estimate, and a history with no tables —
                // which this seeder was — cannot reproduce it.
                // Keeps the `reply \(i):` prefix — the scroll tests anchor on
                // it (`label BEGINSWITH "reply "`), and the last seeded turn
                // can land on this branch.
                content = """
                reply \(i): comparing the options:

                ## Options \(i)

                | provider | boundary | hardware | verdict \(i) |
                |---|---|---|---|
                | one | model enclave | TDX | keep-\(i)0 |
                | two | gateway | SEV-SNP | reject-\(i)1 |
                | three | router | TDX | lower tier-\(i)2 |
                | four | model worker | H100 CC | blocked-\(i)3 |

                \(String(repeating: "Prose after the table so the row is tall. ", count: 4))
                """
            } else {
                content = "reply \(i): "
                    + String(repeating: "some **markdown** with `code` and ordinary text. ", count: 10)
            }
            let message = Message(role: i.isMultiple(of: 2) ? .user : .assistant,
                                  content: content, thread: thread)
            message.timestamp = base.addingTimeInterval(TimeInterval(i * 30))
            context.insert(message)
        }
        try? context.save()
    }

    // MARK: - a closed near.ai incident (chat filter B's smoke step and proof clip)

    /// The seeded record's page: a seeded snapshot is recognised by it, and never outlives its run.
    private static let incidentPage = "incidents/uitest-seeded-incident.md"

    /// `UITEST_SEED_INCIDENT=1`: a closed near.ai incident that ended ten days ago (its everyday period), so the list's
    /// filter shows whatever the date. Fake data only.
    static var seedsIncident: Bool { ProcessInfo.processInfo.environment["UITEST_SEED_INCIDENT"] == "1" || auditsIndexFixture != nil }

    /// `UITEST_AUDITS_INDEX=<json>`: a committed audits index (teemoonUITests/Fixtures/audits, android's own fixtures) taken
    /// byte for byte as the offline snapshot in place of the generated record; the incident chats are seeded with it.
    static var auditsIndexFixture: Data? {
        ProcessInfo.processInfo.environment["UITEST_AUDITS_INDEX"].flatMap { $0.isEmpty ? nil : Data($0.utf8) }
    }
    private static let seededMark = "ai.teemoon.uitest.seededAuditIndex"

    private static func incidentWindow(now: Date) -> (from: Date, to: Date) {
        let day = 86_400.0
        let today = Calendar(identifier: .gregorian).startOfDay(for: now)
        return (today.addingTimeInterval(-12 * day), today.addingTimeInterval(-10 * day))
    }

    /// Three sealed chats inside the incident's window and one that is not sealed.
    static func seedIncidentChats(into container: ModelContainer, now: Date = Date()) {
        let context = ModelContext(container)
        // `UITEST_INCIDENT_CHATS_AT=<yyyy-mm-dd>`: the same chats on that day instead, e.g. before a fixture's window, so
        // a near.ai user has sealed history and nothing marked (the filter's empty result)
        let at = ProcessInfo.processInfo.environment["UITEST_INCIDENT_CHATS_AT"].flatMap { day -> Date? in
            let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]; return f.date(from: day)
        }
        let inWindow = at?.addingTimeInterval(12 * 3600) ?? incidentWindow(now: now).from.addingTimeInterval(36 * 3600)
        let chats: [(String, String, Bool)] = [
            ("summarise the lease agreement", "The lease runs 12 months with a 60-day notice.", true),
            ("symptoms of iron deficiency", "Common signs include tiredness and pale skin.", true),
            ("what is a trusted execution environment", "A TEE is a secure area inside a processor.", true),
            ("packing list for lisbon", "Here's a list for five days in Lisbon.", false),
        ]
        for (i, (question, answer, sealed)) in chats.enumerated() {
            let thread = Thread()
            thread.timestamp = inWindow.addingTimeInterval(Double(i) * 600)
            context.insert(thread)
            for (j, (role, text)) in [(Role.user, question), (.assistant, answer)].enumerated() {
                let m = Message(role: role, content: text, thread: thread, isE2EE: sealed)
                m.timestamp = thread.timestamp.addingTimeInterval(Double(j) * 30)
                context.insert(m)
            }
        }
        try? context.save()
    }

    /// Saves the incident as the audit index's offline snapshot and loads it; without the flag, drops a seeded one.
    @MainActor
    static func seedIncidentIndex(now: Date = Date()) {
        let key = "ai.teemoon.auditIndex.json"
        guard seedsIncident else {
            if UserDefaults.standard.bool(forKey: seededMark) || UserDefaults.standard.data(forKey: key)
                .map({ String(decoding: $0, as: UTF8.self).contains(incidentPage) }) == true {
                AuditIndex.shared.clearCache()
                UserDefaults.standard.removeObject(forKey: seededMark)
            }
            return
        }
        UserDefaults.standard.set(true, forKey: seededMark)
        if let fixture = auditsIndexFixture {
            AuditIndex.shared.clearCache()
            UserDefaults.standard.set(fixture, forKey: key)
            UserDefaults.standard.set(now, forKey: "ai.teemoon.auditIndex.fetchedAt")
            AuditIndex.shared.loadIfNeeded()
            return
        }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]
        let w = incidentWindow(now: now)
        let index: [String: Any] = [
            "schema": 1, "images": [String: Any](), "manifests": [String: Any](), "measured": [String](),
            "incidents": [incidentPage: [
                "status": "closed", "summary": "a seeded incident for UI tests.",
                "scope": [["kind": "provider", "id": "nearai"]],
                "window": ["from": f.string(from: w.from), "to": f.string(from: w.to)],
            ]],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: index) else { return }
        AuditIndex.shared.clearCache()
        UserDefaults.standard.set(data, forKey: key)
        UserDefaults.standard.set(now, forKey: "ai.teemoon.auditIndex.fetchedAt")
        AuditIndex.shared.loadIfNeeded()
    }
}
#endif
