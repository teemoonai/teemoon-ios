import Foundation
import Testing
@testable import teemoon

/// Issue #67. A question that needed web search waits on `SearchKeyRetry` until
/// a key Brave accepted is still the key in effect when the user is back.
///
/// Why a retry at all, not just a key: the refusal written before the key existed
/// stays in the history and the model copies it instead of calling the tool
/// (measured on device: a fresh thread with the same key searches, the old one
/// never does). `retry(from:)` deletes everything after the question, refusal included.
///
/// No network.
@Suite("Search key retry · rule")
struct SearchKeyRetryRuleTests {

    private let thread = UUID()
    private let question = UUID()
    private let key = "BSAvalidkey1234567890"
    /// The place the question was asked of.
    private let place = Provider(name: "asked", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false)

    private func pending(thread: UUID, question: UUID) -> PendingSearchRetry {
        PendingSearchRetry(threadID: thread, userMessageID: question, askedOf: place)
    }

    private func raised() -> SearchKeyRetry {
        var retry = SearchKeyRetry()
        retry.offerRaised(pending(thread: thread, question: question))
        return retry
    }

    // MARK: - The place (backlog #121)

    /// A re-ask is a send nobody tapped, so it only ever goes where the question already went.
    @Test func anotherPlaceIsNeverDue() {
        var retry = raised()
        retry.keyAccepted(key)
        let other = Provider(name: "cloud", endpoint: "https://cloud.invalid/v1", model: "m", requiresAPIKey: false)
        #expect(retry.takeDue(currentKey: key, currentPlace: other) == nil)
        #expect(retry.pending == nil, "consumed: switching back later must not re-ask either")
        #expect(retry.takeDue(currentKey: key, currentPlace: place) == nil)
    }

    @Test func theSamePlaceWithAnotherModelIsNeverDue() {
        var retry = raised()
        retry.keyAccepted(key)
        var edited = place
        edited.model = "another-model"
        #expect(retry.takeDue(currentKey: key, currentPlace: edited) == nil)
        #expect(retry.pending == nil)
    }

    /// An edited endpoint keeps the record's id and model; the server is still another one.
    @Test func theSamePlaceAtAnotherEndpointIsNeverDue() {
        for endpoint in ["https://127.0.0.1:9/v1", "http://127.0.0.2:9/v1", "http://127.0.0.1:10/v1"] {
            var retry = raised()
            retry.keyAccepted(key)
            var edited = place
            edited.endpoint = endpoint
            #expect(retry.takeDue(currentKey: key, currentPlace: edited) == nil, "\(endpoint)")
            #expect(retry.pending == nil, "consumed: putting the endpoint back later must not re-ask either")
            #expect(retry.takeDue(currentKey: key, currentPlace: place) == nil)
        }
    }

    /// The store's own rule for "one endpoint": case and a trailing slash are spelling, not another server.
    @Test func theSameEndpointRespelledIsStillDue() {
        var retry = raised()
        retry.keyAccepted(key)
        var respelled = place
        respelled.endpoint = " HTTP://127.0.0.1:9/V1/ "
        #expect(retry.takeDue(currentKey: key, currentPlace: respelled) == pending(thread: thread, question: question))
    }

    @Test func noPlaceAtAllIsNeverDue() {
        var retry = raised()
        retry.keyAccepted(key)
        #expect(retry.takeDue(currentKey: key, currentPlace: nil) == nil)
    }

    /// Without an accepted key nothing was going to be sent, so the offer keeps waiting as before.
    @Test func anotherPlaceWithNoAcceptedKeyKeepsTheOfferWaiting() {
        var retry = raised()
        let other = Provider(name: "cloud", endpoint: "https://cloud.invalid/v1", model: "m", requiresAPIKey: false)
        #expect(retry.takeDue(currentKey: key, currentPlace: other) == nil)
        #expect(retry.pending != nil)
    }

    // MARK: - The key (issue #67)

    @Test func aKeyAcceptedForThePendingOfferIsDue() {
        var retry = raised()
        retry.keyAccepted(key)
        #expect(retry.takeDue(currentKey: key, currentPlace: place) == pending(thread: thread, question: question))
    }

    @Test func retriesExactlyOnce() {
        var retry = raised()
        retry.keyAccepted(key)
        #expect(retry.takeDue(currentKey: key, currentPlace: place) != nil)
        #expect(retry.takeDue(currentKey: key, currentPlace: place) == nil, "a second sheet close must not re-ask")
        retry.keyAccepted(key)
        #expect(retry.takeDue(currentKey: key, currentPlace: place) == nil, "a later re-check of the same key is not a new offer")
    }

    /// Rejected, out-of-credit and unchecked keys are saved too; only `.valid`
    /// reaches `keyAccepted`, so returning without one leaves the offer waiting.
    @Test func anInvalidKeyDoesNotRetry() {
        var retry = raised()
        #expect(retry.takeDue(currentKey: "BSAtypo", currentPlace: place) == nil)
        #expect(retry.pending != nil, "the card is still showing; a later valid key may still answer it")
        retry.keyAccepted(key)
        #expect(retry.takeDue(currentKey: key, currentPlace: place) != nil)
    }

    /// `currentKey` is `AppSettings.groundingAPIKey`: nil when the key is empty
    /// OR search is off, so both cases land here.
    @Test func aKeyRemovedBeforeReturnDoesNotRetry() {
        var removed = raised()
        removed.keyAccepted(key)
        #expect(removed.takeDue(currentKey: nil, currentPlace: place) == nil)
        #expect(removed.pending == nil, "consumed: the accepted key is gone, so is the reason to re-ask")

        var turnedOff = raised()
        turnedOff.keyAccepted(key)
        #expect(turnedOff.takeDue(currentKey: nil, currentPlace: place) == nil)
    }

    @Test func aSwappedKeyDoesNotRetry() {
        var retry = raised()
        retry.keyAccepted(key)
        #expect(retry.takeDue(currentKey: "BSAsomethingelse", currentPlace: place) == nil)
        #expect(retry.pending == nil)
    }

    /// Settings trims what it hands a turn; a pasted trailing space must not read as a swap.
    @Test func whitespaceAroundTheAcceptedKeyIsNotASwap() {
        var retry = raised()
        retry.keyAccepted(" \(key) ")
        #expect(retry.takeDue(currentKey: key, currentPlace: place) != nil)
    }

    @Test func aDismissedOfferIsNotRetried() {
        var retry = raised()
        retry.offerSettled(inThread: thread)
        retry.keyAccepted(key)
        #expect(retry.takeDue(currentKey: key, currentPlace: place) == nil)
    }

    @Test func onlyTheNewestOfferIsKept() {
        var retry = raised()
        let later = UUID(), otherThread = UUID()
        retry.offerRaised(pending(thread: otherThread, question: later))
        // Settling the OLD thread must not touch the newer offer.
        retry.offerSettled(inThread: thread)
        retry.keyAccepted(key)
        #expect(retry.takeDue(currentKey: key, currentPlace: place) == pending(thread: otherThread, question: later))
    }

    @Test func aKeyAcceptedWithNoOfferPendingIsIgnored() {
        var retry = SearchKeyRetry()
        retry.keyAccepted(key)
        retry.offerRaised(pending(thread: thread, question: question))
        #expect(retry.takeDue(currentKey: key, currentPlace: place) == nil, "a key from before the offer did not answer it")
    }

    // MARK: - The Settings visit (1.2.1 audit F-1)

    /// A close acts on a key only when the visit changed it; "a key is stored" is not a reason.
    @Test func aVisitThatLeavesTheKeyAloneIsNotAChange() {
        var visit = SearchKeyVisit()
        visit.opened(savedKey: key)
        let closed1 = visit.closed(savedKey: key)
        #expect(!closed1)
        visit.opened(savedKey: nil)
        let closed2 = visit.closed(savedKey: nil)
        #expect(!closed2)
    }

    @Test func aKeyAddedReplacedOrRemovedInTheVisitIsAChange() {
        var visit = SearchKeyVisit()
        visit.opened(savedKey: nil)
        let closed3 = visit.closed(savedKey: key)
        #expect(closed3, "added")
        visit.opened(savedKey: key)
        let closed4 = visit.closed(savedKey: "BSAanotherkey12345")
        #expect(closed4, "replaced")
        visit.opened(savedKey: key)
        let closed5 = visit.closed(savedKey: nil)
        #expect(closed5, "removed")
    }

    /// A second close with no open between them must not act on the same key again.
    @Test func aCloseWithNoOpenBeforeItComparesWithTheLastClose() {
        var visit = SearchKeyVisit()
        visit.opened(savedKey: nil)
        let closed6 = visit.closed(savedKey: key)
        #expect(closed6)
        let closed7 = visit.closed(savedKey: key)
        #expect(!closed7)
    }
}
