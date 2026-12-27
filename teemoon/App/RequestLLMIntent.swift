import AppIntents
import SwiftData
import SwiftUI

/// Siri/Shortcuts entry point.
///
/// Uses the same `ConfidentialSession` turn API as the chat UI (`prepareTurn`
/// / `generate` / `finishTurn`), so an attested provider is sealed and
/// verified. The thread is still ephemeral — intents do not share the app's
/// SwiftData store — so the reply is spoken and discarded.
struct RequestLLMIntent: AppIntent {
    static var title: LocalizedStringResource = "new chat"
    static var description: LocalizedStringResource = "start a new chat"
    
    @Parameter(title: "Continuous Chat", default: true)
    var continuous: Bool
    
    @Parameter(title: "message", requestValueDialog: IntentDialog("chat"))
    var prompt: String

    static var parameterSummary: some ParameterSummary {
        Summary("new chat with \(\.$prompt)") {
            // shortcuts additional parameters
            \.$continuous
        }
    }
    
    var maxCharacters: Int? {
        if continuous {
            return 300
        }
        
        return nil
    }
    
    var systemPrompt: String {
        if continuous {
            return "\n you never reply with more than FOUR sentences even if asked to."
        }
        
        return ""
    }
    
    // Held across continuous-mode re-prompts to carry the multi-turn context,
    // and intentionally never inserted into the store — the reply is spoken and
    // discarded (see the type header).
    let thread = Thread()

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let llm = ChatGeneration()
        let settings = AppSettings()
        // The turn's own copy: its selection is this turn's, whatever is picked in the app meanwhile.
        let providers = ProviderStore()
        let session = ConfidentialSession(providers: providers)
        
        if prompt.isEmpty {
            if let output = thread.messages.last?.content {
                // Empty input ends a continuous-mode chat; repeat the last reply.
                return .result(value: output, dialog: "Okay, ending here.")
            } else {
                throw $prompt.requestValue("chat")
            }
        }

        let output: String
        switch await Self.answer(prompt: prompt, in: thread, systemPrompt: systemPrompt, maxCharacters: maxCharacters,
                                 llm: llm, settings: settings, providers: providers, saved: ProviderStore.app ?? providers, session: session) {
        case .refusal(let said): return .result(value: said, dialog: "\(said)")
        case .reply(let reply): output = reply
        }
        let responseMessage = Message(role: .assistant, content: output, thread: thread)
        thread.messages.append(responseMessage)
        await MainActor.run { ChatSearchService.shared.didWrite(responseMessage) }

        if continuous {
            throw $prompt.requestValue("\(output)")
        }
        
        return .result(value: output, dialog: "\(output)")
    }

    /// What a Shortcuts turn says: a refusal or stop to read out as it is, or the reply. The whole turn as perform()
    /// runs it, so a test drives the call itself (RoundGateTests, item 2).
    enum Answer: Equatable { case refusal(String), reply(String) }

    /// `saved`: the places as they are saved now, read by the last look; never `providers` in the app (a copy).
    @MainActor
    static func answer(prompt: String, in thread: Thread, systemPrompt: String, maxCharacters: Int?, llm: ChatGeneration,
                       settings: AppSettings, providers: ProviderStore, saved: ProviderStore,
                       session: ConfidentialSession) async -> Answer {
        guard let provider = providers.activeProvider else {
            let error = "No provider configured. Open the app and set up a provider first."
            return .refusal(error)
        }

        // Same gate as the chat composer: a keyed provider with no stored key
        // would go out with no auth header and come back as a validation error.
        // Before `prepareTurn`: nothing is asked or waited for on behalf of a send that can't go.
        guard providers.hasCredential(for: provider) else {
            let refusal = "\(provider.name) needs an API key — open teemoon to add one."
            return .refusal(refusal)
        }
        // And the same for a setup saved before its model was picked.
        if ChatViewModel.mustRefuseMissingModel(provider: provider) { return .refusal(SetupCopy.chooseModelInApp(provider.name)) }
        let place = ConfidentialSession.TurnPlace(provider)
        // Read with the address, before the wait: never read the key again for the request or the last look.
        let apiKey = providers.credential(for: provider)
        let sentTo = SendTap.Place(provider, key: apiKey)
        let teeContext = await session.prepareTurn(for: place)
        // Fail-closed send gate: the chat UI consults
        // `session.sendPolicy` before generating; this headless entry point
        // must consult the SAME canonical gate. A record merely EXISTING is
        // not a verified record — without this check a session whose
        // attestation failed verification (or produced no E2EE key) still
        // sent via Siri. Nothing is sent on refusal; no outcome is recorded
        // because no request was made.
        if let refusal = Self.refusalDialog(
            policy: session.sendPolicy,
            providerIsAttested: provider.capabilities.contains(.attestation),
            canSeal: teeContext?.e2eePeer != nil
        ) {
            return .refusal(refusal)
        }
        // Same hold as the composer: `prepareTurn` waited for the verdicts;
        // one still missing is not a pass.
        if provider.capabilities.contains(.attestation), session.sendPending {
            let refusal = "Verification is still running — try again in a moment."
            return .refusal(refusal)
        }
        let message = Message(role: .user, content: prompt, thread: thread,
                              isE2EE: session.canSeal)
        thread.messages.append(message)
        // Siri/Shortcuts is chat-mutation site 5 (see ChatSearchService); it
        // can't route through ChatViewModel. A no-op today — the index drops
        // this detached, never-persisted thread — kept so a future persisting
        // intent isn't silently unindexed.
        await MainActor.run { ChatSearchService.shared.didWrite(message) }
        llm.onReplyVerified = { [weak session] verification in session?.recordVerification(verification) }
        // The chat's two gates: nobody is asked here, so a block before the first request or a hard failure between
        // two rounds ends the turn. The verdict sink stays the one set above (a turn context would replace it).
        var turn = ChatGeneration.TurnContext()
        turn.onReplyVerified = llm.onReplyVerified
        let gates = TurnGates(session: session, place: place, sentTo: sentTo, providers: saved, seal: TurnSeal(teeContext))
        turn.seal = gates.seal
        turn.roundGate = { await gates.beforeNext() }
        turn.handOverGate = { gates.beforeFirst() }
        turn.placeStands = { gates.placeStillSaved }
        turn.retryGate = { await gates.beforeRetry() }
        turn.placeLeft = { gates.placeLeft }
        let result = await llm.generateTurn(
            provider: provider,
            thread: thread,
            systemPrompt: settings.systemPrompt + systemPrompt,
            groundingAPIKey: provider.capabilities.contains(.builtInGrounding)
                ? nil : settings.groundingAPIKey,
            apiKey: apiKey,
            teeContext: teeContext,
            turn: turn
        )
        var output = result.output
        await Task.yield()
        if result.withdrawn {
            session.abandonTurn(for: place, reason: result.error?.userMessage)
        } else {
            session.finishTurn(for: place, debugInfo: llm.lastRequestDebugInfo, error: llm.lastError)
        }
        // Stopped between two rounds: the block's own words, never half an answer read out as the reply.
        if let stopped = result.stoppedBetweenRounds {
            return .refusal(stopped)
        }

        // A failed request leaves `output` empty; without this Siri would speak
        // an empty string (silence), and continuous mode would ask a blank
        // follow-up. Say what went wrong and stop.
        if let dialog = Self.failureDialog(errorMessage: llm.lastError?.userMessage,
                                           output: output) {
            return .refusal(dialog)
        }

        let maxCharacters = maxCharacters ?? .max
        if output.count > maxCharacters {
            output = String(output.prefix(maxCharacters)).trimmingCharacters(in: .whitespaces) + "…"
        }
        
        return .reply(output)
    }

    static var openAppWhenRun: Bool = false

    /// The intent's refuse/proceed decision, pure so the regression tests can
    /// pin it. Returns the spoken refusal, or nil to proceed to `generate`.
    ///
    /// - `.block` refuses, same as the chat UI.
    /// - `.confirm` ALSO refuses: a headless Siri intent cannot show the
    ///   confirmation modal, so confirm-to-proceed degrades to refuse.
    /// - An attestation-capable provider without an E2EE peer refuses too —
    ///   the transport would run with a nil codec and send plaintext under an
    ///   E2EE promise (see `ChatViewModel.mustRefuseUnsealedSend`).
    /// - Non-attested providers proceed normally (their policy is `.allow`
    ///   and `canSeal` is not required of them).
    static func refusalDialog(policy: TrustSendPolicy,
                              providerIsAttested: Bool,
                              canSeal: Bool) -> String? {
        if policy != .allow || (providerIsAttested && !canSeal) {
            return "This chat can't be verified right now — open teemoon to check the connection."
        }
        return nil
    }

    /// The spoken message when a Siri turn produced nothing usable, or nil to
    /// speak the reply. Pure so a test can pin it: a failed request must say
    /// something — an empty string is spoken as silence, and in continuous mode
    /// becomes a blank follow-up question.
    static func failureDialog(errorMessage: String?, output: String) -> String? {
        if let errorMessage { return "Sorry — \(errorMessage)" }
        if output.isEmpty { return "No response came back. Please try again." }
        return nil
    }
}

struct NewChatShortcut: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RequestLLMIntent(),
            phrases: [
                "Start a new chat with \(.applicationName)",
                "Start a \(.applicationName) chat",
                "Chat with \(.applicationName)",
                "Ask \(.applicationName) a question"
            ],
            shortTitle: "new chat",
            systemImageName: "bubble"
        )
    }
}
