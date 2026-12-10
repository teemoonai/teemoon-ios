//
//  RenameChatSheet.swift
//  teemoon
//
//  The one rename sheet, from the chats list's row menu and the chat title's long-press (android 25e438ac's RenameSheet:
//  cancel · rename · save over one inset "chat name" field). The rule is ChatRename.
//

import SwiftUI

struct RenameChatSheet: View {
    let thread: Thread
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var selection: TextSelection?
    @FocusState private var focused: Bool

    init(thread: Thread) {
        self.thread = thread
        _text = State(initialValue: ChatRename.initialText(for: thread))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(ChatRename.placeholder, text: $text, selection: $selection)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .accessibilityIdentifier("rename.field")
                }
            }
            // The field sits just under the bar (android: 16 dp), not under a grouped form's empty header room.
            #if os(iOS) || os(visionOS)
            .contentMargins(.top, 8, for: .scrollContent)
            .environment(\.defaultMinListHeaderHeight, 0)
            #endif
            .themePage()
            .themeNavigationTitle(ChatRename.title, place: .page)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS) || os(visionOS)
                ToolbarItem(placement: .topBarLeading) { Button(ChatRename.cancel) { dismiss() }.sheetControl() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(ChatRename.save, action: save).accessibilityIdentifier("rename.save")
                }
                #else
                ToolbarItem(placement: .cancellationAction) { Button(ChatRename.cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ChatRename.save, action: save).accessibilityIdentifier("rename.save")
                }
                #endif
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        // Typing replaces the whole name: select it once the field has focus (a selection set before focus is dropped).
        .onChange(of: focused) { _, isFocused in
            if isFocused { selection = TextSelection(range: text.startIndex..<text.endIndex) }
        }
        .onAppear { focused = true }
        .accessibilityIdentifier("rename.sheet")
    }

    private func save() {
        ChatRename.apply(text, to: thread)
        dismiss()
    }
}
