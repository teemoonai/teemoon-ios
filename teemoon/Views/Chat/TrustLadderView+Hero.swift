//
//  TrustLadderView+Hero.swift
//  teemoon
//

import NearAITrust
import SwiftUI

extension TrustLadderView {
    // MARK: hero

    func hero() -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: summary.headerIcon)
                .scaledFont(size: 40, weight: .semibold, relativeTo: .title)
                .foregroundStyle(heroColor())
            Text(heroTitle)
                .font(.title.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
            Text(heroSubtitle)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // Flows, so "re-verify" moves under the meta line rather than breaking at its hyphen.
            FlowLayout(spacing: 8) {
                if !metaLine.isEmpty {
                    Text(metaLine).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("trust.status")
                }
                Button(action: rerun) {
                    Label {
                        Text("re-verify")
                    } icon: {
                        if session.reverifyInFlight {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .font(.caption.weight(.medium))
                    .fixedSize()
                }
                .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                .disabled(session.reverifyInFlight)
                .accessibilityIdentifier("trust.reverify")
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// TrustVerdict.heroSeverity decides, as for the title lock; a warning review or unchecked code is orange, never red.
    func heroColor() -> Color {
        TitleLockTint.hero(TrustVerdict.heroSeverity(summary.headerSeverity, auditState: modelNodeAuditState,
                                                     provenanceUnchecked: summary.provenanceState == .unchecked)).color
    }

    var heroTitle: String { verdict.heroTitle }
    var heroSubtitle: String { verdict.heroSubtitle }

    var metaLine: String { summary.metaLine(verdict: verdict, reverify: session.reverifyStatusLine) }

    func rerun() {
        timedOut = false
        Task { await session.reverify() }
    }


    // MARK: chain

    /// Everyday (1B): the ladder, then the one slot under a hairline. Expert: 1.1.1's full spine (the maintainer, review
    /// 2026-11-28: the expert view keeps 1.1.1's structure); do not regroup it into near.ai's SDK steps.
    func chainSection(_ proxy: ScrollViewProxy) -> some View {
        let everydayJump: (ChainNode) -> Void = { _ in
            // Up the ladder, not out: flip to expert first, then scroll once its sections exist.
            rung = .expert
            DispatchQueue.main.async { withAnimation(Motion.scroll(reduceMotion: reduceMotion)) { proxy.scrollTo("chain", anchor: .top) } }
        }
        let expertJump: (ChainNode) -> Void = { node in
            guard let target = node.jumpTarget ?? node.jumpTitle else { return }
            withAnimation(Motion.scroll(reduceMotion: reduceMotion)) { proxy.scrollTo(target, anchor: .top) }
        }
        return VStack(alignment: .leading, spacing: TrustUi112Layout.footGap) {
            Text("how your message reaches \(modelName)")
                .font(.subheadline).fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
            if rung == .everyday {
                ChainRailView(nodes: everydayChain, rung: rung, onJump: everydayJump)
                if let foot = verdict.everydayFoot {
                    Divider()
                    ChainRailView(nodes: [ExpertChain.node(foot)], rung: rung, onJump: everydayJump)
                        .accessibilityIdentifier("trust.foot.\(foot.id)")
                }
            } else {
                ChainRailView(nodes: expertChain, rung: rung, onJump: expertJump)
            }
        }
        .id("chain")
    }

    /// The everyday ladder and the expert spine: `ExpertChain` decides them.
    var everydayChain: [ChainNode] { ExpertChain.everyday(verdict) }
    var expertChain: [ChainNode] { session.expertChain(summary, verdict: verdict, errors: expertErrors) }

    /// Worst-verdict rollup for the model node (the slot and the hero read it); nil = no basis to speak.
    var modelNodeAudit: (state: EverydayAuditState?, leaksExposure: String?) { TrustHero.modelNodeAudit(session, audit: audit) }
    var modelNodeAuditState: EverydayAuditState? { modelNodeAudit.state }
}
