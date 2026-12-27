//
//  SheetFormHeight.swift
//  teemoon
//
//  One sheet at a time: a setup form opens as a page inside the sheet that is up, never as a second sheet. While one
//  is up the sheet is at full height; when it goes the sheet returns to the height it had. The presenting view says
//  when its form is up (`asksFullSheetHeight`); the sheet's content owns the height (`growsForSheetForms`).
//

import SwiftUI

@MainActor @Observable
final class SheetFormHeight {
    private(set) var asking: Set<String> = []
    var wantsFull: Bool { !asking.isEmpty }

    /// At least the sheet's full height.
    static var tallest: CGFloat {
        #if os(iOS)
        UIScreen.main.bounds.height
        #else
        1200
        #endif
    }

    func set(_ id: String, asks: Bool) {
        if asks { asking.insert(id) } else { asking.remove(id) }
    }
}

private struct AsksFullSheetHeight: ViewModifier {
    let asks: Bool
    let id: String
    @Environment(SheetFormHeight.self) private var height: SheetFormHeight?

    func body(content: Content) -> some View {
        content.onChange(of: asks, initial: true) { _, now in height?.set(id, asks: now) }
    }
}

private struct GrowsForSheetForms: ViewModifier {
    @Binding var detent: PresentationDetent
    /// Applied inside the sheet's content, so each presentation starts with nothing asking.
    @State private var height = SheetFormHeight()
    @State private var before: PresentationDetent?
    /// While the sheet changes height its pages are laid out as tall as the screen, from the top, and the sheet clips
    /// them: a page that slides in or out is never shorter than the sheet around it (it showed as a block with an edge).
    @State private var stretched = false
    @State private var release: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        Color.clear
            .overlay(alignment: .top) { content.frame(height: stretched ? SheetFormHeight.tallest : nil) }
            .environment(height)
            .onChange(of: height.wantsFull) { _, full in
                stretched = true
                release?.cancel()
                release = Task {
                    try? await Task.sleep(for: .seconds(0.7))
                    if !Task.isCancelled { stretched = false }
                }
                withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy) {
                    if full {
                        before = detent
                        detent = .large
                    } else if let before {
                        detent = before
                        self.before = nil
                    }
                }
            }
    }
}

extension View {
    /// While `asks`, the sheet this view is in stays at full height. `id` tells two forms of one sheet apart.
    func asksFullSheetHeight(_ asks: Bool, id: String) -> some View {
        modifier(AsksFullSheetHeight(asks: asks, id: id))
    }

    /// The sheet's own content: grows to `.large` while a form inside asks, and comes back after.
    func growsForSheetForms(_ detent: Binding<PresentationDetent>) -> some View {
        modifier(GrowsForSheetForms(detent: detent))
    }
}

extension View {
    /// A page pushed in the enclosing stack, or in the panel's column (PanelPages); on the Mac, whose trust surfaces have no stack, a sheet as before.
    @ViewBuilder
    func setupPage<Page: View>(isPresented: Binding<Bool>, @ViewBuilder page: @escaping () -> Page) -> some View {
        #if os(macOS)
        sheet(isPresented: isPresented, content: page)
        #else
        pushedPage(isPresented: isPresented, page)
        #endif
    }

    /// The same for a page made from a value: it is handed the value, and never reads it from the view's state.
    @ViewBuilder
    func setupPage<Item: Hashable & Identifiable, Page: View>(item: Binding<Item?>, @ViewBuilder page: @escaping (Item) -> Page) -> some View {
        #if os(macOS)
        sheet(item: item, content: page)
        #else
        pushedPage(item: item, page)
        #endif
    }
}

enum SetupPage {
    /// True where `setupPage` is a sheet: the page then brings its own stack and its own "cancel".
    #if os(macOS)
    static let ownsStack = true
    #else
    static let ownsStack = false
    #endif
}
