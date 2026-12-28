//
//  PresentationProbe.swift
//  teemoon
//
//  Whether anything is presented over the app's window: a sheet, cover, popover or alert, whoever presented it. The
//  send gate's ask asks this instead of keeping a list of the chat's sheets, which went stale as sheets were added.
//

#if canImport(UIKit)
import UIKit

enum PresentationProbe {
    @MainActor
    static func somethingPresented() -> Bool {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .contains { $0.isKeyWindow && $0.rootViewController?.presentedViewController != nil }
    }

    /// An alert or action sheet is up, arriving or leaving: it stays `presentedViewController` until its dismissal has ended.
    @MainActor
    static func alertIsUp() -> Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).contains { window in
            var top = window.rootViewController
            while let next = top?.presentedViewController {
                if next is UIAlertController { return true }
                top = next
            }
            return false
        }
    }

    @MainActor
    static func isInFront() -> Bool { UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive } }
}
#elseif canImport(AppKit)
import AppKit

enum PresentationProbe {
    @MainActor
    static func somethingPresented() -> Bool {
        guard let window = NSApp.keyWindow else { return NSApp.modalWindow != nil }
        return window.attachedSheet != nil || !window.sheets.isEmpty || NSApp.modalWindow != nil
            || window.contentViewController?.presentedViewControllers?.isEmpty == false
    }

    /// The Mac's alerts are its windows' sheets.
    @MainActor
    static func alertIsUp() -> Bool { somethingPresented() }

    @MainActor
    static func isInFront() -> Bool { true }
}
#else
enum PresentationProbe {
    @MainActor
    static func somethingPresented() -> Bool { false }
    @MainActor
    static func alertIsUp() -> Bool { false }
    @MainActor
    static func isInFront() -> Bool { true }
}
#endif
