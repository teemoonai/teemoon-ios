//
//  GenerationActivityChipView.swift
//  teemoon

import SwiftUI

/// Unified activity indicator shown during LLM generation before output tokens arrive.
/// In order: the gate's wait, the provider's, thinking once the model writes, then its tools' (docs/MOTION.md has its motion).
struct GenerationActivityChipView: View {
    @Environment(\.themeMotion) private var motion
    enum ActivityState: Equatable {
        case thinking
        /// Think Harder, while the old reply waits dimmed above.
        case thinkingHarder
        case searching
        case sourcesFound(Int)
        /// The request is out and its model has not written a word (`ModelText`).
        case waitingForProvider(String)
        /// An on-device engine loading, in EngineLoadLine's words.
        case loadingModel(String)
        /// The attestation gate holds the send: nothing has left yet.
        case waitingForVerification

        init(_ phase: PendingReplyPhase) {
            switch phase {
            case .waitingForVerification: self = .waitingForVerification
            case .waitingForProvider(let name): self = .waitingForProvider(name)
            case .thinking: self = .thinking
            case .thinkingHarder: self = .thinkingHarder
            case .loadingModel(let line): self = .loadingModel(line)
            }
        }

        /// The streaming view's chip: a tool at work, else the turn's phase. `leading`: ChatGeneration.livePhase.
        @MainActor static func live(_ llm: ChatGeneration, at now: Date, leading: Bool, thinkingHarder: Bool) -> ActivityState {
            guard llm.isExecutingTools else { return .init(llm.livePhase(at: now, leading: leading, thinkingHarder: thinkingHarder)) }
            return llm.groundingSources.isEmpty ? .searching : .sourcesFound(llm.groundingSources.count)
        }
    }

    static let waitingForVerificationLabel = "waiting for verification…"

    let state: ActivityState
    var elapsedTime: TimeInterval?
    @State private var chipOpacity: Double = ChipBreath.shared.opacity(at: Date())
    @State private var breathing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Scaled with the text, so a wrapped label's corners stay inside `ChipShape`'s rounding.
    @ScaledMetric(relativeTo: .caption) private var horizontalPadding: CGFloat = 10
    @ScaledMetric(relativeTo: .caption) private var verticalPadding: CGFloat = 5
    @ScaledMetric(relativeTo: .caption) private var cornerRadius: CGFloat = 13

    private var isActive: Bool {
        switch state {
        case .thinking, .thinkingHarder, .searching, .waitingForProvider, .loadingModel, .waitingForVerification: return true
        case .sourcesFound: return false
        }
    }

    private var iconName: String {
        switch state {
        case .thinking: return "sparkles"
        case .thinkingHarder: return "brain"
        case .searching, .sourcesFound: return "globe"
        case .waitingForProvider: return "hourglass"
        case .loadingModel: return "cpu"
        case .waitingForVerification: return "lock.shield"
        }
    }

    private var label: String { Self.label(for: state, elapsed: elapsedTime) }

    static func label(for state: ActivityState, elapsed elapsedTime: TimeInterval?) -> String {
        switch state {
        case .thinking:
            return ThinkingClock.liveLabel(elapsed: elapsedTime)
        case .thinkingHarder:
            if let t = elapsedTime, t >= 1 { return "thinking harder… \(Int(t))s" }
            return "thinking harder…"
        case .searching: return "searching…"
        case .sourcesFound(let n): return "\(n) source\(n == 1 ? "" : "s")"
        case .waitingForProvider(let name):
            return ProviderWait.label(providerName: name, elapsed: elapsedTime)
        case .loadingModel(let line): return line
        case .waitingForVerification: return waitingForVerificationLabel
        }
    }


    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: iconName)
                // .id forces SwiftUI to treat an icon swap as a new view,
                // so the transition crossfades rather than snapping.
                .id(iconName)
                .font(.caption2)
                .transition(motion.arrival(growFrom: 0.8))
            Text(label)
                .font(.caption)
                .fontWeight(.medium)
                // The per-second tick must be LAYOUT-INERT. This label lives
                // inside the transcript's content, and the follow answers
                // every content-size change with a scrollTo — an animated
                // width change here meant ~15 frames of size flutter per
                // second, and the follow rode each one: the chip visibly
                // bounced through the whole reasoning phase. Monospaced
                // digits hold the width between ticks; the update applies
                // without animation, so a digit-count change is one discrete
                // step, not a chase.
                .monospacedDigit()
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .foregroundStyle(.secondary)
        // Not a Capsule: a wrapped label (large text, narrow phone) must not reach past rounded ends.
        // The clip keeps the new label inside while the state spring resizes the shape.
        .background(ChipShape(maxRadius: cornerRadius).fill(.fill))
        .clipShape(ChipShape(maxRadius: cornerRadius))
        // One element with a stable id so a UI test can ask "is the chip on
        // screen right now" without matching on label text — "thinking…"
        // also appears in the collapsible reasoning block above, and matching
        // that would report the chip as present when it isn't.
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat.activityChip")
        .opacity(reduceMotion ? 1 : chipOpacity)
        .animation(.spring(duration: 0.35, bounce: 0.1), value: state)
        .onAppear { startBreathing(since: ChipBreath.shared.appear(at: Date())) }
        .onDisappear {
            breathing = false
            ChipBreath.shared.leave(at: Date())
        }
        .onChange(of: isActive) { _, active in
            if active { startBreathing(since: Date()) } else { stopBreathing() }
        }
    }

    /// `began`: when the breath started, which may be an earlier chip's (ChipBreath): the leg under way is finished first,
    /// then the breath repeats. Reduce Motion: the chip holds still.
    private func startBreathing(since began: Date) {
        guard isActive, !reduceMotion else {
            chipOpacity = 1.0
            return
        }
        breathing = true
        let elapsed = Date().timeIntervalSince(began)
        guard elapsed > 0.05 else {
            chipOpacity = 1.0
            breathe(from: 1.0)
            return
        }
        let leg = ChipBreath.leg(after: elapsed)
        withAnimation(.easeInOut(duration: leg.left)) {
            chipOpacity = leg.end
        } completion: {
            if breathing { breathe(from: leg.end) }
        }
    }

    private func breathe(from opacity: Double) {
        withAnimation(.easeInOut(duration: ChipBreath.legSeconds).repeatForever(autoreverses: true)) {
            chipOpacity = opacity == 1.0 ? ChipBreath.dim : 1.0
        }
    }

    private func stopBreathing() {
        breathing = false
        withAnimation(.easeInOut(duration: 0.15)) {
            chipOpacity = 1.0
        }
    }
}

/// The chip's breath as a clock, so the streaming view's chip goes on where the pending row's was: they are two views at
/// one place, and a breath of its own started the second one bright again (docs/MOTION.md).
struct ChipBreath {
    static let legSeconds: TimeInterval = 0.85
    static let dim = 0.4
    /// A chip that comes this soon after another continues it.
    static let gap: TimeInterval = 0.3

    @MainActor static var shared = ChipBreath()

    private var began: Date?
    private var shown = 0
    private var left: Date?

    /// A chip is on screen; returns when its breath began.
    mutating func appear(at now: Date) -> Date {
        let start = running(at: now) ?? now
        began = start
        shown += 1
        return start
    }

    mutating func leave(at now: Date) {
        shown = max(0, shown - 1)
        if shown == 0 { left = now }
    }

    /// The breath a chip that appears `now` joins, or nil: it starts its own.
    func running(at now: Date) -> Date? {
        if shown > 0 { return began }
        return left.map { now.timeIntervalSince($0) <= Self.gap } == true ? began : nil
    }

    /// The opacity a chip that appears `now` starts at.
    func opacity(at now: Date) -> Double {
        running(at: now).map { Self.opacity(after: now.timeIntervalSince($0)) } ?? 1
    }

    static func opacity(after elapsed: TimeInterval) -> Double {
        let leg = Self.leg(after: elapsed)
        let done = UnitCurve.easeInOut.value(at: 1 - leg.left / legSeconds)
        return leg.end == dim ? 1 - (1 - dim) * done : dim + (1 - dim) * done
    }

    /// The leg under way: down to `dim` first, then back up, and what is left of it.
    static func leg(after elapsed: TimeInterval) -> (end: Double, left: TimeInterval) {
        let legs = max(0, elapsed) / legSeconds
        return (Int(legs) % 2 == 0 ? dim : 1, (1 - (legs - legs.rounded(.down))) * legSeconds)
    }
}

/// A capsule on one line; past that, a rounded rectangle with the one-line rounding.
struct ChipShape: Shape {
    let maxRadius: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: min(maxRadius, rect.height / 2, rect.width / 2), style: .circular)
    }
}

#Preview("Activity Chip") {
    VStack(alignment: .leading, spacing: 16) {
        GenerationActivityChipView(state: .thinking)
        GenerationActivityChipView(state: .thinking, elapsedTime: 45)
        GenerationActivityChipView(state: .searching)
        GenerationActivityChipView(state: .sourcesFound(1))
        GenerationActivityChipView(state: .sourcesFound(5))
        GenerationActivityChipView(state: .waitingForProvider("fireworks"), elapsedTime: 12)
        GenerationActivityChipView(state: .waitingForVerification, elapsedTime: 4)
        GenerationActivityChipView(state: .loadingModel(EngineLoadLine.preparingForImages), elapsedTime: 8)
    }
    .padding()
    .frame(maxWidth: .infinity, alignment: .leading)
    .preferredColorScheme(.dark)
}
