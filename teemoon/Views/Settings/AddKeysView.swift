//
//  AddKeysView.swift
//  teemoon
//
//  What a paste found (KeyPasteCard opens it): the detection moment (MOTION.md §1), then the found list. Layout over
//  AddKeysModel and KeyDetectionTimeline. The paste is never drawn as text: from the first frame only the keys are
//  drawn, masked (KeyMask), and everything else is grey bars (KeyPaste.redact). Never add a text field here: another company's
//  keyboard would then see a key. A ScrollView, not a Form, so keys can fly between rows.
//

import SwiftUI

struct AddKeysView: View {
    @Environment(ProviderStore.self) private var providerStore
    @Environment(AppSettings.self) private var settings
    @PageDismiss() private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    @State private var saved = false
    /// The save tap is checking keys at pasted addresses: a second tap does nothing.
    @State private var saving = false
    @State private var model: AddKeysModel
    @State private var keyNotStored = false
    /// The redacted drawing of a paste, until its rows take over: keys and bar widths only.
    @State private var layout: KeyPaste.Layout?
    @State private var phase: KeyDetectionTimeline.Phase = .list
    @State private var lit: Set<Int> = []
    @State private var sweep: CGFloat = 0
    @State private var shownIgnored = 0
    @State private var stagger = KeyDetectionTimeline.maxStagger
    @State private var run = 0
    /// The rows' own words draw in once their keys have landed, so nothing is ever written over something else.
    @State private var landed = false
    /// Rows whose key is shown in full, by tap.
    @State private var revealed = KeyReveal()
    /// The model list a row opened, pushed in this sheet. The row's number and nothing of its key.
    @State private var models: ModelsPage?
    @ReadsKeyScreen private var keyScreen
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var keySpace
    /// The card whose paste this is. The page takes what was found as it appears.
    private let paste: KeyPasteCard?
    /// Preview seam: a paste to run on appear, so each moment can be recorded. Its keys are checked nowhere.
    private let previewPaste: String?

    init(paste: KeyPasteCard) {
        self.paste = paste
        previewPaste = nil
        _model = State(initialValue: AddKeysModel())
    }

    /// `model`: one whose checks a test answers.
    init(previewPaste: String, model: AddKeysModel? = nil) {
        paste = nil
        self.previewPaste = previewPaste
        _model = State(initialValue: model ?? .asksNobody())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let layout {
                    card { redacted(layout) }
                        .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(.easeOut(duration: 0.1))))
                } else {
                    foundCard
                }
                footer
            }
            .padding()
        }
        .themePage()
        .systemBar { page in
            page
                .navigationTitle(KeyAddCopy.autodetectTitle)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar { ToolbarItem(placement: .confirmationAction) { saveButton } }
        }
        .inspectorPage(KeyAddCopy.autodetectTitle) { saveButton }
        .sensoryFeedback(.impact(weight: .light), trigger: lit.count) { old, new in new > old }
        .sensoryFeedback(.success, trigger: model.checksFinished)
        .sensoryFeedback(.error, trigger: model.rejections)
        // The key form's words. Never the system's own beside them: "OSStatus -25308" helps nobody.
        .alert(SetupCopy.keyNotStored, isPresented: $keyNotStored) { Button("ok", role: .cancel) {} }
        .onAppear {
            model.providerStore = providerStore
            model.webSearchKey = { settings.braveSearchKey }
            model.saveWebSearchKey = { try settings.connectBraveGrounding(apiKey: $0) }
            // A paste that landed while the app was away: its checks wait for the app.
            model.sceneInBackground(scenePhase == .background)
            if model.shown(.found) {
                showList()
                resumeChecks()
            } else if let drawing = paste?.takeFound() ?? previewPaste.map({ KeyPaste.redact($0) }) {
                show(drawing)
            } else {
                dismiss()   // its keys were let go of: there is nothing to show
            }
        }
        // Leaving while the save tap checks a pasted address saves nothing. The drawing holds keys too. The model list over
        // this page is not leaving (`AddKeysModel.hidden`): its rows are drawn and landed by the time one can be tapped.
        .onDisappear {
            run += 1
            layout = nil
            revealed.hideAll()
            model.hidden(.found)
        }
        // It can come long after the found keys were announced, and at the save tap for an address from the text.
        .onChange(of: model.chooseModelLine) { _, line in
            if let line, models == nil { AccessibilityNotification.Announcement(line).post() }
        }
        .setupPage(item: $models) { modelList($0.id) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.sceneInBackground(true) }
            if phase == .active { model.sceneInBackground(false); resumeChecks() }
        }
    }

    private var saveButton: some View {
        Button { save() } label: {
            ZStack {
                Text(KeyAddCopy.saveN(model.saveCount)).opacity(saved ? 0 : model.canSave ? 1 : 0.35)
                if saved { DrawnCheckmark().foregroundStyle(theme.color(\.ok)) }
            }
        }
            .fontWeight(model.canSave ? .semibold : .regular)
            .contentTransition(.numericText(value: Double(model.saveCount)))
            .animation(.snappy, value: model.canSave)
            .animation(.snappy, value: model.saveCount)
            .disabled(!model.canSave || saved || saving)
            .accessibilityHint(model.chooseModelLine ?? "")
            .accessibilityIdentifier("addKeys.save")
    }

    // MARK: - Detection (MOTION.md §1)

    private func redacted(_ layout: KeyPaste.Layout) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(layout.lines.prefix(Self.maxDrawnLines).enumerated()), id: \.offset) { _, line in
                FlowLayout(spacing: 0, lineSpacing: 3) {
                    ForEach(Array(line.segments.enumerated()), id: \.offset) { _, segment in
                        segmentView(segment)
                    }
                }
                .frame(minHeight: 12, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            // One light band, top to bottom, once.
            if phase == .sweeping {
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, theme.color(\.accentFill).opacity(0.18), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 44)
                        .offset(y: sweep * max(0, geo.size.height - 22) - 22)
                }
                .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(KeyAddCopy.found)
    }

    @ViewBuilder
    private func segmentView(_ segment: KeyPaste.RedactedLine.Segment) -> some View {
        switch segment {
        case .bar(let n):
            Capsule().fill(Color.secondary.opacity(0.22))
                .frame(width: min(CGFloat(n) * 6.5, 260), height: 9)
                .padding(.vertical, 3)
        case .space:
            Color.clear.frame(width: 6, height: 9)
        case .key(let key, let found):
            let isLit = found.map(lit.contains) ?? false
            Text(KeyMask.text(key))
                .font(.system(.caption, design: .monospaced))
                .lineLimit(1)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(Capsule().fill(isLit ? theme.color(\.accentFill).opacity(0.2) : Color.clear))
                .modifier(FlyingKey(id: found, namespace: keySpace))
        }
    }

    /// The drawing shows this many lines at most: thousands of lines of bars would hold the main thread.
    static let maxDrawnLines = 300

    private func show(_ drawing: KeyPaste.Layout) {
        run += 1
        let token = run
        model.apply(drawing.result)
        let timeline = KeyDetectionTimeline(found: drawing.result.found.count, lines: drawing.lines.count)
        layout = drawing
        lit = []
        sweep = 0
        shownIgnored = 0
        landed = false
        revealed.hideAll()
        stagger = timeline.stagger
        phase = .redacted
        Task { await model.checkAll() }
        Task { await play(drawing, timeline, token) }
    }

    /// Visual only: the rows already exist, so nothing here holds the user up, and a new paste cancels it.
    private func play(_ drawing: KeyPaste.Layout, _ timeline: KeyDetectionTimeline, _ token: Int) async {
        if reduceMotion {
            try? await Task.sleep(for: .seconds(KeyDetectionTimeline.reducedHold))
            guard run == token else { return }
            withAnimation(.easeInOut(duration: 0.25)) { phase = .list; layout = nil; landed = true }
            shownIgnored = drawing.result.ignoredLines
            announce()
            return
        }
        phase = .sweeping
        withAnimation(.smooth(duration: KeyDetectionTimeline.sweepDuration)) { sweep = 1 }
        var elapsed = 0.0
        for (i, line) in drawing.lines.enumerated() {
            let keys = line.segments.compactMap { seg -> Int? in
                if case .key(_, let found?) = seg { return found } else { return nil }
            }
            guard !keys.isEmpty else { continue }
            let wait = timeline.sweepDelay(i) - elapsed
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)); elapsed += wait }
            guard run == token else { return }
            withAnimation(.snappy) { lit.formUnion(keys) }
        }
        let rest = KeyDetectionTimeline.sweepDuration - elapsed
        if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
        guard run == token else { return }
        withAnimation(.snappy) { phase = .list; layout = nil }
        withAnimation(.snappy.delay(KeyDetectionTimeline.flyDuration)) { shownIgnored = drawing.result.ignoredLines }
        withAnimation(.easeOut(duration: 0.2).delay(KeyDetectionTimeline.flyDuration)) { landed = true }
        announce()
    }

    /// The rows as they are once the drawing is over, with no motion: the page was gone while it played.
    private func showList() {
        phase = .list
        landed = true
        shownIgnored = model.ignoredLines
    }

    /// The checks that going away cut off.
    private func resumeChecks() { Task { await model.checkAll() } }

    private func announce() {
        AccessibilityNotification.Announcement(model.announcement).post()
    }

    // MARK: - Found

    /// The row whose model list is up. It comes with the page: in the panel a row kept beside a flag was still the old one
    /// when the page was made, and the page was empty (2026-12-27).
    private struct ModelsPage: Hashable, Identifiable { let id: Int }

    /// The key form's own list and search. Its pages count as this step's: the sheet closed from one of them leaves it.
    @ViewBuilder
    private func modelList(_ id: Int) -> some View {
        if let row = model.rows.first(where: { $0.id == id }) {
            ModelBrowserView(selectedModel: Binding(get: { model.rows.first { $0.id == id }.flatMap { model.startingModel($0) }?.id ?? "" },
                                                    set: { _ in }),
                             door: ModelBrowserDoor(title: model.modelListTitle(row), models: row.models,
                                                    showsConfidentialityTags: model.showsConfidentialityTags(row)),
                             onSelect: { model.startWith($0, for: id) },
                             embedsNavigationStack: SetupPage.ownsStack,
                             onScreen: { shown, isShown in
                                 let page: AddKeysModel.Page = shown == .list ? .models : .modelInfo
                                 if !isShown { model.hidden(page) } else if model.shown(page) { resumeChecks() }
                             })
        }
    }

    /// The model a key starts with, as the key form's row draws it. Its caption is said once, under the first.
    private func modelRow(_ row: AddKeysModel.Row, _ start: AddKeysModel.StartingModel, captioned: Bool) -> some View {
        Button {
            models = ModelsPage(id: row.id)
        } label: {
            HStack {
                if captioned {
                    TwoLineLabel(title: start.name, caption: SetupCopy.startingModel, isAction: start.needsPick)
                } else {
                    Text(start.name).foregroundStyle(theme.color(start.needsPick ? \.accentText : \.ink)).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if start.isAsking {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                        .foregroundStyle(theme.color(\.ink3)).accessibilityHidden(true)
                }
            }
            .font(.subheadline)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(start.isAsking || saving || saved)
        // With several keys the model alone does not say whose it is.
        .accessibilityLabel("\(row.title), \(start.name)")
        .accessibilityHint(SetupCopy.startingModel)
        .accessibilityIdentifier("addKeys.model")
    }

    private var foundCard: some View {
        let starts = model.rows.map { model.startingModel($0) }, captioned = starts.firstIndex { $0 != nil }
        return card {
            Text(KeyAddCopy.found).font(.footnote.weight(.semibold)).foregroundStyle(theme.color(\.ink2))
                .textCase(.lowercase).opacity(landed ? 1 : 0)
            ForEach(Array(model.rows.enumerated()), id: \.element.id) { i, row in
                rowView(row, start: starts[i], captioned: i == captioned)
                    .animation(reduceMotion ? .easeInOut(duration: 0.25) : .snappy.delay(stagger * Double(i)),
                               value: phase)
                if i < model.rows.count - 1 { Divider() }
            }
            // Back to the card, as the back button goes: what was pasted is dropped with the page.
            RowPill(title: KeyAddCopy.pasteAgain, wraps: true) { dismiss() }
                .opacity(landed ? 1 : 0)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.ignoredLines > 0, phase == .list {
                Text(KeyAddCopy.ignoredLines(shownIgnored))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(shownIgnored)))
            }
            if phase == .list, let line = model.notTakenLine { Text(line) }
        }
        .font(.footnote).foregroundStyle(theme.color(\.ink2)).textCase(.lowercase)
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func rowView(_ row: AddKeysModel.Row, start: AddKeysModel.StartingModel?, captioned: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: row.service?.glyph ?? (row.places.isEmpty ? "questionmark.circle" : WhereLocality.cloud.systemImage))
                    .symbolEffect(.bounce, value: reduceMotion ? 0 : (phase == .list ? 1 : 0))
                    .foregroundStyle(theme.color(\.ink))
                Text(row.title).font(.subheadline.weight(.semibold)).textCase(.lowercase)
                    .accessibilityIdentifier("addKeys.rowTitle")
                Spacer()
                checkMark(row)
                if model.needsPick(row) || model.needsTurningOn(row) {
                    Button { model.pick(row.id) } label: {
                        Image(systemName: model.isPicked(row) ? "largecircle.fill.circle" : "circle")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.plain)
                    .sensoryFeedback(.selection, trigger: model.isPicked(row))
                    .accessibilityLabel(row.title)
                    .accessibilityAddTraits(model.isPicked(row) ? .isSelected : [])
                }
            }
            .opacity(landed ? 1 : 0)
            // A key that can't chat is not kept: there is nothing to show.
            if !row.found.key.isEmpty { keyText(row) }
            Group {
            if let name = row.found.name {
                Text(name).font(.caption2.monospaced()).foregroundStyle(theme.color(\.ink2))
            }
            status(row)
            if let line = model.pickLine(row) {
                Text(line).font(.caption).foregroundStyle(theme.color(\.ink2)).textCase(.lowercase)
            }
            if let question = model.replaceQuestion(row), row.check == .works || row.check == .noCredit || row.check == .couldNotCheck || isNotChecked(row) {
                Text(question).font(.caption)
                // Side by side only where both are whole.
                ViewThatFits(in: .horizontal) {
                    HStack { replacePills(row) }
                    VStack(alignment: .leading, spacing: 8) { replacePills(row) }
                }
                .sensoryFeedback(.selection, trigger: model.replaceAnswer(row))
            }
            if let start { modelRow(row, start, captioned: captioned).transition(.opacity) }
            }
            .opacity(landed ? 1 : 0)
        }
        .padding(.vertical, 2)
        .animation(.snappy, value: row.check)
        .animation(.snappy, value: start)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func replacePills(_ row: AddKeysModel.Row) -> some View {
        RowPill(title: KeyAddCopy.replaceYes, selected: model.replaceAnswer(row) == true, wraps: true) {
            model.decideReplace(row.id, replace: true)
        }
        RowPill(title: KeyAddCopy.keepSaved, selected: model.replaceAnswer(row) == false, wraps: true) {
            model.decideReplace(row.id, replace: false)
        }
    }

    /// Masked until its own tap; in full it wraps and is never cut.
    private func keyText(_ row: AddKeysModel.Row) -> some View {
        let screen = keyScreen, shown = revealed.shows(row.id, on: screen)
        return Button {
            withAnimation(.snappy) { revealed.toggle(row.id, on: screen) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(shown ? row.found.key : KeyMask.text(row.found.key))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.color(\.ink))
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(FlyingKey(id: row.id, namespace: keySpace))
                Image(systemName: shown ? "eye.slash" : "eye").font(.caption).foregroundStyle(theme.color(\.ink))
                    .opacity(landed ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Scrolled off and back it is masked again.
        .onScrollVisibilityChange(threshold: 0.01) { if !$0 { revealed.hide(row.id) } }
        .accessibilityLabel(shown ? KeyAddCopy.hideKey(row.title) : KeyAddCopy.showKey(row.title))
        .accessibilityIdentifier("addKeys.reveal")
    }

    /// A spinner that becomes a drawn checkmark; nothing for a key that is not checked.
    @ViewBuilder
    private func checkMark(_ row: AddKeysModel.Row) -> some View {
        switch row.check {
        case .idle, .checking:
            Image(systemName: "circle.dotted")
                .symbolEffect(.rotate, isActive: !reduceMotion)
                .foregroundStyle(theme.color(\.ink2))
                .transition(.opacity)
        case .works:
            DrawnCheckmark().foregroundStyle(theme.color(\.ok))
        case .rejected:
            Image(systemName: "xmark.circle.fill").foregroundStyle(theme.color(\.red)).transition(.symbolEffect(.appear))
        default:
            EmptyView()
        }
    }

    private func isNotChecked(_ row: AddKeysModel.Row) -> Bool {
        if case .notChecked = row.check { return true }
        return false
    }

    /// The row's lines under its key: its notice first, then the question it asks, else what its check said.
    @ViewBuilder
    private func status(_ row: AddKeysModel.Row) -> some View {
        if let notice = row.notice {
            noticeLines(notice, row)
        } else if let question = row.question {
            questionLines(question, row)
        } else {
            checkLine(row)
        }
    }

    @ViewBuilder
    private func noticeLines(_ notice: AddKeysModel.Row.Notice, _ row: AddKeysModel.Row) -> some View {
        switch notice {
        case .notAChatKey(let never):
            Text(KeyAddCopy.notAChatKey(never)).font(.caption).foregroundStyle(theme.color(\.ink2)).textCase(.lowercase)
        case .badAddress(let problem):
            Text(KeyAddCopy.badAddress(problem)).font(.caption).foregroundStyle(theme.color(\.warning)).textCase(.lowercase)
        case .pastedAddress(let host, let waiting):
            if let owner = row.keyOfAnotherProvider {
                Text(KeyAddCopy.keyOfAnother(owner, sentTo: host)).font(.caption).foregroundStyle(theme.color(\.warning))
            }
            Text(waiting ? KeyAddCopy.checkedOnSave : KeyAddCopy.addressFromText)
                .font(.caption).foregroundStyle(theme.color(\.ink2)).textCase(.lowercase)
            if !waiting { checkLine(row) }
        case .newGoogleKeyRefused:
            Text(KeyAddCopy.newGoogleKeyRefused).font(.caption).foregroundStyle(theme.color(\.red))
        }
    }

    @ViewBuilder
    private func questionLines(_ question: AddKeysModel.Row.Question, _ row: AddKeysModel.Row) -> some View {
        Group {
            switch question {
            case .service(let hint):
                if let hint { Text(KeyAddCopy.hintNote(hint.label)) }
            case .brave:
                EmptyView()
            case .region(let server, let picked, let said):
                Text(KeyAddCopy.whichRegion(server.label))
                if said, let picked { Text(KeyAddCopy.hintNote(regionName(picked))) }
            }
        }
        .font(.caption).foregroundStyle(theme.color(\.ink2))
        answerButtons(row)
        if case .region = question {
            Text(KeyAddCopy.regionNote).font(.caption).foregroundStyle(theme.color(\.ink2)).textCase(.lowercase)
        }
    }

    @ViewBuilder
    private func checkLine(_ row: AddKeysModel.Row) -> some View {
        let name = row.placeName ?? ""
        switch row.check {
        case .idle, .checking:
            Text(KeyAddCopy.checking(name))
                .font(.caption).foregroundStyle(theme.color(\.ink2)).textCase(.lowercase)
                // Gone at once: fading out, it lay under the answer that takes its place.
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
        case .works:
            Text(KeyAddCopy.works).font(.caption).foregroundStyle(theme.color(\.ok)).textCase(.lowercase)
        case .rejected:
            Text(KeyAddCopy.rejectedTitle(name))
                .font(.caption).foregroundStyle(theme.color(\.red))
        case .noCredit:
            // The single-key screen's own note (AddEditProviderModel.keySaveNotice .noCredit): no wording of its own.
            Text(AddEditProviderModel.KeySaveCopy.noCredit).font(.caption).foregroundStyle(theme.color(\.warning)).textCase(.lowercase)
        case .couldNotCheck:
            Text(KeyAddCopy.couldNotCheck(name)).font(.caption).foregroundStyle(theme.color(\.ink2))
                .textCase(.lowercase)
        case .notChecked(let why):
            Text(notCheckedLine(why)).font(.caption).foregroundStyle(theme.color(\.warning)).textCase(.lowercase)
        case .alreadySaved:
            Text(KeyAddCopy.alreadySaved).font(.caption).foregroundStyle(theme.color(\.ink2)).textCase(.lowercase)
        case .mismatch:
            Text(KeyAddCopy.mismatch).font(.caption).foregroundStyle(theme.color(\.warning)).textCase(.lowercase)
        case .unknown:
            Text(KeyAddCopy.unknown).font(.caption).foregroundStyle(theme.color(\.ink2)).textCase(.lowercase)
        case .notHere:
            Text(KeyAddCopy.otherCompatibleNotHere).font(.caption).foregroundStyle(theme.color(\.ink2)).textCase(.lowercase)
        case .waitingForAnswer:
            EmptyView()
        }
    }

    /// `row.choices` in order. The preselected one is outlined as suggested, never chosen: only a tap answers.
    private func answerButtons(_ row: AddKeysModel.Row) -> some View {
        FlowLayout(spacing: 8, lineSpacing: 8) {
            ForEach(Array(row.choices.enumerated()), id: \.offset) { _, choice in
                let suggested = row.preselected == choice
                RowPill(title: answerTitle(choice, row), suggested: suggested, wraps: true) { Task { await model.answer(row.id, choice) } }
                    .accessibilityValue(suggested ? KeyAddCopy.suggested : "")
                    .accessibilityIdentifier("addKeys.answer")
            }
        }
    }

    private func answerTitle(_ choice: KeyChoice, _ row: AddKeysModel.Row) -> String {
        switch choice {
        case .service(.braveSearch): KeyAddCopy.braveSearchChoice
        case .service(let s): s.displayName
        case .bothBrave: KeyAddCopy.braveBoth
        case .otherCompatible: KeyAddCopy.otherCompatible
        case .hinted: KeyAddCopy.hintYes(row.found.hint?.label ?? "")
        case .region(let address): regionName(address)
        }
    }

    private func regionName(_ address: KeyServer.Address) -> String {
        address.region == "china" ? KeyAddCopy.regionChina : KeyAddCopy.regionInternational
    }

    private func notCheckedLine(_ why: AddKeysModel.NotChecked) -> String {
        switch why {
        case .nvidia: KeyAddCopy.notCheckedNVIDIA
        case .braveAnswers: KeyAddCopy.notCheckedBraveAnswers
        case .webSearch: KeyAddCopy.notCheckedWebSearch
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The list's own card tone, so this card matches the other setup forms in every theme.
            .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(PaneCardFill()))
    }

    /// Keys at a pasted address are asked there first; one refused, and nothing is saved on this tap.
    private func save() {
        guard !saving, !saved else { return }
        saving = true
        Task {
            defer { saving = false }
            guard await model.checkPasted() else { return }
            do {
                guard try model.save() > 0 else { return }
                paste?.saved()
                withAnimation(.snappy) { saved = true }
                try? await Task.sleep(for: .seconds(AddEditProviderModel.dismissAfterSaved))
                dismiss()
            } catch {
                keyNotStored = true
            }
        }
    }
}

/// The key's shared identity between the paste and its found row, so it lifts out and flies there.
private struct FlyingKey: ViewModifier {
    let id: Int?
    let namespace: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if let id, !reduceMotion {
            content.matchedGeometryEffect(id: "key-\(id)", in: namespace, properties: .frame, anchor: .leading)
        } else {
            content
        }
    }
}

/// A checkmark that draws in where the OS can (iOS 26), and appears otherwise.
struct DrawnCheckmark: View {
    var body: some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            Image(systemName: "checkmark.circle.fill").transition(.symbolEffect(.drawOn))
        } else {
            Image(systemName: "checkmark.circle.fill").transition(.symbolEffect(.appear))
        }
    }
}

#Preview("motion · key detection") {
    NavigationStack {
        AddKeysView(previewPaste: """
            HOME=/Users/someone
            AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY
            OPENROUTER_API_KEY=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
            XAI_API_KEY=xai-TESTxTESTxTESTxTEST0123456789abcdefABCDEF0123456789abcdefABCDEF0123456789
            NVIDIA_API_KEY=nvapi-TEST_test-TEST_test-0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJ
            BRAVE_SEARCH_API_KEY=BSATESTtestTESTtest0123456789a
            """)
            .environment(ProviderStore(inMemory: true))
            .environment(AppSettings())
    }
}
