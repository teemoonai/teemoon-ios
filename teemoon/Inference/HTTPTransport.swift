//
//  HTTPTransport.swift
//  teemoon
//
//  The remote transport: one OpenAI-compatible chat/completions round-trip.
//
//  Per turn, in order:
//    1. wire-format request construction (messages, tools, extraParams)
//    2. auth (Bearer or provider-specific header)
//    3. optional field-level E2EE sealing (E2EEPeer/E2EEStreamCodec)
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
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "inference")

/// Streams chat completions from an OpenAI-compatible HTTP endpoint.
struct HTTPTransport: GenerationTransport {
    let provider: Provider
    let apiKey: String
    let teeContext: TEEContext?
    let tools: [any Tool]
    let urlSession: URLSession
    /// nil sends the provider's default. See `ReasoningEffort`.
    let effort: ReasoningEffort?
    /// Per-thread routing hint. See `SessionAffinity`.
    let affinityID: String?
    let streamIdle: TimeInterval
    /// Set only by the title request (`ChatTitleRequest`); a turn sends none, and adding one moves every turn's cache.
    let maxTokens: Int?
    /// The title request's lowest level: ignores developer mode's pick (`ReasoningLevel.chosen`).
    let lowestEffort: Bool
    /// Which E2EE version a sealed send uses: v4 (v3 only behind the `v3Only()` test seam).
    let e2eeVersions: E2EEVersionMemory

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
        e2eeVersions: E2EEVersionMemory = .shared
    ) {
        self.provider = provider
        self.apiKey = apiKey
        self.teeContext = teeContext
        self.tools = tools
        self.urlSession = urlSession
        self.effort = effort
        self.affinityID = affinityID
        self.streamIdle = streamIdle
        self.maxTokens = maxTokens
        self.lowestEffort = lowestEffort
        self.e2eeVersions = e2eeVersions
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
        guard let baseURL = provider.openAIBaseURL else {
            throw LLMError(
                source: .provider(name: provider.name),
                userMessage: "this server address isn't valid: \(provider.endpoint)",
                httpStatus: nil, url: nil, requestHeaders: nil, requestBodyJSON: nil,
                messageHistory: nil, responseBody: nil, underlyingError: nil
            )
        }
        let endpoint = baseURL.appendingPathComponent("chat/completions")
        let codec = teeContext?.e2eePeer.map { E2EEStreamCodec(peer: $0) }

        // 1. Wire-format request body (plaintext).
        let plaintextBody = try makeBody(messages: messages, includeTools: includeTools)
        let sentEffort = effortFields(for: messages) != nil

        // 2. Auth.
        var request = URLRequest(url: endpoint, timeoutInterval: StreamStallWatchdog.headerWait)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let headerName = provider.authHeaderName {
            if !apiKey.isEmpty { request.setValue(apiKey, forHTTPHeaderField: headerName) }
        } else if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if let affinityID, let header = SessionAffinity.header(for: provider) {
            request.setValue(affinityID, forHTTPHeaderField: header)
        }

        // 3. E2EE sealing. `codec != nil` means THIS turn promised sealing
        // (attested provider with an established E2EE peer), so a sealing
        // failure must fail CLOSED: throw before anything touches the wire.
        // This used to `try?` the encryption and fall through to sending
        // `plaintextBody` — cleartext to the provider under an E2EE promise.
        // The plaintext path below exists ONLY for `codec == nil`
        // (non-attested providers, which must keep sending normally).
        var isE2EEActive = false
        var bodyToSend = plaintextBody
        var v4Session: E2EEV4Session?
        if let codec {
            if e2eeVersions.version == E2EEV4.version {
                let sealed = try e2eeV4SealedBody(plaintextBody, peer: codec.peer,
                                                  model: teeContext?.attestation.attestedModelName ?? provider.model,
                                                  endpoint: endpoint, request: &request)
                bodyToSend = sealed.body
                v4Session = sealed.session
            } else {
                bodyToSend = try e2eeSealedBody(plaintextBody, codec: codec,
                                                model: teeContext?.attestation.attestedModelName ?? provider.model,
                                                endpoint: endpoint, request: &request)
            }
            isE2EEActive = true
        }
        request.httpBody = bodyToSend

        // 4. One plain request. A sealed one arms its model here, before any reply: errors and stops count.
        if isE2EEActive { teeContext?.noteSealedRequest() }
        let sentAt = Date()
        let refusalsBefore = GatewayPin.refusals(of: urlSession)
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do {
            (bytes, response) = try await urlSession.bytes(for: request)
        } catch {
            throw GatewayPin.transportError(error, session: urlSession, refusalsBefore: refusalsBefore,
                                            provider: provider, url: request.url)
        }
        let responseAt = Date()
        onResponse()
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        let requestHeaders = request.allHTTPHeaderFields ?? [:]
        let prettyBody = String(data: plaintextBody, encoding: .utf8).map { prettyPrintedJSON($0) }
        // What ACTUALLY went out. Only meaningful when sealing changed the
        // bytes — `bodyToSend` is `plaintextBody` when E2EE is off, and showing
        // the same text twice under two different labels would be worse than
        // showing it once.
        let sealedBody = isE2EEActive
            ? String(data: bodyToSend, encoding: .utf8).map { prettyPrintedJSON($0) }
            : nil

        if http.statusCode >= 400 {
            var drainer = ErrorDrainer(
                status: http.statusCode, providerName: provider.name,
                requestURL: endpoint, requestHeaders: requestHeaders, requestBody: plaintextBody
            )
            var errorBody = Data()
            for try await byte in bytes { errorBody.append(byte) }
            if sentEffort, ReasoningEffort.isRefusal(status: http.statusCode, body: errorBody) {
                // Sent again without it; `bodyFields` now returns nil for this model.
                ReasoningEffort.noteRefused(by: provider)
                return try await runTurn(messages: messages, includeTools: includeTools,
                                         onResponse: onResponse, onPartialContent: onPartialContent)
            }
            drainer.append(errorBody)
            throw drainer.makeLLMError(underlyingError: nil)
        }

        let parser = SSEStreamParser(hasTools: !tools.isEmpty,
                                     tools: tools.map(GenerationEngine.recoverySpec))
        // A sealed turn's reply is opened whole, strictly (E2EE v3), before the parser sees it: a protected field of
        // the wrong type or one that does not open fails the turn. The parser never sees ciphertext.
        let opener = (isE2EEActive && v4Session == nil ? codec : nil).map { E2EEReplyOpener(peer: $0.peer) }
        let v4Opener = v4Session.map { E2EEV4StreamOpener(session: $0) }
        let sealedReply = opener != nil || v4Opener != nil

        // The request timeout above covers the wait for headers; from here a
        // stream that stops for `streamIdle` is dead.
        let stall = StreamStallWatchdog(limit: streamIdle)
        let dataTask = bytes.task
        let stallWatch = stall.watch { dataTask.cancel() }
        defer { stallWatch.cancel() }

        let isSSE = (http.value(forHTTPHeaderField: "Content-Type") ?? "").contains("text/event-stream")
        var toolCallRoundDetected = false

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

        if isSSE {
            // Manual line assembly (split on \n, strip trailing \r):
            // preserves blank lines for `rawResponseText` while feeding
            // the parser the same non-empty lines `bytes.lines` yielded.
            var lineBuffer = [UInt8]()
            func processLine() throws {
                if lineBuffer.last == 0x0D { lineBuffer.removeLast() }
                let line = String(decoding: lineBuffer, as: UTF8.self)
                lineBuffer.removeAll(keepingCapacity: true)
                rawResponseText += line + "\n"
                guard !line.isEmpty else { return }
                // inference-sdk #169: the stream ends at [DONE]; nothing after it is opened or parsed.
                if sealedReply, parser.sawDone { return }
                var opened = line
                if let opener {
                    do { opened = try opener.openSSELine(line) } catch {
                        throw decryptionFailedError(endpoint: endpoint, headers: requestHeaders, body: prettyBody)
                    }
                } else if let v4Opener {
                    do {
                        guard let plain = try Self.openV4SSELine(line, opener: v4Opener) else { return }
                        opened = plain
                    } catch {
                        throw decryptionFailedError(endpoint: endpoint, headers: requestHeaders, body: prettyBody)
                    }
                }
                let (_, detected) = parser.consume(Data((opened + "\n\n").utf8))
                if detected { toolCallRoundDetected = true }
                #if DEBUG
                WireTrace.record(turn: wireTurn,
                                 raw: parser.accumulatedContent.count,
                                 visible: parser.visibleContent.count,
                                 reasoning: parser.accumulatedReasoning.count)
                #endif
                // `visibleContent`, not `accumulatedContent`: the parser elides
                // tool-call markup regions as they stream, so this is safe to
                // show mid-region — and prose AFTER a closed tool call keeps
                // streaming instead of arriving in one batch at end of turn
                // (the old sticky-suppression defect, StreamSuppressionTests).
                if parser.toolCallStates.isEmpty && !parser.visibleContent.isEmpty {
                    onPartialContent(parser.visibleContent)
                }
            }
            do {
                for try await byte in bytes {
                    if byte == 0x0A {
                        stall.touch()
                        try processLine()
                        // Stop after the [DONE] *event*, not the [DONE] line.
                        // An SSE event is `data: [DONE]\n\n` — the trailing blank
                        // line is in the signed payload (see
                        // Fixtures/nearai_signed_response.json). Breaking on the
                        // data line dropped that "\n" and failed content binding
                        // on live streams (the "reply didn't check out" caption).
                        // A keep-alive server never closes; once the terminator
                        // is in `rawResponseText` we can leave.
                        if parser.sawDone, rawResponseText.hasSuffix("\n\n") { break }
                    } else {
                        lineBuffer.append(byte)
                        if lineBuffer.count & 0x3FF == 0 { stall.touch() }
                    }
                }
            } catch where stall.didFire {
                throw URLError(.timedOut)
            }
            if !parser.sawDone, !lineBuffer.isEmpty { try processLine() }
            // v4: complete only after an authenticated encrypted_end.
            if let v4Opener {
                do { try v4Opener.finish() } catch {
                    throw decryptionFailedError(endpoint: endpoint, headers: requestHeaders, body: prettyBody)
                }
            }
            // Stream closed right after `data: [DONE]\n` with no terminator.
            // The signed form still includes the event's blank line.
            if parser.sawDone, !rawResponseText.hasSuffix("\n\n") {
                rawResponseText += "\n"
            }
            sawDoneOnWire = parser.sawDone
            // Stream ended without [DONE]: give the parser a chance to
            // resolve buffered text-based tool calls.
            if !toolCallRoundDetected {
                let (_, detected) = parser.consume(Data("data: [DONE]\n\n".utf8))
                if detected { toolCallRoundDetected = true }
            }
        } else {
            // Non-streaming JSON (E2EE servers force stream=false; also any
            // provider that ignores the stream flag).
            var data = Data()
            do {
                for try await byte in bytes {
                    data.append(byte)
                    if data.count & 0x3FF == 0 { stall.touch() }
                }
            } catch where stall.didFire {
                throw URLError(.timedOut)
            }
            rawResponseText = String(decoding: data, as: UTF8.self)
            var payload = data
            if let v4Session {
                do {
                    guard let outer = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        throw E2EEV4Error.badFrame
                    }
                    payload = try JSONSerialization.data(withJSONObject: try E2EEV4.openResponse(outer, session: v4Session))
                } catch {
                    throw decryptionFailedError(endpoint: endpoint, headers: requestHeaders, body: prettyBody)
                }
            } else if let opener, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                do { payload = try JSONSerialization.data(withJSONObject: try opener.openChat(json, streaming: false)) } catch {
                    throw decryptionFailedError(endpoint: endpoint, headers: requestHeaders, body: prettyBody)
                }
            }
            let detected = try consumeNonStreamingResponse(
                payload, into: parser, endpoint: endpoint, headers: requestHeaders, body: prettyBody
            )
            if detected { toolCallRoundDetected = true }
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
        let verify: (@Sendable () async -> ResponseVerification?)? = {
            guard let ctx else {
                logger.debug("[TEE] verification skipped — no attestation context")
                return nil
            }
            guard let chatID else {
                logger.debug("[TEE] verification skipped — no chat ID in response")
                return nil
            }
            return { await TEESignatureVerifier.verify(chatID: chatID, ctx: ctx, exchange: exchange) }
        }()

        return TurnOutput(
            content: content,
            reasoning: parser.accumulatedReasoning,
            toolCalls: toolCallRoundDetected ? parser.toolCallStates : [:],
            isTextBasedToolCall: toolCallRoundDetected && isTextBased,
            completionTokens: parser.completionTokens,
            finish: Self.turnEnd(finishReason: parser.lastFinishReason, streamed: isSSE, sawDone: sawDoneOnWire),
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
            "messages": messages,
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

    /// Seals one request body for an E2EE turn, adding the codec's headers to
    /// `request`. Both failure modes — encryption THROWING, and
    /// `encryptedBodyIfChanged` returning nil because the body came back
    /// unchanged (a parse failure inside `encryptRequestBody`) — become a
    /// thrown `LLMError`, so a caller can never fall back to sending the
    /// plaintext body under an E2EE promise. Internal (not private) so the
    /// regression tests can drive each mode directly.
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

    func e2eeSealedBody(_ plaintextBody: Data, codec: E2EEStreamCodec, model: String? = nil,
                        endpoint: URL, request: inout URLRequest) throws -> Data {
        // Sealed only to chat/completions, only with allow-listed keys, never asking for a plaintext reply field.
        let body = try? JSONSerialization.jsonObject(with: plaintextBody)
        guard endpoint.path.hasSuffix("/chat/completions"), Self.isSealable(body) else {
            logger.error("[E2EE] the sealed request carries a key outside the allow-list — NOT sent")
            throw encryptionFailedError(endpoint: endpoint, headers: request.allHTTPHeaderFields ?? [:],
                                        plaintextBody: plaintextBody)
        }
        // Names the attested id like v4; re-encoded only when it differs, so a matching body keeps its bytes.
        var toSeal = plaintextBody
        if let model, var inner = body as? [String: Any], inner["model"] as? String != model {
            inner["model"] = model
            toSeal = try JSONSerialization.data(withJSONObject: inner, options: .sortedKeys)
        }
        let sealed: Data?
        do {
            sealed = try codec.encryptedBodyIfChanged(toSeal)
        } catch {
            // Mode 1: encryption itself threw (bad key, RNG failure, …).
            logger.error("[E2EE] encryption threw — request NOT sent: \(error)")
            throw encryptionFailedError(endpoint: endpoint,
                                        headers: request.allHTTPHeaderFields ?? [:],
                                        plaintextBody: plaintextBody)
        }
        guard let sealed else {
            // Mode 2: the body came back byte-identical — nothing was sealed.
            logger.error("[E2EE] encryption returned unchanged body — request NOT sent")
            throw encryptionFailedError(endpoint: endpoint,
                                        headers: request.allHTTPHeaderFields ?? [:],
                                        plaintextBody: plaintextBody)
        }
        for (k, v) in codec.headers { request.setValue(v, forHTTPHeaderField: k) }
        return sealed
    }

    /// Seals the whole chat body as v4 under `model`, the attested id (v4 refuses aliases). Fails closed like v3:
    /// a body outside the allow-list, another path, or a seal that throws sends nothing.
    func e2eeV4SealedBody(_ plaintextBody: Data, peer: E2EEPeer, model: String,
                          endpoint: URL, request: inout URLRequest) throws -> E2EEV4SealedRequest {
        let body = try? JSONSerialization.jsonObject(with: plaintextBody)
        guard endpoint.path == E2EEV4.chatPath, Self.isSealable(body), var inner = body as? [String: Any] else {
            logger.error("[E2EE] the v4 request is outside the allow-list or path — NOT sent")
            throw encryptionFailedError(endpoint: endpoint, headers: request.allHTTPHeaderFields ?? [:],
                                        plaintextBody: plaintextBody)
        }
        inner["model"] = model
        let sealed: E2EEV4SealedRequest
        do {
            sealed = try E2EEV4.sealChat(inner, peer: peer)
        } catch {
            logger.error("[E2EE] v4 encryption threw — request NOT sent: \(error)")
            throw encryptionFailedError(endpoint: endpoint, headers: request.allHTTPHeaderFields ?? [:],
                                        plaintextBody: plaintextBody)
        }
        for (k, v) in sealed.headers { request.setValue(v, forHTTPHeaderField: k) }
        return sealed
    }

    /// One v4 SSE line, opened into a plaintext `data:` line for the parser; nil for nothing to parse (a comment, the
    /// end frame). Any other SSE field, a plaintext chunk or an abort throws.
    static func openV4SSELine(_ line: String, opener: E2EEV4StreamOpener) throws -> String? {
        if line.hasPrefix(":") { return nil }
        guard line.hasPrefix("data:") else { throw E2EEV4Error.unexpectedOuter("sse") }
        var payload = line.dropFirst(5)
        if payload.first == " " { payload = payload.dropFirst() }
        switch try opener.open(data: String(payload)) {
        case nil: return "data: [DONE]"
        case .end?: return nil
        case .event(let object)?:
            return "data: " + String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }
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

    /// reply-machine.json G4: a stream that closed with neither [DONE] nor a finish_reason was cut short.
    static func turnEnd(finishReason: String?, streamed: Bool, sawDone: Bool) -> TurnEnd {
        switch finishReason {
        case "length": .length
        case "content_filter": .contentFilter
        case nil: streamed && !sawDone ? .endedWithoutDone : TurnEnd.none
        default: .stop
        }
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
