//
//  KeyPasteCardTests.swift
//  teemoonTests
//
//  The one paste of places & keys and "add cloud key" (the maintainer, 2026-12-26): what a tap brings, however late, belongs to
//  the page it was made on, and what was found is handed over once. No request leaves the process. Each test names its promise.
//

import Foundation
import Observation
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import teemoon

@MainActor
@Suite("The paste card", .serialized)
struct KeyPasteCardTests {

    nonisolated static let key = "TESTtest01abcdef0123456789"
    nonisolated static let line = "MISTRAL_API_KEY=\(key)"

    private func foundKeys(_ card: KeyPasteCard) -> [String]? { card.takeFound()?.result.found.map { $0.key } }

    /// Until the card has said what the tap brought.
    private func settle(_ card: KeyPasteCard) async {
        for _ in 0..<2_500 where card.phase == .reading { try? await Task.sleep(for: .milliseconds(2)) }
    }

    /// protects: the card's approved words, and which of them it says when.
    @Test func theWords() {
        #expect(KeyAddCopy.autodetectTitle == "autodetect keys")
        #expect(KeyAddCopy.autodetectBody == "paste a key, or any text containing keys, like a .env file. teemoon detects each provider from the key's name or prefix.")
        #if os(macOS)
        #expect(KeyAddCopy.autodetectNote == "teemoon checks keys with their provider. nothing else leaves this Mac.")
        #expect(KeyAddCopy.nothingArrivedBody == "copy the text again, then click paste. from another device it can take a moment.")
        #else
        #expect(KeyAddCopy.autodetectNote == "teemoon checks keys with their provider. nothing else leaves your phone.")
        #expect(KeyAddCopy.nothingArrivedBody == "copy the text again, then tap paste. from another device it can take a moment.")
        #endif
        #expect(KeyAddCopy.pickInstead == "pick a provider instead" && KeyAddCopy.pickInsteadCaption == "then type or paste its key")
        #expect(KeyAddCopy.orPick == "or pick a provider")
        #expect(KeyPasteCard.Phase.ready.said?.title == nil && KeyPasteCard.Phase.reading.said?.title == nil)
        #expect(KeyPasteCard.Phase.nothingArrived.said?.title == "nothing arrived")
        #expect(KeyPasteCard.Phase.noKeysFound.said?.title == "no keys found")
    }

    /// protects: text with keys opens the page; text with none, and no text, say so in the card and open nothing.
    @Test func onlyFoundKeysOpenThePage() {
        let card = KeyPasteCard()
        card.arrived("see you at nine")
        #expect(card.phase == .noKeysFound && !card.showsFound && card.takeFound() == nil)
        card.arrived(" \n")
        #expect(card.phase == .nothingArrived && !card.showsFound)
        card.arrived(nil)
        #expect(card.phase == .nothingArrived && !card.showsFound)
        card.arrived(Self.line)
        #expect(card.phase == .ready && card.showsFound)
        #expect(foundKeys(card) == [Self.key])
    }

    /// protects: the found keys have one holder. The page takes them once, and going back drops what it did not take.
    @Test func whatWasFoundIsHandedOverOnce() {
        let card = KeyPasteCard()
        card.arrived(Self.line)
        card.pageGoes()   // the page with the card goes as the next one comes
        #expect(card.showsFound && foundKeys(card) == [Self.key])
        #expect(card.takeFound() == nil)
        card.showsFound = false
        card.arrived(Self.line)
        card.showsFound = false
        #expect(card.takeFound() == nil, "kept after going back")
    }

    /// protects: a tap that leaves the page wins over a text that landed in the same moment: no page over the one it opens.
    @Test func leavingDropsWhatHasJustLanded() {
        let card = KeyPasteCard(), door = KeyPasteDoor()
        card.arrived(Self.line)
        card.leave()
        #expect(!card.showsFound && card.takeFound() == nil)
        card.arrived(Self.line)
        door.paste = card
        door.closes()
        #expect(!card.showsFound && card.takeFound() == nil, "settings' own close beside the page")
    }

    /// protects: a paste its page's going ended is said when the page is in front again; one that had ended is not said twice, and
    /// a new one starts clean.
    @Test func aPasteThatWasCutOffIsSaidWhenThePageIsBack() {
        let long = String(repeating: "nothing to see here\n", count: 400) + Self.line
        let card = KeyPasteCard()
        card.pageIsBack()
        #expect(card.phase == .ready)
        card.arrived(long)
        card.leave()
        #expect(card.phase == .ready)
        card.pageIsBack()
        #expect(card.phase == .nothingArrived)
        card.leave()
        card.pageIsBack()
        #expect(card.phase == .ready, "said once")
        card.arrived(Self.line)
        card.pageGoes()
        card.pageIsBack()
        #expect(card.showsFound && card.phase == .ready, "the found page is no leaving")
    }

    /// protects: any save ends "add cloud key", one that makes no new setup too (a web search key, a replaced key); going back
    /// does not, nor does a save told once already.
    @Test func aSaveIsToldToThePageOnce() {
        let card = KeyPasteCard()
        card.arrived(Self.line)
        #expect(!card.takeSaved())
        card.saved()
        card.showsFound = false
        card.pageGoes()
        #expect(card.takeSaved())
        #expect(!card.takeSaved())
        card.saved()
        card.arrived(Self.line)
        #expect(!card.takeSaved(), "an earlier paste's save")
    }

    /// protects: every action that leaves a page with the card ends its paste itself, before the next update; a long press opens
    /// no menu while a text is on its way; and the found page tells of its save.
    @Test func everyActionEndsThePasteItself() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let settings = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoon/Views/Settings")
        func source(_ file: String) throws -> String {
            try String(contentsOf: settings.appendingPathComponent(file), encoding: .utf8)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        func count(_ text: String, in source: String) -> Int { source.components(separatedBy: text).count - 1 }
        let places = try source("PlacesKeysViews.swift"), picker = try source("CloudKeyProviderPickerView.swift")
        #expect(count(" page = ", in: places) == 1 && places.contains("paste.leave() page = next"))
        #expect(count("pendingDelete = ", in: places) == 1 && places.contains("paste.leave(); pendingDelete = provider"))
        #expect(places.contains(".contextMenu { if paste.allowsMenus {"))
        #expect(count(" destination = ", in: picker) == 1)
        #expect(picker.contains("paste?.leave() addWatch.leaving(with: providerStore.providers.map(\\.id)) destination = to"))
        #expect(picker.contains("paste?.leave(); dismiss()"), "cancel")
        #expect(picker.contains("paste?.takeSaved() == true"))
        let sendCard = try source("../Chat/KeyFixCard.swift")
        #expect(sendCard.contains("paste.leave(); onClose()") && sendCard.contains("paste.leave(); onSomethingElse()"), "the key card at send")
        let list = try source("SettingsView.swift"), found = try source("AddKeysView.swift")
        #expect(count("pasteDoor.closes(); dismiss()", in: list) == 2, "settings' close")
        #expect(found.contains("model.save() > 0 else { return } paste?.saved()"))
    }

    /// protects: a long paste is read off the main thread, and one whose page is gone opens nothing.
    @Test func aLongPasteIsReadBesideThePage() async {
        let long = String(repeating: "nothing to see here\n", count: 400) + Self.line
        #expect(long.count > KeyPasteCard.readOffMainAbove)
        let card = KeyPasteCard()
        card.arrived(long)
        #expect(card.phase == .reading && !card.showsFound)
        await settle(card)
        #expect(card.showsFound && foundKeys(card) == [Self.key])
        card.showsFound = false
        card.arrived(long)
        card.leave()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(card.phase == .ready && !card.showsFound && card.takeFound() == nil)
    }

    /// protects: beside a field the text is handed on as it is, once, and opens no page; no text says so; and leaving, or typing
    /// in the field, drops what has landed.
    @Test func besideAFieldTheTextIsHandedOnOnce() {
        let card = KeyPasteCard(handsTextOn: true)
        card.arrived("see you at nine")
        #expect(card.landed == 1 && card.phase == .ready && !card.showsFound)
        #expect(card.takeText() == "see you at nine" && card.takeText() == nil)
        card.arrived(" \n")
        #expect(card.landed == 1 && card.phase == .nothingArrived)
        card.fieldChanged()
        #expect(card.phase == .ready)
        card.arrived(Self.key)
        card.leave()
        #expect(card.landed == 2 && card.takeText() == nil)
        card.arrived(Self.key)
        card.fieldChanged()
        #expect(card.takeText() == nil)
        let page = KeyPasteCard()
        page.arrived(Self.line)
        #expect(page.landed == 0 && page.takeText() == nil && page.showsFound)
    }

    #if os(iOS)
    /// protects: a key typed while a paste is on its way stays, and nothing is said about the paste.
    @Test func aLatePasteNeverReplacesATypedKey() async {
        let card = KeyPasteCard(limits: .init(total: .seconds(5), between: .milliseconds(5)), handsTextOn: true)
        tap(card, [Self.textAfter(0.05)])
        #expect(card.phase == .reading)
        card.fieldChanged()
        try? await Task.sleep(for: .milliseconds(300))
        card.pageIsBack()
        #expect(card.phase == .ready && card.landed == 0 && card.takeText() == nil)
        tap(card, [Self.textAfter(0.05)])
        await settle(card)
        #expect(card.takeText() == Self.line, "the next one is taken")
    }

    private struct FormRow: View {
        let form: AddEditProviderModel
        var body: some View { Form { KeyFieldRow(form: form, placeholder: "paste or type the key", onSave: {}) } }
    }

    /// protects: the key form's paste lands in the form, trimmed, a second one replaces it, and one with no text leaves it alone.
    @Test func theFormsPasteFillsItsField() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let form = AddEditProviderModel(mode: .add), window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: FormRow(form: form))
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        func host(_ view: UIView) -> KeyPasteHost? { (view as? KeyPasteHost) ?? view.subviews.lazy.compactMap { host($0) }.first }
        func wait(_ done: () -> Bool) async throws {
            for _ in 0..<600 where !done() { window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(5)) }
        }
        for (text, wanted) in [(" one-key\n", "one-key"), ("two-key", "two-key"), (" \n", "two-key")] {
            try await wait { (host(window)?.bounds.width ?? 0) > 0 }
            let button = try #require(host(window), "no paste button in the row")
            #expect(button.control.accessibilityIdentifier == "provider.paste")
            #expect(button.bounds.width >= 44 && button.bounds.width < 200, "\(button.bounds)")
            button.paste(itemProviders: [NSItemProvider(object: text as NSString)])
            try await wait { form.apiKey == wanted }
            try await Task.sleep(for: .milliseconds(100))
            #expect(form.apiKey == wanted)
        }
    }

    /// A clipboard text whose hand-over a test decides: `answers` by ask, from 1; nil is a failure.
    private static func slowText(_ answers: @escaping @Sendable (Int, _ done: @escaping @Sendable (Data?) -> Void) -> Void) -> NSItemProvider {
        let provider = NSItemProvider(), asks = LockedBox(0)
        provider.registerDataRepresentation(forTypeIdentifier: "public.utf8-plain-text", visibility: .all) { done in
            let ask = asks.withValue { (n: inout Int) -> Int in n += 1; return n }
            answers(ask) { done($0, $0 == nil ? CocoaError(.fileReadUnknown) : nil) }
            return nil
        }
        return provider
    }

    private static func textAfter(_ seconds: Double, _ text: String = line) -> NSItemProvider {
        slowText { _, done in DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { done(Data(text.utf8)) } }
    }

    private func makeCard(total: Duration = .milliseconds(150)) -> KeyPasteCard {
        KeyPasteCard(limits: .init(total: total, between: .milliseconds(5)))
    }

    /// A tap on the system's button, whose view is gone right after, as a list drops a row that scrolls away.
    private func tap(_ card: KeyPasteCard, _ providers: [NSItemProvider]) {
        let host = KeyPasteHost(ink: .black, fill: .orange)
        host.onPaste = { card.paste($0) }
        host.paste(itemProviders: providers)
    }

    /// protects: a paste that brings nothing says so (the maintainer, 2026-12-26: text copied on a Mac, and the tap did nothing).
    @Test func aPasteThatBringsNothingSaysSo() async {
        let failing = Self.slowText { _, done in done(nil) }, silent = Self.slowText { _, _ in }
        for provider in [failing, silent] {
            let card = makeCard()
            tap(card, [provider])
            #expect(card.phase == .reading)
            await settle(card)
            #expect(card.phase == .nothingArrived)
        }
        let blank = makeCard(total: .seconds(60))
        tap(blank, [NSItemProvider(object: " \n" as NSString)])
        await settle(blank)
        #expect(blank.phase == .nothingArrived, "spaces are an answer")
        let empty = makeCard()
        tap(empty, [])
        #expect(empty.phase == .nothingArrived)
    }

    /// protects: good text that comes late is taken (filmed 2026-12-26: 3 s late, and the page said "nothing arrived"): one that
    /// is there only at a later ask, and one whose single answer takes its time. The button's view is gone in each.
    @Test func aLatePasteIsWaitedFor() async {
        let text = Data(Self.line.utf8)
        // Each round asks twice, for the string and for the data.
        let providers = [NSItemProvider(object: Self.line as NSString),
                         Self.slowText { ask, done in done(ask <= 4 ? nil : text) },
                         Self.slowText { ask, done in done(ask <= 4 ? Data() : text) },
                         Self.textAfter(0.3)]
        for provider in providers {
            let card = makeCard(total: .seconds(5))
            tap(card, [provider])
            await settle(card)
            #expect(card.showsFound && foundKeys(card) == [Self.key])
        }
    }

    /// protects: a text that lands after the page was left is nobody's, and one from before another tap is not that tap's.
    @Test func aLatePasteEndsWithItsVisit() async {
        let left = makeCard(total: .seconds(5))
        tap(left, [Self.textAfter(0.05)])
        left.leave()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(left.phase == .ready && !left.showsFound && left.takeFound() == nil)

        let again = makeCard(total: .seconds(5)), other = "TESTtest02abcdef0123456700"
        tap(again, [Self.textAfter(0.05)])
        tap(again, [Self.textAfter(0.3, "MISTRAL_API_KEY=\(other)")])
        await settle(again)
        #expect(foundKeys(again) == [other])
    }

    /// protects: a text that lands while the sheet is closing opens nothing: the paste ends as the page starts to go, not once
    /// it has gone.
    @Test func aPasteEndsAsItsSheetStartsToClose() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        let card = makeCard(total: .seconds(30)), silent = Self.slowText { _, _ in }
        let page = NavigationStack { Color.clear.pushesFoundKeys(card, otherPageIsUp: false) }
        root.present(UIHostingController(rootView: page), animated: false)
        for _ in 0..<100 { window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(5)) }
        tap(card, [silent])
        #expect(card.phase == .reading && !card.allowsMenus)
        // A drag that is let go: the page goes and is back. The paste it ended says so.
        let shown = try #require(root.presentedViewController)
        shown.beginAppearanceTransition(false, animated: false)
        #expect(card.phase == .ready, "still reading while its sheet is dragged")
        shown.beginAppearanceTransition(true, animated: false)
        shown.endAppearanceTransition()
        #expect(card.phase == .nothingArrived, "dropped in silence")
        tap(card, [silent])
        #expect(card.phase == .reading)
        root.dismiss(animated: true)
        for _ in 0..<20 where card.phase == .reading { try await Task.sleep(for: .milliseconds(2)) }
        #expect(card.phase == .ready && root.presentedViewController != nil, "still reading while its sheet goes")
        card.leave()
    }

    @Test func plainTextIsReadInTheEncodingItsTypeSays() {
        for (type, encoding) in [("public.utf8-plain-text", String.Encoding.utf8), ("public.utf16-plain-text", .utf16), ("public.plain-text", .utf8)] {
            #expect(KeyPasteReading.text("KEY=ä".data(using: encoding) ?? Data(), type: type) == "KEY=ä", "\(type)")
        }
    }

    /// protects: the button is in its own theme's colours of the appearance it stands in, whatever traits it is made under (filmed
    /// 2026-12-26 in mochi dark: made again, it was near-white).
    @Test func thePasteButtonsColoursAreTheAppearancesOwn() {
        let light = UITraitCollection(userInterfaceStyle: .light), dark = UITraitCollection(userInterfaceStyle: .dark)
        for theme in Themes.all {
            for isDark in [false, true] {
                let made = KeyPasteButton.colours(theme, dark: isDark), host = KeyPasteHost(ink: made.ink, fill: made.fill)
                let wanted = theme.tokens(dark: isDark).accentFill.uiColor
                for traits in [light, dark] {
                    #expect(host.control.configuration.baseBackgroundColor?.resolvedColor(with: traits) == wanted, "\(theme.id), dark \(isDark)")
                }
            }
        }
        #expect(KeyPasteButton.Look(theme: .mochi, dark: true) != KeyPasteButton.Look(theme: .mochi, dark: false))
    }

    @MainActor @Observable final class Mounted { var isOn = true }

    private struct ButtonPage: View {
        let mounted: Mounted
        let paste = KeyPasteCard()
        var body: some View { VStack { Color.clear; if mounted.isOn { KeyPasteButton(paste: paste) } } }
    }

    /// protects: the paste button has a size when it comes back (filmed 2026-12-26: 0 pt wide), and grows with the text size.
    @Test func thePasteButtonNeverCollapses() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let mounted = Mounted(), window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ButtonPage(mounted: mounted))
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        func host(_ view: UIView) -> KeyPasteHost? { (view as? KeyPasteHost) ?? view.subviews.lazy.compactMap { host($0) }.first }
        func button() async throws -> KeyPasteHost {
            for _ in 0..<200 where (host(window)?.bounds.width ?? 0) == 0 {
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(5))
            }
            return try #require(host(window), "no paste button drawn")
        }
        let first = try await button().bounds.size
        #expect(first.width >= 44 && first.height >= 48, "\(first)")
        for _ in 0..<3 {
            mounted.isOn = false
            for _ in 0..<200 where host(window) != nil { window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(5)) }
            mounted.isOn = true
            let again = try await button().bounds.size
            #expect(abs(again.width - first.width) < 2 && abs(again.height - first.height) < 2, "\(again) after \(first)")
        }
        let unlaid = KeyPasteHost(ink: .black, fill: .orange), small = unlaid.measured()
        #expect(small.width >= 44 && small.height > 20)
        unlaid.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        unlaid.updateTraitsIfNeeded()
        let large = unlaid.measured()
        #expect(large.width > small.width && large.height > small.height)
    }
    #endif
}
