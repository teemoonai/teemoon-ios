//
//  TrustLadderView+None.swift
//  teemoon
//

import SwiftUI

extension TrustLadderView {
    // MARK: on device (nothing to attest, because nothing is sent)

    var isOnDevice: Bool {
        providerStore.activeProvider?.isLocal == true
    }

    /// Shown when the model runs on this phone.
    ///
    /// The generic not-attestable copy was rendering here, and every line of it
    /// was false — not merely unhelpful:
    ///
    ///   - "standard HTTPS protects your messages on the way to Gemma 4 E2B" —
    ///     there is no way to it and no HTTPS. Nothing leaves the device.
    ///   - "Gemma 4 E2B can read your messages" — the model is a file in this
    ///     app's container. There is no operator behind it to read anything.
    ///   - "teemoon can't prove where this runs" — it runs here, which is the one
    ///     claim on this screen that needs no proof at all.
    ///
    /// And it offered "choose an end-to-end encrypted model", which would move
    /// the user OFF the most private option teemoon has and onto someone else's
    /// hardware. Same argument as `selfHostedView`, one step stronger: there
    /// isn't even a network hop to describe.
    ///
    /// Deliberately the same SHAPE as `selfHostedView` — hero, one evidence card,
    /// no rung picker. These are the two "nothing to attest because there is
    /// nobody to attest to" states and they should read as siblings; the ladder
    /// adds technical depth to a PROOF, and neither of these has one to descend
    /// into.
    ///
    /// Like home, it closes on one honest limit rather than a wall of green. The
    /// limit is the attestation one, not an at-rest-encryption lecture: this
    /// screen answers "who else can read this", the answer is nobody remote, and
    /// what's missing is a proof you could show a third party.
    var onDeviceView: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "lock.iphone")
                    .scaledFont(size: 40, weight: .semibold, relativeTo: .title)
                    .foregroundStyle(teeVerified)
                    // decorative: the title under it says the same thing, and VoiceOver read the raw symbol
                    // name ("lock.laptopcomputer") — the accessibility audit's finding, 2026-10-05
                    .accessibilityHidden(true)
                Text("nothing leaves this phone unless you turn on web search")
                    .font(.title.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("attestation.onDevice.hero")
                Text("\(modelName) runs on this device. your messages are answered here, so there is no server to trust and no network to protect them on. web search, if you turn it on, sends its queries to Brave.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            EvidenceCard(title: "what this means",
                         subtitle: "the whole picture — nothing hidden.") {
                noneRow("checkmark.circle.fill", teeVerified,
                        "the model runs on this phone",
                        "teemoon runs the model directly on your phone. nothing leaves this device unless web search is on. with web search on, only search queries go to Brave.")
                noneRow("checkmark.circle.fill", teeVerified,
                        "no company to trust",
                        "no company answers this chat, so no company has your messages to hand over.")
                noneRow("checkmark.circle.fill", teeVerified,
                        "works offline",
                        "this chat works in airplane mode, because the model runs on your phone.")
                // No "no hardware proof" row, unlike home. Attestation
                // exists to answer "can I trust a machine I don't control", and
                // there is no such machine here — so listing its absence invents a
                // shortfall against a bar this state doesn't need to clear. Home
                // keeps the row because there IS a remote host there, even if it's
                // yours.
            }
        }
    }


    // MARK: self-hosted (nothing to attest, because there is no one to attest to)

    /// True when the active provider points at a machine on the user's own
    /// network — loopback, LAN, link-local, or a Tailscale/`.local` name.
    var isSelfHosted: Bool {
        providerStore.activeProvider?.isSelfHosted == true
    }

    /// Whether the hop to that machine is itself encrypted. Tailscale serve gives
    /// https; a plain LAN box is usually http, and saying "encrypted in transit"
    /// there would be a lie.
    var selfHostedUsesTLS: Bool {
        providerStore.activeProvider?.openAIBaseURL?.scheme?.lowercased() == "https"
    }

    /// Shown when the model runs on hardware the user controls. The generic
    /// not-attestable copy is actively WRONG here: it says "<provider> can read
    /// your messages" (the provider is your own computer), and "teemoon can't
    /// prove where this runs" (you started it). Framing the most private option
    /// teemoon supports with the warning built for the least private one is
    /// backwards, so this states what is actually true.
    ///
    /// No rung picker: the ladder exists to add technical depth to a proof, and
    /// there is no proof here to go deeper into.
    ///
    /// The machine's name is deliberately never printed — it is a personal
    /// hostname and this screen gets screenshotted.
    var selfHostedView: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "lock.laptopcomputer")
                    .scaledFont(size: 40, weight: .semibold, relativeTo: .title)
                    .foregroundStyle(teeVerified)
                    // decorative: the title under it says the same thing, and VoiceOver read the raw symbol
                    // name ("lock.laptopcomputer") — the accessibility audit's finding, 2026-10-05
                    .accessibilityHidden(true)
                Text("on your own machine")
                    .font(.title.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("attestation.selfHosted.hero")
                Text("this model runs on hardware you control. teemoon talks to it directly — no company sits in the middle.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            EvidenceCard(title: "what this means",
                         subtitle: "the whole picture — nothing hidden.") {
                noneRow("checkmark.circle.fill", teeVerified,
                        "messages stay on your network",
                        PlainPageCopy.ownNetwork)
                noneRow("checkmark.circle.fill", teeVerified,
                        "no operator to trust",
                        "there is no provider here who could read your chats. the only party with access is you, on the machine serving the model.")
                if selfHostedUsesTLS {
                    noneRow("checkmark.circle.fill", teeVerified,
                            "encrypted in transit",
                            "the connection to your server uses https, so the hop across your network is protected too.")
                } else {
                    plainRow(PlainPageCopy.plainHTTPAtHome(provider: providerStore.activeProvider))
                }
                noneRow("minus.circle", .secondary,
                        "no hardware proof",
                        "teemoon can't prove what software runs on your computer, unlike a secure enclave. you control the machine, though there's no proof to show others.")
            }
        }
    }


    // MARK: not attestable (honest .none — never a fabricated chain)

    /// Shown when there's nothing to attest: a non-attestation provider, or a
    /// near.ai model with no confidential endpoint (e.g. a retired model). It
    /// states the truth — not end-to-end encrypted, the provider can read it —
    /// instead of the ladder, which would imply a proof that doesn't exist.
    var notAttestableView: some View {
        VStack(alignment: .leading, spacing: 22) {
            // Hero — calm and honest. An open lock, never a shield: there is no
            // protection here to imply.
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "lock.open")
                    .scaledFont(size: 40, weight: .semibold, relativeTo: .title)
                    .foregroundStyle(.secondary)
                    // decorative: the title under it says the same thing, and VoiceOver read the raw symbol
                    // name ("lock.laptopcomputer") — the accessibility audit's finding, 2026-10-05
                    .accessibilityHidden(true)
                Text("not end-to-end encrypted")
                    .font(.title.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(notAttestableLead)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 3A on a plain near.ai chat: the incident's card under the hero, at both rungs (android NoneView).
            if let notice = IncidentCardDismissal.shared.card(session.incidentNotices(audit: audit)) { IncidentCard(notice: notice) }

            if showsRungPicker { RungPicker(rung: $rung) }

            // The honest split: the one real guarantee (transit) with a green
            // check, and what's absent with a neutral grey minus — never a red
            // alarm. This is a limitation of the chosen model, not a breach.
            EvidenceCard(title: "what this means",
                         subtitle: "the whole picture — nothing hidden.") {
                plainRow(PlainPageCopy.onTheWay(provider: providerStore.activeProvider, providerName: providerDisplayName))
                noneRow("minus.circle", .secondary,
                        "\(providerDisplayName) can read your messages",
                        "your messages aren't locked to an enclave, so \(providerDisplayName) can read what you send.")
                noneRow("minus.circle", .secondary,
                        "no hardware proof to check",
                        "without hardware proof, teemoon can't prove where this runs or who sees your messages.")
            }

            // near.ai-specific: make clear this isn't teemoon failing — the model
            // simply isn't offered confidentially.
            if let note = PlainPageCopy.note(provider: providerStore.activeProvider, modelName: modelName, listHasSaid: PlainPageCopy.listHasSaid(providerStore.activeProvider),
                                             noConfidentialEndpoint: session.noConfidentialEndpoint) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle").font(.footnote)
                        .foregroundStyle(.tertiary).glyphColumn(18, relativeTo: .footnote)
                    Text(note)
                        .font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Expert: the technical reason there's nothing to attest.
            if rung == .expert {
                EvidenceCard(title: "why there's nothing to attest",
                             subtitle: "the technical reason, for the record.") {
                    trustRow("network", "no confidential endpoint — this model has no entry in near.ai's `/endpoints` directory, so there's no sealed host to reach.")
                    trustRow("cpu", "no enclave quote — without a direct host there's no Intel TDX / NVIDIA GPU quote to verify.")
                    trustRow("lock.open", PlainPageCopy.transportOnly(provider: providerStore.activeProvider))
                }
            }

            // The way out, named honestly: whose models, whose key, and that
            // the chat leaves this provider. One gate — the credential lookup
            // the send gate uses — so a keyless near.ai setup (legacy, or a
            // lost key) reads as "add a key", never as a picker that dies at send.
            let cta = EncryptedModelCTA.resolve(nearAI: nearAIProvider, hasKey: nearAIHasKey)
            Button {
                if cta.opensPicker { showEncryptedModelPicker = true } else { showNearAIKeyForm = true }
            } label: {
                let words = VStack(alignment: .leading, spacing: 2) {
                    Text(cta.title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(cta.opensPicker ? AnyShapeStyle(teeVerified) : AnyShapeStyle(.primary))
                    Text(cta.detail)
                        .font(.footnote)
                        .foregroundStyle(cta.opensPicker ? AnyShapeStyle(teeVerified.opacity(0.8)) : AnyShapeStyle(.secondary))
                }
                .fixedSize(horizontal: false, vertical: true)
                let glyph = Image(systemName: cta.opensPicker ? "checkmark.shield.fill" : "shield")
                Group {
                    if typeSize.isAccessibilitySize {
                        // Glyphs above the words: beside them the words got a one-word column ("en-cryp-tion").
                        VStack(alignment: .leading, spacing: 8) {
                            HStack { glyph; Spacer(minLength: 0); Image(systemName: "arrow.right") }
                            words
                        }
                    } else {
                        HStack(spacing: 10) {
                            glyph
                            words
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.right")
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .background(cta.opensPicker ? AnyShapeStyle(teeVerifiedSoft) : AnyShapeStyle(Color(.tertiarySystemFill)),
                            in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(cta.opensPicker ? AnyShapeStyle(teeVerified) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(cta.opensPicker ? "trust.switchToNearAI" : "trust.addNearAIKey")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Pages inside the trust screen, never a second sheet (the maintainer 2026-12-22). Saving comes back here. Round the whole
    /// screen, not on the button that opens them: in the panel a page takes the place of what it is on.
    func setupPages(_ screen: some View) -> some View {
        screen
            .setupPage(isPresented: $showEncryptedModelPicker) {
                if let p = nearAIProvider {
                    ModelBrowserView(selectedModel: $pickedEncryptedModel,
                                     door: .encryptedPicker(for: p, apiKey: providerStore.browseCredential(for: p)),
                                     onSelect: selectEncryptedModel,
                                     embedsNavigationStack: SetupPage.ownsStack)
                }
            }
            .setupPage(isPresented: $showNearAIKeyForm) {
                if case .addNearAIKey(let existing) = EncryptedModelCTA.resolve(nearAI: nearAIProvider, hasKey: nearAIHasKey), let existing {
                    AddEditProviderView(mode: .edit(existing), embedInNavigationStack: SetupPage.ownsStack)
                } else {
                    AddEditProviderView(mode: .add, initialPreset: .nearAI, embedInNavigationStack: SetupPage.ownsStack)
                }
            }
            .onChange(of: showNearAIKeyForm) { _, shown in if !shown { refreshNearAIKey() } }
    }

    /// nil hides the CTA — nothing actionable.
    var nearAIProvider: Provider? { providerStore.nearAIProvider }

    /// Re-snapshot the credential the CTA is resolved from. Called on
    /// appearance and whenever the key form closes — the form is the one thing
    /// on this screen that can make the answer change under it.
    func refreshNearAIKey() {
        nearAIHasKey = nearAIProvider.map { providerStore.hasCredential(for: $0) } ?? false
    }

    /// Applies the pick: point the near.ai provider at the chosen model,
    /// make it active, and re-verify — the sheet re-renders into the live
    /// verifying → verified chain for the new model.
    func selectEncryptedModel(_ model: KnownModel) {
        guard var p = nearAIProvider, p.isSealableNearAI else { return }   // never a /v1/messages setup
        p.model = model.id
        // The store's hook starts the check.
        providerStore.saveAndSelect(p)
    }

    var notAttestableLead: String {
        let provider = providerStore.activeProvider
        // Read through the session, so a list that arrives late redraws the page.
        if let provider { _ = session.deadline.tier(for: provider.model) }
        return PlainPageCopy.lead(provider: provider, providerName: providerDisplayName, modelName: modelName, listHasSaid: PlainPageCopy.listHasSaid(provider))
    }

    func plainRow(_ row: PlainPageCopy.Row) -> some View {
        noneRow(row.holds ? "checkmark.circle.fill" : "minus.circle", row.holds ? teeVerified : .secondary, row.title, row.detail)
    }

    func noneRow(_ icon: String, _ tint: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.body).foregroundStyle(tint).glyphColumn(20, relativeTo: .body)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout).fontWeight(.medium)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }


}
