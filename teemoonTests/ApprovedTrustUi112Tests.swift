//
//  ApprovedTrustUi112Tests.swift
//  teemoonTests
//
//  1.1.2 trust UI final wording, byte for byte android ApprovedTrustUi112Test (approved: the maintainer 2026-11-27, typed in
//  the android session, "go on the strings, orange for both"). A change here is a new go. The 2A expert strings
//  (near.ai's checks, who can read your message, details) are not shown: the expert rung keeps 1.1.1's layout.
//

import Testing
@testable import teemoon

struct ApprovedTrustUi112Tests {
    @Test func everydayPointer() {
        #expect(EverydayPointerCopy.title == "what runs inside the enclave")
        #expect(EverydayPointerCopy.detail == "the running code and teemoon's reviews of it are in expert view. they don't change who holds the key.")
    }

    /// The sealed step with no key and nothing in flight, byte for byte android TrustChain.kt:80-81 (android 095bfccd).
    /// Final wording: the maintainer, typed in ios 2026-11-27: "Yes, use Android's words" (android TrustChain.kt:80-81).
    @Test func sealedStepKeyUnavailable() {
        #expect(KeyCustodyCopy.lockFailed == "couldn't lock this chat")
        #expect(KeyCustodyCopy.keyUnavailable(model: "glm-5.2") == "glm-5.2's key wasn't available, so nothing was sealed to it.")
    }

    @Test func incidentNotice() {
        #expect(IncidentNoticeCopy.title(dates: "6–8 november") == "near.ai incident, 6–8 november")
        #expect(IncidentNoticeCopy.titleOpen(since: "6 november") == "near.ai incident, since 6 november")
        #expect(IncidentNoticeCopy.expertSection == "incidents")
        #expect(IncidentNoticeCopy.showAffected == "show chats that may have been exposed")
    }

    @Test func exposureFilter() {
        #expect(ExposureFilterCopy.allChats == "all")
        #expect(ExposureFilterCopy.deleteThese == "delete these chats")
        #expect(ExposureFilterCopy.deleteTitle(1) == "delete 1 chat?")
        #expect(ExposureFilterCopy.deleteTitle(3) == "delete 3 chats?")
        #expect(ExposureFilterCopy.deleteMessage(1) == "this chat is removed from this phone. it can't be undone. this doesn't delete any copy near.ai kept.")
        #expect(ExposureFilterCopy.deleteMessage(3) == "these 3 chats are removed from this phone. it can't be undone. this doesn't delete any copy near.ai kept.")
        #expect(ExposureFilterCopy.cancel == "cancel")
        #expect(ExposureFilterCopy.delete == "delete")
    }

    @Test func openIncidentExposure() {
        #expect(IncidentExposureCopy.openQualifier(from: "6 november") == "encrypted near.ai messages sent since the incident began on 6 november. it isn't over, so new near.ai messages may be seen too. teemoon can't tell which unencrypted near.ai messages were sent, so other chats may also have been seen.")
        #expect(IncidentExposureCopy.openDivider(from: "6 november") == "messages above may have been seen during the near.ai incident that began 6 november and isn't over")
        #expect(IncidentExposureCopy.openEmptyState(from: "6 november") == "no encrypted near.ai messages since 6 november, when the incident began. that doesn't mean nothing else was seen.")
    }
}
