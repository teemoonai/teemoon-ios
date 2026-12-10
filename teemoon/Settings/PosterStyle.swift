//
//  PosterStyle.swift
//  teemoon
//
//  1.2.0: the coconut can's packed v4 poster (the maintainer approved the
//  layout in pm 2026-11-30; android variants/120-coconut-v4 b8da5ec0, CoconutV4.kt). Theme data and the rules the
//  poster views obey; the views are PosterViews.swift. Nothing checks for a theme id: a theme with a `poster` draws it.
//

import CoreGraphics
import CoreText
import Foundation

/// Text colour on a fill.
struct PosterInk: Equatable, Sendable {
    let fill: LiftRGB
    let ink: LiftRGB
}

/// One reply panel in the cycle: its fill and inks, the lead line (and its outline), the enlarged numbers, the fine print.
struct PanelStyle: Equatable, Sendable {
    let fill: LiftRGB, ink: LiftRGB, ink2: LiftRGB, link: LiftRGB
    let lead: LiftRGB, leadOutline: LiftRGB?
    let number: LiftRGB
    let finePrint: PosterInk
}

/// A tilted sticker with a hard shadow (the user's messages).
struct StickerStyle: Equatable, Sendable {
    let fill: LiftRGB, ink: LiftRGB, shadow: LiftRGB
    let tilt: Double
    let shadowSize: CGFloat
}

/// A heading or section banner: its fill, its text, and its frame (nil: none).
struct BannerInk: Equatable, Sendable {
    let fill: LiftRGB, ink: LiftRGB
    var frame: LiftRGB? = nil
}

/// The inks off a panel, on the ground: a list's marker and the lead line. They follow the mode, as the ground does.
struct GroundInks: Equatable, Sendable {
    let marker: LiftRGB, lead: LiftRGB
}

/// A product line on the can face, and its banner.
struct PosterClaim: Equatable, Sendable {
    let text: String
    let ink: PosterInk
}

/// The poster chrome (ThemeTokens.poster): every colour, size and line the packed layout reads.
struct PosterStyle: Equatable, Sendable {
    var font: ThemeFont
    let frame: LiftRGB, frameWidth: CGFloat
    let title: PosterInk, titleMax: CGFloat, titleMin: CGFloat
    let providerCell: PosterInk, captionCell: PosterInk, dateCell: PosterInk
    let panels: [PanelStyle], numberScale: CGFloat, leadScale: CGFloat
    let userSticker: StickerStyle
    let leftColumn: PosterInk, rightColumn: PosterInk, columnWidth: CGFloat
    let stamp: PosterInk, stampTilt: Double
    let hero: PosterInk, heroOutline: LiftRGB, heroShadow: LiftRGB
    let faceProvider: PosterInk, faceCaption: PosterInk, faceGround: [LiftRGB]
    /// The composer's panel and the controls' squares.
    let composerGround: LiftRGB, control: PosterInk
    /// The figure (the empty chat) and its head-and-shoulders peek (the title banner's right end).
    let art: String, artPeek: String
    /// the maintainer's WORDING GO (pm themes-1.1.md, 2026-11-30): each line is true of every chat; see `can` for what establishes it.
    let sideLine: String
    let faceClaims: [PosterClaim]
    /// The starburst's one word: shown only where `CanStamp.shows` says.
    let stampWord: String
    /// Block inks the kit carries (design kit 0.2.0, android BlockInks) that no iOS view draws yet: the heading and section
    /// banners, the markers and inline code, and the inks off a panel. Data only; never read them as a drawn surface.
    let headings: [BannerInk], sections: [BannerInk]
    let markerNumber: PosterInk, code: PosterInk, quoteBar: LiftRGB
    let groundLight: GroundInks, groundDark: GroundInks
    /// An untitled chat's banner (android's; the app's existing "new chat", RequestLLMIntent).
    var emptyTitle = "new chat"
    /// Ground above and below a user turn, sticker or photo (the panels touch; a user turn never does).
    var userTurnGap: CGFloat = 8

    /// The lead's size at this Dynamic Type scale (the body's 17 pt × `leadScale`).
    func leadSize(_ textScale: CGFloat) -> CGFloat { 17 * leadScale * textScale }

    func ground(dark: Bool) -> GroundInks { dark ? groundDark : groundLight }

    func panel(_ index: Int) -> PanelStyle { panels[((index % panels.count) + panels.count) % panels.count] }
}

// MARK: - the trust rules

/// The title block's verdict, from the same inputs the plain title reads (E2EETitleBlock and the can face share it).
enum PosterTrust {
    static func chipMode(state: AttestationState, provider: Provider?, isHardFailure: Bool,
                         hardwareUnconfirmedButSealed: Bool, mismatchCount: Int) -> TrustChipMode {
        TrustVerdict.chipMode(.init(
            attestationState: state, requiresConfirmation: false, degradeIsHardFailure: isHardFailure,
            mismatchedResponseCount: mismatchCount, modelName: "", isLocal: provider?.isLocal == true,
            isSelfHosted: provider?.isSelfHosted == true, provenanceDetail: "", hasSigningAddress: false,
            quantDrift: false, deviceBoundary: "", deviceSubject: "",
            hardwareUnconfirmedButSealed: hardwareUnconfirmedButSealed))
    }
}

/// The starburst: ONLY a verified chip with no incident colouring the lock. Every other mode, or no verdict: none.
enum CanStamp {
    static func shows(_ mode: TrustChipMode?, incidentOrange: Bool) -> Bool { mode == .verified && !incidentOrange }
}

/// The lock in the provider cell is closed only while verified or checking.
enum CanCaption {
    static func inBanner(_ mode: TrustChipMode?, incidentOrange: Bool) -> Bool {
        guard !incidentOrange, let mode else { return false }
        return mode == .verified || mode == .verifying
    }
}

/// The empty chat's verdict line: the chip's own caption, only where the starburst would show.
enum CanFaceCaption {
    static func of(_ mode: TrustChipMode?, incidentOrange: Bool, label: String?) -> String? {
        CanStamp.shows(mode, incidentOrange: incidentOrange) ? label : nil
    }
}

// MARK: - the chat's facts

/// A reply's real stats, or nil when none is known: its generation time, its sources, the time it arrived. The app keeps
/// no per-reply token count, so none is shown.
enum CanFinePrint {
    static func of(generatingTime: TimeInterval?, sources: Int, arrivedAt: Date?, timeZone: TimeZone = .current) -> String? {
        var parts: [String] = []
        if let t = generatingTime, t > 0 { parts.append(String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), t)) }
        if sources > 0 { parts.append(sources == 1 ? "1 source" : "\(sources) sources") }
        if let arrivedAt, arrivedAt.timeIntervalSince1970 > 0 {
            var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
            let c = cal.dateComponents([.hour, .minute], from: arrivedAt)
            parts.append(String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The date cell and the left column: the chat's own facts only.
enum CanFacts {
    static func date(_ d: Date?, timeZone: TimeZone = .current) -> String? {
        guard let d else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let c = cal.dateComponents([.day, .month], from: d)
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        return "\(c.day ?? 1) \(months[((c.month ?? 1) - 1) % 12])"
    }

    static func left(replies: Int, hasMessages: Bool, place: String?, date: String?) -> String {
        [hasMessages ? "\(replies) \(replies == 1 ? "reply" : "replies")" : nil, place?.lowercased(), date]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - the lead line

/// The lead: set big, so at most `maxLines` lines at the panel's width (`fits` measures that). The first sentence when it
/// fits; else the sentence up to its first clause break (",", "—", "–", " - "), punctuation kept, when THAT fits; else
/// none. The words never change: only which part is big.
enum CanLead {
    struct Split: Equatable { let lead: String; let rest: String }
    static let maxLines = 3

    static func split(_ markdown: String, fits: (String) -> Bool = { _ in true }) -> Split? {
        let text = String(markdown.drop(while: \.isWhitespace))
        guard !text.isEmpty else { return nil }
        let firstLine = text[..<(text.firstIndex(of: "\n") ?? text.endIndex)]
        if firstLine.range(of: #"^(\s{0,3}([-*+]\s|\d+[.)]\s|#|>|```|~~~|\|))"#, options: .regularExpression) != nil { return nil }
        let paragraph = text[..<(text.range(of: "\n\n")?.lowerBound ?? text.endIndex)]
        let lineEnd = paragraph.firstIndex(of: "\n") ?? paragraph.endIndex
        var sentenceEnd: String.Index?
        var i = paragraph.startIndex
        while i < paragraph.endIndex {
            let next = paragraph.index(after: i)
            if ".!?".contains(paragraph[i]) && (next == paragraph.endIndex || paragraph[next].isWhitespace) { sentenceEnd = next; break }
            i = next
        }
        let end = sentenceEnd.map { $0 <= lineEnd ? $0 : lineEnd } ?? lineEnd
        let whole = strip(text[..<end].trimmingCharacters(in: .whitespacesAndNewlines))
        if fits(whole) { return Split(lead: whole, rest: String(text[end...].drop(while: \.isWhitespace))) }
        let head = text[..<end]
        guard let brk = head.range(of: ",|—|–| - ", options: .regularExpression) else { return nil }
        let cut = head[brk] == " - " ? head.index(brk.lowerBound, offsetBy: 2) : brk.upperBound
        let clause = strip(text[..<cut].trimmingCharacters(in: .whitespacesAndNewlines))
        guard !clause.isEmpty, fits(clause) else { return nil }
        return Split(lead: clause, rest: String(text[cut...].drop(while: \.isWhitespace)))
    }

    /// Mid-stream, whether the lead can be decided yet: the first line is whole, or the first sentence has ended (a . ! ?
    /// followed by whitespace; one at the very end may still be "4.5"). From then on every longer prefix splits the same
    /// lead (android CanLead.ready, eb4e3d65).
    static func ready(_ markdown: String) -> Bool {
        var previous: Character?
        for c in markdown.drop(while: \.isWhitespace) {
            if c == "\n" { return true }
            if c.isWhitespace, let p = previous, ".!?".contains(p) { return true }
            previous = c
        }
        return false
    }

    /// A lead decided mid-stream and held to landing: the lead (nil: none) and where the rest starts.
    struct Held: Equatable {
        let lead: String?
        /// Characters of the reply, from its start, that the lead and the whitespace after it take.
        private let cut: Int
        private let prefix: String

        init(_ markdown: String, split: Split?) {
            lead = split?.lead
            cut = split.map { markdown.count - $0.rest.count } ?? 0
            prefix = split == nil ? String(markdown.drop(while: \.isWhitespace).prefix(1)) : String(markdown.prefix(cut))
        }

        /// Whether `markdown` is still the reply this was decided on (a Think Harder answer in the same place is not).
        func holds(_ markdown: String) -> Bool {
            lead == nil ? markdown.drop(while: \.isWhitespace).hasPrefix(prefix) : markdown.hasPrefix(prefix)
        }

        /// The body under the lead as the reply grows (it only grows at its end).
        func rest(of markdown: String) -> String {
            guard lead != nil else { return markdown }
            return String(markdown.dropFirst(cut).drop(while: \.isWhitespace))
        }
    }

    /// The words without their inline markup.
    static func strip(_ s: String) -> String {
        s.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: #"(?<![\w*])\*(?!\s)([^*]+?)\*(?![\w*])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?<![\w_])_(?!\s)([^_]+?)_(?![\w_])"#, with: "$1", options: .regularExpression)
    }
}

// MARK: - the title block

/// The title shrinks to fit one line from `max` down to `min`; past that it wraps to `maxLines`, then ends in "…"
/// (pm 2026-11-30). `width` measures one line.
enum CanTitleFit {
    static let maxLines = 2
    struct Fit: Equatable { let size: CGFloat; let lineLimit: Int }

    static func fit(room: CGFloat, max: CGFloat, min: CGFloat, width: (CGFloat) -> CGFloat) -> Fit {
        var size = max
        while size > min && width(size) > room { size -= 1 }
        return Fit(size: size, lineLimit: width(size) > room ? maxLines : 1)
    }
}

/// The banner's right end. The starburst is a trust mark and wins the space: its own square (58 pt × the text scale,
/// capped at the banner plus the controls row, never under 56), its foot on the banner's foot, its right edge clear of
/// the trailing control's column. The peek yields: 44 pt wide beside a starburst, inside that column.
enum CanTitleLayout {
    static let peekMax: CGFloat = 64
    static let peekAspect: CGFloat = 389.0 / 499.0
    static let stamp: CGFloat = 58
    static let stampMin: CGFloat = 56
    /// The starburst's word, never below the cells strip's caption.
    static let stampText: CGFloat = 14
    static let captionText: CGFloat = 13
    /// The where-line shrinks to this share of its size before it is cut.
    static let captionMinScale: CGFloat = 0.7
    static let controlColumn: CGFloat = 48
    static let controlsRow: CGFloat = 44
    static let peekBesideStamp: CGFloat = 44
    static let peekEnd: CGFloat = 2
    static let figure: CGFloat = 488
    static let figureDrop: CGFloat = 193

    /// The figure's height in a ground this tall: the mock's 488 pt, but its head never above the ground's top. iOS's hero
    /// and claim lines leave a shorter ground than android's, and a fixed 488 pt covered the maintainer's approved lines.
    static func figureHeight(ground: CGFloat) -> CGFloat { Swift.max(0, Swift.min(figure, ground + figureDrop)) }

    static func peekWidth(stamp: Bool) -> CGFloat { stamp ? peekBesideStamp : peekMax * peekAspect }

    /// What the title leaves free at its end.
    static func titleEndRoom(stamp: Bool, scale: CGFloat) -> CGFloat {
        stamp ? controlColumn + Self.stamp * Swift.max(scale, 1) : peekWidth(stamp: false) + 4
    }

    static func stampSide(scale: CGFloat, banner: CGFloat) -> CGFloat {
        Swift.max(stampMin, Swift.min(stamp * Swift.max(scale, 1), banner + controlsRow))
    }

    static func stampWordSize(scale: CGFloat, banner: CGFloat) -> CGFloat {
        let full = stamp * Swift.max(scale, 1)
        return stampText * Swift.max(scale, 1) * stampSide(scale: scale, banner: banner) / full
    }

    struct Frames: Equatable { let stamp: CGRect?; let peek: CGRect }

    /// In the banner's coordinates (0,0 its top-left; `banner` its height). The views place both from this.
    static func frames(width: CGFloat, banner: CGFloat, scale: CGFloat, stamp: Bool) -> Frames {
        let pw = peekWidth(stamp: stamp), ph = Swift.min(peekMax, banner)
        let peek = CGRect(x: width - peekEnd - pw, y: (banner - ph) / 2, width: pw, height: ph)
        guard stamp else { return Frames(stamp: nil, peek: peek) }
        let side = stampSide(scale: scale, banner: banner)
        return Frames(stamp: CGRect(x: width - controlColumn - side, y: banner - side, width: side, height: side), peek: peek)
    }
}

// MARK: - measuring

/// The real text layout (CoreText, both platforms): one line's width for the title fit, a block's line count for the lead.
/// The can face's hero: "teemoon", one word on one line (the maintainer, pm 2026-11-30: "teemoon should be one word"), never
/// broken. It shrinks to the panel's width, outline and shadow included.
enum CanHero {
    static let word = "teemoon"
    /// Android 7e2367a4: it fills the panel's width between these.
    static let maxSize: CGFloat = 96
    static let minSize: CGFloat = 28
    /// Under this much striped ground the art is not drawn (android 7e2367a4).
    static let artMinGround: CGFloat = 120
    /// Past the glyphs: the outline's 3 pt each side and the shadow's 5 pt to the right, plus the panel's 8 pt insets.
    static let edges: CGFloat = 3 * 2 + 5 + 16
    /// The steps a short band takes (ChatView): full, smaller, the smallest, none. The art has already given way.
    static let scales: [CGFloat] = [1, 0.6, -1, 0]

    /// The largest size up to `maxSize` (times `scale`) at which the word fits `width`. `widthAtMax`: its measured
    /// width at `maxSize` (PosterMeasure.lineWidth); text width is linear in size.
    /// The face's figure height in a ground this tall: none under `artMinGround`, and none while a trust screen is up over
    /// the chat (`decorHidden`; the pin-up is never on a trust surface).
    static func artHeight(ground: CGFloat, decorHidden: Bool) -> CGFloat {
        decorHidden || ground < artMinGround ? 0 : CanTitleLayout.figureHeight(ground: ground)
    }

    static func size(width: CGFloat, widthAtMax: CGFloat, scale: CGFloat = 1) -> CGFloat {
        if scale == 0 { return 0 }
        let fit = widthAtMax > 0 ? Swift.min(maxSize, maxSize * (width - edges) / widthAtMax) : maxSize
        // -1: the smallest step
        return scale < 0 ? Swift.min(minSize, fit) : Swift.max(Swift.min(minSize, fit), fit * scale)
    }
}

enum PosterMeasure {
    private static func string(_ text: String, font: ThemeFont, size: CGFloat) -> NSAttributedString {
        let f = CTFontCreateWithName(font.rawValue as CFString, size, nil)
        return NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): f])
    }

    static func lineWidth(_ text: String, font: ThemeFont, size: CGFloat) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string(text, font: font, size: size)), nil, nil, nil))
    }

    static func lines(_ text: String, font: ThemeFont, size: CGFloat, width: CGFloat) -> Int {
        let setter = CTFramesetterCreateWithAttributedString(string(text, font: font, size: size))
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0),
                                             CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 1_000_000), transform: nil), nil)
        return CFArrayGetCount(CTFrameGetLines(frame))
    }

    /// The lead for `markdown` at `width`, measured at `size`: at most `CanLead.maxLines` lines.
    static func lead(_ markdown: String, font: ThemeFont, size: CGFloat, width: CGFloat) -> CanLead.Split? {
        guard width > 0 else { return nil }
        return CanLead.split(markdown) { lines($0, font: font, size: size, width: width) <= CanLead.maxLines }
    }
}

// MARK: - the streaming reply's panel

/// The panel a streaming reply takes: the one it lands on, after every visible reply (a reply Think Harder is replacing
/// leaves the transcript when the new one lands, so it does not count).
enum CanPanelIndex {
    static func streaming(_ messages: [Message], superseded: Set<UUID>) -> Int {
        messages.filter { $0.role == .assistant && !superseded.contains($0.id) }.count
    }
}
