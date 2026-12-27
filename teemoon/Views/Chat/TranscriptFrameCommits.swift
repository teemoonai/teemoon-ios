//
//  TranscriptFrameCommits.swift
//  teemoon
//

#if os(iOS)

import QuartzCore
import UIKit

/// Points of Interest for the frames after a hand-off, only while a trace records: "frame commit" is the offset
/// and end as each runloop turn's Core Animation commit leaves them (what the render server is handed), "frame" the same
/// at each display refresh. A state that only lives between two of them was never drawn.
@MainActor
final class TranscriptFrameCommits: NSObject {
    /// After UIKit's after-commit handler (Core Animation commits at 2_000_000, UIKit's handler is 2_001_000).
    private static let afterCommit: CFIndex = 2_001_001

    private var observer: CFRunLoopObserver?
    private var link: CADisplayLink?
    private var until: CFTimeInterval = 0
    private var sample: () -> (offset: CGFloat, end: CGFloat) = { (0, 0) }

    func watch(seconds: CFTimeInterval, _ sample: @escaping () -> (offset: CGFloat, end: CGFloat)) {
        guard TranscriptSignposts.poster.isEnabled else { return }
        self.sample = sample
        until = CACurrentMediaTime() + seconds
        if observer == nil {
            let observer = CFRunLoopObserverCreateWithHandler(
                kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                true, Self.afterCommit) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.mark("frame commit") }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            self.observer = observer
        }
        if link == nil {
            let link = CADisplayLink(target: self, selector: #selector(refresh))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    @objc private func refresh() { mark("frame") }

    private func mark(_ name: StaticString) {
        guard CACurrentMediaTime() < until else { return stop() }
        let now = sample()
        TranscriptSignposts.event(name, now.offset, now.end)
    }

    /// The display link holds its target: always end here, never leave a watch running.
    func stop() {
        if let observer { CFRunLoopObserverInvalidate(observer) }
        observer = nil
        link?.invalidate()
        link = nil
    }
}

#endif
