//
//  DownloadSpaceCheckTests.swift
//  teemoonTests
//
//  #68: a local model download needs the bytes still to come plus 500 MB
//  free before it starts. Equal is enough; one byte short is not. A resumed
//  download counts only what it has left.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Download free-space check")
struct DownloadSpaceCheckTests {

    private let mib: Int64 = 1024 * 1024

    @Test func requiredIsRemainingPlus500MB() {
        #expect(DownloadSpaceCheck.headroomBytes == 500 * mib)
        #expect(DownloadSpaceCheck.requiredBytes(totalBytes: 2_468 * mib, receivedBytes: 0)
                == 2_968 * mib)
    }

    @Test func exactlyEnoughIsAllowedAndOneByteShortIsBlocked() {
        let total = 2_468 * mib
        let required = total + 500 * mib
        #expect(DownloadSpaceCheck.shortfallMessage(totalBytes: total, receivedBytes: 0,
                                                    availableBytes: required) == nil)
        #expect(DownloadSpaceCheck.shortfallMessage(totalBytes: total, receivedBytes: 0,
                                                    availableBytes: required - 1) != nil)
        #expect(DownloadSpaceCheck.shortfallMessage(totalBytes: total, receivedBytes: 0,
                                                    availableBytes: required + 1) == nil)
    }

    @Test func aResumedDownloadCountsOnlyTheRemainingBytes() {
        let total = 2_468 * mib
        let received = 2_000 * mib
        #expect(DownloadSpaceCheck.requiredBytes(totalBytes: total, receivedBytes: received)
                == 968 * mib)
        // Enough for the rest, nowhere near enough for the whole file.
        #expect(DownloadSpaceCheck.shortfallMessage(totalBytes: total, receivedBytes: received,
                                                    availableBytes: 968 * mib) == nil)
        #expect(DownloadSpaceCheck.shortfallMessage(totalBytes: total, receivedBytes: received,
                                                    availableBytes: 968 * mib - 1) != nil)
    }

    @Test func receivedBeyondTotalNeverGoesNegative() {
        #expect(DownloadSpaceCheck.requiredBytes(totalBytes: 10 * mib, receivedBytes: 20 * mib)
                == 500 * mib)
        #expect(DownloadSpaceCheck.requiredBytes(totalBytes: 10 * mib, receivedBytes: -5)
                == 510 * mib)
    }

    /// The figure could not be read: do not block on a number we do not have,
    /// the way `LocalMemory.check` treats a silent API.
    @Test func unreadableFreeSpaceDoesNotBlock() {
        #expect(DownloadSpaceCheck.shortfallMessage(totalBytes: 2_468 * mib, receivedBytes: 0,
                                                    availableBytes: nil) == nil)
    }

    /// Final wording (the maintainer 2026-12-16).
    @Test func theMessageFillsInBothFiguresToOneDecimal() {
        let gib = 1024 * mib
        let message = DownloadSpaceCheck.message(requiredBytes: 2_968 * mib, availableBytes: gib + gib / 2)
        #expect(message == "not enough free space. this download needs about 2.9 gb free and the phone has 1.5 gb free. free up some space, then tap download again.")
        #expect(DownloadSpaceCheck.message(requiredBytes: 3 * gib, availableBytes: gib)
                == "not enough free space. this download needs about 3.0 gb free and the phone has 1.0 gb free. free up some space, then tap download again.")
    }

    // MARK: Resume data → bytes already on disk

    @Test func receivedBytesAreReadFromPlainResumeData() throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["NSURLSessionResumeBytesReceived": 123_456_789,
                               "NSURLSessionDownloadURL": "https://example.com/x"],
            format: .binary, options: 0)
        #expect(DownloadSpaceCheck.receivedBytes(resumeData: data) == 123_456_789)
    }

    @Test func receivedBytesAreReadFromKeyedArchiveResumeData() throws {
        let dict: NSDictionary = ["NSURLSessionResumeBytesReceived": NSNumber(value: 987_654_321),
                                  "NSURLSessionDownloadURL": "https://example.com/x"]
        let data = try NSKeyedArchiver.archivedData(withRootObject: dict, requiringSecureCoding: true)
        #expect(DownloadSpaceCheck.receivedBytes(resumeData: data) == 987_654_321)
    }

    @Test func missingOrUnreadableResumeDataCountsAsNothingReceived() {
        #expect(DownloadSpaceCheck.receivedBytes(resumeData: nil) == 0)
        #expect(DownloadSpaceCheck.receivedBytes(resumeData: Data([1, 2, 3])) == 0)
    }
}
