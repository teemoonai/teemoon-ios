//
//  LiftLayoutTests.swift
//  teemoonTests
//
//  Lift's margins, gaps, sizes and the send's looks, measured on the shipping views in a window (android
//  LiftMeasureTest). Light is the pick; the dark cases pin that dark still draws what it drew through 1.1.1.
//

#if os(iOS)

import SwiftData
import SwiftUI
import Textual
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class LiftLayoutTests: XCTestCase {
    private static var keep: [ModelContainer] = []
    private let width: CGFloat = 402

    // MARK: - hosting

    private func host<V: View>(_ view: V, dark: Bool, height: CGFloat = 874, settle: Int = 8) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        for _ in 0..<settle { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        return window
    }

    /// The window drawn at 1 px per point, RGBA. `layer.render`: `drawHierarchy` draws nothing off the host's screen.
    private struct Bitmap {
        let w: Int, h: Int, data: [UInt8]
        func at(_ x: Int, _ y: Int) -> [Int] { let i = (y * w + x) * 4; return [Int(data[i]), Int(data[i + 1]), Int(data[i + 2])] }
        func at(_ p: CGPoint) -> [Int] { at(Int(p.x), Int(p.y)) }
    }

    private func bitmap(_ view: UIView) -> Bitmap {
        let w = Int(view.bounds.width), h = Int(view.bounds.height)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
            view.layer.render(in: ctx)
        }
        return Bitmap(w: w, h: h, data: data)
    }

    private func near(_ rgb: [Int], _ hex: LiftRGB, _ what: String, tol: Int = 3, file: StaticString = #filePath, line: UInt = #line) {
        let want = [hex.r, hex.g, hex.b].map { Int(($0 * 255).rounded()) }
        XCTAssertTrue(rgb.count == 3 && zip(rgb, want).allSatisfy { abs($0 - $1) <= tol },
                      "\(what): drew \(rgb), the pick is \(want)", file: file, line: line)
    }

    private static func differs(_ a: [Int], _ b: [Int], by t: Int = 6) -> Bool { zip(a, b).contains { abs($0 - $1) > t } }

    /// The transcript's rows, top to bottom, in window coordinates.
    private func rows(_ window: UIWindow) throws -> [CGRect] {
        func find(_ v: UIView) -> UICollectionView? {
            if let c = v as? UICollectionView { return c }
            for s in v.subviews { if let c = find(s) { return c } }
            return nil
        }
        let cv = try XCTUnwrap(find(window), "no transcript collection view")
        return cv.visibleCells.map { $0.convert($0.bounds, to: window) }.filter { $0.height > 1 }.sorted { $0.minY < $1.minY }
    }

    /// A user row's bubble: the box of its fill colour inside the row (shadow and hairline left out).
    private func bubble(in row: CGRect, _ bmp: Bitmap) -> CGRect? {
        let ground = bmp.at(1, Int(row.midY))
        let mid = Int(row.midY)
        guard let coarse = (0..<bmp.w).reversed().first(where: { Self.differs(bmp.at($0, mid), ground, by: 2) }) else { return nil }
        let x = coarse - 30
        let span = Int(row.minY)..<Int(row.maxY)
        guard let first = span.first(where: { Self.differs(bmp.at(x, $0), ground, by: 2) }) else { return nil }
        let fill = bmp.at(x, first + 4)
        let inFill = span.filter { !Self.differs(bmp.at(x, $0), fill, by: 3) }
        guard let top = inFill.first, let bottom = inFill.last else { return nil }
        let y = (top + bottom) / 2
        guard let right = (0..<bmp.w).reversed().first(where: { !Self.differs(bmp.at($0, y), fill, by: 3) }) else { return nil }
        return CGRect(x: 0, y: CGFloat(top), width: CGFloat(right + 1), height: CGFloat(bottom - top + 1))
    }

    /// A reply row's leftmost ink.
    private func inkLeft(in row: CGRect, _ bmp: Bitmap) -> CGFloat? {
        let ground = bmp.at(1, Int(row.minY) + 1)
        return (0..<bmp.w / 2).first { x in
            stride(from: Int(row.minY), to: Int(row.maxY), by: 1).contains { Self.differs(bmp.at(x, $0), ground, by: 60) }
        }.map(CGFloat.init)
    }

    // MARK: - the transcript

    private let question = "two days in lisbon?"
    private let reply = "start in alfama in the morning."

    private func chat(model: String? = nil) -> some View {
        let container = try! ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(container)
        let thread = ChatThread(); thread.title = "two days in lisbon"; container.mainContext.insert(thread)
        // One turn: the transcript opens on the latest turn at the top, so its user row is the first row drawn.
        for (i, (role, text)) in [(Role.user, question), (.assistant, reply)].enumerated() {
            let m = Message(role: role, content: text, thread: thread)
            m.timestamp = Date().addingTimeInterval(Double(i - 2)); container.mainContext.insert(m)
        }
        let store = previewStore()
        let watch = ExposureWatch(audit: .shared)
        // Fresh settings: the simulator's standard defaults carry other suites' developer mode, which puts a reasoning
        // level on the where chip in place of its place.
        let suite = "lift-layout"
        UserDefaults().removePersistentDomain(forName: suite)
        return LiftChatHost(thread: thread)
            .environment(AppSettings(defaults: UserDefaults(suiteName: suite)!)).environment(store)
            .environment(withModel(model, previewSession(store: store), store))
            .environment(ChatGeneration()).environment(watch).modelContainer(container)
            .modifier(LiftInk())
    }

    /// The session as `previewSession` leaves it (near.ai on glm-5.1), or with near.ai's model set after it.
    private func withModel(_ model: String?, _ session: ConfidentialSession, _ store: ProviderStore) -> ConfidentialSession {
        if let model, var p = store.providers.first(where: { $0.id == Provider.nearAI.id }) { p.model = model; store.updateProvider(p) }
        return session
    }

    /// Row padding, bubble edge and reply ink, measured on the drawn transcript. Returns (side margin of the user
    /// bubble, reply ink's left, bubble's top and bottom inset in its row).
    private func measureTranscript(dark: Bool) throws -> (bubbleRight: CGFloat, replyLeft: CGFloat, top: CGFloat, bottom: CGFloat) {
        let w = host(chat(), dark: dark, settle: 12)
        defer { w.isHidden = true }
        let bmp = bitmap(w)
        let r = try rows(w)
        XCTAssertGreaterThanOrEqual(r.count, 2, "rows: \(r)")
        let user = try XCTUnwrap(r.first), reply = r[1]
        let b = try XCTUnwrap(bubble(in: user, bmp), "no bubble in \(user)")
        // 1.2.0: light's bubble is flat #ECEAE6, no hairline, so the fill's box is the bubble (pm 2026-11-29).
        let ink = try XCTUnwrap(inkLeft(in: reply, bmp), "no reply ink in \(reply)")
        return (width - b.maxX, ink, b.minY - user.minY, user.maxY - b.maxY)
    }

    /// Light: 22 side margins and 24 between turns, 12 above and below each row
    /// (android theTranscriptSitsAt22dpMarginsWith24dpBetweenTurns).
    func testTheTranscriptSitsAt22MarginsWith24BetweenTurns() throws {
        let m = try measureTranscript(dark: false)
        XCTAssertEqual(m.bubbleRight, 22, accuracy: 1, "the user bubble's right margin")
        XCTAssertEqual(m.replyLeft, 22, accuracy: 2, "the reply's left margin (ink, so a glyph's bearing)")
        XCTAssertEqual(m.top + m.bottom, 24, accuracy: 1, "between turns: a row's padding above and below")
    }

    /// Dark keeps `.padding()`'s 16 on every side: 16 margins, 32 between turns (android darkKeepsItsSixteens).
    func testDarkKeepsItsSixteens() throws {
        let m = try measureTranscript(dark: true)
        XCTAssertEqual(m.bubbleRight, 16, accuracy: 1)
        XCTAssertEqual(m.replyLeft, 16, accuracy: 2)
        XCTAssertEqual(m.top + m.bottom, 32, accuracy: 1)
    }

    /// Replies read 17 / 26 in light; dark keeps Textual's 0.23 em (17 / 24.2).
    func testRepliesReadSeventeenOnTwentySixInLight() throws {
        func height(_ lines: Int, dark: Bool) -> CGFloat {
            let md = (1...lines).map { "line \($0)" }.joined(separator: "  \n")
            let view = StructuredText(markdown: md).chatTextualStyles().font(.body).frame(width: 300)
                .fixedSize(horizontal: false, vertical: true)
            let controller = UIHostingController(rootView: view)
            controller.overrideUserInterfaceStyle = dark ? .dark : .light
            let w = host(EmptyView(), dark: dark, height: 400, settle: 1)
            w.rootViewController = controller
            controller.view.layoutIfNeeded()
            let h = controller.sizeThatFits(in: CGSize(width: 300, height: 2000)).height
            w.isHidden = true
            return h
        }
        let light = (height(5, dark: false) - height(1, dark: false)) / 4
        let dark = (height(5, dark: true) - height(1, dark: true)) / 4
        XCTAssertEqual(light, 26, accuracy: 0.5, "light's reply line")
        XCTAssertEqual(dark, 20.29 + 0.23 * 17, accuracy: 0.5, "dark's reply line")
    }

    // MARK: - a reply's first and last lines

    private static let mikanReply = """
    Nice find! These look like Japanese mikan, small winter mandarins, packed by a farmers' cooperative in Kumamoto. \
    The label names the variety and the sorting facility that graded them.

    A few notes:

    - **The cooperative** is one of the larger citrus growers on Kyushu, and Kumamoto is a major mikan region.
    - The fruit looks like classic winter mikan: easy to peel, sweet-tart, and at its best from late autumn into winter.
    - The code on the label most likely links to the cooperative's own page.

    If they are a bit tart, leaving them at room temperature for a few days usually sweetens them. Are you wondering \
    about anything specific, such as storage, the variety, or something else?
    """

    /// An image turn, then a markdown reply: the screen the maintainer reported (1.1.2 dev, 45ab9aad).
    private func imageChat(reply: String, image: Bool) -> some View {
        let container = try! ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(container)
        let thread = ChatThread(); thread.title = "image"; container.mainContext.insert(thread)
        let q = Message(role: .user, content: image ? "" : "what are these?", thread: thread)
        q.timestamp = Date().addingTimeInterval(-10); container.mainContext.insert(q)
        if image {
            let png = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).image { ctx in
                UIColor.systemOrange.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            }.jpegData(compressionQuality: 0.8)!
            container.mainContext.insert(ImageAttachment(id: UUID(), messageID: q.id, index: 0, mimeType: "image/jpeg",
                                                         width: 400, height: 300, data: png, thumbnail: png))
        }
        let a = Message(role: .assistant, content: reply, thread: thread)
        a.timestamp = Date().addingTimeInterval(-5); container.mainContext.insert(a)
        let store = previewStore()
        let suite = "lift-layout"
        UserDefaults().removePersistentDomain(forName: suite)
        return LiftChatHost(thread: thread)
            .environment(AppSettings(defaults: UserDefaults(suiteName: suite)!)).environment(store)
            .environment(previewSession(store: store))
            .environment(ChatGeneration()).environment(ExposureWatch(audit: .shared)).modelContainer(container)
            .modifier(LiftInk())
    }

    /// Ink rows (y) inside `rect`: a pixel at least 60 off the row's ground in any channel, scanned over the text column.
    private func inkRows(in rect: CGRect, _ bmp: Bitmap) -> [Int] {
        let ground = bmp.at(1, max(0, Int(rect.minY)))
        let ys = max(0, Int(rect.minY))..<min(bmp.h, Int(rect.maxY.rounded(.up)))
        return ys.filter { y in stride(from: 30, to: bmp.w - 30, by: 1).contains { Self.differs(bmp.at($0, y), ground, by: 60) } }
    }

    /// The reply's first and last lines lie inside its cell, under a turn's gap from the image above. the maintainer, 1.1.2
    /// dev at 45ab9aad: "First line and last line of text are slightly cut off". The row first reported ~35 pt short
    /// (Textual before its list resolved), `.latest` went absolute at that, and the real height, under 40 pt off,
    /// was never taken: the content sat centred in a short cell, its top and bottom clipped.
    func testTheReplysFirstAndLastLinesAreNotClipped() throws {
        let plain = "Plain text.\n\nA second paragraph, which wraps onto a second line at this width."
        for dark in [false, true] {
            for image in [true, false] {
                let what = "\(dark ? "dark" : "light"), \(image ? "image + list" : "plain text")"
                let w = host(imageChat(reply: image ? Self.mikanReply : plain, image: image), dark: dark, height: 1800, settle: 14)
                defer { w.isHidden = true }
                let bmp = bitmap(w)
                if let dir = ProcessInfo.processInfo.environment["TEEMOON_RENDER_OUT"] {
                    let img = UIGraphicsImageRenderer(bounds: w.bounds).image { ctx in w.layer.render(in: ctx.cgContext) }
                    try img.pngData()?.write(to: URL(fileURLWithPath: dir)
                        .appendingPathComponent("reply-clip-\(dark ? "dark" : "light")\(image ? "" : "-plain").png"))
                }
                let r = try rows(w)
                XCTAssertEqual(r.count, 2, "\(what): rows \(r)")
                guard r.count == 2 else { continue }
                let pad = TranscriptRowPadding.insets(dark ? nil : .lift).vertical ?? 16
                let above = try XCTUnwrap(inkRows(in: r[0], bmp).last, "\(what): no ink in the user row")
                let ink = inkRows(in: r[1], bmp)
                let top = try XCTUnwrap(ink.first, "\(what): no reply ink"), bottom = try XCTUnwrap(ink.last)
                XCTAssertGreaterThanOrEqual(CGFloat(top) - r[1].minY, pad - 1,
                    "\(what): the first line's tops are cut by the cell (ink at \(top), cell from \(r[1].minY))")
                XCTAssertGreaterThanOrEqual(r[1].maxY - CGFloat(bottom + 1), pad - 1,
                    "\(what): the last line's descenders are cut by the cell (ink to \(bottom), cell to \(r[1].maxY))")
                XCTAssertGreaterThanOrEqual(CGFloat(top - above - 1), 2 * pad - 1,
                    "\(what): the gap from the row above to the reply's first line (\(above) → \(top))")
            }
        }
    }

    // MARK: - the where chip and the title capsule

    /// The place shows whole or not at all, before the name gives way: never truncated, the glyph already says where
    /// (pm 2026-12-01, both apps; the body face made android's read "on thi…").
    func testThePlaceShowsWholeOrDropsBeforeTheName() {
        let w = { (avail: CGFloat?) in NameThenPlaceLayout.widths(available: avail, name: 90, place: 60, spacing: 6, floor: 28) }
        XCTAssertEqual(w(nil).place, 60)
        XCTAssertEqual(w(200).name, 90); XCTAssertEqual(w(200).place, 60)
        XCTAssertEqual(w(156).place, 60, "exactly fits: whole")
        XCTAssertEqual(w(155).place, 0, "a point short: dropped, never shortened")
        XCTAssertEqual(w(140).name, 90); XCTAssertEqual(w(140).place, 0, "room for a truncated place is not room for the place")
        XCTAssertEqual(w(123).place, 0, "under the floor the place drops")
        XCTAssertEqual(w(123).name, 90, "and the name keeps its width")
        XCTAssertEqual(w(60).name, 60, "only then does the name truncate")
        XCTAssertEqual(NameThenPlaceLayout.widths(available: 0, name: 90, place: 60, spacing: 6, floor: 28, nameFloor: 40).name,
                       40, "a 0 proposal still gets the name's floor, or the next item lands on the name")
        XCTAssertEqual(NameThenPlaceLayout.widths(available: 0, name: 30, place: 60, spacing: 6, floor: 28, nameFloor: 40).name,
                       30, "a name shorter than the floor keeps its own width")
    }

    /// The chat's where chip at the default size (the Menu around it, not the bare chip): the name keeps at least its
    /// four-character floor and the chevron sits after it, never on it. A render once drew "glm⇕…" in a wide capsule.
    func testTheChatsWhereChipKeepsItsNameAndTheChevronClear() throws {
        let s = 3
        // glm 5.3 flash: a name long enough that the place must shorten to fit the row (glm-5.1 fits whole).
        let w = host(chat(model: "z-ai/glm-5.3-flash"), dark: false, settle: 12)
        defer { w.isHidden = true }
        let pw = Int(w.bounds.width) * s, ph = Int(w.bounds.height) * s
        var data = [UInt8](repeating: 0, count: pw * ph * 4)
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: CGFloat(ph)); ctx.scaleBy(x: CGFloat(s), y: -CGFloat(s))
            w.layer.render(in: ctx)
        }
        func lum(_ x: Int, _ y: Int) -> Int { let i = (y * pw + x) * 4; return (Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2])) / 3 }
        // The "+" glyph: the darkest ink at the panel's left, in the bottom 110 pt. Its centre is the row's middle.
        let band = (ph - 110 * s)..<ph
        let plus = band.flatMap { y in (0..<(70 * s)).filter { lum($0, y) < 90 }.map { (x: $0, y: y) } }
        XCTAssertFalse(plus.isEmpty, "no + in the panel")
        let midY = plus.map(\.y).reduce(0, +) / max(plus.count, 1)
        let plusX = plus.map(\.x).reduce(0, +) / max(plus.count, 1)
        // 15 pt above the middle only the capsules' edges cross: the + circle's right, then the chip's two ends.
        let edgeY = midY - 15 * s
        var crossings: [Int] = []
        var inEdge = false
        for x in plusX..<pw { let e = lum(x, edgeY) < 245; if e && !inEdge { crossings.append(x) }; inEdge = e }
        XCTAssertGreaterThanOrEqual(crossings.count, 3, "edges right of the +: \(crossings.map { $0 / s })")
        guard crossings.count >= 3 else { return }
        let left = crossings[1], right = crossings[2]
        // Ink columns inside the chip, clustered at 2 pt gaps: the place glyph, the words, the chevron last.
        let ink = ((left + 3 * s)..<(right - 3 * s)).filter { x in ((midY - 7 * s)...(midY + 7 * s)).contains { lum(x, $0) < 160 } }
        var clusters: [ClosedRange<Int>] = []
        for x in ink {
            if let last = clusters.last, x - last.upperBound <= 2 * s { clusters[clusters.count - 1] = last.lowerBound...x }
            else { clusters.append(x...x) }
        }
        let pt = clusters.map { "\(($0.lowerBound - left) / s)–\(($0.upperBound - left) / s)" }
        XCTAssertGreaterThanOrEqual(clusters.count, 3, "chip \(left / s)–\(right / s) pt, ink \(pt)")
        guard clusters.count >= 3 else { return }
        let chevron = clusters[clusters.count - 1], beforeChevron = clusters[clusters.count - 2]
        XCTAssertLessThanOrEqual(chevron.count, 12 * s, "the last ink is the chevron alone: \(pt)")
        XCTAssertGreaterThanOrEqual(chevron.lowerBound - beforeChevron.upperBound, 4 * s, "the chevron clears the text: \(pt)")
        XCTAssertGreaterThanOrEqual(beforeChevron.upperBound - clusters[1].lowerBound, 34 * s,
                                    "the name keeps its floor (40 pt with its bearing): \(pt)")
        XCTAssertLessThanOrEqual(right - chevron.upperBound, (Int(ControlMetrics.pillHorizontalPadding) + 4) * s,
                                 "the chevron ends the capsule, no empty run inside it: \(pt)")
    }

    /// The row reads `+ · where · web … send`, packed left at the table's 8 between capsules whatever the name's length
    /// (backlog #47, the maintainer 2026-12-12: with "grok 4.7" the where chip floated mid-row and web sat by send; with
    /// glm-5.3-flash they sat together). Measured on the hairlines 12 pt above the row's middle, where no ink reaches.
    func testTheRowsChipsPackLeftAtEightWhateverTheNamesLength() throws {
        for model in ["x-ai/grok-4.7", "z-ai/glm-5.3-flash"] {
            let s = 3
            let w = host(chat(model: model), dark: false, settle: 12)
            defer { w.isHidden = true }
            let pw = Int(w.bounds.width) * s, ph = Int(w.bounds.height) * s
            var data = [UInt8](repeating: 0, count: pw * ph * 4)
            data.withUnsafeMutableBytes { buf in
                let ctx = CGContext(data: buf.baseAddress, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.translateBy(x: 0, y: CGFloat(ph)); ctx.scaleBy(x: CGFloat(s), y: -CGFloat(s))
                w.layer.render(in: ctx)
            }
            func lum(_ x: Int, _ y: Int) -> Int { let i = (y * pw + x) * 4; return (Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2])) / 3 }
            let band = (ph - 110 * s)..<ph
            let plus = band.flatMap { y in (0..<(70 * s)).filter { lum($0, y) < 90 }.map { (x: $0, y: y) } }
            XCTAssertFalse(plus.isEmpty, "\(model): no + in the panel")
            guard !plus.isEmpty else { continue }
            let midY = plus.map(\.y).reduce(0, +) / plus.count
            let plusX = plus.map(\.x).reduce(0, +) / plus.count
            let dy: CGFloat = 12
            let edgeY = midY - Int(dy) * s
            // Rising edges right of the +'s centre: the + circle's right, where's two ends, web's two ends, then send.
            var rising: [Int] = [], falling: [Int] = []
            var inEdge = false
            for x in plusX..<pw {
                let e = lum(x, edgeY) < 245
                if e && !inEdge { rising.append(x) }
                if !e && inEdge { falling.append(x) }
                inEdge = e
            }
            let pt = rising.map { $0 / s }
            XCTAssertGreaterThanOrEqual(rising.count, 6, "\(model): edges right of the +: \(pt)")
            XCTAssertGreaterThanOrEqual(falling.count, 5, "\(model): edges right of the +: \(pt)")
            guard rising.count >= 6, falling.count >= 5 else { continue }
            // At dy from the middle a 34 pt end sits r − √(r² − dy²) in from its tangent, on both sides of each gap.
            let r = ControlMetrics.pillHeight / 2
            let inset = 2 * (r - (r * r - dy * dy).squareRoot())
            let plusRight = CGFloat(falling[0]) / CGFloat(s), whereLeft = CGFloat(rising[1]) / CGFloat(s)
            let whereRight = CGFloat(falling[2]) / CGFloat(s), webLeft = CGFloat(rising[3]) / CGFloat(s)
            XCTAssertEqual(whereLeft - plusRight - inset, 8, accuracy: 1.5, "\(model): + to where, edges \(pt)")
            XCTAssertEqual(webLeft - whereRight - inset, 8, accuracy: 1.5, "\(model): where to web, edges \(pt)")
        }
    }

    /// No capsule behind the title in light (pm 2026-11-29 pick 7, the maintainer; android 5604ee32): the title and its caption
    /// sit on the ground, so nothing in the block is lighter than the ground (a white capsule was).
    func testNoCapsuleBehindTheTitleInLight() throws {
        let w = host(E2EETitleBlock(title: "chat", state: .ok, provider: .nearAI, showsModel: false)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(LiftTone.ground), dark: false, height: 120)
        defer { w.isHidden = true }
        let b = bitmap(w)
        let g = ThemeTokens.default.light.ground
        let ground = [g.r, g.g, g.b].map { Int(($0 * 255).rounded()) }
        var lighter = 0
        for y in stride(from: 0, to: b.h, by: 2) { for x in stride(from: 0, to: b.w, by: 2) where zip(b.at(x, y), ground).contains(where: { $0 > $1 + 3 }) {
            lighter += 1
        } }
        XCTAssertEqual(lighter, 0, "pixels lighter than the ground: a capsule is drawn behind the title")
    }

    // MARK: - the composer

    private func composer(dark: Bool, prompt: String = "", running: Bool = false, theme: ThemeTokens = .default) -> Bitmap {
        let vm = ChatViewModel()
        vm.prompt = prompt
        let llm = ChatGeneration()
        llm.running = running
        let w = host(LiftComposerHost(viewModel: vm).environment(llm).modifier(LiftInk()).environment(\.theme, theme)
            .frame(maxHeight: .infinity, alignment: .bottom).background(theme.groundColor), dark: dark, height: 300)
        defer { w.isHidden = true }
        return bitmap(w)
    }

    /// The send's disc, below its glyph: the panel sits 16 in from the window, the send's 44 target 4 in from the panel.
    private func disc(_ b: Bitmap) -> [Int] { b.at(b.w - 16 - 4 - 22, b.h - 16 - 4 - 22 + 13) }

    /// The send's looks: idle a quiet grey under a grey arrow, ready the text orange under a white one, stop an ink disc;
    /// the panel white (no glass) on the grey ground.
    func testTheSendsLooksInLight() throws {
        let idle = composer(dark: false)
        near(disc(idle), LiftPalette.sendIdle.over(LiftPalette.surface), "idle send")
        near(idle.at(16 + 10, idle.h - 16 - 52), LiftPalette.surface, "the panel's surface")
        near(idle.at(4, 4), LiftPalette.ground, "the ground")
        near(disc(composer(dark: false, prompt: "hi")), LiftPalette.sendReady, "ready send")
        near(disc(composer(dark: false, running: true)), LiftPalette.stopFill, "stop")
    }

    /// Dark's ready send is the brand orange, as through 1.1.1.
    func testDarksReadySendIsTheBrandOrange() throws {
        near(disc(composer(dark: true, prompt: "hi")), LiftRGB(hex: 0xFF7A1A), "dark ready send")
    }

    /// The ready send is the theme's accent fill in both modes (1.2.0 themes; the tints retired): pond's in light, mochi
    /// #FF9DB0 in dark.
    func testTheReadySendTakesTheThemesAccent() throws {
        near(disc(composer(dark: false, prompt: "hi", theme: Themes.pond)), Themes.pond.accentFill(dark: false), "pond send, light")
        near(disc(composer(dark: true, prompt: "hi", theme: Themes.mochi)), Themes.mochi.accentFill(dark: true), "mochi send, dark")
    }

    /// The web chip says "web" beside the magnifier in light as in dark (the maintainer 2026-11-25, android 372fe74c).
    func testTheWebChipCarriesItsWordInLight() throws {
        func width(_ dark: Bool) -> CGFloat {
            let h = UIHostingController(rootView: WebSearchChip(state: .off, action: {}).environment(\.colorScheme, dark ? .dark : .light))
            return h.sizeThatFits(in: CGSize(width: 400, height: 100)).width
        }
        XCTAssertEqual(width(false), width(true), accuracy: 1, "light drops the word")
    }

    // MARK: - the request card and the sources chip (1.1.2 light polish, android 1c1a0262 + 7fef1989)

    private static let longURL = "https://api.fireworks.ai/inference/v1/chat/completions?a=" + String(repeating: "x", count: 120)

    private func requestCard(dark: Bool) -> UIWindow {
        let info = LastRequestDebugInfo(providerName: "fireworks", modelID: "accounts/fireworks/models/deepseek-v4-flash",
                                        url: URL(string: Self.longURL), requestHeaders: nil, requestBodyJSON: "{}",
                                        responseBody: "hi", toolCalls: [], threadID: UUID(), totalDuration: 0.9,
                                        timeToFirstToken: 0.9, outputTokens: 24, isE2EEActive: false, teeVerification: nil)
        return host(RequestDebugView(info: info).modifier(LiftInk()).padding(16)
            .frame(maxHeight: .infinity, alignment: .top).background(LiftTone.ground), dark: dark, height: 400)
    }

    /// The card's top edge on the middle column and its left edge a little below: the first pixels off the ground.
    private func cardCorner(_ b: Bitmap) throws -> (Int, Int) {
        let ground = b.at(1, 1)
        let top = try XCTUnwrap((0..<b.h).first { Self.differs(b.at(b.w / 2, $0), ground, by: 2) }, "no card")
        let left = try XCTUnwrap((0..<b.w).first { Self.differs(b.at($0, top + 40), ground, by: 2) }, "no card edge")
        return (top, left)
    }

    private func sidewaysScrollers(_ v: UIView) -> Int {
        let me = (v as? UIScrollView).map { $0.contentSize.width > $0.bounds.width + 1 ? 1 : 0 } ?? 0
        return me + v.subviews.reduce(0) { $0 + sidewaysScrollers($1) }
    }

    /// Light: a white card with a 1 pt #DCD7CF edge (1.2.0's warm edge; #D5DAE1 in 1.1.2) on the grey ground (was the grey secondary fill), the url wrapped
    /// whole (was one line scrolling sideways). Dark keeps the secondary fill and the scrolling url.
    func testTheRequestCardIsAWhiteCardWithAWrappedURLInLight() throws {
        let light = requestCard(dark: false)
        defer { light.isHidden = true }
        let b = bitmap(light)
        let (top, left) = try cardCorner(b)
        near(b.at(left + 40, top + 3), LiftRGB(hex: 0xFFFFFF), "the card's fill")
        near(b.at(left, top + 40), LiftRGB(hex: 0xDCD7CF), "the card's edge", tol: 6)
        XCTAssertEqual(sidewaysScrollers(light), 0, "the url still scrolls sideways in light")

        let dark = requestCard(dark: true)
        defer { dark.isHidden = true }
        let d = bitmap(dark)
        let (dt, dl) = try cardCorner(d)
        near(d.at(dl + 40, dt + 3), LiftRGB(hex: 0x1C1C1E), "dark's fill")
        XCTAssertGreaterThan(sidewaysScrollers(dark), 0, "dark's url scrolls sideways, as through 1.1.1")
    }

    /// One capsule in both modes since 1.2.0's quiet chip (pm 2026-11-29, android d2e45b7f): no peeks and no end padding
    /// kept for them, in dark too (1.1.2 light dropped them in light only).
    func testTheSourcesChipIsOneCapsuleInBothModes() {
        let sources = (1...3).map { GroundingSource(url: "https://s\($0).com", domain: "s\($0).com", title: "S", snippet: "s") }
        func width(_ dark: Bool, _ n: Int) -> CGFloat {
            let c = UIHostingController(rootView: SourceStackChipView(sources: Array(sources.prefix(n)))
                .environment(\.colorScheme, dark ? .dark : .light))
            return c.sizeThatFits(in: CGSize(width: 400, height: 100)).width
        }
        for n in 1...3 {
            XCTAssertEqual(width(true, n), width(false, n), accuracy: 1, "\(n) sources: one capsule in both")
        }
        XCTAssertEqual(width(true, 3), width(true, 2), accuracy: 2, "dark kept room for a peek")
    }

    /// Our grouped pages stand on the warm ground in light, not the system's cool #F2F2F7 (android groupedBackground
    /// #F5F4F2); the row panels stay white, the token card.
    func testGroupedPagesStandOnTheWarmGroundInLight() throws {
        let w = host(NavigationStack { AppearanceSettingsView() }.environment(AppSettings(defaults: UserDefaults(suiteName: "lift-layout")!))
                         .environment(ProviderStore(inMemory: true)), dark: false)
        defer { w.isHidden = true }
        let b = bitmap(w)
        near(b.at(4, b.h - 60), ThemeTokens.default.light.ground, "the page's ground")
        near(b.at(b.w / 2, b.h - 60), ThemeTokens.default.light.ground, "the page's ground, middle")
    }
}

private struct LiftChatHost: View {
    let thread: ChatThread
    @FocusState var focused: Bool
    var body: some View {
        ChatView(currentThread: .constant(thread), isPromptFocused: $focused, showChats: .constant(false),
                 showSettings: .constant(false), showSettingsProviders: .constant(false), showSettingsSearch: .constant(false))
    }
}

private struct LiftComposerHost: View {
    let viewModel: ChatViewModel
    @FocusState private var focused: Bool
    var body: some View {
        ChatComposer(viewModel: viewModel, isPromptFocused: $focused, onSend: {}).padding(16)
    }
}

#endif
