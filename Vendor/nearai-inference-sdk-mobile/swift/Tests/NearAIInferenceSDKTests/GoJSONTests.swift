import Foundation
import Synchronization
import Testing

@testable import NearAIInferenceSDK

@Suite struct GoJSONTests {
    private func roundTrip(_ s: String) -> String? { GoJSON.parse(Array(s.utf8)).map { text(GoJSON.encode($0)) } }
    private func same(_ a: String?, _ b: String) -> Bool { a.map { sameBytes($0, b) } ?? false }

    @Test func writesWhatGoWrites() {
        #expect(same(roundTrip(#" { "b" : 1e5, "a":-0 , "😀":{}, "é":[ ], "A":1.0 } "#), #"{"A":1.0,"a":-0,"b":1e5,"é":[],"😀":{}}"#))
        #expect(same(roundTrip("\"<>&\u{2028}\u{2029}\\\"\\\\\\/\\b\\f\\n\\r\\t\\u0001\u{7f}\""), "\"\\u003c\\u003e\\u0026\\u2028\\u2029\\\"\\\\/\\b\\f\\n\\r\\t\\u0001\u{7f}\""))
        #expect(same(roundTrip(#"{"k":1,"k":2}"#), #"{"k":2}"#))
        #expect(same(roundTrip("[true,false,null]"), "[true,false,null]"))
        #expect(same(roundTrip("{\"😀\":2,\"\u{E000}\":1}"), "{\"\u{E000}\":1,\"😀\":2}"))
    }

    @Test func surrogateEscapesFollowGo() {
        #expect(same(roundTrip("\"\\ud83d\\ude00\""), "\"😀\""))
        #expect(same(roundTrip("\"\\ud83d\""), "\"\u{FFFD}\""))
        #expect(same(roundTrip("\"\\ud83d\\u0041\""), "\"\u{FFFD}A\""))
        #expect(same(roundTrip("\"\\ude00\""), "\"\u{FFFD}\""))
        #expect(same(roundTrip("\"\\ud83d\\ud83d\""), "\"\u{FFFD}\u{FFFD}\""))
        #expect(roundTrip("\"\\ud83d\\uZZZZ\"") == nil)
    }

    @Test func refusesWhatGoRefuses() {
        for bad in [
            "", " ", "{", "}", "[1,]", "{\"a\":1,}", "{a:1}", "{'a':1}", "01", "-", "1.", ".5", "1e", "+1", "0x1", "NaN", "Infinity",
            "tru", "nul", "True", "\"a", "\"\u{1}\"", "\"\\x\"", "\"\\u12\"", "{} {}", "{}x", "[1 2]", "{\"a\" 1}", "\u{FEFF}{}", "/**/{}",
            "{\"a\":1}\u{0}", "1 2", "--1", "1e+", "\"\t\"",
        ] {
            #expect(GoJSON.parse(Array(bad.utf8)) == nil, "\(bad)")
        }
        for good in ["0", "-0", "1.5e-3", "1E+2", "\"\"", " \t\r\n{} \n", "[[[]]]", "\"\u{7f}\""] {
            #expect(GoJSON.parse(Array(good.utf8)) != nil, "\(good)")
        }
    }

    @Test func invalidUtf8IsRefusedUnlessCoercedAsGoCoercesIt() {
        let quote = UInt8(ascii: "\"")
        let bad: [UInt8] = [quote, 0xe2, 0x82, UInt8(ascii: "x"), 0xff, quote]
        #expect(GoJSON.parse(bad) == nil)
        #expect(GoJSON.parse(bad, coerceInvalidUTF8: true) == .string("\u{FFFD}\u{FFFD}x\u{FFFD}"))
        let sequences: [[UInt8]] = [
            [0xc0, 0x80],
            [0xed, 0xa0, 0x80],
            [0xf4, 0x90, 0x80, 0x80],
            [0x80],
            [0xe2, 0x82],
        ]
        for sequence in sequences {
            #expect(!Utf8.isValid(sequence))
            #expect(GoJSON.parse([quote] + sequence + [quote]) == nil)
        }
        #expect(Utf8.isValid(Array("é€😀".utf8)))
        #expect(GoJSON.parse([0xff], coerceInvalidUTF8: true) == nil)
    }

    @Test func nestingIsBounded() {
        let deepest = String(repeating: "[", count: GoJSON.maxDepth) + String(repeating: "]", count: GoJSON.maxDepth)
        #expect(GoJSON.parse(Array(deepest.utf8)) != nil)
        #expect(GoJSON.parse(Array("[\(deepest)]".utf8)) == nil)
        let objects = String(repeating: "{\"a\":", count: GoJSON.maxDepth + 1) + "1" + String(repeating: "}", count: GoJSON.maxDepth + 1)
        #expect(GoJSON.parse(Array(objects.utf8)) == nil)
        #expect(GoJSON.parse([UInt8](repeating: UInt8(ascii: "["), count: 100_000)) == nil)
    }

    static func onASmallStack<T: Sendable>(_ stackBytes: Int, _ body: @escaping @Sendable () -> T) -> T {
        let result = Mutex<T?>(nil)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            let value = body()
            result.withLock { $0 = value }
            done.signal()
        }
        thread.stackSize = stackBytes
        thread.start()
        done.wait()
        return result.withLock { $0! }
    }

    @Test func theDeepestDocumentIsReadAndWrittenOnASmallStack() {
        let arrays = String(repeating: "[", count: GoJSON.maxDepth) + String(repeating: "]", count: GoJSON.maxDepth)
        let objects = String(repeating: "{\"a\":", count: GoJSON.maxDepth - 1) + "[1,\"x\"]" + String(repeating: "}", count: GoJSON.maxDepth - 1)
        let mixed = String(repeating: "[{\"k\":", count: GoJSON.maxDepth / 2) + "null" + String(repeating: "}]", count: GoJSON.maxDepth / 2)
        for document in [arrays, objects, mixed] {
            let written = Self.onASmallStack(256 * 1024) { () -> String? in
                guard let value = GoJSON.parse(Array(document.utf8)) else { return nil }
                let members = document.hasPrefix("[") ? GoJSON.rawElements(Array(document.utf8))?.count : GoJSON.rawMembers(Array(document.utf8))?.count
                guard members == 1 else { return "raw walk: \(String(describing: members))" }
                guard let kept = GoJSON.read(Array(document.utf8)), GoJSON.encode(kept.value) == Array(document.utf8) else { return "read in place" }
                return String(decoding: GoJSON.encode(value), as: UTF8.self)
            }
            #expect(written == document)
        }
        #expect(Self.onASmallStack(256 * 1024) { GoJSON.parse(Array("[\(arrays)]".utf8)) == nil })
        #expect(Self.onASmallStack(256 * 1024) { GoJSON.read(Array("[\(arrays)]".utf8)) == nil })
        #expect(Self.onASmallStack(256 * 1024) { GoJSON.parse([UInt8](repeating: UInt8(ascii: "["), count: 1_000_000)) == nil })
    }

    @Test func aContainerStillHeldElsewhereKeepsItsContentsWhenItsParentIsFreed() throws {
        let document = Array("{\"a\":[{\"b\":[1,2]},[3]],\"c\":{\"d\":[4]}}".utf8)
        var kept: (JSONArray, JSONObject)?
        do {
            let value = try #require(GoJSON.parse(document))
            let object = try #require(value.objectOrNil)
            kept = (try #require(object["a"]?.arrayOrNil), try #require(object["c"]?.objectOrNil))
        }
        #expect(text(GoJSON.encode(.array(kept!.0))) == "[{\"b\":[1,2]},[3]]")
        #expect(text(GoJSON.encode(.object(kept!.1))) == "{\"d\":[4]}")
    }

    private func everyValue(_ raw: RawJSON) -> [RawJSON] { [raw] + ((raw.members()?.map(\.value) ?? raw.elements()) ?? []).flatMap(everyValue) }

    @Test func aValueReadInPlaceIsWhatItsOwnBytesRead() throws {
        let text = #" { "a" : [ 1 , -0.5e+3 , [ ] , { } , "x\u0041\ud83d\ude00\ud800" , true , false , null ] ,"":{"k":[[{"d":"\"}]"}]],"k":0},"a": "last" , "é":[{},[]] } "#
        let invalid: [UInt8] = Array("[\"".utf8) + [0xff, 0xe2] + Array("\", 7]".utf8)
        for bytes in [Array(text.utf8), invalid, Array("7".utf8), Array("\"s\"".utf8)] {
            let whole = try #require(GoJSON.read(bytes))
            #expect(whole.value == GoJSON.parse(bytes, coerceInvalidUTF8: true))
            for value in everyValue(whole) {
                let own = Array(value.bytes)
                let note = Comment(rawValue: String(decoding: own, as: UTF8.self))
                let parsed = try #require(GoJSON.parse(own, coerceInvalidUTF8: true), note)
                #expect(value.value == parsed, note)
                var number: String?, flag: Bool?
                if case .number(let text) = parsed { number = text }
                if case .bool(let value) = parsed { flag = value }
                #expect(value.string == parsed.stringOrNil && value.number == number && value.bool == flag && value.isNull == parsed.isNull, note)
                #expect((value.members() != nil) == (parsed.objectOrNil != nil) && (value.elements() != nil) == (parsed.arrayOrNil != nil), note)
                #expect(GoJSON.rawMembers(own)?.map { [Array($0.name.utf8), Array($0.value)] } == value.members()?.map { [Array($0.name.utf8), Array($0.value.bytes)] }, note)
                #expect(GoJSON.rawElements(own)?.map { Array($0) } == value.elements()?.map { Array($0.bytes) }, note)
            }
        }
        #expect(GoJSON.read(Array(text.utf8))?.members()?.map(\.name) == ["a", "", "a", "é"])
    }

    @Test func readRefusesWhatParseRefuses() {
        for bad in [
            "", " ", "{", "[1,]", "{\"a\":1,}", "{\"a\"}", "{\"a\":1 \"b\":2}", "01", "1.", "tru", "\"a", "\"\\x\"", "\"\t\"", "{} {}", "{}x", "[1 2]", "1 2", "}", ",",
        ] {
            #expect(GoJSON.read(Array(bad.utf8)) == nil, "\(bad)")
        }
        #expect(GoJSON.read([0xff]) == nil)
        let deepest = String(repeating: "[", count: GoJSON.maxDepth) + String(repeating: "]", count: GoJSON.maxDepth)
        #expect(GoJSON.read(Array(deepest.utf8)) != nil)
        #expect(GoJSON.read(Array("[\(deepest)]".utf8)) == nil)
        #expect(GoJSON.read([UInt8](repeating: UInt8(ascii: "["), count: 100_000)) == nil)
    }

    @Test func goSpaceIsUnicodeWhiteSpace() {
        #expect(Utf8.isBlank(Array(" \t\r\n\u{b}\u{c}\u{85}\u{a0}\u{1680}\u{2000}\u{200a}\u{2028}\u{2029}\u{202f}\u{205f}\u{3000}".utf8)))
        #expect(Utf8.isBlank([]))
        for notSpace in ["x", "\u{200b}", "\u{0}", "\u{1f}", "\u{feff}", "\u{180e}"] { #expect(!Utf8.isBlank(Array(notSpace.utf8)), "\(notSpace)") }
        #expect(!Utf8.isBlank([0x20, 0xff]))
        #expect(sameBytes(Utf8.trimGoSpace("\u{a0} a b\u{2028}\n"), "a b"))
    }

    @Test func canonicallyEquivalentTextIsNotEqual() throws {
        let precomposed = "\u{e9}"
        let decomposed = "e\u{301}"
        #expect(precomposed == decomposed)
        #expect(!sameBytes(precomposed, decomposed))
        let object = try #require(GoJSON.parseObject(Array("{\"\(precomposed)\":1,\"\(decomposed)\":2}".utf8)))
        #expect(object.fields.count == 2)
        #expect(object[precomposed] == .number("1"))
        #expect(object[decomposed] == .number("2"))
        #expect(sameBytes(text(GoJSON.encode(.object(object))), "{\"\(decomposed)\":2,\"\(precomposed)\":1}"))
        #expect(JSONValue.string(precomposed) != JSONValue.string(decomposed))
        #expect(SigningIdentity(signingAlgorithm: .ed25519, signingAddress: precomposed) != SigningIdentity(signingAlgorithm: .ed25519, signingAddress: decomposed))
    }
}
