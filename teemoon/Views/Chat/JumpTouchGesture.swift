//
//  JumpTouchGesture.swift
//  teemoon
//
//  The jump character's touch: a UIKit recognizer that reads the finger at touch-down. The system gesture gate holds a
//  low touch from views (SwiftUI gestures included) until it times out; it does not hold recognizers.
//  Evidence and the gate's numbers: JumpTouchTests.
//

#if os(iOS)

import Observation
import os
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

private let logger = Logger(subsystem: "ai.teemoon", category: "jump-press")

/// `.gesture(JumpTouchGesture(session: …) { … })` on the hit area: the recognizer half of the session's touch; `onTouch`
/// gets every phase of the press, from either half.
/// Do not turn this into a UIViewRepresentable: ImageRenderer draws a platform view as a placeholder box
/// (JumpCharacterChatTests.testTheMoonGlowsInDarkOnly).
struct JumpTouchGesture: UIGestureRecognizerRepresentable {
    let session: JumpTouchSession
    let onTouch: (JumpTouchEvent) -> Void

    func makeUIGestureRecognizer(context: Context) -> JumpTouchRecognizer {
        let recognizer = JumpTouchRecognizer(target: nil, action: nil)
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.session = session
        session.onTouch = onTouch
        return recognizer
    }

    /// Each body: the view's current closure (its character and composer hook), for the drag's reports too.
    func updateUIGestureRecognizer(_ recognizer: JumpTouchRecognizer, context: Context) {
        recognizer.session = session
        session.onTouch = onTouch
    }
}

/// Reports one touch from touch-down to its session and never recognizes: it stays `.possible` until the lift, then
/// fails, so it can take nothing from the drag or the home swipe. Do not let it reach `.began`.
final class JumpTouchRecognizer: UIGestureRecognizer {
    weak var session: JumpTouchSession?
    private var tracked: UITouch?
    /// touchesMoved calls for the tracked touch (the trace's proof a slide reached UIKit's side).
    private var moves = 0

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override var state: UIGestureRecognizer.State {
        didSet { if state != oldValue { JumpTouchTrace.log("recognizer state \(oldValue.name) → \(state.name)") } }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil, let touch = touches.first else { return }
        tracked = touch
        moves = 0
        let uptime = ProcessInfo.processInfo.systemUptime
        if let window = view?.window {
            logger.notice("\(JumpTouchClock.trace(path: "recognizer", window: touch.location(in: nil), windowHeight: window.bounds.height, safeBottom: window.safeAreaInsets.bottom, touchTime: touch.timestamp, uptime: uptime), privacy: .public)")
        }
        JumpTouchTrace.log("recognizer on \(view.map { String(describing: type(of: $0)) } ?? "no view"), delegate \(delegate.map { String(describing: type(of: $0)) } ?? "none"), \(view?.gestureRecognizers?.count ?? 0) recognizers there")
        session?.recognizerBegan(at: touch.location(in: nil), time: time(of: touch), lag: uptime - touch.timestamp)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        moves += 1
        session?.recognizerMoved(to: touch.location(in: nil), time: time(of: touch))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        tracked = nil
        JumpTouchTrace.log("recognizer touchesEnded after \(moves) touchesMoved")
        session?.recognizerEnded(at: touch.location(in: nil), time: time(of: touch))
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        tracked = nil
        session?.recognizerCancelled(time: time(of: touch))
        state = .failed
    }

    /// With a touch still tracked, UIKit (SwiftUI's gesture graph) failed this recognizer mid-press: not the touch's end.
    override func reset() {
        if let lost = tracked {
            tracked = nil
            JumpTouchTrace.log("recognizer reset with the touch down, after \(moves) touchesMoved; state \(state.name)")
            session?.recognizerReset(touch: lost)
        }
        super.reset()
    }

    private func time(of touch: UITouch) -> Date {
        JumpTouchClock.date(touchTime: touch.timestamp, uptime: ProcessInfo.processInfo.systemUptime, now: Date())
    }
}

/// The character's touch and its clocks: JumpTouchTracker fed by the recognizer and the drag, the hold timer from
/// touch-down, and the orphan check after a dropped recognizer. Main thread only.
final class JumpTouchSession {
    var onTouch: ((JumpTouchEvent) -> Void)?
    private(set) var tracker = JumpTouchTracker()
    /// Bumped by each press's start and end: a timer from an earlier press finds it changed and does nothing.
    private var generation = 0
    private var lastLoggedX: CGFloat = 0, lastLoggedY: CGFloat = 0
    /// How long a dropped recognizer's press waits for the drag: the gate holds the drag ~0.8 s at most (JumpTouchTests).
    static let orphanWait: TimeInterval = 1.5
    /// The drag's first report may come with its lift right behind it (the gate lets a tap through whole): a hold the
    /// drag decides waits this long for that lift. Do not open the row on the drag's first report alone.
    static let liftGrace: TimeInterval = 0.05
    /// The touch UIKit stopped sending this recognizer (trace only: its phase when the hold came due unseen).
    private weak var lostTouch: UITouch?

    func recognizerBegan(at p: CGPoint, time: Date, lag: TimeInterval) {
        JumpTouchTrace.log(String(format: "recognizer began (%.1f, %.1f) lag %.3f s", p.x, p.y, lag))
        apply(tracker.began(at: p, time: time), from: .recognizer)
    }

    func recognizerMoved(to p: CGPoint, time: Date) {
        apply(tracker.moved(to: p, time: time), from: .recognizer)
    }

    func recognizerEnded(at p: CGPoint, time: Date) {
        JumpTouchTrace.log(String(format: "recognizer ended (%.1f, %.1f)", p.x, p.y))
        apply(tracker.ended(at: p, time: time), from: .recognizer)
    }

    func recognizerCancelled(time: Date) {
        JumpTouchTrace.log("recognizer touchesCancelled")
        apply(tracker.cancelled(time: time), from: .recognizer)
    }

    func recognizerReset(touch: UITouch? = nil) {
        lostTouch = touch
        tracker.recognizerReset()
        JumpTouchTrace.log("recognizer reset mid-press; press \(tracker.press == nil ? "none" : "kept"), drag joined \(tracker.dragJoined)")
        guard tracker.awaitingDrag else { return }
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.orphanWait) { [weak self] in self?.orphanCheck(g) }
    }

    /// A DragGesture `onChanged`: `time` is the value's own stamp (JumpTouchClock.date(dragTime:)).
    func dragChanged(origin: CGPoint, at p: CGPoint, time dragTime: Date) {
        let time = JumpTouchClock.date(dragTime: dragTime, uptime: ProcessInfo.processInfo.systemUptime, now: Date())
        let joined = tracker.dragJoined, had = tracker.press != nil
        let e = tracker.dragChanged(origin: origin, at: p, time: time)
        if !joined && tracker.dragJoined || !had && e != nil {
            JumpTouchTrace.log(String(format: "drag first report (%.1f, %.1f), %.3f s after the touch: %@", origin.x, origin.y,
                                      Date().timeIntervalSince(time), had ? "joined" : "started the press"))
        }
        // the hold came due while nothing saw the finger: the drag decides it, unless its lift follows at once (a tap)
        if had, !joined, tracker.dragJoined, tracker.press?.holdUnseen == true {
            let g = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.liftGrace) { [weak self] in self?.holdElapsed(g) }
        }
        apply(e, from: .drag)
    }

    func dragEnded(origin: CGPoint, at p: CGPoint, time dragTime: Date) {
        let time = JumpTouchClock.date(dragTime: dragTime, uptime: ProcessInfo.processInfo.systemUptime, now: Date())
        let e = tracker.dragEnded(origin: origin, at: p, time: time)
        JumpTouchTrace.log(String(format: "drag ended (%.1f, %.1f)%@", p.x, p.y, e == nil ? ", dropped" : ""))
        apply(e, from: .drag)
    }

    private func apply(_ event: JumpTouchEvent?, from source: JumpTouchTracker.Source) {
        guard let event else { return }
        switch event.phase {
        case .began:
            generation += 1
            // a press the drag started may be a gated tap delivered whole: its lift gets `liftGrace` to arrive
            let g = generation
            let delay = max(JumpTouchClock.holdDelay(start: event.press.start, now: Date()), source == .drag ? Self.liftGrace : 0)
            lastLoggedX = event.location.x
            lastLoggedY = event.location.y
            JumpTouchTrace.log(String(format: "press began by %@ at (%.1f, %.1f), hold timer in %.3f s", source.rawValue,
                                      event.location.x, event.location.y, delay))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.holdElapsed(g) }
        case .held:
            JumpTouchTrace.log(String(format: "hold fired %.3f s after touch-down", event.time.timeIntervalSince(event.press.start)))
        case .ended, .cancelled:
            generation += 1
            // travelled counts only before the hold (JumpPress.moved): after it, a slide is the row's and reads false
            JumpTouchTrace.log(String(format: "press %@ by %@ at (%.1f, %.1f), held %@, travelled before the hold %@",
                                      "\(event.phase)", source.rawValue, event.location.x, event.location.y,
                                      "\(event.press.holding)", "\(event.press.travelled)"))
        case .moved:
            // one line per ~20 pt: enough to see whether a slide reached the app, and where
            if abs(event.location.x - lastLoggedX) >= 20 || abs(event.location.y - lastLoggedY) >= 20 {
                lastLoggedX = event.location.x
                lastLoggedY = event.location.y
                JumpTouchTrace.log(String(format: "move by %@ (%.1f, %.1f)", source.rawValue, event.location.x, event.location.y))
            }
        }
        onTouch?(event)
    }

    private func holdElapsed(_ g: Int) {
        guard g == generation else { return }
        let e = tracker.holdDue(at: Date())
        if e == nil, tracker.awaitingDrag {
            JumpTouchTrace.log("hold due unseen: recognizer dropped, no drag yet; no row until the drag joins (lost touch phase \(lostTouch.map { "\($0.phase.rawValue)" } ?? "gone"))")
        } else if e == nil {
            JumpTouchTrace.log("hold timer fired, no row (travelled \(tracker.press?.travelled ?? false))")
        }
        apply(e, from: .recognizer)
    }

    private func orphanCheck(_ g: Int) {
        guard g == generation else { return }
        let e = tracker.orphaned(at: Date())
        if e != nil { JumpTouchTrace.log("orphan: recognizer dropped and no drag in \(Self.orphanWait) s, press cancelled") }
        apply(e, from: .recognizer)
    }
}

/// DEBUG builds: the character's gesture states and timer events, to os_log category `jump-touch-debug` and, under
/// `--uitesting`, to the `debug.jumpTouchTrace` element the UI tests attach on a failure. Release: nothing.
@Observable
final class JumpTouchTrace {
    static let shared = JumpTouchTrace()
    private(set) var lines: [String] = []

    #if DEBUG
    private static let debugLog = Logger(subsystem: "ai.teemoon", category: "jump-touch-debug")
    static let exposed = ProcessInfo.processInfo.arguments.contains("--uitesting")
    #else
    static let exposed = false
    #endif

    static func log(_ line: @autoclosure () -> String) {
        #if DEBUG
        let text = String(format: "%.3f ", ProcessInfo.processInfo.systemUptime) + line()
        debugLog.notice("\(text, privacy: .public)")
        guard exposed else { return }
        shared.lines.append(text)
        if shared.lines.count > 80 { shared.lines.removeFirst(shared.lines.count - 80) }
        #endif
    }
}

/// `--uitesting` DEBUG only: the trace as an invisible accessibility element beside the character.
struct JumpTouchTraceProbe: View {
    var body: some View {
        if JumpTouchTrace.exposed {
            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: JumpTouchTrace.shared.lines.joined(separator: "\n")))
                .accessibilityIdentifier("debug.jumpTouchTrace")
        }
    }
}

private extension UIGestureRecognizer.State {
    var name: String {
        switch self {
        case .possible: "possible"
        case .began: "began"
        case .changed: "changed"
        case .ended: "ended"
        case .cancelled: "cancelled"
        case .failed: "failed"
        @unknown default: "\(rawValue)"
        }
    }
}

#endif
