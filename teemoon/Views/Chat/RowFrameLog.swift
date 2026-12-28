#if TEEMOON_FRAME_LOG
//
//  RowFrameLog.swift
//  teemoon
//
//  Dev installs only: TEEMOON_FRAME_LOG is passed by the dev-install script and set by no build configuration
//  (RowFrameLogReleaseTests). Never define it in the project.
//

import QuartzCore
import UIKit

@MainActor
enum RowFrameLog {
    struct Frame: Codable {
        /// The frame's presented time, its deadline, and this frame's step work (seconds, CACurrentMediaTime clock).
        let t: Double, target: Double, work: Double
        /// rowframes.json: the row's running slot-change count. glideframes.json: the glide's number since launch.
        let slot: Int
        /// glideframes.json, a session's first frame: what started the glide (follow, resize, jump).
        var kind: String? = nil
    }

    private static var session: [Frame] = []
    private static var glideSession: [Frame] = []
    private static var glides = 0
    private static let cap = 20

    static func frame(_ link: CADisplayLink, work: Double, slotChanges: Int?) {
        guard let slotChanges else {
            if !session.isEmpty { flush(&session, to: url) }
            return
        }
        session.append(Frame(t: link.timestamp, target: link.targetTimestamp, work: work, slot: slotChanges))
    }

    /// One frame of the transcript's glide link (a send's ride, a follow, a jump); `glideEnded` closes the session.
    /// Set by the glide's start; read by its first frame.
    static var glideKind: String?

    static func glideFrame(_ link: CADisplayLink, work: Double) {
        var kind: String?
        if glideSession.isEmpty { glides += 1; kind = glideKind }
        glideSession.append(Frame(t: link.timestamp, target: link.targetTimestamp, work: work, slot: glides, kind: kind))
    }

    static func glideEnded() {
        if !glideSession.isEmpty { flush(&glideSession, to: glideURL) }
    }

    /// The transcript's geometry, one line per change (numbers only, never message text): for a bug that shows only on
    /// the phone (the second send stopping short at the debug card, 2026-12-06). Documents/transcripttrace.log, the last
    /// `traceCap` lines, written a second after the last change and when the app goes inactive.
    /// The trace's last second is written when the app goes inactive (a kill, a switch away).
    private static let resignObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if !traceLines.isEmpty { flushTrace() } }
        }
    private static var traceLines: [String] = []
    private static var traceLast = ""
    private static var traceFlushPending = false
    private static let traceCap = 4000

    /// A test's terminate gives no resign: the trace is also written before the app exits.
    private static let terminateObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if !traceLines.isEmpty { flushTrace() } }
        }

    static func transcript(_ event: String, _ state: String) {
        _ = resignObserver
        _ = terminateObserver
        if sendLink != nil { sendEvents.append(event == "body" ? "body:" + state : event) }
        guard event != "scroll" || state != traceLast else { return }
        traceLast = state
        traceLines.append(String(format: "%.3f ", CACurrentMediaTime()) + event + " " + state)
        if traceLines.count > traceCap { traceLines.removeFirst(traceLines.count - traceCap) }
        guard !traceFlushPending else { return }
        traceFlushPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { flushTrace() } }
    }

    private static func flushTrace() {
        traceFlushPending = false
        try? Data((traceLines.joined(separator: "\n") + "\n").utf8)
            .write(to: documents.appendingPathComponent("transcripttrace.log"), options: .atomic)
    }

    /// A page's frames (scrollframes.json) while it shows, one session per visit: every display-link frame. Settings → appearance's theme grid (2026-12-08, the Pixel's grid scrolled choppily).
    private static var scrollSession: [Frame] = []
    private static var scrollLink: CADisplayLink?
    private static var scrolls = 0
    private final class LinkTarget: NSObject {
        @objc func step(_ link: CADisplayLink) {
            MainActor.assumeIsolated {
                RowFrameLog.scrollSession.append(Frame(t: link.timestamp, target: link.targetTimestamp, work: 0, slot: RowFrameLog.scrolls))
            }
        }
    }

    static func scrolling(_ on: Bool) {
        if on {
            guard scrollLink == nil else { return }
            scrolls += 1
            let link = CADisplayLink(target: LinkTarget(), selector: #selector(LinkTarget.step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            scrollLink = link
        } else {
            scrollLink?.invalidate()
            scrollLink = nil
            if !scrollSession.isEmpty { flush(&scrollSession, to: scrollURL) }
        }
    }

    /// sendframes.json: every display-link frame for the 2 s after a send tap, each with the trace events
    /// (names only) that ran since the frame before, so a long frame says what was in it. Read with
    /// `python3 -I tools/send_frame_stats.py sendframes.json`.
    private static var sendSession: [Frame] = []
    private static var sendLink: CADisplayLink?
    private static var sendEvents: [String] = []
    private static var sendEnds: CFTimeInterval = 0
    private static var sends = 0
    private final class SendLinkTarget: NSObject {
        @objc func step(_ link: CADisplayLink) {
            MainActor.assumeIsolated { RowFrameLog.sendFrame(link) }
        }
    }

    /// SendLagDriver's case for the next tap ("name#index"), put before the tap's own label.
    static var sendCase: String?

    static func sendTapped(_ tapLabel: String) {
        if sendLink != nil { sendFinished() }
        let label = sendCase.map { $0 + "|" + tapLabel } ?? tapLabel
        sends += 1
        sendEvents = ["tap:" + label]
        sendEnds = CACurrentMediaTime() + 2
        let link = CADisplayLink(target: SendLinkTarget(), selector: #selector(SendLinkTarget.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        sendLink = link
        sendSession.append(Frame(t: CACurrentMediaTime(), target: 0, work: 0, slot: sends, kind: "tap:" + label))
    }

    private static func sendFrame(_ link: CADisplayLink) {
        let kind = sendEvents.isEmpty ? nil : sendEvents.joined(separator: ",")
        sendEvents = []
        sendSession.append(Frame(t: link.timestamp, target: link.targetTimestamp, work: 0, slot: sends, kind: kind))
        if link.timestamp >= sendEnds { sendFinished() }
    }

    private static func sendFinished() {
        sendLink?.invalidate()
        sendLink = nil
        if !sendSession.isEmpty { flush(&sendSession, to: sendURL, keep: 200) }
    }

    static var sendURL: URL { documents.appendingPathComponent("sendframes.json") }
    static var scrollURL: URL { documents.appendingPathComponent("scrollframes.json") }
    static var url: URL { documents.appendingPathComponent("rowframes.json") }
    static var glideURL: URL { documents.appendingPathComponent("glideframes.json") }
    private static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    private static func flush(_ frames: inout [Frame], to file: URL, keep: Int = cap) {
        var all = (try? JSONDecoder().decode([[Frame]].self, from: Data(contentsOf: file))) ?? []
        all.append(frames)
        frames = []
        try? JSONEncoder().encode(Array(all.suffix(keep))).write(to: file, options: .atomic)
    }
}
#endif
