//
//  SendQuestion.swift
//  teemoon
//
//  The send gate's question, a system alert. iOS never redraws an alert that is up: when a check ended under it, it went on saying
//  "still checking" and offering "send anyway" (2026-12-24). So the question on screen is frozen as it was raised, and when what is asked
//  changes, the old alert is taken down and the new one raised once the old one has really gone.
//

import SwiftUI

/// Which question is on screen, and when the next one may come up. `due` is what the session asks now; `shown` is what the alert says.
@MainActor @Observable
final class SendQuestionPresenter {
    /// What the screen is asked. Tests plant it.
    struct Screen {
        /// An alert is up, arriving or leaving.
        var alertIsUp: @MainActor () -> Bool = { PresentationProbe.alertIsUp() }
        /// A sheet or cover came up meanwhile: no alert of the chat's could.
        var covered: @MainActor () -> Bool = { PresentationProbe.somethingPresented() }
        var inFront: @MainActor () -> Bool = { PresentationProbe.isInFront() }
        /// One look at the screen to the next. Not a wait for the alert: how long that takes is the system's, so it is looked for.
        var tick: @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(16)) }
    }

    private(set) var shown: E2EEAsk?
    @ObservationIgnored private var due: E2EEAsk?
    @ObservationIgnored private var turning: Task<Void, Never>?
    @ObservationIgnored private let screen: Screen
    /// The question can't come up again: nobody could answer it, so what waits on it must not wait.
    @ObservationIgnored var onUnaskable: () -> Void = {}

    init(screen: Screen = Screen()) { self.screen = screen }

    /// What is asked now, nil for nothing. Never a dismissal by the user.
    func follow(_ ask: E2EEAsk?) {
        due = ask
        guard ask != shown else { return }
        if shown == nil, turning == nil { shown = ask; return }
        shown = nil
        turnOver()
    }

    /// The system took the alert down for a tap. False when it was already coming down for new words: that is no dismissal.
    func closed() -> Bool {
        guard shown != nil else { return false }
        shown = nil
        due = nil
        turnOver()   // one raised right after waits for this one to go
        return true
    }

    func stop() { turning?.cancel() }

    private func turnOver() {
        guard turning == nil else { return }
        turning = Task { [weak self] in await self?.raiseOnceGone() }
    }

    /// `presentedViewController` is nil only when the dismissal has ended, and an alert raised before that is dropped by the system. Whatever
    /// changed meanwhile, the question raised is the one due then, or none.
    private func raiseOnceGone() async {
        defer { turning = nil }
        var dropped = 0
        while !Task.isCancelled {
            var clear = 0
            while clear < 2, !Task.isCancelled {
                await screen.tick()
                clear = screen.alertIsUp() || due != nil && !screen.inFront() ? 0 : clear + 1
            }
            guard !Task.isCancelled, let next = due else { return }
            guard dropped < 3, !screen.covered() else {
                due = nil
                onUnaskable()
                return
            }
            shown = next
            // Seen coming up, or raised again.
            for _ in 0..<60 {
                await screen.tick()
                guard shown == next, !Task.isCancelled else { break }
                if screen.alertIsUp() { return }
            }
            if shown == next { shown = nil; dropped += 1 }
        }
    }
}

/// The alert on a clear view of its own, so its tint reaches the alert's buttons and not the chat.
struct SendQuestion: View {
    /// A question is wanted; it stays true while one gives way to the next.
    @Binding var isDue: Bool
    /// What the session asks now, nil when none is due.
    let ask: E2EEAsk?
    let onUnaskable: () -> Void
    /// A tapped button and the question it was drawn for: the words that were read, never the session's of the moment.
    let answer: (E2EESendChoice, E2EEAsk) -> Void
    @State private var presenter = SendQuestionPresenter()
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let shown = presenter.shown
        let isLarge = textSize.isAccessibilitySize
        Color.clear.alert((isLarge ? shown?.largeTextTitle : shown?.title) ?? "", isPresented: Binding(get: { presenter.shown != nil },
                                                                 set: { if !$0, presenter.closed() { isDue = false } })) {
            if let shown {
                ForEach(shown.choices, id: \.label) { choice in
                    Button(isLarge ? choice.largeTextLabel : choice.label, role: choice.role) { answer(choice, shown) }
                }
            }
        } message: {
            Text(shown?.message ?? "")
        }
        .onAppear {
            presenter.onUnaskable = onUnaskable
            presenter.follow(ask)
        }
        .onChange(of: ask) { _, now in
            presenter.onUnaskable = onUnaskable
            presenter.follow(now)
        }
        .onDisappear { presenter.stop() }
    }
}

private extension E2EESendChoice {
    var role: ButtonRole? {
        switch self {
        case .sendAnyway: isDestructive ? .destructive : nil
        case .dontSend, .wait: .cancel
        case .retryVerification, .sendSealedUnconfirmed, .fixKey: nil
        }
    }
}
