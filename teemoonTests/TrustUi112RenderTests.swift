//
//  TrustUi112RenderTests.swift — renders the 1.1.2 trust UI surfaces to PNG, named as android's TrustUi112SnapshotTest
//  goldens, for a side-by-side read. A tool, not a gate: no asserts, and it skips unless TEEMOON_RENDER_TRUST_UI=1
//  (xcodebuild: TEST_RUNNER_TEEMOON_RENDER_TRUST_UI=1, TEST_RUNNER_TEEMOON_RENDER_OUT=<dir>). It seeds the shared audit
//  index's saved snapshot, so run it on its own. The chat_* shots are not device geometry: a bare UIWindow has no
//  status bar, so the title and the transcript's insets don't line up as on a phone. Judge overlap on a device.
//

#if os(iOS)
import SwiftData
import SwiftUI
import ObjectiveC
import XCTest
@testable import teemoon

@MainActor
final class TrustUi112RenderTests: XCTestCase {
    private var outDir: URL {
        ProcessInfo.processInfo.environment["TEEMOON_RENDER_OUT"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("trust-ui-ios")
    }

    /// nil height: the view's own fitted height at the phone's width.
    private func shoot<V: View>(_ name: String, height: CGFloat? = nil, dark: Bool, size: DynamicTypeSize = .large,
                                settle: Int = 6, @ViewBuilder _ view: () -> V) throws {
        let host = UIHostingController(rootView: view().environment(\.dynamicTypeSize, size))
        let width: CGFloat = 402
        let h = height ?? ceil(host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height) + 40
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: h))
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        for _ in 0..<settle { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }
        let img = UIGraphicsImageRenderer(bounds: window.bounds).image { ctx in window.layer.render(in: ctx.cgContext) }
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let url = outDir.appendingPathComponent("\(name).png")
        try img.pngData()?.write(to: url)
        print("[render] \(url.path)")
        window.isHidden = true
    }

    private func ladder(_ rung: TrustRung, _ audit: AuditIndex, watch: ExposureWatch? = nil) -> some View {
        let store = previewStore()
        return NavigationStack { TrustLadderView(initialRung: rung, audit: audit) }
            .environment(previewSession(store: store)).environment(store)
            .environment(watch ?? ExposureWatch(audit: audit))
    }

    private static let emptyIndex = AuditIndex.Index(schema: 1, images: [:], sources: nil, projects: nil, tagAudits: nil,
                                                     manifests: [:], measured: [], os: nil, verdicts: nil)
    private var emptyAudit: AuditIndex { AuditIndex(fixedIndex: Self.emptyIndex, loadedAt: Date()) }

    /// An index that reviews every image of the preview's model enclave and its guest OS: the E2EE terminator
    /// (vllm-proxy-rs, a reader) gets `reader`, the rest "private".
    private func reviewAudit(reader: String) -> AuditIndex {
        let session = previewSession(store: previewStore())
        let groups = EnclaveGrouping(attestation: session.attestation, imageProvenance: session.imageProvenance,
                                     modelLayerManifest: session.modelLayerManifest,
                                     modelLayerVerification: session.modelLayerVerification, audit: emptyAudit,
                                     hardwarePending: false, dcapVerification: session.dcapVerification).groups()
        var images: [String: [String]] = [:], os: [String] = []
        var classes: [String: String] = [:]
        for img in groups.flatMap(\.images) {
            guard let digest = img.digestFull else { continue }
            let ref = AuditIndex.normalizedRef(img.name), hex = AuditIndex.bareDigest(digest)
            if img.kind == .guestOS {
                os.append(hex); classes["os/sha256-\(hex).md"] = "private"
            } else {
                images[ref, default: []].append(hex)
                classes["images/\(ref)/sha256-\(hex).md"] = img.name.contains("vllm-proxy") ? reader : "private"
            }
        }
        var index = AuditIndex.Index(schema: 1, images: images, sources: nil, projects: nil, tagAudits: nil, manifests: [:],
                                     measured: [], os: os, verdicts: nil)
        index.verdictClass = classes
        return AuditIndex(fixedIndex: index, loadedAt: Date())
    }

    /// Views can outlive the snapshot; their stores must too, or SwiftData traps at teardown.
    private static var keep: [ModelContainer] = []

    private func container() -> ModelContainer {
        let c = try! ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(c)
        return c
    }

    /// `sealedInWindow: false` moves every chat to the day after the window: sealed, but nothing marked.
    private func listWatch(_ audit: AuditIndex, sealedInWindow: Bool = true) -> (ModelContainer, ExposureWatch) {
        let container = container()
        let inWindow = ISO8601DateFormatter().date(from: sealedInWindow ? "2026-11-07T10:00:00Z" : "2026-11-20T10:00:00Z")!
        for (title, sealed) in [("lisbon trip", true), ("tax letter", true), ("bread recipe", false)] {
            let t = ChatThread(); t.title = title; container.mainContext.insert(t)
            for (i, role) in [Role.user, .assistant].enumerated() {
                let m = Message(role: role, content: role == .user ? title : "an answer about \(title).", thread: t, isE2EE: sealed)
                m.timestamp = inWindow.addingTimeInterval(Double(i)); container.mainContext.insert(m)
            }
        }
        let watch = ExposureWatch(audit: audit)
        watch.refresh(context: container.mainContext)
        return (container, watch)
    }

    /// ChatView reads the shared index; give it the incidents fixture through the saved snapshot it loads offline.
    private func seedSharedIndex() throws {
        guard AuditIndex.shared.index?.incidents == nil else { return }
        UserDefaults.standard.set(try TestFixture.data("audits_index_incidents_39eed56.json"), forKey: "ai.teemoon.auditIndex.json")
        UserDefaults.standard.set(Date(), forKey: "ai.teemoon.auditIndex.fetchedAt")
        AuditIndex.shared.loadIfNeeded()
    }

    /// The chat screen with the lease conversation; `exposedTurns` of its turns fall inside the incident's window.
    private func chat(exposedTurns: Int) -> some View {
        let container = container()
        let thread = ChatThread(); thread.title = "lease agreement"; container.mainContext.insert(thread)
        let inWindow = ISO8601DateFormatter().date(from: "2026-11-07T10:00:00Z")!
        let turns = [("summarise the lease agreement I pasted",
                      "The lease runs 12 months from 1 December, rent is due on the 1st, and either side can end it with 60 days' notice."),
                     ("what does it say about pets?",
                      "Pets need written permission from the landlord; a deposit of one month's rent applies.")]
        for (i, (q, a)) in turns.enumerated() {
            let base = i < exposedTurns ? inWindow.addingTimeInterval(Double(i) * 60) : Date().addingTimeInterval(Double(i - 2) * 60)
            for (j, (role, text)) in [(Role.user, q), (.assistant, a)].enumerated() {
                let m = Message(role: role, content: text, thread: thread, isE2EE: true)
                m.timestamp = base.addingTimeInterval(Double(j)); container.mainContext.insert(m)
            }
        }
        let store = previewStore()
        let watch = ExposureWatch(audit: .shared)
        watch.refresh(context: container.mainContext)
        return ChatHost(thread: thread)
            .environment(AppSettings()).environment(store).environment(previewSession(store: store))
            .environment(ChatGeneration()).environment(watch).modelContainer(container)
    }

    private func sheet(_ n: IncidentNotice.Notice, exposed: Int) -> some View {
        IncidentSheetView(notice: n, exposedCount: exposed, onShowExposed: {}, onGotIt: {}).frame(height: 460)
    }

    func testRenderAll() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEEMOON_RENDER_TRUST_UI"] == "1", "a render tool, not a test")
        try seedSharedIndex()
        let notice = IncidentNotice.all(previewIncidentAudit(), now: Date()).first!
        let divider = ExposureFilter.Divider(afterID: UUID(), named: .init(dates: notice.dates, url: notice.url, open: false, incident: notice.incident))
        let open = IncidentNotice.all(previewIncidentAudit(open: true), now: Date()).first!
        let leaks = reviewAudit(reader: "leaks"), compromisable = reviewAudit(reader: "compromisable")
        for dark in [false, true] {
            let p = dark ? "dark_" : "light_"
            try shoot(p + "everyday_pointer", height: 1500, dark: dark) { ladder(.everyday, emptyAudit) }
            try shoot(p + "everyday_leaks", height: 1500, dark: dark) { ladder(.everyday, leaks) }
            try shoot(p + "everyday_compromisable", height: 1500, dark: dark) { ladder(.everyday, compromisable) }
            try shoot(p + "everyday_incident", height: 1700, dark: dark) { ladder(.everyday, previewIncidentAudit()) }
            try shoot(p + "expert_ok", height: 2600, dark: dark) { ladder(.expert, emptyAudit) }
            try shoot(p + "expert_leaks", height: 2600, dark: dark) { ladder(.expert, leaks) }
            let afterWarning = previewIncidentAudit(afterWarning: true)
            try shoot(p + "expert_incidentAfterWarning", height: 2900, dark: dark) {
                ladder(.expert, afterWarning, watch: listWatch(afterWarning).1)
            }
            // The one-time sheet is system-drawn over the chat; its content alone here, closed and open incident.
            try shoot(p + "chat_sheet", dark: dark) { sheet(notice, exposed: 1) }
            try shoot(p + "chat_sheetOpenIncident", dark: dark) { sheet(open, exposed: 0) }
            try shoot(p + "chat_divider", height: 874, dark: dark, settle: 10) { chat(exposedTurns: 1) }
            for (name, audit, filtered) in [("chatsList_button", previewIncidentAudit(), false),
                                            ("chatsList_filtered", previewIncidentAudit(), true),
                                            ("chatsList_afterWarning", afterWarning, false)] {
                let (container, watch) = listWatch(audit)
                watch.openFilteredRequested = filtered
                try shoot(p + name, height: 874, dark: dark) {
                    ListHost().environment(AppSettings()).environment(watch).modelContainer(container)
                }
            }
        }
        // An open incident: the card, with the shield in the proof's own colour (the maintainer 2026-12-12: the notice is informational).
        try shoot("light_everyday_incidentOpen", height: 1700, dark: false) { ladder(.everyday, previewIncidentAudit(open: true)) }
        let ax = DynamicTypeSize.accessibility5
        try shoot("light200_incidentSheet", dark: false, size: ax) { sheet(notice, exposed: 1) }
        try shoot("light200_incidentSheetOpen", dark: false, size: ax) { sheet(open, exposed: 0) }
        try shoot("light200_incidentCard", dark: false, size: ax) { IncidentCard(notice: notice).padding(20) }
        try shoot("light200_divider", dark: false, size: ax) { ExposureDividerView(divider: divider) }
    }

    /// Chat filter B (the maintainer's pick, 2026-12-01): the list with the button, and filtered (the token in search and the
    /// qualifier on top), light and dark, at the default size and AX3. Skips unless TEEMOON_RENDER_CHAT_FILTER=1.
    /// Prints `[token]` lines: the search field's tokens and the accessibility actions VoiceOver gets on them.
    func testRenderChatFilterB() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEEMOON_RENDER_CHAT_FILTER"] == "1", "a render tool, not a test")
        for dark in [false, true] {
            for size in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
                for filtered in [false, true] {
                    let (container, watch) = listWatch(previewIncidentAudit())
                    watch.openFilteredRequested = filtered
                    let name = "\(dark ? "dark" : "light")\(size == .large ? "" : "AX3")_chatsList_\(filtered ? "filtered" : "button")"
                    try shootScreen(name, dark: dark, size: size) {
                        ListHost().environment(Self.renderSettings()).environment(watch).modelContainer(container)
                    }
                }
                // filtered with nothing marked: the empty state and "what happened" as the result (pm 2026-12-06)
                let (container, watch) = listWatch(previewIncidentAudit(), sealedInWindow: false)
                watch.openFilteredRequested = true
                try shootScreen("\(dark ? "dark" : "light")\(size == .large ? "" : "AX3")_chatsList_emptyResult", dark: dark, size: size) {
                    ListHost().environment(Self.renderSettings()).environment(watch).modelContainer(container)
                }
            }
        }
    }

    /// Settings from an empty suite: the host app's saved theme, mode and text size must not reach a render.
    private static func renderSettings() -> AppSettings {
        let suite = "ai.teemoon.render.chatfilter"
        UserDefaults().removePersistentDomain(forName: suite)
        return AppSettings(defaults: UserDefaults(suiteName: suite)!)
    }

    /// A full-screen window in the host's scene, captured by the render server (drawHierarchy), so UIKit-drawn bars,
    /// the search field and glass show. `size` is the phone's text size: AppTextSize reads it from UIApplication, not
    /// the environment, so the getter is replaced for the shot and restored after.
    private func shootScreen<V: View>(_ name: String, dark: Bool, size: UIContentSizeCategory,
                                      @ViewBuilder _ view: () -> V) throws {
        let restore = Self.overridePhoneTextSize(size)
        defer { restore() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.windowLevel = .alert + 1
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.traitOverrides.preferredContentSizeCategory = size
        window.rootViewController = UIHostingController(rootView: view())
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        for _ in 0..<10 { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }
        print("[render] \(name) style=\(window.traitCollection.userInterfaceStyle.rawValue) "
              + "size=\(window.traitCollection.preferredContentSizeCategory.rawValue) "
              + "app=\(UIApplication.shared.preferredContentSizeCategory.rawValue)")
        Self.reportTokens(name, in: window)
        let img = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let url = outDir.appendingPathComponent("\(name).png")
        try img.pngData()?.write(to: url)
        print("[render] \(url.path)")
    }

    private static func overridePhoneTextSize(_ size: UIContentSizeCategory) -> () -> Void {
        let method = class_getInstanceMethod(UIApplication.self, #selector(getter: UIApplication.preferredContentSizeCategory))!
        let block: @convention(block) (UIApplication) -> UIContentSizeCategory = { _ in size }
        let old = method_setImplementation(method, imp_implementationWithBlock(block))
        return { method_setImplementation(method, old) }
    }

    /// What VoiceOver can reach on the search field's tokens.
    private static func reportTokens(_ name: String, in window: UIWindow) {
        func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }
        let fields = all(window).compactMap { $0 as? UISearchTextField }
        print("[token] \(name) searchFields=\(fields.count)")
        for field in fields {
            print("[token] \(name) field frame=\(field.convert(field.bounds, to: window)) hidden=\(field.isHidden) "
                  + "tokens=\(field.tokens.map { $0.representedObject.map { "\($0)" } ?? "nil" })")
            let labels = field.tokens.count
            for v in all(field) where v !== field {
                let actions = (v.accessibilityCustomActions ?? []).map(\.name)
                if !actions.isEmpty || v.isAccessibilityElement || String(describing: type(of: v)).contains("Token") {
                    print("[token] \(name) view=\(type(of: v)) label=\(v.accessibilityLabel ?? "-") "
                          + "element=\(v.isAccessibilityElement) actions=\(actions)")
                }
            }
            let fieldActions = (field.accessibilityCustomActions ?? []).map(\.name)
            print("[token] \(name) field actions=\(fieldActions) tokenCount=\(labels)")
            let count = field.accessibilityElementCount()
            let counted = count == NSNotFound ? [] : (0..<count).compactMap { field.accessibilityElement(at: $0) }
            for el in (field.accessibilityElements ?? []) + counted {
                let obj = el as? NSObject
                print("[token] \(name) element=\(type(of: el)) label=\(obj?.accessibilityLabel ?? "-") "
                      + "actions=\((obj?.accessibilityCustomActions ?? []).map(\.name))")
            }
        }
    }
}

extension TrustUi112RenderTests {
    /// The expert rung beside 1.1.1's (pm 2026-11-28): good, couldn't check (intel's collateral and the TLS probe didn't
    /// answer) and the incident, light and dark, at 1x, as {prefix}_{light|dark}_{state}.png. Skips unless
    /// TEEMOON_RENDER_EXPERT=1; TEEMOON_RENDER_PREFIX names the build (default "restored").
    func testRenderExpertRung() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["TEEMOON_RENDER_EXPERT"] == "1", "a render tool, not a test")
        let prefix = env["TEEMOON_RENDER_PREFIX"] ?? "restored"
        let out = env["TEEMOON_RENDER_OUT"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("expert-restore")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let empty = AuditIndex(fixedIndex: Self.renderEmptyIndex, loadedAt: Date())
        for dark in [false, true] {
            for (state, audit, cantCheck) in [("good", empty, false), ("cantcheck", empty, true), ("incident", previewIncidentAudit(), false)] {
                let store = previewStore()
                let session = previewSession(store: store)
                if cantCheck {
                    session.dcapVerification?.model = .unchecked("intel's collateral service didn't answer, so this quote couldn't be checked.")
                    session.tlsAttestation = .inconclusive("the model node didn't answer the probe.")
                }
                let view = NavigationStack { TrustLadderView(initialRung: .expert, audit: audit) }
                    .environment(session).environment(store).environment(ExposureWatch(audit: audit))
                let host = UIHostingController(rootView: view)
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 5200))
                window.overrideUserInterfaceStyle = dark ? .dark : .light
                window.rootViewController = host
                window.makeKeyAndVisible()
                for _ in 0..<8 { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }
                let format = UIGraphicsImageRendererFormat(); format.scale = 1
                let img = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { window.layer.render(in: $0.cgContext) }
                let url = out.appendingPathComponent("\(prefix)_\(dark ? "dark" : "light")_\(state).png")
                try img.pngData()?.write(to: url)
                print("[render] \(url.path)")
                window.isHidden = true
            }
        }
    }

    fileprivate static let renderEmptyIndex = AuditIndex.Index(schema: 1, images: [:], sources: nil, projects: nil, tagAudits: nil,
                                                               manifests: [:], measured: [], os: nil, verdicts: nil)
}

private struct ListHost: View {
    @FocusState var focused: Bool
    var body: some View { ChatsListView(currentThread: .constant(nil), isPromptFocused: $focused) }
}

private struct ChatHost: View {
    let thread: ChatThread
    @FocusState var focused: Bool
    var body: some View {
        ChatView(currentThread: .constant(thread), isPromptFocused: $focused, showChats: .constant(false),
                 showSettings: .constant(false), showSettingsProviders: .constant(false), showSettingsSearch: .constant(false))
    }
}

#endif
