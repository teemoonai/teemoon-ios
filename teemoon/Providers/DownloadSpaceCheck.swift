//
//  DownloadSpaceCheck.swift
//  teemoon
//
//  Free disk a local model download needs before it starts: the bytes still
//  to come plus 500 MB. See DownloadSpaceCheckTests.
//

import Foundation

enum DownloadSpaceCheck {

    static let headroomBytes: Int64 = 500 * 1024 * 1024

    /// Binary GB, the same unit `LocalModel.sizeLabel` shows.
    private static let bytesPerGB: Double = 1024 * 1024 * 1024

    static func requiredBytes(totalBytes: Int64, receivedBytes: Int64) -> Int64 {
        max(0, totalBytes - max(0, receivedBytes)) + headroomBytes
    }

    /// nil when the download fits. Do not block when free space is unreadable.
    static func shortfallMessage(totalBytes: Int64, receivedBytes: Int64,
                                 availableBytes: Int64?) -> String? {
        guard let availableBytes else { return nil }
        let required = requiredBytes(totalBytes: totalBytes, receivedBytes: receivedBytes)
        guard availableBytes < required else { return nil }
        return message(requiredBytes: required, availableBytes: availableBytes)
    }

    /// Final wording (the maintainer 2026-12-16): change only with his go. See DownloadSpaceCheckTests.
    static func message(requiredBytes: Int64, availableBytes: Int64) -> String {
        "not enough free space. this download needs about \(gb(requiredBytes)) gb free "
            + "and the phone has \(gb(availableBytes)) gb free. "
            + "free up some space, then tap download again."
    }

    private static func gb(_ bytes: Int64) -> String {
        String(format: "%.1f", Double(max(0, bytes)) / bytesPerGB)
    }

    private static let receivedKey = "NSURLSessionResumeBytesReceived"

    /// Bytes an interrupted download already has, from its resume data. 0 when
    /// unreadable, which asks for the whole file — never less than is needed.
    static func receivedBytes(resumeData: Data?) -> Int64 {
        guard let resumeData, !resumeData.isEmpty else { return 0 }
        if let plist = try? PropertyListSerialization.propertyList(from: resumeData, format: nil),
           let dict = plist as? [String: Any],
           let number = dict[receivedKey] as? NSNumber {
            return number.int64Value
        }
        let allowed: [AnyClass] = [NSDictionary.self, NSArray.self, NSString.self,
                                   NSNumber.self, NSData.self, NSDate.self, NSURL.self]
        if let archived = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: allowed, from: resumeData),
           let dict = archived as? NSDictionary,
           let number = dict[receivedKey] as? NSNumber {
            return number.int64Value
        }
        return 0
    }
}
