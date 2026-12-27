//
//  ThumbnailCacheTests.swift
//  teemoonTests
//
//  protects:, the send's glide and a streamed reply lagging with a photo in the chat (the maintainer's report,
//  2026-12-23, on near.ai): a bubble's picture was decoded from the stored 2048 px image in the view's body, on the main
//  thread, at every redraw. Counts, not times: a picture is decoded once per size, never on the main thread, and
//  no body decodes at all.
//

#if os(iOS)
import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import teemoon

@MainActor
@Suite("Images — one decode per picture, off the main thread", .serialized)
struct ThumbnailCacheTests {

    /// A 2048 × 1536 JPEG, the size a camera photo is stored at.
    static let stored: Data = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 2048, height: 1536), format: format).image { ctx in
            UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 2048, height: 1536))
            UIColor.systemOrange.setFill(); ctx.fill(CGRect(x: 300, y: 200, width: 900, height: 700))
        }.jpegData(compressionQuality: 0.8)!
    }()

    @Test func aPictureIsDecodedOncePerSizeAndNeverOnTheMainThread() async {
        let cache = ThumbnailCache.shared
        cache.reset()
        let id = UUID()
        var reads = 0
        let source = ThumbnailCache.Source.stored(id, "data", maxPixels: 600) { reads += 1; return Self.stored }
        async let a = cache.image(source)
        async let b = cache.image(source)
        let first = await [a, b]
        for _ in 0..<20 { _ = await cache.image(source) }
        #expect(first.allSatisfy { $0 != nil })
        #expect(cache.decodes == 1, "decoded \(cache.decodes) times for one picture at one size")
        #expect(cache.mainThreadDecodes == 0)
        #expect(reads == 1, "the stored bytes were read \(reads) times")
        #expect(max(first[0]!.size.width, first[0]!.size.height) <= 600, "decoded larger than the tile needs")
        #expect(cache.cached(source) != nil)
    }

    /// Held bytes are compared, not only hashed: another picture with the same size and header is never shown.
    @Test func heldBytesNeverShowAnotherPicture() async {
        let cache = ThumbnailCache.shared
        cache.reset()
        let one = Self.stored
        var other = one
        other[other.count - 3] ^= 0xFF
        _ = await cache.image(.held(one))
        #expect(cache.cached(.held(one)) != nil)
        #expect(cache.cached(.held(other)) == nil)
    }

    /// The bubble redraws many times through a send and a streamed reply; none of those redraws decodes.
    @Test func redrawingABubbleDecodesNothing() async throws {
        let cache = ThumbnailCache.shared
        cache.reset()
        let source = ThumbnailCache.Source.stored(UUID(), "data", maxPixels: 600) { Self.stored }
        _ = await cache.image(source)
        let view = ThumbnailImage(source: source).frame(width: 200, height: 150)
        for _ in 0..<30 { _ = ImageRenderer(content: view).uiImage }
        #expect(cache.decodes == 1, "redraws decoded \(cache.decodes - 1) more times")
    }

    /// A 256 px thumbnail, the size stored beside every picture and held by the composer's pill.
    static let small: Data = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 256, height: 192), format: format).image { ctx in
            UIColor.systemPink.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 192))
        }.jpegData(compressionQuality: 0.8)!
    }()

    /// protects: round 2 (review read round 1's code, 2026-12-23): with neither picture decoded yet, a bubble and the
    /// composer's pill showed a grey box. The small stand-in is there in the first frame, decoded once and kept; the
    /// stored picture is read only by its one decode, never for a frame. Red at round 1's code: nothing was cached by a frame.
    @Test func theFirstFrameShowsTheStandInDecodedOnce() {
        let cache = ThumbnailCache.shared
        cache.reset()
        var bigReads = 0
        let big = ThumbnailCache.Source.stored(UUID(), "data", maxPixels: 600) { bigReads += 1; return Self.stored }
        let bubble = ThumbnailImage(source: big, standIn: .held(Self.small)).frame(width: 200, height: 150)
        for _ in 0..<20 { _ = ImageRenderer(content: bubble).uiImage }
        #expect(cache.cached(.held(Self.small)) != nil, "the bubble's first frame had no stand-in")
        #expect(cache.standInDecodes == 1, "the stand-in was decoded \(cache.standInDecodes) times")
        // The stored picture is read once, by its own decode off the main thread (the view's task); never by a frame.
        #expect(bigReads <= 1, "the stored picture's bytes were read \(bigReads) times: a frame read them")

        var other = Self.small
        other[other.count - 3] ^= 0xFF
        let pill = ThumbnailImage(source: .held(other)).frame(width: 56, height: 56)
        for _ in 0..<20 { _ = ImageRenderer(content: pill).uiImage }
        #expect(cache.cached(.held(other)) != nil, "the pill's first frame was empty")
        #expect(cache.standInDecodes == 2)
    }

    /// protects: round 2: a deleted picture or chat does not stay in the cache. A save that deletes an attachment
    /// empties it; delete-all does too.
    @Test func aDeletedPictureLeavesTheCache() throws {
        let cache = ThumbnailCache.shared
        cache.reset()
        let container = try ModelContainer(for: ImageAttachment.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let attachment = ImageAttachment(id: UUID(), messageID: UUID(), index: 0, mimeType: "image/jpeg", width: 256,
                                         height: 192, data: Self.small, thumbnail: Self.small)
        context.insert(attachment)
        try context.save()
        _ = cache.firstFrame(.held(Self.small))
        #expect(cache.cached(.held(Self.small)) != nil)
        // An unrelated save keeps it.
        try context.save()
        #expect(cache.cached(.held(Self.small)) != nil)
        context.delete(attachment)
        try context.save()
        #expect(cache.cached(.held(Self.small)) == nil, "a deleted picture stayed decoded")

        _ = cache.firstFrame(.held(Self.small))
        NotificationCenter.default.post(name: ThumbnailCache.allImagesDeleted, object: nil)
        #expect(cache.cached(.held(Self.small)) == nil, "delete-all left a picture decoded")
    }

    /// protects: the review of 2026-12-23 (a picture of another message). The transcript reuses a cell for the next
    /// message and SwiftUI keeps the view's state with it: the bubble drew the last message's decoded picture until its
    /// own was ready, and for good when its own decode gave nothing. A kept picture is drawn for its own source only.
    @Test func aKeptPictureIsNeverDrawnForAnotherSource() throws {
        let one = UUID()
        let mine = ThumbnailCache.Source.stored(one, "data", maxPixels: 600) { Data() }
        let kept = ThumbnailCache.Shown("mine", of: mine)
        #expect(kept.picture(of: mine) == "mine")
        #expect(kept.picture(of: .stored(UUID(), "data", maxPixels: 600) { Data() }) == nil,
                "a reused cell drew the last message's picture")
        #expect(kept.picture(of: .stored(one, "data", maxPixels: 300) { Data() }) == nil, "another size is another decode")
        // Held bytes are compared whole, as in the cache: the same key with other bytes is another picture.
        var changed = Self.small
        changed[changed.count - 3] ^= 0xFF
        let other = changed
        let held = ThumbnailCache.Shown("pill", of: .held(Self.small))
        #expect(held.picture(of: .held(Self.small)) == "pill")
        #expect(held.picture(of: ThumbnailCache.Source(key: ThumbnailCache.Source.held(Self.small).key, maxPixels: nil,
                                                       bytes: { other }, heldBytes: other)) == nil)
        guard TestFixture.sourceTreeAvailable() else { return }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoon/Views/Chat/ThumbnailImage.swift")
        let code = try String(contentsOf: file, encoding: .utf8)
        #expect(code.contains("loaded?.picture(of: source)"), "the view draws its kept picture without asking whose it is")
        #expect(!code.contains("@State private var loaded: UIImage?"))
    }

    /// protects: the review of 2026-12-23 (a deleted picture still shown). A picture forgotten while it decodes is given
    /// to no one: the bubble that began the decode got nothing, but one that joined it got the picture and drew it.
    @Test func aPictureForgottenWhileItDecodesIsGivenToNoOne() async {
        let cache = ThumbnailCache.shared
        cache.reset()
        var began = false, readAgain = false
        let id = UUID()
        let source = ThumbnailCache.Source.stored(id, "data", maxPixels: 600) { began = true; return Self.stored }
        let again = ThumbnailCache.Source.stored(id, "data", maxPixels: 600) { readAgain = true; return Self.stored }
        let first = Task { await cache.image(source) }
        let joined = Task { await cache.image(again) }
        while !began { await Task.yield() }
        for _ in 0..<5 { await Task.yield() }
        cache.forgetAll()
        let begun = await first.value
        #expect(begun == nil)
        // `readAgain`: the second asked only after the forget and decoded for itself, which is no join.
        let late = await joined.value
        if !readAgain { #expect(late == nil, "a bubble that joined the decode drew the forgotten picture") }
        cache.reset()
    }

    /// protects: the review of 2026-12-23 (memory with hundreds of photos). Up to 64 decoded pictures and every viewed
    /// message's attachments, stored bytes included, stayed until the next deletion. A memory warning lets them go.
    @Test func aMemoryWarningEmptiesTheCache() async {
        let cache = ThumbnailCache.shared
        cache.reset()
        _ = cache.firstFrame(.held(Self.small))
        #expect(cache.cached(.held(Self.small)) != nil)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(cache.cached(.held(Self.small)) == nil, "a memory warning left a decoded picture")
    }

    /// Red before the fix: ThumbnailImage's body called the decoders itself.
    @Test func noViewBodyCallsADecoder() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoon/Views/Chat/ThumbnailImage.swift")
        let code = try String(contentsOf: file, encoding: .utf8)
        let start = try #require(code.range(of: "var body: some View {"))
        let end = try #require(code.range(of: "#elseif os(macOS)", range: start.upperBound..<code.endIndex))
        let body = code[start.upperBound..<end.lowerBound]
        for decoder in ["downsampled(", "UIImage(data", "uiImage("] {
            #expect(!body.contains(decoder), "ThumbnailImage.body calls \(decoder)")
        }
    }
}
#endif
