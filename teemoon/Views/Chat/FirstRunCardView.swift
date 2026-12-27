//
//  FirstRunCardView.swift
//  teemoon
//
//  The empty chat's card ( 1a / 4a). Draws `FirstRunCard.State`; the rows open today's routes (the computer form,
//  the cloud key picker). Decisions belong in FirstRunCard, timings and haptics in FirstRunMotion.
//

import SwiftUI

struct FirstRunCardView: View {
    let state: FirstRunCard.State
    /// "use another model": the Where sheet.
    let onElsewhere: () -> Void

    @Environment(ProviderStore.self) private var providerStore
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ask: (model: LocalModel, ask: FirstRunCard.InlineAsk)?
    @State private var route: Route?
    /// The card's arrival: the moon settles, then the rows (FirstRunMotion).
    @State private var arrived = false
    /// One `.selection` per choice the user makes in the card.
    @State private var choices = 0
    @Namespace private var zoom
    private let downloader = LocalModelDownloader.shared
    private let pathObserver = NetworkPathObserver.shared

    enum Route: String, Identifiable { case computer, cloud; var id: String { rawValue } }

    /// Which face the card shows; the card itself stays and its content crossfades between faces.
    private var face: Int {
        switch state {
        case .hidden: return 0
        case .setUp: return 1
        case .downloading: return 2
        }
    }

    var body: some View {
        Group {
            switch state {
            case .hidden: EmptyView()
            case .setUp(let phone): setUp(phone).transition(.opacity)
            case .downloading(let download): downloading(download).transition(.opacity)
            }
        }
        .animation(.smooth, value: face)
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(theme.color(\.card)))
        .padding(.horizontal, 16)
        .frame(maxWidth: 520)
        .textCase(.lowercase)
        .sensoryFeedback(.selection, trigger: choices)
        .onAppear { withAnimation(.smooth) { arrived = true } }
        .sheet(item: $route) { route in
            Group {
                switch route {
                case .computer: AddEditProviderView(mode: .add, startsCustom: true, customStart: .computer)
                case .cloud: NavigationStack { CloudKeyProviderPickerView(showsCancel: true) }
                }
            }
            #if os(iOS)
            // The row grows into its form, as Photos' tiles do; the system fades instead under Reduce Motion.
            .navigationTransition(.zoom(sourceID: route, in: zoom))
            #endif
        }
    }

    // MARK: 1a

    private func setUp(_ phone: FirstRunCard.Phone) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: MoonPhase.currentSymbolName)
                    .font(.title3)
                    .foregroundStyle(theme.color(\.ink2))
                    .scaleEffect(arrived ? 1 : FirstRunMotion.moonStartScale(reduceMotion: reduceMotion))
                    .opacity(arrived ? 1 : 0)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(FirstRunCopy.title).font(.title3.weight(.bold))
                    Text(FirstRunCopy.body).font(.subheadline).foregroundStyle(theme.color(\.ink2))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            placeRow(FirstRunCopy.phone, glyph: WhereLocality.phone.systemImage,
                     facts: phone.alreadyHere ? [FirstRunCopy.use(phone.model.displayName.lowercased())] : phone.facts,
                     caption: phone.caption, tone: phone.captionTone,
                     accessibilityID: "firstRun.phone") { tapPhone(phone) }
                .arriving(arrived, index: 0, reduceMotion: reduceMotion)
            if let pending = ask, pending.model == phone.model {
                inlineAsk(pending.model, pending.ask).transition(insertion)
            }
            placeRow(FirstRunCopy.computer, glyph: WhereLocality.home.systemImage, facts: FirstRunCopy.computerFacts,
                     accessibilityID: "firstRun.computer") { choose(.computer) }
                .zoomSource(Route.computer, in: zoom)
                .arriving(arrived, index: 1, reduceMotion: reduceMotion)
            placeRow(FirstRunCopy.cloud, glyph: WhereLocality.cloud.systemImage, facts: FirstRunCopy.cloudFacts,
                     accessibilityID: "firstRun.cloud") { choose(.cloud) }
                .zoomSource(Route.cloud, in: zoom)
                .arriving(arrived, index: 2, reduceMotion: reduceMotion)
        }
    }

    private var insertion: AnyTransition {
        switch FirstRunMotion.insertion(reduceMotion: reduceMotion) {
        case .crossfade: return .opacity
        case .riseAndFade: return .opacity.combined(with: .move(edge: .top))
        }
    }

    private func placeRow(_ title: String, glyph: String, facts: [String], caption: String? = nil,
                          tone: WhereCaptionTone = .muted, accessibilityID: String,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: glyph).font(.body).foregroundStyle(.primary).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary).font(.body.weight(.semibold))
                    ForEach(facts, id: \.self) { fact in
                        // "Ollama", "API": as written, not the card's lower case.
                        Text(fact).font(.caption).foregroundStyle(theme.color(\.ink2)).textCase(nil)
                    }
                    if let caption {
                        Text(caption).font(.caption)
                            .foregroundStyle(tone == .attention ? theme.color(\.warning) : theme.color(\.ink2))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityID)
    }

    private func inlineAsk(_ model: LocalModel, _ ask: FirstRunCard.InlineAsk) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ask.message).font(.footnote).foregroundStyle(theme.color(\.ink2))
                .fixedSize(horizontal: false, vertical: true)
            pill(ask.downloadLabel) { startAndSelect(model, network: ask.downloadNetwork) }
            Button(ask.waitLabel) { startAndSelect(model, network: ask.waitNetwork) }
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .padding(.leading, 36)
    }

    // MARK: 4a

    private func downloading(_ d: FirstRunCard.Download) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(FirstRunCopy.downloadingTitle(d.name)).font(.title3.weight(.bold))
            if d.stopped {
                Text(FirstRunCopy.stopped).font(.subheadline).foregroundStyle(theme.color(\.ink2))
                pill(FirstRunCopy.restart) { tapRestart(d.model) }
                if let pending = ask, pending.model == d.model {
                    inlineAsk(pending.model, pending.ask).transition(insertion)
                }
            } else {
                ProgressView(value: d.fraction ?? 0)
                    .tint(theme.color(\.accentFill))
                    .animation(reduceMotion ? nil : .smooth, value: d.fraction)
                HStack(spacing: 6) {
                    if d.waiting != nil {
                        // Waiting, not stuck: a quiet pulse while the phone is off wi-fi.
                        Image(systemName: "wifi")
                            .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                            .accessibilityHidden(true)
                    }
                    Text(d.figures)
                        .monospacedDigit()
                        .contentTransition(.numericText(value: d.fraction ?? 0))
                        .animation(.snappy, value: d.figures)
                }
                .font(.caption)
                .foregroundStyle(theme.color(\.ink2))
                Text(FirstRunCopy.queueLine(d.name)).font(.subheadline).foregroundStyle(theme.color(\.ink2))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(FirstRunCopy.elsewhere, action: onElsewhere)
                .font(.subheadline.weight(.semibold))
                .padding(.top, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("firstRun.downloading")
    }

    private func pill(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ThemeReader { _, theme, dark in
                Text(label)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(theme.onAccent(dark: dark).color)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 46)
                    .padding(.horizontal, 12)
                    .background(Capsule(style: .continuous).fill(theme.accentFill(dark: dark).color))
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: Actions (today's routes; the decision is FirstRunCard.tap)

    private func choose(_ next: Route) {
        choices += 1
        route = next
    }

    private func tapPhone(_ phone: FirstRunCard.Phone) {
        choices += 1
        switch FirstRunCard.tap(phone, pathIsExpensive: pathObserver.isMobileData,
                                pathIsConstrained: pathObserver.isConstrained) {
        case .use: startAndSelect(phone.model, network: .any)
        case .start(let network): startAndSelect(phone.model, network: network)
        case .ask(let reason):
            // Expands in place, inside the card: no alert.
            withAnimation(.snappy) { ask = (phone.model, FirstRunCard.inlineAsk(reason, model: phone.model)) }
        }
    }

    private func tapRestart(_ model: LocalModel) {
        tapPhone(FirstRunCard.Phone(model: model, alreadyHere: false, mayNotFit: false))
    }

    /// As the Where sheet's first run: the model becomes the active setup at once, then the bytes follow.
    private func startAndSelect(_ model: LocalModel, network: DownloadNetwork) {
        withAnimation(.snappy) { ask = nil }
        let provider = providerStore.providers.first { $0.localModelID == model.id } ?? Provider.local(model)
        if !providerStore.providers.contains(where: { $0.id == provider.id }) { providerStore.addProvider(provider) }
        providerStore.activate(modelID: provider.model, on: provider)
        if !LocalModelStorage.isInstalled(model) { downloader.start(model, network: network) }
    }
}

extension FirstRunMotion.Haptic {
    var feedback: SensoryFeedback {
        switch self {
        case .selection: return .selection
        case .lightImpact: return .impact(weight: .light)
        case .success: return .success
        case .error: return .error
        }
    }
}

private extension View {
    /// A row's arrival: rise and fade on the stagger, or a plain fade under Reduce Motion.
    func arriving(_ arrived: Bool, index: Int, reduceMotion: Bool) -> some View {
        opacity(arrived ? 1 : 0)
            .offset(y: arrived || reduceMotion ? 0 : 8)
            .animation(.smooth.delay(FirstRunMotion.rowDelay(index: index, reduceMotion: reduceMotion)), value: arrived)
    }

    @ViewBuilder
    func zoomSource(_ id: FirstRunCardView.Route, in namespace: Namespace.ID) -> some View {
        #if os(iOS)
        matchedTransitionSource(id: id, in: namespace)
        #else
        self
        #endif
    }
}

// MARK: - The moments, for the Mac to record (MOTION-first-run.md)

#Preview("1a first launch") {
    FirstRunCardView(state: FirstRunCard.state(hasSetups: false, loadFailed: false, arriving: nil,
                                               installed: { _ in false }, redesign: true), onElsewhere: {})
        .environment(ProviderStore(inMemory: true))
}

#Preview("1a below the RAM floor") {
    FirstRunCardView(state: FirstRunCard.state(hasSetups: false, loadFailed: false, arriving: nil,
                                               physicalBytes: 4 << 30, installed: { _ in false }, redesign: true), onElsewhere: {})
        .environment(ProviderStore(inMemory: true))
}

#Preview("4a downloading 37%") {
    FirstRunCardView(state: .downloading(.init(model: LocalModelCatalog.all[0], fraction: 0.37, waiting: nil)),
                     onElsewhere: {})
        .environment(ProviderStore(inMemory: true))
}

#Preview("4a waiting for wi-fi") {
    FirstRunCardView(state: .downloading(.init(model: LocalModelCatalog.all[0], fraction: 0.37,
                                               waiting: "waiting for wi-fi")), onElsewhere: {})
        .environment(ProviderStore(inMemory: true))
}

#Preview("4a download stopped") {
    FirstRunCardView(state: .downloading(.init(model: LocalModelCatalog.all[0], fraction: nil, waiting: nil)),
                     onElsewhere: {})
        .environment(ProviderStore(inMemory: true))
}

/// The empty chat's column for the card: centred when it fits, scrolling when it doesn't. Never a bare
/// VStack { Spacer; card; Spacer }: a card taller than the room above the keyboard sets the column's height and pushes
/// the composer's inset under the keyboard (FirstRunCardColumnTests).
struct FirstRunCardColumn<Card: View>: View {
    @ViewBuilder let card: Card

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                card
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
    }
}
