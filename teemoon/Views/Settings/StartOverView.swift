//
//  StartOverView.swift
//  teemoon
//
//  teemoon play only. Never remove the `#if PLAY`: the store and dev builds must not carry this screen.
//

#if PLAY
import SwiftUI

struct StartOverView: View {
    @State private var keepGemma = StartOver.keepModelsByDefault
    @State private var confirming = false
    @State private var failure: String?
    /// The screen fades out before the app closes, so the quit reads as the end of a step, not a crash.
    @State private var fading = false
    private let downloader = LocalModelDownloader.shared

    var body: some View {
        Form {
            Section {
                Toggle("keep downloaded gemma", isOn: $keepGemma)
            } footer: {
                Text(StartOverCopy.keepFooter)
            }
            Section {
                Button("start over", role: .destructive) { confirming = true }
            } footer: {
                Text(failure ?? StartOverCopy.footer)
            }
        }
        .formStyle(.grouped)
        .textCase(.lowercase)
        .themePage()
        .navigationTitle("start over")
        .overlay { if fading { Color.black.ignoresSafeArea().transition(.opacity) } }
        .confirmationDialog(StartOverCopy.confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
            Button("start over", role: .destructive) { startOver() }
            Button("cancel", role: .cancel) {}
        } message: {
            Text(StartOverCopy.confirmMessage)
        }
    }

    private func startOver() {
        do {
            try StartOver.app.request(keepModels: keepGemma)
        } catch {
            failure = "couldn't start over: \(error.localizedDescription)"
            return
        }
        // A download left running would land again after the wipe.
        if !keepGemma { for model in LocalModelCatalog.all { downloader.cancel(model.id) } }
        withAnimation(.smooth(duration: 0.3)) { fading = true } completion: { exit(0) }
    }
}

enum StartOverCopy {
    static let keepFooter = "the model file stays on this phone, so first run can use it without downloading it again."
    static let footer = "deletes this app's chats, settings, keys and setups, and opens it as if just installed. only in teemoon play."
    static let confirmTitle = "start over?"
    static let confirmMessage = "teemoon play closes. open it again and it starts from the first launch."
}
#endif
