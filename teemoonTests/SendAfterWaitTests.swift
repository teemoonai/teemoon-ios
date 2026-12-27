//
//  SendAfterWaitTests.swift
//  teemoonTests
//
//  A tap sends one message, as it was at the tap, to the place chosen at the tap. A send that starts later than its
//  tap (a re-verify, a refetch, a home model's photo check) reads the place and the draft again after the wait: if
//  either changed, nothing is sent and the composer stays as it is.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@Suite("A send after a wait goes to the tap's place, as tapped, or not at all", .serialized)
@MainActor struct SendAfterWaitTests {

    struct Case {
        let container: ModelContainer
        let store: ProviderStore
        let first: Provider
        let second: Provider
        let session: ConfidentialSession
        let vm: ChatViewModel
    }

    /// Two plain places, the first selected: neither asks anything, so a clean re-verify would send.
    private func twoPlaces() throws -> Case {
        let container = try TestStore.inMemory()
        let store = ProviderStore(inMemory: true)
        let first = Provider(name: "first", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false)
        let second = Provider(name: "second", endpoint: "http://127.0.0.1:10/v1", model: "m", requiresAPIKey: false)
        store.addProvider(first)
        store.addProvider(second)
        store.currentProviderID = first.id.uuidString
        return Case(container: container, store: store, first: first, second: second,
                    session: ConfidentialSession(providers: store), vm: ChatViewModel.offline())
    }

    private func reverifyTap(_ c: Case) -> ChatViewModel.ReverifyTap {
        c.vm.reverifyTapped(currentThread: nil, modelContext: c.container.mainContext, providers: c.store,
                            session: c.session)
    }

    private func end(_ c: Case, _ tapped: ChatViewModel.ReverifyTap) -> ChatViewModel.ReverifyEnd {
        c.vm.afterReverify(tapped, in: nil, providers: c.store, session: c.session)
    }

    // protects: "retry check", then another place picked while it checks, sends nothing to that place.
    @Test func aPlacePickedDuringAReverifyGetsNothing() throws {
        let c = try twoPlaces()
        c.vm.prompt = "for the first place"
        let tapped = reverifyTap(c)
        #expect(end(c, tapped) == .send, "nothing changed: a clean re-verify sends what was held")
        c.store.currentProviderID = c.second.id.uuidString
        #expect(end(c, tapped) == .drop, "the composer went to the place picked during the wait")
        #expect(c.vm.prompt == "for the first place", "the draft stays")
    }

    // protects: a retry kept by "retry check" is not resent to a place picked during the wait.
    @Test func aKeptRetryIsNotResentToAPlacePickedDuringAReverify() throws {
        let c = try twoPlaces()
        c.vm.holdRetryForAlert(Message(role: .user, content: "asked of the first place"), effort: .chatDefault)
        try #require(c.vm.pendingRetry != nil)
        let tapped = reverifyTap(c)
        c.store.currentProviderID = c.second.id.uuidString
        #expect(end(c, tapped) == .drop, "the kept retry went to the place picked during the wait")
        #expect(c.vm.pendingRetry == nil, "a later \"send anyway\" must not resend it there either")
    }

    // protects: a place whose model or address was edited, or that was deleted, during a re-verify gets nothing.
    @Test func aPlaceEditedOrDeletedDuringAReverifyGetsNothing() throws {
        var c = try twoPlaces()
        c.vm.prompt = "hi"
        var tapped = reverifyTap(c)
        var edited = c.first
        edited.model = "another-model"
        c.store.updateProvider(edited)
        #expect(end(c, tapped) == .drop, "the composer went to a model picked during the wait")

        c = try twoPlaces()
        c.vm.prompt = "hi"
        tapped = reverifyTap(c)
        edited = c.first
        edited.endpoint = "http://127.0.0.1:11/v1"
        c.store.updateProvider(edited)
        #expect(end(c, tapped) == .drop, "the composer went to an address typed during the wait")

        c = try twoPlaces()
        c.vm.prompt = "hi"
        tapped = reverifyTap(c)
        c.store.removeProvider(c.first)
        #expect(end(c, tapped) == .drop, "the composer went to another place once its own was deleted")
    }

    // protects: text typed while "retry check" checks is not sent.
    @Test func textTypedDuringAReverifyIsNotSent() throws {
        let c = try twoPlaces()
        c.vm.prompt = "hi"
        let tapped = reverifyTap(c)
        c.vm.prompt = "hi, and one more thing"
        #expect(end(c, tapped) == .drop, "text typed after the tap went out")
        #expect(c.vm.prompt == "hi, and one more thing", "the draft stays")
    }

    // protects: a re-verify that ends clean while the app is not in front sends nothing.
    @Test func aReverifyThatEndsOffScreenSendsNothing() throws {
        let c = try twoPlaces()
        c.vm.prompt = "hi"
        let tapped = reverifyTap(c)
        // The app leaves after the tap: the tap's own view still holds "active", so the answer is the view model's.
        c.vm.scenePhaseChanged(active: false)
        #expect(end(c, tapped) == .drop, "a message left while the app was not in front")
        #expect(c.vm.prompt == "hi", "the draft stays")
        c.vm.scenePhaseChanged(active: true)
        #expect(end(c, tapped) == .send, "back in front, the same tap sends")
    }

    // protects: a kept retry's message is its stored question, so typing during the wait does not cancel it.
    @Test func typingDoesNotCancelAKeptRetry() throws {
        let c = try twoPlaces()
        c.vm.holdRetryForAlert(Message(role: .user, content: "q"), effort: .chatDefault)
        try #require(c.vm.pendingRetry != nil)
        let tapped = reverifyTap(c)
        c.vm.prompt = "typed meanwhile"
        #expect(end(c, tapped) == .retry)
    }

    // protects: a home model's photo check that ends after another place was picked sends nothing there.
    @Test func aPlacePickedDuringThePhotoCheckGetsNothing() throws {
        let c = try twoPlaces()
        c.vm.prompt = "what is this?"
        let tap = c.vm.sendTap(providers: c.store)
        #expect(c.vm.afterImageRecheck(tap, sees: true, providers: c.store) == .send, "nothing changed: it sends")
        #expect(c.vm.afterImageRecheck(tap, sees: false, providers: c.store) == .refuse)
        c.store.currentProviderID = c.second.id.uuidString
        #expect(c.vm.afterImageRecheck(tap, sees: true, providers: c.store) == .drop,
                "the photo went to the place picked during the check")
        #expect(c.vm.afterImageRecheck(tap, sees: false, providers: c.store) == .drop,
                "the place picked during the check was refused a photo nobody sent it")
    }

    // protects: text typed while a home model's photo check runs is not sent.
    @Test func textTypedDuringThePhotoCheckIsNotSent() throws {
        let c = try twoPlaces()
        c.vm.prompt = "what is this?"
        let tap = c.vm.sendTap(providers: c.store)
        c.vm.prompt = "what is this? also,"
        #expect(c.vm.afterImageRecheck(tap, sees: true, providers: c.store) == .drop, "text typed after the tap went out")
    }

    // protects: "save and send" sends the composer as it was at that tap, to the card's place, or nothing.
    @Test func theKeyCardSendsOnlyWhatWasThereAtItsTap() throws {
        let c = try twoPlaces()
        c.vm.prompt = "hi"
        let tap = c.vm.sendTap(providers: c.store)
        #expect(c.vm.afterKeySaved(tap, placeStands: true), "nothing changed: it sends")
        #expect(!c.vm.afterKeySaved(tap, placeStands: false), "the message went to a place the card was not for")
        c.vm.prompt = "hi, and one more thing"
        #expect(!c.vm.afterKeySaved(tap, placeStands: true), "text typed after the tap went out")
        #expect(!c.vm.afterKeySaved(nil, placeStands: true), "a save nobody tapped sent the composer")
    }

    // protects: a retry that waited out a stopped reply keeps the place of its tap. Another place picked during the
    // wait gets nothing; a plain place still saved as it was keeps its turn; a place edited, re-keyed or deleted
    // meanwhile gets nothing and the question keeps its retry.
    @Test func aRetryAfterAStopKeepsThePlaceOfItsTap() throws {
        var c = try twoPlaces()
        var place = SendTap.Place(c.store)
        #expect(ChatViewModel.afterStopWait(tapped: c.first, place: place, providers: c.store) == .selected)

        c.store.currentProviderID = c.second.id.uuidString
        #expect(ChatViewModel.afterStopWait(tapped: c.first, place: place, providers: c.store) == .own(c.first),
                "the retry went to the place picked during the wait, or was dropped though its own place stands")

        var edited = c.first
        edited.endpoint = "http://127.0.0.1:11/v1"
        c.store.updateProvider(edited)
        #expect(ChatViewModel.afterStopWait(tapped: c.first, place: place, providers: c.store) == .refuse,
                "the retry went to an address typed during the wait")

        c = try twoPlaces()
        place = SendTap.Place(c.store)
        c.store.removeProvider(c.first)
        #expect(ChatViewModel.afterStopWait(tapped: c.first, place: place, providers: c.store) == .refuse,
                "the retry went somewhere once its own place was deleted")
    }

    // protects: an attested place's retry never runs once another place is selected: its checks are the session's.
    @Test func anAttestedPlacesRetryIsGivenBackOnceAnotherPlaceIsPicked() throws {
        let c = try twoPlaces()
        NearAIModelCatalog.seeTierListForTests()
        var near = Provider.nearAI
        near.model = AttestationRecord.preview.model ?? near.model
        near.requiresAPIKey = false
        try #require(near.capabilities.contains(.attestation), "precondition: the place attests")
        c.store.addProvider(near)
        c.store.currentProviderID = near.id.uuidString
        let place = SendTap.Place(c.store)
        #expect(ChatViewModel.afterStopWait(tapped: near, place: place, providers: c.store) == .selected)
        c.store.currentProviderID = c.first.id.uuidString
        #expect(ChatViewModel.afterStopWait(tapped: near, place: place, providers: c.store) == .refuse)
    }

    // protects: what a turn reads again after its own waits: the setup as saved, selected or not.
    @Test func aPlaceIsStillSavedOnlyWithTheSameModelAddressAndKey() throws {
        let c = try twoPlaces()
        let place = try #require(SendTap.Place(c.store))
        #expect(place.stillSaved(in: c.store)?.id == c.first.id)
        c.store.currentProviderID = c.second.id.uuidString
        #expect(place.stillSaved(in: c.store) != nil, "another pick is not an edit")
        #expect(SendTap.Place(c.first, key: "another-key").stillSaved(in: c.store) == nil, "another key is another place")
        var edited = c.first
        edited.model = "another-model"
        c.store.updateProvider(edited)
        #expect(place.stillSaved(in: c.store) == nil)
        c.store.removeProvider(c.first)
        #expect(place.stillSaved(in: c.store) == nil)
    }
}
