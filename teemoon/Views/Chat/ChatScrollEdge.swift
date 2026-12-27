//
//  ChatScrollEdge.swift
//  teemoon
//

import SwiftUI

extension View {
    /// The top is the system's soft effect (the bar's items size it); the bottom stays hidden, the composer band
    /// (`ChatChrome`) draws that edge. SwiftUI applies these to the representable's collection view too.
    @ViewBuilder func chatScrollEdgeEffects() -> some View {
        #if os(iOS)
        self.scrollEdgeEffectStyle(.soft, for: .top)
            .scrollEdgeEffectHidden(true, for: .bottom)
        #else
        self
        #endif
    }
}
