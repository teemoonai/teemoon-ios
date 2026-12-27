//
//  WhereNoModelRowTests.swift
//  teemoonTests
//
//  protects: a saved cloud setup with no model is in the where sheet's list, "choose a model", and opens its models; the sheet
//  never says "no setups yet" over it, and the chip names its provider once (the maintainer, 2026-12-26).
//

#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class WhereNoModelRowTests: XCTestCase {
    private var window: UIWindow?
    private let bare = Provider(name: "openai", endpoint: "https://api.openai.com/v1/chat/completions", model: "", requiresAPIKey: true)

    override func tearDown() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        super.tearDown()
    }

    /// The sheet over these setups, the first one active.
    private func show(_ providers: [Provider], keyed: Bool = true, saved key: String? = nil,
                      only: ModelBrowserQuery.Filter = []) throws -> UIWindow {
        window?.isHidden = true
        _ = ContrastWalk.enableAccessibility
        let store = ProviderStore(inMemory: true)
        store.providers = providers
        store.currentProviderID = providers[0].id.uuidString
        if let key {
            try store.setCredential(key, forProviderID: providers[0].id)
            addTeardownBlock { @MainActor in try? store.setCredential("", forProviderID: providers[0].id) }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 1400)
        window.rootViewController = UIHostingController(rootView:
            WhereSheetView(showingOnly: only, isInstalled: { _ in true }, hasKey: { _ in keyed }).environment(store))
        window.makeKeyAndVisible()
        self.window = window
        wait(1.5) { false }
        return window
    }

    private func wait(_ seconds: Double = 5, _ done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { window?.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func rows(_ id: String, in window: UIWindow) -> [NSObject] { AXTree.elements(in: window).filter { $0.id == id }.map(\.element) }
    private func labels(in window: UIWindow) -> [String] { ContrastWalk.nodes(in: window).map { $0.label.lowercased() } }
    /// How many pages the sheet's stack has.
    private func pages(in window: UIWindow) -> Int { ContrastWalk.views(UINavigationBar.self, in: window).compactMap { $0.items?.count }.max() ?? 0 }

    func testTheOnlySetupIsListedAndOpensItsModels() throws {
        let window = try show([bare])
        XCTAssertFalse(labels(in: window).contains { $0.contains("no setups yet") })
        let row = try XCTUnwrap(rows("where.chooseModel", in: window).first, "no row: \(labels(in: window))")
        XCTAssertEqual(row.accessibilityLabel, "choose a model, openai, selected")
        XCTAssertEqual(pages(in: window), 1)
        _ = row.accessibilityActivate()
        wait { pages(in: window) == 2 }
        XCTAssertEqual(pages(in: window), 2, "its models did not open")
        XCTAssertTrue(rows("provider.keyField", in: window).isEmpty, "the key form opened over a saved key")
    }

    func testWithNoKeyTheRowOpensTheForm() throws {
        let window = try show([bare], keyed: false)
        _ = try XCTUnwrap(rows("where.chooseModel", in: window).first).accessibilityActivate()
        wait { !rows("provider.keyField", in: window).isEmpty }
        XCTAssertFalse(rows("provider.keyField", in: window).isEmpty, "the key form did not open")
    }

    /// Under the setups that have a model, not ticked when another is active, and gone under a "show only" filter.
    func testItStandsLastAndNoFilterFindsIt() throws {
        let window = try show([.grok, bare])
        let row = try XCTUnwrap(rows("where.chooseModel", in: window).first)
        XCTAssertEqual(row.accessibilityLabel, "choose a model, openai")
        let grok = try XCTUnwrap(rows("where.row", in: window).first, "no row for the setup with a model")
        XCTAssertLessThan(grok.accessibilityFrame.minY, row.accessibilityFrame.minY)

        let filtered = try show([bare], only: [.vision])
        XCTAssertTrue(rows("where.chooseModel", in: filtered).isEmpty)
        XCTAssertFalse(labels(in: filtered).contains { $0.contains("no setups yet") })
    }

    /// protects: "choose a model" is the setup's only row: no "browse openai" under get. A preset keeps its row there.
    func testNoBrowseRowBesideIt() throws {
        // A key in the store: without one its list can't be opened, and there is no such row anyway.
        let window = try show([bare], saved: "fake-key")
        XCTAssertFalse(rows("where.chooseModel", in: window).isEmpty)
        let said = labels(in: window)
        XCTAssertFalse(said.contains { $0.contains("browse openai") }, "\(said)")
        XCTAssertTrue(said.contains { $0.contains("grok") }, "the presets went too: \(said)")
    }

    func testTheChipNamesTheProviderOnce() {
        XCTAssertNil(WhereChip.place(for: bare))
        XCTAssertEqual(WhereChip.accessibilityLabel(for: bare), "openai")
        var near = Provider.nearAI
        near.model = ""
        XCTAssertNil(WhereChip.place(for: near))
        XCTAssertEqual(WhereChip.accessibilityLabel(for: near).lowercased().components(separatedBy: "near.ai").count - 1, 1)
        // A label made from a model that has since been taken off.
        var emptied = Provider.grok
        emptied.name = "grok grok-test"
        emptied.model = ""
        XCTAssertEqual(WhereProviderPresentation.chipLabel(for: emptied), Provider.grok.canonicalName)
        XCTAssertNil(WhereChip.place(for: emptied))
        // With a model, both are said as before.
        var picked = bare
        picked.model = "gpt-test"
        XCTAssertEqual(WhereChip.place(for: picked)?.lowercased(), "openai")
        XCTAssertEqual(WhereChip.accessibilityLabel(for: picked), "\(WhereProviderPresentation.chipLabel(for: picked)), openai")
    }
}
#endif
