//
//  ChatTitleRequest.swift
//  teemoon
//
//  The one title request a new chat makes after its first reply (docs/CHAT_TITLES.md "Where it goes", "The request").
//

import Foundation
import NearAITrust

/// The turn's provider, model and key on their own transport call. Never `ChatGeneration.generate` (it owns the chat's
/// error and last-request card), and never `ConfidentialSession.finishTurn`/`recordRequestOutcome` (not a message).
enum ChatTitleRequest {
    /// The transport the title takes; nil sends nothing. Tests inject a fake.
    typealias MakeTransport = (Provider, String, TEEContext?) -> (any GenerationTransport)?

    struct Outcome {
        /// The reply's content, never its reasoning; nil when the request failed or the reply was not read whole.
        var reply: String?
        var debugInfo: LastRequestDebugInfo
        /// The request died on the way (the connection lost, a time-out, offline, or cancelled when iOS suspended the
        /// app), not refused: worth one more try when the app is active again.
        var lostOnTheWay = false
    }

    static func lostOnTheWay(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let url = (error as? URLError) ?? ((error as? LLMError)?.underlyingError as? URLError)
        guard let code = url?.code else { return false }
        return [.networkConnectionLost, .timedOut, .notConnectedToInternet, .cancelled].contains(code)
    }

    static func messages(firstUserText: String, firstReply: String) -> [[String: Any]] {
        [["role": "system", "content": ChatTitlePrompt.system],
         ["role": "user", "content": ChatTitlePrompt.user(firstUserText: firstUserText, firstReply: firstReply)]]
    }

    /// The turn's own path: LiteRT for an on-device model, else HTTP, sealed when `teeContext` carries a peer.
    static func liveTransport(provider: Provider, apiKey: String, teeContext: TEEContext?,
                              urlSession: URLSession? = nil, wire: NearWire = NearAI.wire) -> (any GenerationTransport)? {
        if let localModelID = provider.localModelID {
            guard let ref = LocalModelStorage.ref(for: localModelID) else { return nil }
            return LiteRTTransport(modelPath: ref.bundleFile, estimatedSizeMB: ref.sizeMB, tools: [], events: nil,
                                   maxAnswerTokens: ChatTitlePrompt.maxTokens, thinking: false)
        }
        return HTTPTransport(provider: provider, apiKey: apiKey, teeContext: teeContext, tools: [],
                             urlSession: urlSession ?? .chat,
                             effort: .fast, maxTokens: ChatTitlePrompt.maxTokens, lowestEffort: true, wire: wire)
    }

    /// Sends the request once. Never throws: a failure is an outcome with no reply, and its card says what went out.
    static func run(_ transport: any GenerationTransport, provider: Provider, threadID: UUID, sealed: Bool,
                    firstUserText: String, firstReply: String) async -> Outcome {
        let started = Date()
        let messages = messages(firstUserText: firstUserText, firstReply: firstReply)
        do {
            let out = try await transport.runTurn(messages: messages, includeTools: false, onPartialContent: { _ in })
            let r = out.report
            let info = LastRequestDebugInfo(
                providerName: provider.canonicalName, modelID: provider.model, url: r.url,
                requestHeaders: r.requestHeaders, requestBodyJSON: r.requestBodyJSON, sealedBodyJSON: r.sealedBodyJSON,
                responseBody: out.content, toolCalls: [], threadID: threadID,
                totalDuration: Date().timeIntervalSince(started),
                timeToFirstToken: r.firstVisibleTokenAt.map { $0.timeIntervalSince(r.sentAt ?? started) },
                outputTokens: out.completionTokens, engineTimings: r.engineTimings, onDeviceRun: r.onDeviceRun,
                isE2EEActive: r.isE2EEActive, teeVerification: nil)
            let whole = out.finish != .endedWithoutDone && out.finish != .contentFilter
            // A provider that writes its sources and cost into the text does so here too: the card keeps what came.
            let said = provider.capabilities.contains(.builtInGrounding) ? BraveAnswersFormat.split(out.content, isFinal: true).visible : out.content
            return Outcome(reply: whole ? said : nil, debugInfo: info)
        } catch {
            let e = error as? LLMError
            let info = LastRequestDebugInfo(
                providerName: provider.canonicalName, modelID: provider.model, url: e?.url,
                requestHeaders: e?.requestHeaders, requestBodyJSON: e?.requestBodyJSON,
                responseBody: e?.responseBody ?? e?.userMessage ?? String(describing: error), toolCalls: [],
                threadID: threadID, totalDuration: Date().timeIntervalSince(started), timeToFirstToken: nil,
                outputTokens: nil, isE2EEActive: sealed, teeVerification: nil)
            return Outcome(reply: nil, debugInfo: info, lostOnTheWay: lostOnTheWay(error))
        }
    }
}

/// The title request's row on the developer card, tied to the reply whose completion fired it (android 2efb0c86).
struct TitleRequestDebug {
    let replyID: UUID
    let info: LastRequestDebugInfo
    func row(forTurnEndingWith lastReplyID: UUID?) -> LastRequestDebugInfo? { lastReplyID == replyID ? info : nil }
}
