//
//  InspectorPageTests.swift
//  teemoonTests
//
//  protects: every page pushed inside the inspector (where or trust at regular width) has a way back. The system's bar
//  is hidden there, and with it went the back button, the title, "save" and the model list's search (2026-12-27).
//

import Foundation
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import teemoon

@Suite("Inspector: a pushed page has back, its title and its action", .enabled(if: TestFixture.sourceTreeAvailable()))
struct InspectorPageTests {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// The pages the where and trust stacks push, and what each must hand its header.
    @Test(arguments: [
        ("Settings/AddEditProviderView.swift", ".inspectorPage(navTitle) { saveButton }"),
        ("Settings/AddKeysView.swift", ".inspectorPage(KeyAddCopy.autodetectTitle) { saveButton }"),
        ("Settings/CloudKeyProviderPickerView.swift", ".inspectorPage("),
        ("Settings/ModelBrowserView.swift", ".inspectorPage("),
        ("Settings/ModelDetailView.swift", ".inspectorPage("),
        ("Settings/OllamaModelDownloadView.swift", ".inspectorPage(\"download a model\") { downloadButton }"),
        ("Where/WhereReasoningBar.swift", ".inspectorPage("),
    ])
    func everyPushedPageDrawsTheHeader(file: String, header: String) throws {
        #expect(try source("teemoon/Views/" + file).contains(header), "\(file): no way back in the inspector")
    }

    /// The first page's header sits inside its stack, or it stays above every pushed page's own.
    @Test func theFirstPagesHeaderIsNotRoundTheStack() throws {
        #expect(try !source("teemoon/Views/Chat/ChatView.swift").contains("InspectorHeaderBar("))
        #expect(try source("teemoon/Views/Where/WhereSheetView.swift").contains("InspectorHeaderBar(pane: .whereList"))
        #expect(try source("teemoon/Views/Chat/TrustLadderView.swift").contains("InspectorHeaderBar(pane: .trust"))
    }

    @Test func theModelListKeepsItsSearch() throws {
        #expect(try source("teemoon/Views/Settings/ModelBrowserView.swift").contains("InspectorSearch(text: $query.text"))
    }

    // MARK: - nothing in the panel touches the chat's stack

    /// Every file a page of where or trust is drawn from.
    private func reachable() throws -> [(name: String, code: String)] {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoon/Views").resolvingSymlinksInPath()
        func files(_ folder: String, _ starts: [String]) throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: views.appendingPathComponent(folder), includingPropertiesForKeys: nil)
                .filter { url in url.pathExtension == "swift" && !url.lastPathComponent.contains("Previews")
                    && starts.contains { url.lastPathComponent.hasPrefix($0) } }
        }
        let found = try files("Where", [""]) + files("Chat", ["Trust", "Enclave", "Inspector"])
            + files("Settings", ["AddEdit", "AddKeys", "AddSetup", "CloudKey", "Key", "ModelBrowser", "ModelDetail", "Ollama", "Provider"])
        return try found.map { url in
            let text = try String(contentsOf: url, encoding: .utf8)
            let code = (text.components(separatedBy: "\n#Preview").first ?? text).components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            return (url.lastPathComponent, code)
        }
    }

    /// The code less every `.systemBar { … }`, which the panel leaves out.
    private func outsideSystemBar(_ code: String) -> String {
        var rest = Substring(code), out = ""
        while let start = rest.range(of: ".systemBar {") {
            out.append(contentsOf: rest[..<start.lowerBound])
            var depth = 1, end = start.upperBound
            while depth > 0, end < rest.endIndex {
                if rest[end] == "{" { depth += 1 } else if rest[end] == "}" { depth -= 1 }
                end = rest.index(after: end)
            }
            rest = rest[end...]
        }
        return out + String(rest)
    }

    /// 2026-12-27: the panel sits inside the chat's NavigationStack, and a push from it covered the whole window, from a stack
    /// of its own and from a hosting controller of its own alike. In the panel pages go through PanelPages alone.
    @Test func nothingInThePanelPushesOnTheChatsStack() throws {
        let files = try reachable()
        for name in ["WhereSheetView.swift", "AddEditProviderView.swift", "KeyPasteCard.swift", "TrustLadderView+None.swift"] {
            #expect(files.contains { $0.name == name }, "\(name) is not scanned")
        }
        for (name, code) in files {
            #expect(!code.contains("navigationDestination("), "\(name): a push goes to the chat's stack; use pushedPage")
            #expect(!code.contains("NavigationLink"), "\(name): a push goes to the chat's stack; use pushedPage")
            for line in code.components(separatedBy: "\n") where line.contains(" NavigationStack {") {
                #expect(line.contains(".environment(\\.inInspector, false)"), "\(name): a stack in the panel; use PageStack")
            }
        }
        let chat = try source("teemoon/Views/Chat/ChatView.swift")
        #expect(chat.contains("PageStack { TrustLadderView(onClose: closeInspector) }"))
    }

    /// The bar is the chat's too: a title, a button or a search in it would land there.
    @Test func nothingInThePanelWritesOnTheChatsBar() throws {
        for (name, code) in try reachable() where name != "InspectorHeader.swift" {
            // The form's bar is a function of its own, called in `systemBar`.
            let code = outsideSystemBar(name == "AddEditProviderView.swift"
                ? code.replacingOccurrences(of: "func barred(_ page: some View) -> some View {", with: ".systemBar {") : code)
            for mark in [".navigationTitle(", ".themeNavigationTitle(", ".navigationBarTitleDisplayMode(", ".toolbar", ".searchable("] {
                #expect(!code.contains(mark), "\(name): \(mark) outside systemBar")
            }
        }
        #expect(try source("teemoon/Views/Settings/AddEditProviderView.swift").contains(".systemBar { barred($0) }"))
        #expect(try !source("teemoon/Views/Chat/InspectorHeader.swift").contains(".toolbar("))
    }

    /// A page opened by a flag that reads which row it is for from the view's state gets the old row in the panel: found keys
    /// -> a key's model -> an empty panel (2026-12-27). The value comes with the page.
    @Test func theFoundKeysModelListIsHandedItsRow() throws {
        let page = try source("teemoon/Views/Settings/AddKeysView.swift")
        #expect(page.contains(".setupPage(item: $models) { modelList($0.id) }"))
        #expect(!page.contains("setupPage(isPresented:"))
    }

    /// The system's `dismiss` in the panel is the chat's. The two first pages keep it for the phone, and close by `onClose` here.
    @Test func everyPageClosesThroughThePanel() throws {
        let firstPages: Set<String> = ["WhereSheetView.swift", "TrustLadderView.swift"]
        for (name, code) in try reachable() where !firstPages.contains(name) {
            #expect(!code.contains("@Environment(\\.dismiss)"), "\(name): use @PageDismiss")
        }
    }
}

#if os(iOS)
/// The panel's pages hosted as the app lays them out: inside a NavigationStack, beside other content.
@MainActor
@Suite("Inspector: its pages leave the chat's stack alone", .serialized)
struct PanelPagesHostedTests {
    @Observable final class Path {
        var first: Int?
        var second = false
        var log: [String] = []
        var closes = false
    }

    private struct Deep: View {
        let path: Path
        var body: some View {
            Text("two").onAppear { path.log.append("two") }
        }
    }

    private struct Middle: View {
        @Bindable var path: Path
        @PageDismiss() private var dismiss
        var body: some View {
            Text("one")
                .onAppear { path.log.append("one") }
                .onDisappear { path.log.append("one gone") }
                .pushedPage(isPresented: $path.second) { Deep(path: path) }
                .onChange(of: path.closes) { _, closes in if closes { dismiss() } }
        }
    }

    private struct Root: View {
        @Bindable var path: Path
        let panel: Bool
        var body: some View {
            NavigationStack {
                HStack {
                    Text("chat")
                    Text("list")
                        .onAppear { path.log.append("list") }
                        .pushedPage(item: $path.first) { _ in Middle(path: path) }
                        .environment(\.inInspector, panel)
                }
            }
        }
    }

    struct Setup: Identifiable, Hashable {
        let id: Int
        var name: String
    }

    @Observable final class Editing {
        var setup: Setup?
        var types: String?
        /// What the form on screen holds, by the title over it.
        var shown: (title: String, key: String)?
    }

    private struct KeyForm: View {
        let setup: Setup
        let editing: Editing
        @State private var key = ""
        var body: some View {
            Text(setup.name + key)
                .onChange(of: editing.types) { _, typed in if let typed { key = typed } }
                .onChange(of: setup.name + "|" + key, initial: true) { editing.shown = (setup.name, key) }
        }
    }

    private struct Forms: View {
        @Bindable var editing: Editing
        var body: some View {
            Text("list")
                .pushedPage(item: $editing.setup) { KeyForm(setup: $0, editing: editing) }
                .environment(\.inInspector, true)
        }
    }

    /// protects: a key typed for one provider never stands under another's title, whatever changes the item; and editing the
    /// one setup keeps what was typed.
    @Test func anotherItemIsAnotherFormAndTheSameOneKeepsItsKey() async throws {
        let editing = Editing()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Forms(editing: editing))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        editing.setup = Setup(id: 1, name: "grok")
        await settle()
        editing.types = "typed"
        await settle()
        #expect(editing.shown?.title == "grok" && editing.shown?.key == "typed")
        editing.setup = Setup(id: 1, name: "grok at work")
        await settle()
        #expect(editing.shown?.title == "grok at work" && editing.shown?.key == "typed", "the same setup, renamed")
        editing.setup = Setup(id: 2, name: "fireworks")
        await settle()
        #expect(editing.shown?.title == "fireworks" && editing.shown?.key == "", "grok's key under fireworks' title")
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(700)) }

    private func host(_ path: Path, panel: Bool) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Root(path: path, panel: panel))
        window.makeKeyAndVisible()
        return window
    }

    private func depth(_ controller: UIViewController?) -> Int {
        guard let controller else { return 0 }
        if let stack = controller as? UINavigationController { return stack.viewControllers.count }
        return controller.children.map(depth).max() ?? 0
    }

    @Test func aPageInThePanelTakesTheColumnAndClosesOneStep() async throws {
        let path = Path()
        let window = try host(path, panel: true)
        defer { window.isHidden = true }
        await settle()
        #expect(path.log == ["list"] && depth(window.rootViewController) == 1)
        path.first = 1
        await settle()
        #expect(path.log == ["list", "one"] && depth(window.rootViewController) == 1, "\(path.log)")
        path.second = true
        await settle()
        #expect(path.log.contains("one gone") && path.log.contains("two"), "\(path.log)")
        #expect(depth(window.rootViewController) == 1)
        path.second = false
        await settle()
        #expect(path.log.last == "one", "the page under it is back and says so: \(path.log)")
        path.closes = true
        await settle()
        #expect(path.first == nil && path.log.last(where: { $0 != "one gone" }) == "list", "\(path.log)")
    }

    /// The control: outside the panel the same page is the system's push.
    @Test func thePhoneKeepsItsStack() async throws {
        let path = Path()
        let window = try host(path, panel: false)
        defer { window.isHidden = true }
        await settle()
        path.first = 1
        await settle()
        #expect(depth(window.rootViewController) == 2)
    }
}
#endif
