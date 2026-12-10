//
//  SearchFieldActions.swift
//  teemoon
//
//  VoiceOver actions on the system search field of the screen this sits in. SwiftUI's search token becomes a
//  UISearchToken, which drops any `.accessibilityAction`; the field itself keeps custom actions.
//

#if os(iOS)
import SwiftUI
import UIKit

/// Puts `actions` on the nearest UISearchTextField (searching outward from where it is placed); empty clears them.
/// Zero-size and hidden from VoiceOver itself. Do not give it layout or content.
struct SearchFieldActions: UIViewRepresentable {
    struct Action { let name: String; let run: () -> Void }
    let actions: [Action]

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ view: Probe, context: Context) {
        view.actions = actions
        view.apply()
    }

    final class Probe: UIView {
        var actions: [Action] = []
        private weak var field: UISearchTextField?

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            accessibilityElementsHidden = true
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        /// The field can appear after this view (the navigation bar lays it out later), so it retries on the next turn.
        func apply() {
            set()
            DispatchQueue.main.async { [weak self] in self?.set() }
        }

        private func set() {
            if field == nil || field?.window == nil { field = nearestField() }
            field?.accessibilityCustomActions = actions.isEmpty ? nil : actions.map { action in
                UIAccessibilityCustomAction(name: action.name) { _ in action.run(); return true }
            }
        }

        private func nearestField() -> UISearchTextField? {
            func find(_ v: UIView) -> UISearchTextField? {
                if let f = v as? UISearchTextField { return f }
                for s in v.subviews { if let f = find(s) { return f } }
                return nil
            }
            var node: UIView? = superview
            while let n = node {
                if let f = find(n) { return f }
                node = n.superview
            }
            return nil
        }
    }
}
#endif
