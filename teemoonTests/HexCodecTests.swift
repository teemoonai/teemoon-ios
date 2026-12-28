//
//  HexCodecTests.swift
//  teemoonTests
//
//  protects: round 2 (2026-12-23): the trust verdict read during every chat redraw encoded nonces with one
//  String(format:) per byte (about 12 ms of a send's 58 ms hitch). The faster codec must give exactly the old output,
//  since the nonce echo, the gateway's key binding and the E2EE wire all compare these strings.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Hex codec: same output, no formatter")
struct HexCodecTests {
    private static func oldHex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    @Test func everyByteEncodesAsBefore() {
        let all = Data((0...255).map { UInt8($0) })
        #expect(all.hexString == Self.oldHex(all))
        #expect(Data().hexString == "")
        var seed: UInt64 = 221
        for length in [1, 31, 32, 33, 64, 1000] {
            let bytes = (0..<length).map { _ -> UInt8 in
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return UInt8(truncatingIfNeeded: seed >> 33)
            }
            #expect(Data(bytes).hexString == Self.oldHex(Data(bytes)))
        }
    }

    @Test func decodingAcceptsAndRefusesWhatItDidBefore() {
        let cases = ["", "00", "ff", "FF", "aB", "0123456789abcdefABCDEF", "abc", "f", "+f", "-0", "-1", " a", "a ",
                     "zz", "0g", "é1", "0x12", "12\n", String(repeating: "ab", count: 500), "Ａ1"]
        for hex in cases {
            let new = try? Data(hexString: hex)
            let old = try? Data.slowHex(hex)
            #expect(new == old, "\(hex.debugDescription): \(String(describing: new)) vs \(String(describing: old))")
        }
        let all = Data((0...255).map { UInt8($0) })
        #expect((try? Data(hexString: all.hexString)) == all)
        #expect((try? Data(hexString: all.hexString.uppercased())) == all)
    }

    /// Red before the fix: the encoder called String(format:) once per byte.
    @Test func theEncoderUsesNoFormatter() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoon/Confidential/Data+Hex.swift")
        let code = try String(contentsOf: file, encoding: .utf8)
        #expect(!code.contains("String(format"), "Data.hexString formats each byte")
    }
}
