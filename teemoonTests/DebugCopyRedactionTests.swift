//
//  DebugCopyRedactionTests.swift
//  teemoonTests
//
//  Regression pins for the debug card's COPY path: "Copy Debug Info" used to
//  put the live `Authorization` header on the system pasteboard in every
//  shipping build (redaction was gated to `--uitesting`, i.e. off for real
//  users), and the card that hosts the menu appears on ANY provider error.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Debug copy redaction")
@MainActor
struct DebugCopyRedactionTests {

    /// A key shaped like the real thing — long, with a distinctive tail so a
    /// leak of "just the end" is still caught by the whole-string assertion.
    // Unmistakably fake (audit rule 1.5): a plausible-looking hex literal here
    // would trip every secret scanner pointed at the public repo.
    static let liveKey = "sk-or-v1-fake00000000000000000000000000000000000000000000000000000-1f18"

    private var headers: [String: String] {
        [
            "Authorization": "Bearer \(Self.liveKey)",
            "X-Api-Key": Self.liveKey,
            "x-subscription-token": Self.liveKey,
            "Content-Type": "application/json",
            "User-Agent": "teemoon/1.0"
        ]
    }

    // MARK: - The header block

    @Test func headerBlock_dropsEveryCredential_keepsEverythingElse() {
        let block = DebugHeaderRedaction.copyHeaderBlock(headers)

        #expect(!block.contains(Self.liveKey))
        // Not even a long prefix of it — a "first 20 chars" style redaction
        // would still hand over most of a key.
        #expect(!block.contains(Self.liveKey.prefix(16)))

        // Non-secret headers survive verbatim: a redacted dump has to stay a
        // useful bug report.
        #expect(block.contains("Content-Type: application/json"))
        #expect(block.contains("User-Agent: teemoon/1.0"))

        // Shape kept, so the reporter can still match it against their panel.
        #expect(block.contains("Bearer ••••…1f18"))
        #expect(block.contains("X-Api-Key: ••••…1f18"))
        #expect(block.contains("x-subscription-token: ••••…1f18"))
    }

    @Test func headerNameMatching_isCaseInsensitive() {
        for name in ["AUTHORIZATION", "authorization", "Authorization"] {
            let out = DebugHeaderRedaction.copyValue("Bearer \(Self.liveKey)", for: name)
            #expect(!out.contains(Self.liveKey), "leaked under header name \(name)")
        }
    }

    @Test func nonSecretHeader_passesThroughUntouched() {
        #expect(DebugHeaderRedaction.copyValue("application/json", for: "Content-Type")
                == "application/json")
    }

    @Test func shortSecret_isMaskedWhole() {
        // Too short for a 4-char tail to be a hint rather than the secret.
        #expect(DebugHeaderRedaction.copyValue("Bearer abc", for: "Authorization") == "Bearer ••••")
        #expect(DebugHeaderRedaction.copyValue("abc", for: "X-Api-Key") == "••••")
        // A first word that is no known scheme may be part of the secret: masked with it, as on screen.
        #expect(DebugHeaderRedaction.copyValue("hunter2 0123456789abcdef", for: "Authorization") == "••••…cdef")
        #expect(!DebugHeaderRedaction.value("hunter2 0123456789abcdef", for: "Authorization").contains("hunter2"))
    }

    @Test func schemelessSecret_keepsNoScheme() {
        #expect(DebugHeaderRedaction.copyValue(Self.liveKey, for: "api-key") == "••••…1f18")
    }

    // MARK: - On screen

    /// protects: a screenshot, a recording or a selection of the last-request card never holds a usable key. The key
    /// page's own mask: the first six and the last four, and a short value not at all.
    @Test func onScreenAKeyIsShortenedInEveryBuild() {
        #expect(DebugHeaderRedaction.headerBlock(headers) == """
            Authorization: Bearer sk-or-…1f18
            Content-Type: application/json
            User-Agent: teemoon/1.0
            X-Api-Key: sk-or-…1f18
            x-subscription-token: sk-or-…1f18
            """)
        #expect(DebugHeaderRedaction.value("Bearer abc123", for: "Authorization") == "Bearer ••••••")
        #expect(DebugHeaderRedaction.value("abc123", for: "x-api-key") == "••••••")
        #expect(DebugHeaderRedaction.value("hunter2 and more words here", for: "x-api-key") == "hunter…here",
                "the first word is kept only when it is a scheme")
        for name in ["X-My-Key", "Proxy-Authorization", "x-goog-api-key", "X-Auth-Token", "Cookie"] {
            #expect(DebugHeaderRedaction.value(Self.liveKey, for: name) == "sk-or-…1f18", "\(name)")
        }
    }

    @Test func onScreenEverythingElseIsAsSent() {
        for (name, value) in [("X-Client-Pub-Key", Self.liveKey), ("X-Model-Pub-Key", Self.liveKey), ("X-Signing-Algo", "ecdsa"),
                              ("anthropic-version", "2023-06-01"), ("x-session-affinity", "7C1B2E1A-0000-0000-0000-000000000000")] {
            #expect(DebugHeaderRedaction.value(value, for: name) == value, "\(name)")
        }
    }

    // MARK: - The URL

    @Test func urlQueryCredentials_areRedacted_othersSurvive() {
        let url = "https://api.example.com/v1/chat?model=glm-5.2&api_key=QQQQWWWWEEEERRRRTTTT&stream=true"
        let out = DebugHeaderRedaction.copyURLString(url)

        #expect(!out.contains("QQQQWWWWEEEERRRRTTTT"))
        #expect(out.contains("api_key=••••…TTTT"))
        #expect(out.contains("model=glm-5.2"))
        #expect(out.contains("stream=true"))
        #expect(out.hasPrefix("https://api.example.com/v1/chat?"))
    }

    @Test func urlWithoutSecrets_isByteIdentical() {
        let plain = "https://cloud-api.near.ai/v1/chat/completions"
        #expect(DebugHeaderRedaction.copyURLString(plain) == plain)
        let withQuery = "https://api.example.com/search?q=hello&count=10"
        #expect(DebugHeaderRedaction.copyURLString(withQuery) == withQuery)
    }

    // MARK: - End to end, through the views that own the menu

    @Test func errorCardCopy_carriesNoLiveToken() {
        let error = LLMError(
            source: .provider(name: "near.ai glm 5.2"),
            userMessage: LLMError.providerMessage(httpStatus: 401, provider: "near.ai"),
            httpStatus: 401,
            url: URL(string: "https://cloud-api.near.ai/v1/chat/completions?api_key=\(Self.liveKey)"),
            requestHeaders: headers,
            requestBodyJSON: "{\"model\":\"z-ai/glm-5.2\"}",
            messageHistory: nil,
            responseBody: "{\"error\":{\"message\":\"Invalid API key\"}}",
            underlyingError: nil
        )
        let copied = ErrorMessageView(error: error).debugText

        #expect(!copied.contains(Self.liveKey))
        // Still a report: the sections a triager needs are all there.
        #expect(copied.contains("--- Headers ---"))
        #expect(copied.contains("Content-Type: application/json"))
        #expect(copied.contains("--- Request Body ---"))
        #expect(copied.contains("z-ai/glm-5.2"))
        #expect(copied.contains("HTTP 401"))

    }

    /// protects: "copy" never puts a photo's bytes on the pasteboard, whatever the wire (2026-12-25): the Messages wire keeps them outside a
    /// data URL, and a server's error can quote the request. The unfolded rows show the same text.
    @Test func errorCardCopy_namesAPhotoAndNeverCopiesItsBytes() throws {
        let photo = Data((0..<217_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).base64EncodedString()
        let url = "data:image/jpeg;base64,\(photo)", asked = ["type": "text", "text": "what is in this?"]
        let bodies: [String: [String: Any]] = [
            "chat completions": ["model": "m", "messages": [["role": "user", "content": [asked, ["type": "image_url", "image_url": ["url": url]]]]]],
            "messages": ["model": "m", "messages": [["role": "user", "content": [asked, ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": photo]]]]]],
        ]
        for (wire, body) in bodies {
            let sent = try JSONSerialization.data(withJSONObject: body)
            // JSON that quotes the request inside a string, and an answer that is no JSON at all.
            for answer in [try JSONSerialization.data(withJSONObject: ["error": ["message": "can't read \"\(url)\" here"]]), Data("bad request: \(url) <end>".utf8)] {
                var drainer = ErrorDrainer(status: 400, providerName: "p", requestURL: URL(string: "https://p.invalid/v1")!, requestHeaders: [:], requestBody: sent)
                drainer.append(answer)
                let error = drainer.makeLLMError(underlyingError: nil), whole = prettyPrintedJSON(String(decoding: sent, as: UTF8.self))
                let shown = [error.messageHistory, error.responseBody, whole].compactMap { $0 }
                for text in shown + [ErrorMessageView(error: error).debugText] {
                    #expect(!text.contains(photo.prefix(200)) && !text.contains(photo.suffix(200)) && text.utf8.count < 4_000, "\(wire): the photo's bytes, \(text.utf8.count) characters")
                    #expect(text.contains("image · jpeg · 211 KB"), "\(wire): it doesn't say what was there: \(text.prefix(400))")
                }
                #expect(error.messageHistory?.contains("what is in this?") == true, "\(wire): the words went too")
                #expect(error.responseBody?.contains(" here") == true || error.responseBody?.contains(" <end>") == true, "the answer's own words went too")
            }
        }
    }

    @Test func requestCardCopy_carriesNoLiveToken() {
        let info = LastRequestDebugInfo(
            providerName: "near.ai",
            modelID: "zai-org/GLM-5.1-FP8",
            url: URL(string: "https://cloud-api.near.ai/v1/chat/completions"),
            requestHeaders: headers,
            requestBodyJSON: "{\"model\":\"zai-org/GLM-5.1-FP8\"}",
            responseBody: "hello",
            toolCalls: [],
            threadID: UUID(),
            totalDuration: 2.341,
            timeToFirstToken: 0.612,
            outputTokens: 187,
            isE2EEActive: false,
            teeVerification: nil
        )
        let copied = RequestDebugView(info: info).debugText

        #expect(!copied.contains(Self.liveKey))
        #expect(copied.contains("--- Headers ---"))
        #expect(copied.contains("User-Agent: teemoon/1.0"))
        #expect(copied.contains("zai-org/GLM-5.1-FP8"))
    }

    // MARK: - Photos

    /// A baseline JPEG header with an SOF0 of 1536 × 2048, padded to 400 KB with bytes that need every letter of base64.
    static let jpeg: String = {
        let sof: [UInt8] = [0xFF, 0xC0, 0, 17, 8, 8, 0, 6, 0, 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1]
        let rest = (0..<400 * 1024).map { UInt8(truncatingIfNeeded: $0 * 31 + $0 / 7) }
        return Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 0, 0] + sof + rest).base64EncodedString()
    }()

    static func wrapped(_ text: String, at width: Int, by end: String) -> String {
        let all = Array(text.utf8)
        return stride(from: 0, to: all.count, by: width).map { String(decoding: all[$0..<min($0 + width, all.count)], as: UTF8.self) }.joined(separator: end)
    }

    /// protects: "copy" never copies a photo's bytes, whichever shape the request had and wherever an answer or an error quotes them (2026-12-25).
    /// Android's ImageBodyTextTest has the same shapes.
    @Test func noShapeOfAPhotoIsCopied() {
        let b64 = Self.jpeg, twice = b64.replacingOccurrences(of: "/", with: #"\\\/"#)
        let quoted = [
            "a data address": #"{"url":"data:image/jpeg;base64,\#(b64)"}"#,
            "a source block": #"{"source":{"type":"base64","media_type":"image/jpeg","data":"\#(b64)"}}"#,
            "escaped slashes": #"{"url":"data:image\/jpeg;base64,\#(b64.replacingOccurrences(of: "/", with: #"\/"#))"}"#,
            "wrapped at 76": "body: \(Self.wrapped(b64, at: 76, by: "\r\n"))\nnot accepted",
            "wrapped in json": #"{"data":"\#(Self.wrapped(b64, at: 64, by: #"\n"#))"}"#,
            "url-safe": b64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: ""),
            "echoed twice over": #"{"error":"{\"url\":\"data:image\\\/jpeg;base64,\#(twice)\"}"}"#,
            "bare and echoed twice over": #"{"error":"bad data \n\#(twice)"}"#,
            "plus signs as code points": #"{"data":"\#(b64.replacingOccurrences(of: "+", with: #"\u002B"#))"}"#,
            "cut off": "data:image/jpeg;base64,\(b64.prefix(5001))…",
            "bare webp": "got \(String(repeating: "UklGRiQAAABXRUJQ", count: 80))!",
        ]
        for (name, text) in quoted {
            let out = DebugHeaderRedaction.scrubStoredSecrets(text)
            #expect(out.contains("image · ") && out.count < 200, "\(name): \(out.prefix(300))")
        }
        #expect(PhotoBytes.summarized("before \(b64)\nThe photo was refused.") == "before image · jpeg · 400 KB · 1536×2048\nThe photo was refused.")
    }

    /// Text that is no photo stays as it is, also beside one, and a megabyte of anything is read in one pass.
    @Test func ordinaryTextStaysAndAMegabyteTakesOnePass() {
        let sealed = Data((0..<3000).map { UInt8(truncatingIfNeeded: $0 * 7 + $0 / 251) }).base64EncodedString()
        for text in [String(repeating: "a", count: 5000), String(repeating: "words of a long answer, line by line.\n", count: 400), sealed, Self.wrapped(sealed, at: 76, by: "\n"),
                     "UklGR and /9j/ and iVBORw0KGgo are how three kinds begin", "data:image/png;base64, is how it starts", String(repeating: ";base64,", count: 50), "¿qué? 日本語 🙂"] {
            #expect(PhotoBytes.summarized(text) == text)
        }
        #expect(PhotoBytes.summarized("\(Self.wrapped(Self.jpeg, at: 76, by: "\n"))\nfailed\n") == "image · jpeg · 400 KB · 1536×2048\nfailed\n")
        for piece in ["/9j/", "\\", "/9j/\\", "/9j/\n", ";base64,", "data:image/", "data:image/png;base64,\\", "UklGR ", "\n", "A", "/9j/\(String(repeating: "A", count: 80))\n", "é"] {
            let text = String(repeating: piece, count: 1_000_000 / piece.utf8.count), clock = ContinuousClock()
            let took = clock.measure { _ = PhotoBytes.summarized(text) }
            #expect(took < .seconds(10), "\(piece.prefix(20)): \(took)")
        }
    }
}
