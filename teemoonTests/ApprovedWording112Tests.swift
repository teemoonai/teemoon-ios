import Testing
@testable import teemoon

/// 1.1.2 final wording, typed in ios by the maintainer 2026-11-26 ("Go, all five"; card "A").
@Suite("1.1.2 approved wording")
struct ApprovedWording112Tests {
    @Test func trustStrings() {
        #expect(KeyCustodyCopy.listedSentence(.checked) == "teemoon checked the hardware and key of each enclave near.ai listed.")
        #expect(KeyCustodyCopy.listedTail(.checked) == "teemoon checked the hardware and key of each one near.ai listed.")
        #expect(ListedEnclaveReason.enclaveFailed == "an enclave near.ai lists for this model failed verification.")
        #expect(AuditedSealText.compromisable
                == "sealed to the model's hardware on the way in. teemoon's AI-assisted fable miniaudit found code inside that could expose it \u{2014} see below.")
        #expect(TrustScopeText.actionLogNotBound
                == "near.ai gave no signed record of what runs on this enclave, so the list below is what near.ai reports, not proven.")
    }

    @Test func backgroundCardIsA() {
        #expect("\(BackgroundReplyPolicy.Wording.title)" == "finishing a reply")
        #expect("\(BackgroundReplyPolicy.Wording.subtitle)" == "you can switch apps")
    }
}

/// The maintainer, typed in ios 2026-11-26 ("Go, A and B"; exposure "Go, dates from incident").
@Suite("1.1.2 approved wording: enclave lines and exposure")
@MainActor struct ApprovedWording112EnclaveTests {
    @Test func enclaveLines() {
        #expect(ReadEnclaveReason.notListed == "this enclave isn't on near.ai's list for this model, so teemoon won't send to it.")
        #expect(TrustScopeText.bootRecordMissingBanner
                == "near.ai didn't send this enclave's boot record, so teemoon can't check how it started. nothing is sent.")
        #expect(ConfidentialSession.readScopeReason(TrustScope(binding: .bound, boot: .absent)) == TrustScopeText.bootRecordMissingBanner)
        #expect(ConfidentialSession.readScopeReason(TrustScope(binding: .bound, boot: .mismatch(.rtmr3))) == TrustScopeText.bootLogBanner,
                "a real mismatch keeps its own line")
    }

    @Test func exposureCopy() {
        let d = "6\u{2013}8 november"
        #expect(IncidentExposureCopy.filterLabel == "may have been exposed")
        #expect(IncidentExposureCopy.badge == "may have been exposed")
        #expect(IncidentExposureCopy.qualifier(dates: d) == "encrypted near.ai messages sent during the 6\u{2013}8 november incident. teemoon can't tell which unencrypted near.ai messages were sent then, so other chats may also have been seen.")
        #expect(IncidentExposureCopy.divider(dates: d) == "messages above may have been seen during the 6\u{2013}8 november near.ai incident", "reworded 2026-11-26: attacker-neutral")
        #expect(IncidentExposureCopy.dividerLink == "what happened")
        #expect(IncidentExposureCopy.emptyState(dates: "6\u{2013}8 nov") == "teemoon found no encrypted near.ai messages from 6\u{2013}8 nov. that doesn't mean nothing else was seen.", "reworded 2026-11-28 (audit LOW); short months, android 22ce016f")
        #expect(IncidentExposureCopy.modelScopeOnly == "this incident affected one near.ai model. teemoon doesn't record which model each message used, so it can't mark chats.")
        #expect(IncidentExposureCopy.unreadableRecord == "teemoon couldn't read this incident's details. see near.ai's incident page.")
    }

    @Test func datesComeFromTheIncidentWindow() {
        typealias W = AuditIndex.Incident.Window
        #expect(IncidentExposureCopy.dates(W(from: "2026-11-06", to: "2026-11-08")) == "6\u{2013}8 november")
        #expect(IncidentExposureCopy.dates(W(from: "2026-11-06", to: "2026-11-06")) == "6 november")
        #expect(IncidentExposureCopy.dates(W(from: "2026-11-30", to: "2026-12-02")) == "30 november\u{2013}2 december")
        #expect(IncidentExposureCopy.dates(W(from: "2026-11-06T03:00:00Z", to: "2026-11-08T21:00:00Z")) == "6\u{2013}8 november")
    }
}

/// Open incidents (window.to null): the maintainer, typed in ios 2026-11-26 ("Go"). Lifts the open-incident hold.
@Suite("1.1.2 approved wording: open incident")
struct ApprovedWording112OpenIncidentTests {
    typealias W = AuditIndex.Incident.Window
    @Test func openIncidentCopy() {
        let w = AuditIndex.Incident(status: "open", summary: nil, scope: [], window: W(from: "2026-11-06", to: nil), sources: nil)
        #expect(IncidentExposureCopy.qualifier(w) == "encrypted near.ai messages sent since the incident began on 6 november. it isn't over, so new near.ai messages may be seen too. teemoon can't tell which unencrypted near.ai messages were sent, so other chats may also have been seen.")
        #expect(IncidentExposureCopy.divider(w) == "messages above may have been seen during the near.ai incident that began 6 november and isn't over")
        #expect(IncidentExposureCopy.emptyState(w) == "no encrypted near.ai messages since 6 november, when the incident began. that doesn't mean nothing else was seen.")
    }

    @Test func aClosedIncidentKeepsItsDatedWording() {
        let w = AuditIndex.Incident(status: "closed", summary: nil, scope: [], window: W(from: "2026-11-06", to: "2026-11-08"), sources: nil)
        #expect(IncidentExposureCopy.qualifier(w) == IncidentExposureCopy.qualifier(dates: "6\u{2013}8 november"))
        #expect(IncidentExposureCopy.divider(w) == IncidentExposureCopy.divider(dates: "6\u{2013}8 november"))
        #expect(IncidentExposureCopy.emptyState(w) == "teemoon found no encrypted near.ai messages from 6\u{2013}8 nov. that doesn't mean nothing else was seen.")
    }
}
