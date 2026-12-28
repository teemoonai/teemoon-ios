//
//  FirstRunCard.swift
//  teemoon
//
//  What the empty chat shows ( 1a, 4a): the setup card, the download card, or nothing (the moon). The view draws
//  this; it does not decide. See FirstRunCardTests.
//

import Foundation

/// The redesigned first run: the setup card, the download card in the chat, and holding a message until a download
/// lands. Off (the maintainer's call, 2026-12-22): the empty chat is 1.2.1's, with "choose where" as the way in, and no
/// new message can be held. A question an earlier build held still shows "not sent" with retry and remove.
enum FirstRunRedesign {
    static let isOn = false
}

enum FirstRunCard {
    /// The active setup is a phone model whose weights are not on the phone yet.
    struct Arriving: Equatable {
        var model: LocalModel
        /// nil: no download is running (interrupted or never started).
        var fraction: Double?
        /// `CellularDownloadGate.waitingLabel`, for a wi-fi-only download parked on mobile data.
        var waiting: String?
    }

    struct Phone: Equatable {
        var model: LocalModel
        var alreadyHere: Bool
        /// Below the model's RAM floor: the shipped get row's warning, not a guided start.
        var mayNotFit: Bool

        var sizeLabel: String { model.sizeLabel.lowercased() }
        static func facts(sizeLabel: String) -> [String] {
            ["free", "\(sizeLabel) download", "the model runs on this phone, even offline"]
        }
        var facts: [String] { Self.facts(sizeLabel: sizeLabel) }
        /// Only below the floor: the get row's caption, as WhereGetSection writes it.
        var caption: String? { mayNotFit ? "\(model.blurb.lowercased()) · may not fit in memory on this device" : nil }
        var captionTone: WhereCaptionTone { mayNotFit ? .attention : .muted }
    }

    struct Download: Equatable {
        var model: LocalModel
        var fraction: Double?
        var waiting: String?

        var name: String { model.displayName.lowercased() }
        var stopped: Bool { fraction == nil }
        /// "37% · 0.9 of 2.4 gb". No time left: the downloader measures no rate.
        var figures: String {
            let done = String(format: "%.1f", Double(model.sizeMB) * (fraction ?? 0) / 1024)
            let lead = waiting ?? "\(Int((fraction ?? 0) * 100))%"
            return "\(lead) · \(done) of \(model.sizeLabel.lowercased())"
        }
    }

    enum State: Equatable {
        case hidden
        case setUp(Phone)
        case downloading(Download)
    }

    static func state(hasSetups: Bool, loadFailed: Bool, arriving: Arriving?,
                      catalog: [LocalModel] = LocalModelCatalog.all,
                      physicalBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
                      installed: (LocalModel) -> Bool = LocalModelStorage.isInstalled,
                      redesign: Bool = FirstRunRedesign.isOn) -> State {
        guard redesign else { return .hidden }
        if let arriving {
            return .downloading(Download(model: arriving.model, fraction: arriving.fraction, waiting: arriving.waiting))
        }
        // A config that can't be read is not "nothing is set up": adding would be the wrong advice.
        guard !hasSetups, !loadFailed, let model = catalog.first else { return .hidden }
        return .setUp(Phone(model: model, alreadyHere: installed(model),
                            mayNotFit: WhereGetPolicy.recommendedPhoneModel(catalog: catalog,
                                                                            physicalBytes: physicalBytes) == nil))
    }

    /// F2's key panel ( keys) never stacks under the setup card: an empty chat with the card up shows the card.
    static func keyPanelShows(card: State, inThread: Bool) -> Bool {
        inThread || card == .hidden
    }

    enum Tap: Equatable {
        /// The weights are here: equip and select, nothing to fetch.
        case use
        case start(DownloadNetwork)
        /// Ask inline, in the card.
        case ask(CellularDownloadGate.Reason)
    }

    /// The phone row's one tap: the shipped gate, answered in the card instead of an alert.
    static func tap(_ phone: Phone, pathIsExpensive: Bool, pathIsConstrained: Bool) -> Tap {
        if phone.alreadyHere { return .use }
        switch CellularDownloadGate.decision(pathIsExpensive: pathIsExpensive, pathIsConstrained: pathIsConstrained) {
        case .download(let network): return .start(network)
        case .ask(let reason): return .ask(reason)
        }
    }

    struct InlineAsk: Equatable {
        var message: String
        var downloadLabel: String
        var waitLabel: String
        var downloadNetwork: DownloadNetwork = .any
        var waitNetwork: DownloadNetwork = .wifiOnly
    }

    static func inlineAsk(_ reason: CellularDownloadGate.Reason, model: LocalModel) -> InlineAsk {
        InlineAsk(message: CellularDownloadGate.message(for: reason, model: model),
                  downloadLabel: reason == .mobileData
                      ? "download on mobile data (\(model.sizeLabel.lowercased()))"
                      : CellularDownloadChoice.downloadNow.label,
                  waitLabel: CellularDownloadChoice.waitForWiFi.label)
    }
}

/// The first-run and download cards' words, approved 2026-12-26 (`use`, `stopped` and `restart` are still drafts). A fact is one row, so it has no full stop.
enum FirstRunCopy {
    static let title = "nothing is set up yet"
    static let body = "teemoon needs a model to reply. pick where it runs. you can change this later."
    static let phone = "on this phone"
    static let computer = "on your own computer"
    static let cloud = "in the cloud with your key"
    static let computerFacts = ["needs Ollama, LM Studio, or llama.cpp",
                                "teemoon sends messages only to that computer"]
    static let cloudFacts = ["needs a provider account and API key",
                             "the provider bills you and can read your messages, except with near.ai's secure models, which are end-to-end encrypted"]
    static func use(_ name: String) -> String { "use \(name) — it's already on this phone" }

    static func downloadingTitle(_ name: String) -> String { "downloading \(name)" }
    static func queueLine(_ name: String) -> String {
        "\(name) is still downloading. send now and teemoon sends your message once the download finishes."
    }
    static let elsewhere = "use another model"
    static let stopped = "the download stopped."
    static let restart = "restart download"
}
