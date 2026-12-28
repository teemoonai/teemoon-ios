//
//  LeaveBegins.swift
//  teemoon
//
//  When a page starts to go: back, the sheet closed, or a swipe at the moment the finger lets go. A setup form drops
//  the answer of a check that is still out from that moment. LeaveBeginsTests.
//

import SwiftUI

extension View {
    /// Runs when this page starts to leave the screen. A swipe that springs back never runs it. May run more than
    /// once for one leave: the action must not count on once.
    @ViewBuilder
    func onLeaveBegins(_ action: @escaping () -> Void) -> some View {
        #if canImport(UIKit)
        background { LeaveProbe(action: action).frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true) }
        #else
        onDisappear(perform: action)
        #endif
    }
}

#if canImport(UIKit)
import UIKit

/// Never wait for SwiftUI's `onDisappear` here: it comes when the animation has ended.
private struct LeaveProbe: UIViewControllerRepresentable {
    let action: () -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.action = action
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) { controller.action = action }

    final class Controller: UIViewController {
        var action: () -> Void = {}

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            let action = action
            // While the finger is down nothing is decided: the coordinator says which way it went when it lifts.
            guard let coordinator = transitionCoordinator, coordinator.isInteractive else { return action() }
            coordinator.notifyWhenInteractionChanges { context in
                if !context.isCancelled { action() }
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            action()
        }
    }
}
#endif
