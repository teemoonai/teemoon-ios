//
//  HTTPTransport.swift
//  teemoon
//
//  The remote transport: one OpenAI-compatible chat/completions round-trip.
//
//  Per turn, in order:
//    1. wire-format request construction (messages, tools, extraParams)
//    2. auth (Bearer or provider-specific header)
//    3. optional E2EE sealing (E2EEPeer), over near.ai's shared SDK's own transport (NearWire)
//    4. one plain URLSession request; SSE parsing via SSEStreamParser (with
//       E2EE decryption — decrypt failures FAIL the stream, they are never
//       rendered as message content), or direct JSON handling when the server
//       responds non-streaming
//    5. a `verify` closure that will check the TEE response signature
//
//  Everything past that — executing tool calls, chaining rounds, coercing
//  arguments — is `GenerationEngine`, shared with on-device inference.
//
//  This file is the extracted transport half of what used to be one
//  GenerationEngine. Behaviour is unchanged; the seam is new.
//

import Foundation
import ModelBackend
import NearAITrust
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "inference")

/// Streams chat completions from an OpenAI-compatible HTTP endpoint.
struct HTTPTransport: GenerationTransport {
    let provider: Provider
    let apiKey: String
    /// What each request is sealed to, read when it is built: a turn's gate may have moved it to a newer record.
    var seal: TurnSeal
    let tools: [any Tool]
    let urlSession: URLSession
    /// nil sends the provider's default. See `ReasoningEffort`.
    let effort: ReasoningEffort?
    /// Per-thread routing hint. See `SessionAffinity`.
    let affinityID: String?
    var limits: StreamStallWatchdog.Limits
    /// Set only by the title request (`ChatTitleRequest`); a turn sends none, and adding one moves every turn's cache.
    let maxTokens: Int?
    /// The title request's lowest level: ignores developer mode's pick (`ReasoningLevel.chosen`).
    let lowestEffort: Bool
    /// What a sealed request goes out on: the gateway's attested key is checked in the TLS handshake, before a byte.
    let wire: NearWire
    /// Each request this transport starts (`StreamCallbacks.onRequestSent`).
    var onRequestSent: @Sendable () -> Void = {}
    /// The reply's first text, reasoning on its own channel included (`StreamCallbacks.onModelText`).
    var onModelText: @Sendable (ModelText) -> Void = { _ in }
    /// The reply is over for the user (`StreamCallbacks.onReplyOver`).
    var onReplyOver: @Sendable () -> Void = {}
    /// The setup and its key are still the turn's (`StreamCallbacks.placeStands`), read before each request for the reply's signature.
    var placeStands: @Sendable () async -> Bool = { true }
    /// The turn's own gates (`StreamCallbacks`), asked again once a request is built, as the last thing before it goes. True: it
    /// does not. A request sent a second time in one round is a later one.
    var stopsBeforeFirst: (@Sendable () async -> Bool)? = nil
    var stopsBeforeNext: (@Sendable () async -> Bool)? = nil
    private let sent = LockedBox(0)
    /// What the chat hears of a wait for a busy near.ai, and what ends it. nil: no automatic try (a title, a test's own transport).
    var busy: BusyTurn? = nil
    /// The whole message's tries, and whether a word of its reply was shown: a round never starts either anew.
    private let busyTries = LockedBox(BusyRetry())
    private let spoke = LockedBox(false)
    /// The longest a streamed reply's new text waits before the chat hears of it. See `StreamPublishGate`.
    var publishInterval: Duration = StreamPublishGate.frame
    var publishSchedule: StreamPublishGate.Schedule = StreamPublishGate.sleepThenFire
    /// The turn's link to the chat (`StreamCallbacks.gateLink`): a stop flushes through it.
    var gateLink: StreamGateLink? = nil

    init(
        provider: Provider,
        apiKey: String,
        teeContext: TEEContext?,
        tools: [any Tool],
        urlSession: URLSession,
        effort: ReasoningEffort? = nil,
        affinityID: String? = nil,
        streamIdle: TimeInterval = StreamStallWatchdog.streamIdle,
        maxTokens: Int? = nil,
        lowestEffort: Bool = false,
        wire: NearWire = NearAI.wire
    ) {
        self.provider = provider
        self.apiKey = apiKey
        seal = TurnSeal(teeContext)
        self.tools = tools
        self.urlSession = urlSession
        self.effort = effort
        self.affinityID = affinityID
        limits = StreamStallWatchdog.Limits(beforeText: streamIdle)
        self.maxTokens = maxTokens
        self.lowestEffort = lowestEffort
        self.wire = wire
    }

    // MARK: - GenerationTransport

    func runTurn(
        messages: [[String: Any]],
        includeTools: Bool,
        onPartialContent: @escaping @Sendable (String) -> Void
    ) async throws -> TurnOutput {
        try await runTurn(messages: messages, includeTools: includeTools,
                          onResponse: {}, onPartialContent: onPartialContent)
    }

    func runTurn(
        messages: [[String: Any]],
        includeTools: Bool,
        onResponse: @escaping @Sendable () -> Void,
        onPartialContent: @escaping @Sendable (String) -> Void
    ) async throws -> TurnOutput {
        let spoke = self.spoke
        let output = try await runTurn(messages: messages, includeTools: includeTools, again: false, onResponse: onResponse) {
            if !$0.isEmpty { spoke.value = true }
            onPartialContent($0)
        }
        if !output.content.isEmpty { spoke.value = true }
        return output
    }

    /// `again`: this round's request was already answered "busy"; the message goes out again, built and sealed anew.
    private func runTurn(
        messages: [[String: Any]],
        includeTools: Bool,
        again: Bool,
        onResponse: @escaping @Sendable () -> Void,
        onPartialContent: @escaping @Sendable (String) -> Void
    ) async throws -> TurnOutput {
        guard let baseURL = provider.openAIBaseURL else {
            throw LLMError(
                source: .provider(name: provider.name),
                userMessage: "this server address isn't valid: \(provider.endpoint)",
                httpStatus: nil, url: nil, requestHeaders: nil, requestBodyJSON: nil,
                messageHistory: nil, responseBody: nil, underlyingError: nil
            )
        }
        let teeContext = seal.context
        let format = provider.wireFormat
        let messagesWire = format == .anthropicMessages
        let endpoint = baseURL.appendingPathComponent(messagesWire ? AnthropicMessagesRequest.path : "chat/completions")
        // The Messages wire is plain TLS: a TEE context here would be a promise it cannot keep, so nothing is sent.
        // DRAFT copy (2026-12-19): the maintainer sets the final words; keep LocalInferenceOracle.errorFragments in step.
        if messagesWire, teeContext != nil {
            throw LLMError(
                source: .provider(name: provider.name),
                userMessage: "this place can't encrypt end to end, so nothing was sent.",
                httpStatus: nil, url: endpoint, requestHeaders: nil, requestBodyJSON: nil,
                messageHistory: nil, responseBody: nil, underlyingError: E2EEError.encryptionFailed
            )
        }
        // The last stop for a key that is none (KeyEntry): a rejected key, before anything leaves. `ProviderStore.credential`
        // hands none over, so no send gets here with one.
        if !apiKey.isEmpty, !KeyEntry.isClean(apiKey, at: endpoint) {
            throw LLMError(
                source: .provider(name: provider.name), userMessage: KeyAddCopy.rejectedAtSend(provider.consoleDisplayName),
                httpStatus: 401, url: endpoint, requestHeaders: nil, requestBodyJSON: nil,
                messageHistory: nil, responseBody: nil, underlyingError: nil
            )
        }
        // 1. Wire-format request body (plaintext).
        let plaintextBody = messagesWire
            ? try anthropicBody(messages: messages, includeTools: includeTools, endpoint: endpoint)
            : try makeBody(messages: messages, includeTools: includeTools)
        let sentEffort = !messagesWire && effortFields(for: messages) != nil

        // 2. Auth.
        var request = URLRequest(url: endpoint, timeoutInterval: StreamStallWatchdog.headerWait)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if messagesWire {
            // x-api-key and anthropic-version only: no Authorization, no affinity, no anthropic-beta.
            for (name, value) in AnthropicMessagesRequest.headers(apiKey: apiKey, to: endpoint)
            where name != "content-type" && !(name == "x-api-key" && apiKey.isEmpty) {
                request.setValue(value, forHTTPHeaderField: name)
            }
        } else if let headerName = provider.authHeaderName {
            if !apiKey.isEmpty { KeyedRedirectGuard.setCredential(apiKey, header: headerName, on: &request) }
        } else if !apiKey.isEmpty {
            KeyedRedirectGuard.setBearer(apiKey, on: &request)
        }
        if !messagesWire, let affinityID, let header = SessionAffinity.header(for: provider) {
            request.setValue(affinityID, forHTTPHeaderField: header)
        }
        if messagesWire { try checkMessagesHeaders(request, endpoint: endpoint) }

        // 3. E2EE sealing. A peer means THIS turn promised sealing, so a sealing failure throws before anything touches the
        // wire. Never fall through to `plaintextBody`: that path exists only for a turn with no peer.
        var sealed: NearSealedChat?
        if let peer = teeContext?.e2eePeer {
            sealed = try seal(plaintextBody, to: peer, model: teeContext?.attestation.attestedModelName ?? provider.model,
                              endpoint: endpoint, headers: request.allHTTPHeaderFields ?? [:])
        }
        let isE2EEActive = sealed != nil
        let bodyToSend = sealed?.body ?? plaintextBody
        for (name, value) in sealed?.headers ?? [:] { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = bodyToSend

        // The gate's last word, read with the bytes in hand. It may have moved the turn to a newer record: sealed again then.
        let first = sent.value == 0
        let stops = first ? stopsBeforeFirst : again && busy != nil ? busy?.stops : stopsBeforeNext
        let turnSeal = seal, sealedTo = teeContext.map { SentBeforeConfirmed.recordKey(for: $0.attestation) }
        /// Throws when nothing may go. False: the turn is on a newer record, and the bytes in hand are the old one's.
        let mayGo: @Sendable () async throws -> Bool = {
            if let stops, await stops() { throw first ? SendWithdrawn() as Error : SendStopped() }
            // The gate may have waited, and a stop given meanwhile ends the turn here: nothing below may run for it.
            try Task.checkCancellation()
            guard let sealedTo, let now = turnSeal.context else { return true }
            return SentBeforeConfirmed.recordKey(for: now.attestation) == sealedTo
        }
        // Here because this one may wait, for a refetch or the checks to settle. Never leave it to the look below alone: a
        // connection would stand open meanwhile.
        guard try await mayGo() else {
            return try await runTurn(messages: messages, includeTools: includeTools, again: again, onResponse: onResponse, onPartialContent: onPartialContent)
        }
        busy?.waiting(false)

        // 4. One plain request. A sealed one arms its model here, before any reply: errors and stops count.
        if isE2EEActive { teeContext?.noteSealedRequest() }
        let sentAt = Date()
        sent.withValue { $0 += 1 }
        onRequestSent()
        let reply: Reply
        if sealed != nil {
            do {
                // The last look: connecting took its time, and the gate is asked again with no byte written.
                reply = .near(try await postSealed(request, pin: teeContext?.pinnedFingerprint) { guard try await mayGo() else { throw OnANewerRecord() } })
            } catch is OnANewerRecord {
                return try await runTurn(messages: messages, includeTools: includeTools, again: again, onResponse: onResponse, onPartialContent: onPartialContent)
            }
        } else {
            reply = try await postPlain(request)
        }
        var staysOpen = false   // for near.ai's own end of the stream, once the turn has all of the reply
        defer { if !staysOpen { reply.close() } }
        let responseAt = Date()
        onResponse()
        let requestHeaders = request.allHTTPHeaderFields ?? [:]
        let prettyBody = String(data: plaintextBody, encoding: .utf8).map { prettyPrintedJSON($0) }
        // What ACTUALLY went out. Only meaningful when sealing changed the
        // bytes — `bodyToSend` is `plaintextBody` when E2EE is off, and showing
        // the same text twice under two different labels would be worse than
        // showing it once.
        let sealedBody = isE2EEActive
            ? String(data: bodyToSend, encoding: .utf8).map { prettyPrintedJSON($0) }
            : nil

        if reply.status >= 400 {
            var drainer = ErrorDrainer(
                status: reply.status, providerName: provider.name,
                requestURL: endpoint, requestHeaders: requestHeaders, requestBody: plaintextBody
            )
            let errorBody = try await reply.wholeBody {}
            if sentEffort, ReasoningEffort.isRefusal(status: reply.status, body: errorBody) {
                // Sent again without it; `bodyFields` now returns nil for this model.
                ReasoningEffort.noteRefused(by: provider)
                return try await runTurn(messages: messages, includeTools: includeTools, again: again,
                                         onResponse: onResponse, onPartialContent: onPartialContent)
            }
            let named = BusyRetry.named(reply.header)
            // Only while no word of the reply has arrived, an earlier round's included.
            if provider.isNearAI, let busy, BusyRetry.statuses.contains(reply.status), !spoke.value,
               BusyCopy.line(status: reply.status, body: String(decoding: errorBody, as: UTF8.self), provider: provider.name, nearAI: true) != nil,
               let wait = busyTries.withValue({ $0.next(named: named, shortening: busy.clock.shortening()) }) {
                reply.close()
                try await busy.hold(wait)
                return try await runTurn(messages: messages, includeTools: includeTools, again: true, onResponse: onResponse, onPartialContent: onPartialContent)
            }
            drainer.append(errorBody)
            throw plain(drainer.makeLLMError(underlyingError: nil), raw: String(decoding: errorBody, as: UTF8.self), named: named)
        }

        let parser = SSEStreamParser(hasTools: !tools.isEmpty,
                                     tools: tools.map(GenerationEngine.recoverySpec), wire: format)
        // The request timeout above covers the wait for headers; from here the stream's own limits do.
        let stall = StreamStallWatchdog(limits: limits)
        let stallWatch = stall.watch { reply.close() }
        defer { stallWatch.cancel() }

        let isSSE = (reply.contentType ?? "").contains("text/event-stream")
        var toolCallRoundDetected = false
        let modelText = ModelText.Teller(onModelText)

        #if DEBUG
        // -scrollTrace only: stamp each SSE event as it ARRIVES, so the wire's
        // own cadence can be read against what was forwarded for display.
        let wireTurn = WireTrace.nextTurn()
        WireTrace.event(turn: wireTurn, "requestSent sse=\(isSSE ? 1 : 0)")
        #endif

        // Raw response text for signature content binding: near.ai signs
        // sha256 over the response lines re-joined with "\n" (streaming)
        // or the whole raw body (non-streaming), so it must be captured
        // exactly as received — including blank SSE separator lines,
        // which `bytes.lines` would drop.
        var rawResponseText = ""
        // Whether the WIRE said [DONE]; the synthetic one below exists only for tool-call recovery.
        var sawDoneOnWire = false
        // The stream ended before the reply did: its text stays, and nothing else of it counts.
        var isCutShort = false
        let raw = SealedReplyBytes()

        if isSSE {
            // Only how often the chat hears of new text and how it accumulates. What is opened or verified, and in
            // what order, never waits on this gate: each line is still opened and parsed the moment it arrives.
            let gate = StreamPublishGate(interval: publishInterval, schedule: publishSchedule, link: gateLink,
                                         publish: onPartialContent)
            gateLink?.attach(gate)
            defer {
                gate.cancel()
                gateLink?.detach(gate)
            }
            var handedToGate = 0, written = 0, hasText = false, isFinished = false, isOver = false
            /// One line of the reply, as the parser reads it: opened already when the turn is sealed.
            func take(_ line: String) {
                let (_, detected) = parser.consume(Data((line + "\n\n").utf8))
                if detected { toolCallRoundDetected = true }
                modelText.heard(reasoning: parser.accumulatedReasoning, content: parser.visibleContent)   // no call's markup
                #if DEBUG
                WireTrace.record(turn: wireTurn,
                                 raw: parser.accumulatedContent.count,
                                 visible: parser.visibleContent.count,
                                 reasoning: parser.accumulatedReasoning.count)
                #endif
                // `visibleContent`, not `accumulatedContent`: the parser elides tool-call markup regions as they stream
                // (StreamSuppressionTests). Hand over only the new tail, so no snapshot pins the parser's buffer: it is
                // append-only, and if that ever changes this duplicates text.
                if parser.toolCallStates.isEmpty {
                    let visible = parser.visibleContent.utf8
                    if visible.count > handedToGate {
                        let tail = visible[visible.index(visible.startIndex, offsetBy: handedToGate)...]
                        gate.append(String(decoding: tail, as: UTF8.self))
                        handedToGate = visible.count
                    }
                }
                if !hasText { hasText = parser.visibleContent.contains { !$0.isWhitespace } }
                if parser.written > written { written = parser.written; stall.progressed(hasText: hasText) }
                // The reasons that end a reply: some servers send an empty one with every chunk.
                guard toolCallRoundDetected || ["stop", "length", "content_filter"].contains(parser.lastFinishReason ?? "") else { return }
                isFinished = true
                stall.finished()
                if !isOver, hasText, !toolCallRoundDetected, !parser.holdsToolCall {
                    isOver = true
                    onReplyOver()
                }
            }
            do {
                switch reply {
                case .near(let answer):
                    // The SDK hands on each event once it authenticates, and ends without an error only for the whole reply: right at its
                    // authenticated end, [DONE] or not (SealedReplyWire).
                    guard let sealed else { throw E2EEError.decryptionFailed }
                    for try await event in sealed.open(SealedReplyWire(body: answer.body, bytes: raw, onRead: { stall.touch() })) {
                        for line in String(decoding: event, as: UTF8.self).split(whereSeparator: \.isNewline) where line.hasPrefix("data:") {
                            take("data: " + line.dropFirst(5).drop { $0 == " " })
                        }
                    }
                    rawResponseText = raw.signedText ?? ""
                case .session(let bytes, _):
                    // Manual line assembly (split on \n, strip trailing \r): `bytes.lines` would drop the blank lines.
                    var lineBuffer = [UInt8]()
                    func processLine() {
                        if lineBuffer.last == 0x0D { lineBuffer.removeLast() }
                        let line = String(decoding: lineBuffer, as: UTF8.self)
                        lineBuffer.removeAll(keepingCapacity: true)
                        rawResponseText += line + "\n"
                        if !line.isEmpty { take(line) }
                    }
                    for try await byte in bytes {
                        if byte == 0x0A {
                            stall.touch()
                            processLine()
                            // Stop after the [DONE] *event*, its blank line included: that line is signed too, and a
                            // keep-alive server never closes.
                            if parser.sawDone, rawResponseText.hasSuffix("\n\n") { break }
                            if parser.streamFailed { break }   // a Messages error event: nothing after it is read
                        } else {
                            lineBuffer.append(byte)
                            if lineBuffer.count & 0x3FF == 0 { stall.touch() }
                        }
                    }
                    if !parser.sawDone, !parser.streamFailed, !lineBuffer.isEmpty { processLine() }
                }
            } catch where Task.isCancelled && !stall.didFire && (raw.isDrained || !(error is E2EEError || NearSealedChat.didNotOpen(error))) {
                throw isE2EEActive ? NearWire.networkError(error) : error   // the user's stop
            } catch {
                let didNotOpen = error is E2EEError || NearSealedChat.didNotOpen(error)
                switch StreamEnding.of(sealed: isE2EEActive, fired: stall.fired, isFinished: isFinished, hasText: hasText,
                                       opened: raw.isDrained || !didNotOpen || NearSealedChat.wasAborted(error), isNetworkError: !didNotOpen) {
                case .finished: break
                case .cutShort: isCutShort = true
                case .undecryptable: throw decryptionFailedError(endpoint: endpoint, headers: requestHeaders, body: prettyBody)
                case .timedOut: throw URLError(.timedOut)
                case .failed:
                    if isE2EEActive { throw NearWire.networkError(error) }
                    if NetworkFailure.code(of: error) != nil { gate.finish() }   // what had arrived is shown: the reply ends as one cut short
                    throw error
                }
            }
            // Every sealed chunk was authenticated before it came here, so what the frame still holds may show.
            gate.finish()
            // Stream closed right after `data: [DONE]\n` with no terminator.
            // The signed form still includes the event's blank line.
            if parser.sawDone, !rawResponseText.hasSuffix("\n\n") {
                rawResponseText += "\n"
            }
            sawDoneOnWire = parser.sawDone && parser.messagesStopped
            if let failure = parser.anthropic?.error {
                throw streamError(failure, endpoint: endpoint, headers: requestHeaders, body: prettyBody,
                                  response: rawResponseText)
            }
            // Stream ended without [DONE]: give the parser a chance to
            // resolve buffered text-based tool calls.
            if !toolCallRoundDetected, !messagesWire, !isCutShort {
                let (_, detected) = parser.consume(Data("data: [DONE]\n\n".utf8))
                if detected { toolCallRoundDetected = true }
            }
            // A call without the reply's end is never run.
            if isCutShort { toolCallRoundDetected = false; parser.toolCallStates = [:] }
        } else {
            // Non-streaming JSON (E2EE servers force stream=false; also any
            // provider that ignores the stream flag).
            let data: Data
            do { data = try await reply.wholeBody { stall.touch() } } catch where stall.didFire { throw URLError(.timedOut) }
            rawResponseText = String(decoding: data, as: UTF8.self)
            var payload = data
            if let sealed {
                do { payload = try sealed.openJSON(data) } catch {
                    throw decryptionFailedError(endpoint: endpoint, headers: requestHeaders, body: prettyBody)
                }
            }
            let detected = try consumeNonStreamingResponse(
                payload, into: parser, endpoint: endpoint, headers: requestHeaders, body: prettyBody
            )
            if detected { toolCallRoundDetected = true }
            modelText.heard(reasoning: parser.accumulatedReasoning, content: parser.accumulatedContent)
            if !detected {
                onPartialContent(parser.accumulatedContent)
            }
        }

        #if DEBUG
        WireTrace.event(turn: wireTurn,
                        "turnEnd raw=\(parser.accumulatedContent.count) "
                        + "vis=\(parser.visibleContent.count) "
                        + "reas=\(parser.accumulatedReasoning.count) "
                        + "toolRound=\(toolCallRoundDetected ? 1 : 0)")
        #endif

        // 5. Package the turn. Tool markup is stripped here (parser knowledge);
        // the engine sees only clean text.
        let isTextBased = parser.isTextBasedToolCall
        let content: String
        if toolCallRoundDetected && isTextBased {
            content = SSEStreamParser.stripTextToolCalls(from: parser.accumulatedContent)
        } else {
            content = parser.accumulatedContent
        }

        // The signature covers this round's request/response pair. Under E2EE
        // the signer may hash either the wire (encrypted) or plaintext request
        // body — offer both candidates.
        let exchange = SignedExchange(
            requestBodyCandidates: bodyToSend == plaintextBody ? [bodyToSend] : [bodyToSend, plaintextBody],
            responseText: rawResponseText
        )
        // Input-token accounting. Skipped under E2EE, where the sent-size
        // estimate would be measuring ciphertext.
        let promptBudget: PromptBudget? = {
            guard !isE2EEActive, let evaluated = parser.promptTokens else { return nil }
            return PromptBudget(
                sentEstimate: PromptBudget.estimateSentTokens(messages: messages),
                evaluated: evaluated
            )
        }()
        if let promptBudget, promptBudget.looksTruncated {
            logger.warning("""
                [context] \(provider.name, privacy: .public) evaluated only \
                \(promptBudget.evaluated) input tokens of an estimated \
                \(promptBudget.sentEstimate) — the server is discarding the front of \
                the prompt (system prompt and question go first). Raise its context \
                window; for Ollama that is OLLAMA_CONTEXT_LENGTH.
                """)
        }

        let chatID = parser.chatCompletionID
        let ctx = teeContext
        // The turn is over at the reply's authenticated end; near.ai's signature covers the stream up to its [DONE], read behind the turn.
        var tail: Task<Bool, Never>?
        if case .near(let answer) = reply, isSSE, !isCutShort, !toolCallRoundDetected, ctx != nil, chatID != nil, maxTokens == nil {
            staysOpen = true
            tail = raw.awaitDone(from: answer.body, upTo: Self.doneWait, close: { answer.close() })
        }
        let sealedStream = isE2EEActive && isSSE, streamEnd = tail, mayAsk = self.placeStands
        let verify: (@Sendable () async -> ResponseVerification?)? = {
            guard let ctx else {
                logger.debug("[TEE] verification skipped — no attestation context")
                return nil
            }
            guard !isCutShort else { return nil }   // a part of a reply has no signature of its own
            guard let chatID else {
                logger.debug("[TEE] verification skipped — no chat ID in response")
                return nil
            }
            return {
                guard sealedStream else { return await TEESignatureVerifier.verify(chatID: chatID, ctx: ctx, exchange: exchange, mayAsk: mayAsk) }
                // Without [DONE] there is nothing to check a signature against: none is asked for, and the reply counts as unsigned.
                _ = await streamEnd?.value
                guard let text = raw.signedText else { return nil }
                return await TEESignatureVerifier.verify(chatID: chatID, ctx: ctx,
                                                         exchange: SignedExchange(requestBodyCandidates: exchange.requestBodyCandidates, responseText: text),
                                                         plainTail: raw.hasPlainTail, mayAsk: mayAsk)
            }
        }()

        // A Messages stream that never reached message_stop was cut short, whatever its stop_reason said: no tool runs.
        let roundComplete = !isSSE || parser.messagesStopped
        let finish = isCutShort ? .endedWithoutDone : Self.turnEnd(finishReason: roundComplete ? parser.lastFinishReason : nil, streamed: isSSE,
                                  sawDone: sawDoneOnWire)
        return TurnOutput(
            content: content,
            reasoning: parser.accumulatedReasoning,
            toolCalls: toolCallRoundDetected && roundComplete ? parser.toolCallStates : [:],
            isTextBasedToolCall: toolCallRoundDetected && isTextBased,
            completionTokens: parser.completionTokens,
            wasTruncated: messagesWire && finish == .length,
            finish: finish,
            assistantBlocks: parser.anthropic?.assistantContentData,
            report: TurnReport(
                url: endpoint,
                requestHeaders: requestHeaders,
                requestBodyJSON: prettyBody,
                sealedBodyJSON: sealedBody,
                isE2EEActive: isE2EEActive,
                firstTokenAt: parser.firstDeltaAt,
                firstVisibleTokenAt: parser.firstVisibleAt,
                sentAt: sentAt,
                responseAt: responseAt,
                promptTokens: parser.promptTokens,
                cachedTokens: parser.cachedTokens,
                engineTimings: parser.engineTimings,
                promptBudget: promptBudget,
                verify: verify
            )
        )
    }

    // MARK: - Request construction

    /// The `tools` array as it goes on the wire. The on-device card shows the same JSON.
    static func wireTools(_ tools: [any Tool]) -> [[String: Any]] {
        tools.map { tool -> [String: Any] in
            ["type": "function",
             "function": ["name": tool.name,
                          "description": tool.description,
                          "parameters": GenerationEngine.flattenedToolSchema(tool)] as [String: Any]]
        }
    }

    private func makeBody(messages: [[String: Any]], includeTools: Bool) throws -> Data {
        var body: [String: Any] = [
            "model": provider.model,
            "messages": Self.withoutPrivateKeys(messages),
            "stream": true,
            "stream_options": ["include_usage": true],
        ]
        if includeTools {
            body["tools"] = Self.wireTools(tools)
        }
        // Provider extras, auto-coerced: "true"/"false" → Bool, numbers → Double, else String.
        for (key, value) in provider.extraParams {
            switch value {
            case "true":  body[key] = true
            case "false": body[key] = false
            default:      body[key] = Double(value) ?? value
            }
        }
        // A key the person set in the provider's extra parameters wins.
        for (key, value) in effortFields(for: messages) ?? [:] where body[key] == nil {
            body[key] = value
        }
        if let maxTokens { body["max_tokens"] = maxTokens }
        // Sorted: a dictionary's order changes the bytes per request, and every prompt cache misses.
        return try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
    }

    /// The Messages echo key never reaches an OpenAI body (one engine runs one transport; this pins it).
    static func withoutPrivateKeys(_ messages: [[String: Any]]) -> [[String: Any]] {
        messages.map { $0.filter { $0.key != AnthropicMessagesRequest.privateBlocksKey } }
    }

    /// The Messages body (docs/ANTHROPIC_MESSAGES.md §3): extra parameters and effort never merge, and a body outside
    /// the allowlist throws here, before the wire.
    private func anthropicBody(messages: [[String: Any]], includeTools: Bool, endpoint: URL) throws -> Data {
        let refused = { (error: Error) in messagesRefusal(error, endpoint: endpoint) }
        let body: [String: Any]
        do {
            body = try AnthropicMessagesRequest.body(
                messages: messages, tools: Self.wireTools(tools).compactMap { $0["function"] as? [String: Any] },
                includeTools: includeTools, model: provider.model,
                maxTokens: maxTokens ?? AnthropicMessagesRequest.defaultMaxTokens,
                thinking: AnthropicMessagesRequest.thinking(for: provider))
        } catch {
            throw refused(error)
        }
        let violations = AnthropicMessagesRequest.bodyViolations(body)
        guard violations.isEmpty else {
            logger.error("[messages] request refused before the wire: \(violations.map(\.description).joined(separator: ", "), privacy: .public)")
            throw refused(AnthropicMessagesRequest.Refused(violations: violations))
        }
        return try AnthropicMessagesRequest.bytes(body)
    }

    /// The request's own headers, once auth is on it: anything outside the allowlist stops it here.
    private func checkMessagesHeaders(_ request: URLRequest, endpoint: URL) throws {
        let violations = AnthropicMessagesRequest.headerViolations(request.allHTTPHeaderFields ?? [:])
        guard violations.isEmpty else {
            logger.error("[messages] request refused before the wire: \(violations.map(\.description).joined(separator: ", "), privacy: .public)")
            throw messagesRefusal(AnthropicMessagesRequest.Refused(violations: violations), endpoint: endpoint)
        }
    }

    private func messagesRefusal(_ error: Error, endpoint: URL) -> LLMError {
        LLMError(source: .provider(name: provider.name),
                 userMessage: "teemoon stopped this request before sending it: it asked for something this place isn't allowed to receive.",
                 httpStatus: nil, url: endpoint, requestHeaders: nil, requestBodyJSON: nil,
                 messageHistory: nil, responseBody: nil, underlyingError: error)
    }

    private func effortFields(for messages: [[String: Any]]) -> [String: Any]? {
        lowestEffort ? effort?.bodyFields(for: provider, chosen: nil) : effort?.bodyFields(for: provider)
    }

    // MARK: - Non-streaming responses

    /// Feeds a complete (non-SSE) chat-completion JSON into the parser state
    /// so the finish path is identical to streaming. Returns whether a
    /// tool-call round was detected.
    private func consumeNonStreamingResponse(
        _ data: Data, into parser: SSEStreamParser, endpoint: URL, headers: [String: String], body: String?
    ) throws -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let choice = choices.first else {
            throw LLMError(
                source: .provider(name: provider.name),
                userMessage: "\(provider.name) sent an answer teemoon couldn't read.",
                httpStatus: nil, url: endpoint, requestHeaders: headers,
                requestBodyJSON: body, messageHistory: nil,
                responseBody: String(data: data, encoding: .utf8), underlyingError: nil
            )
        }
        if let id = json["id"] as? String, !id.isEmpty { parser.chatCompletionID = id }
        if let usage = json["usage"] as? [String: Any],
           let tokens = usage["completion_tokens"] as? Int {
            parser.completionTokens = tokens
        }

        let message = choice["message"] as? [String: Any] ?? [:]
        // Thinking tokens, under whichever key this server uses — the same
        // reasoning-only fallback has to work when the server ignores `stream`.
        if let (_, reasoning) = SSEStreamParser.reasoningChunk(in: message) {
            parser.accumulatedReasoning = reasoning
        }
        if let reason = choice["finish_reason"] as? String, reason != "tool_calls" { parser.lastFinishReason = reason }
        if let content = message["content"] as? String, !content.isEmpty {
            parser.accumulatedContent = content
        }

        if choice["finish_reason"] as? String == "tool_calls",
           let tcArray = message["tool_calls"] as? [[String: Any]] {
            for (fallbackIdx, tc) in tcArray.enumerated() {
                guard let fn = tc["function"] as? [String: Any] else { continue }
                var state = ToolCallState()
                let idx = tc["index"] as? Int ?? fallbackIdx
                state.id = tc["id"] as? String ?? "tool_\(idx)"
                state.name = fn["name"] as? String ?? ""
                state.arguments = fn["arguments"] as? String ?? "{}"
                let key = (parser.toolCallStates.keys.max() ?? -1) + 1
                parser.toolCallStates[key] = state
            }
            return !parser.toolCallStates.isEmpty
        }
        return false
    }

    // MARK: - E2EE sealing (fail-closed)

    /// Request fields under which near.ai's proxy returns parts of the reply in plaintext (audit, proxy
    /// 0be4ee8f). conformance/e2ee-request-keys.json holds the same list; keep them equal.
    static let plaintextReplyKeys: Set<String> = [
        "prompt_logprobs", "return_token_ids", "return_prompt_text", "return_hidden_states", "logprobs", "top_logprobs",
        "return_prompt_token_ids", "return_meta_info",
    ]

    /// The only top-level keys a sealed body may carry: what `makeBody` sends to near.ai. Anything else is refused,
    /// not sent. conformance/e2ee-request-keys.json `allowedTopLevelKeys` holds the same list; keep them equal.
    static let sealedRequestKeys: Set<String> = [
        "model", "messages", "stream", "stream_options", "tools", "reasoning_effort", "max_tokens",
    ]

    /// Sampling parameters a sealed body may carry, only as a JSON number. conformance: `numericTopLevelKeys`.
    static let sealedNumericKeys: Set<String> = [
        "temperature", "top_p", "top_k", "min_p", "seed", "presence_penalty", "frequency_penalty", "repetition_penalty",
    ]

    /// Keys a sealed body may carry with one of these strings only. conformance: `enumTopLevelKeys`.
    static let sealedEnumKeys: [String: Set<String>] = ["tool_choice": ["auto", "none"]]

    static func asksForPlaintext(_ value: Any) -> Bool {
        switch value {
        case let d as [String: Any]: d.keys.contains(where: plaintextReplyKeys.contains) || d.values.contains(where: asksForPlaintext)
        case let a as [Any]: a.contains(where: asksForPlaintext)
        default: false
        }
    }

    static func isSealable(_ body: Any?) -> Bool {
        guard let fields = body as? [String: Any], !asksForPlaintext(fields) else { return false }
        return fields.allSatisfy { key, value in
            if sealedRequestKeys.contains(key) { return true }
            if sealedNumericKeys.contains(key) { return isJSONNumber(value) }
            if let allowed = sealedEnumKeys[key] { return (value as? String).map(allowed.contains) ?? false }
            return false
        }
    }

    /// A parsed JSON number; a JSON bool also bridges to NSNumber and is not one.
    private static func isJSONNumber(_ value: Any) -> Bool {
        guard let n = value as? NSNumber, !(value is String) else { return false }
        return CFGetTypeID(n) != CFBooleanGetTypeID()
    }

    /// near.ai's one sealed address.
    static let sealedPath = "/v1/chat/completions"

    /// Seals the whole chat body under `model`, the attested id (near.ai refuses an alias). A body outside the allow-list,
    /// another address or a seal that throws sends nothing.
    func seal(_ plaintextBody: Data, to peer: E2EEPeer, model: String, endpoint: URL, headers: [String: String]) throws -> NearSealedChat {
        let body = try? JSONSerialization.jsonObject(with: plaintextBody)
        do {
            guard endpoint.path == Self.sealedPath, Self.isSealable(body), var inner = body as? [String: Any] else { throw E2EEError.encryptionFailed }
            inner["model"] = model
            return try peer.seal(try JSONSerialization.data(withJSONObject: inner, options: [.sortedKeys, .withoutEscapingSlashes]), to: endpoint)
        } catch {
            logger.error("[E2EE] the request was not sealed — NOT sent: \(error)")
            throw encryptionFailedError(endpoint: endpoint, headers: headers, plaintextBody: plaintextBody)
        }
    }

    /// A "busy" answer in teemoon's words; the provider's own stay in the card's details. Any other error as it is.
    private func plain(_ e: LLMError, raw: String, named: BusyRetry.Named = .none) -> LLMError {
        guard let status = e.httpStatus, let line = BusyCopy.line(status: status, body: raw, provider: provider.name, nearAI: provider.isNearAI, named: named) else { return e }
        return LLMError(source: e.source, userMessage: line, httpStatus: e.httpStatus, url: e.url, requestHeaders: e.requestHeaders, requestBodyJSON: e.requestBodyJSON,
                        messageHistory: e.messageHistory, responseBody: e.responseBody, underlyingError: e.underlyingError)
    }

    // MARK: - The way out

    /// One answer, off either way out: near.ai's own transport for a sealed request, URLSession for every other.
    private enum Reply {
        case near(NearWire.Reply)
        case session(URLSession.AsyncBytes, HTTPURLResponse)

        var status: Int { switch self { case .near(let r): r.status; case .session(_, let http): http.statusCode } }
        var contentType: String? {
            switch self { case .near(let r): r.header("Content-Type"); case .session(_, let http): http.value(forHTTPHeaderField: "Content-Type") }
        }
        /// near.ai's own wait on a refusal, or any provider's.
        func header(_ name: String) -> String? {
            switch self { case .near(let r): r.header(name); case .session(_, let http): http.value(forHTTPHeaderField: name) }
        }
        /// Ends the connection, and with it a read in progress.
        func close() { switch self { case .near(let r): r.close(); case .session(let bytes, _): bytes.task.cancel() } }

        func wholeBody(onRead: () -> Void) async throws -> Data {
            var data = Data()
            switch self {
            case .near(let reply):
                do { for try await chunk in reply.body { data.append(chunk); onRead() } } catch { throw NearWire.networkError(error) }
            case .session(let bytes, _):
                for try await byte in bytes {
                    data.append(byte)
                    if data.count & 0x3FF == 0 { onRead() }
                }
            }
            return data
        }
    }

    /// The gate moved the turn to a newer record while the connection was made: nothing was written.
    private struct OnANewerRecord: Error {}

    /// `pin`: the gateway's attested key. nil only after "send anyway" with no gateway evidence.
    private func postSealed(_ request: URLRequest, pin: String?, lastLook: @escaping NearWire.LastLook) async throws -> NearWire.Reply {
        guard let url = request.url, let body = request.httpBody else { throw URLError(.badURL) }
        do {
            return try await wire.post(url, headers: request.allHTTPHeaderFields ?? [:], body: body, pin: pin, wait: .seconds(StreamStallWatchdog.headerWait), lastLook: lastLook)
        } catch is NearWire.PinRefused {
            throw LLMError(source: .provider(name: provider.name), userMessage: GatewayPinRefused.userMessage, httpStatus: nil, url: url,
                           requestHeaders: nil, requestBodyJSON: nil, messageHistory: nil, responseBody: nil, underlyingError: GatewayPinRefused())
        }
    }

    private func postPlain(_ request: URLRequest) async throws -> Reply {
        let (bytes, response) = try await urlSession.bytes(for: request, delegate: KeyedRedirectGuard.sendDelegate(for: request))
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return .session(bytes, http)
    }

    // MARK: - Errors

    private func encryptionFailedError(endpoint: URL, headers: [String: String], plaintextBody: Data) -> LLMError {
        LLMError(
            source: .provider(name: provider.name),
            userMessage: "the request couldn't be encrypted, so it wasn't sent. try again. if it keeps happening, re-verify from the lock icon.",
            httpStatus: nil, url: endpoint, requestHeaders: headers,
            requestBodyJSON: String(data: plaintextBody, encoding: .utf8).map { prettyPrintedJSON($0) },
            messageHistory: nil, responseBody: nil,
            underlyingError: E2EEError.encryptionFailed
        )
    }

    /// How long the connection of a whole sealed reply stays open behind the turn for its `[DONE]`: minutes were seen, and nothing waits.
    static let doneWait: TimeInterval = 180

    /// reply-machine.json G4: a stream that closed with neither [DONE] nor a finish_reason was cut short.
    static func turnEnd(finishReason: String?, streamed: Bool, sawDone: Bool) -> TurnEnd {
        switch finishReason {
        case "length": .length
        case "content_filter": .contentFilter
        case nil: streamed && !sawDone ? .endedWithoutDone : TurnEnd.none
        default: .stop
        }
    }

    /// A Messages `error` event after a 200: worded like the same error as an HTTP status.
    private func streamError(_ failure: AnthropicStreamDecoder.StreamError, endpoint: URL, headers: [String: String],
                             body: String?, response: String) -> LLMError {
        let status = failure.status ?? 500
        let envelope: [String: Any] = ["type": "error", "error": ["type": failure.type ?? "", "message": failure.message ?? ""]]
        let raw = (try? JSONSerialization.data(withJSONObject: envelope)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return plain(LLMError(
            source: .provider(name: provider.name),
            userMessage: apiErrorMessage(from: raw, httpStatus: status, provider: provider.name),
            httpStatus: status, url: endpoint, requestHeaders: headers, requestBodyJSON: body,
            messageHistory: nil, responseBody: response, underlyingError: nil
        ), raw: raw)
    }

    private func decryptionFailedError(endpoint: URL, headers: [String: String], body: String?) -> LLMError {
        LLMError(
            source: .provider(name: provider.name),
            userMessage: "the encrypted answer couldn't be decrypted, so it isn't shown. try again. if it keeps happening, re-verify from the lock icon.",
            httpStatus: nil, url: endpoint, requestHeaders: headers,
            requestBodyJSON: body, messageHistory: nil, responseBody: nil,
            underlyingError: E2EEError.decryptionFailed
        )
    }
}
