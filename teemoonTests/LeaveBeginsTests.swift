//
//  LeaveBeginsTests.swift
//  teemoonTests
//
//  protects: a setup form is told it is being left when the page starts to go (back, the sheet closed, a swipe let
//  go), not when the animation has ended: a key check answering in between saved behind the user's back. A swipe that
//  springs back is not leaving. Real UIKit transitions in the app's scene; nothing on the wire.
//

#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import teemoon

@MainActor
@Suite("A page says it is leaving when it starts to go", .serialized)
struct LeaveBeginsTests {
    private final class Count { var left = 0 }

    private func window(_ root: UIViewController) -> UIWindow {
        // In the app's scene: a window with none does not finish UIKit transitions.
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.rootViewController = root
        window.makeKeyAndVisible()
        return window
    }

    private func page(_ count: Count) -> UIViewController {
        UIHostingController(rootView: Color.gray.onLeaveBegins { count.left += 1 })
    }

    private func wait(_ seconds: Double = 5, until done: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return done()
    }

    /// A stack with one page pushed and at rest.
    private func pushed(_ count: Count) async -> (UIWindow, UINavigationController) {
        let nav = UINavigationController(rootViewController: UIViewController())
        let window = window(nav)
        nav.pushViewController(page(count), animated: false)
        _ = await wait { nav.transitionCoordinator == nil && nav.viewControllers.count == 2 }
        try? await Task.sleep(for: .milliseconds(100))
        return (window, nav)
    }

    @Test func backTellsThePageWhileItIsStillSlidingOut() async throws {
        let animated = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(true)
        defer { UIView.setAnimationsEnabled(animated) }
        let count = Count()
        let (window, nav) = await pushed(count)
        defer { window.isHidden = true }
        #expect(count.left == 0)

        nav.popViewController(animated: true)
        #expect(await wait(until: { nav.transitionCoordinator != nil }), "the pop did not start")
        try? await Task.sleep(for: .milliseconds(40))
        try #require(nav.transitionCoordinator != nil, "the pop ended before it could be looked at")
        #expect(count.left == 1, "the page is sliding out and has not been told it is being left")
        _ = await wait { nav.transitionCoordinator == nil }
        #expect(count.left >= 1)
    }

    @Test func closingTheSheetTellsThePageWhileItIsStillGoingDown() async throws {
        let animated = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(true)
        defer { UIView.setAnimationsEnabled(animated) }
        let count = Count()
        let root = UIViewController()
        let window = window(root)
        defer { window.isHidden = true }
        let sheet = UINavigationController(rootViewController: page(count))
        root.present(sheet, animated: false)
        _ = await wait { root.presentedViewController === sheet && sheet.transitionCoordinator == nil }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(count.left == 0)

        root.dismiss(animated: true)
        #expect(await wait(until: { sheet.transitionCoordinator != nil }), "the sheet did not start to close")
        try? await Task.sleep(for: .milliseconds(40))
        try #require(sheet.transitionCoordinator != nil, "the sheet closed before it could be looked at")
        #expect(count.left == 1, "the sheet is going down and its page has not been told it is being left")
        _ = await wait { root.presentedViewController == nil }
    }

    /// A back swipe held, then let go back to the page; then one carried through.
    private final class Swipe: NSObject, UINavigationControllerDelegate, UIViewControllerAnimatedTransitioning {
        let finger = UIPercentDrivenInteractiveTransition()

        func navigationController(_ navigationController: UINavigationController,
                                  animationControllerFor operation: UINavigationController.Operation,
                                  from fromVC: UIViewController, to toVC: UIViewController) -> UIViewControllerAnimatedTransitioning? {
            operation == .pop ? self : nil
        }

        func navigationController(_ navigationController: UINavigationController,
                                  interactionControllerFor animationController: UIViewControllerAnimatedTransitioning)
            -> UIViewControllerInteractiveTransitioning? { finger }

        func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval { 0.3 }

        func animateTransition(using context: UIViewControllerContextTransitioning) {
            guard let from = context.view(forKey: .from), let to = context.view(forKey: .to) else {
                return context.completeTransition(false)
            }
            context.containerView.insertSubview(to, belowSubview: from)
            UIView.animate(withDuration: 0.3, animations: { from.alpha = 0 }, completion: { _ in
                from.alpha = 1
                context.completeTransition(!context.transitionWasCancelled)
            })
        }
    }

    @Test func aSwipeThatSpringsBackIsNotLeavingAndOneLetGoIs() async throws {
        let animated = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(true)
        defer { UIView.setAnimationsEnabled(animated) }
        let count = Count()
        let (window, nav) = await pushed(count)
        defer { window.isHidden = true }
        let swipe = Swipe()
        nav.delegate = swipe

        nav.popViewController(animated: true)
        #expect(await wait(until: { nav.transitionCoordinator != nil }), "the swipe did not start")
        swipe.finger.update(0.3)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(count.left == 0, "the finger is still down and the page was told it is being left")
        swipe.finger.cancel()
        _ = await wait { nav.transitionCoordinator == nil }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(nav.viewControllers.count == 2, "the cancelled swipe popped the page")
        #expect(count.left == 0, "a swipe that sprang back counted as leaving")

        nav.popViewController(animated: true)
        #expect(await wait(until: { nav.transitionCoordinator != nil }), "the second swipe did not start")
        swipe.finger.update(0.5)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(count.left == 0, "the finger is still down and the page was told it is being left")
        swipe.finger.finish()
        _ = await wait { nav.transitionCoordinator == nil }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(nav.viewControllers.count == 1)
        #expect(count.left >= 1, "the page left and was never told")
    }
}
#endif
