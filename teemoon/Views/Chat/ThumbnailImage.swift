//
//  ThumbnailImage.swift
//  teemoon
//
//  Shows image bytes teemoon itself encoded (ImageAttachment.thumbnail / .data, ImageIntake output).
//  The one place the app hands bytes to UIImage: never received bytes, which only ImageIntake reads.
//
//  : a view's body never decodes a picture. Each picture is decoded once per size, off the main thread, and kept
//  (ThumbnailCache); until it is ready the small stored thumbnail stands in, so a bubble is never an empty box. Decoding
//  the stored 2048 px picture in `body` ran at every redraw: through the send's glide and every frame of a streamed reply.
//

import ImageIO
import SwiftData
import SwiftUI

struct ThumbnailImage: View {
    /// The picture to show: a stored attachment's picture at a size, or small bytes the composer holds.
    let source: ThumbnailCache.Source
    /// Shown while `source` decodes: the small stored thumbnail. Nil: `source` is the small one.
    var standIn: ThumbnailCache.Source? = nil

    #if os(iOS) || os(visionOS)
    /// Never a bare image: a reused transcript cell hands this state to the next message's picture (ThumbnailCache.Shown).
    @State private var loaded: ThumbnailCache.Shown<UIImage>?

    var body: some View {
        Group {
            // The first frame never shows an empty box: the small stand-in (≤ 256 px, held in memory) is decoded right
            // away, once, and kept (round 2; review read round 1's grey `Color.secondary` box in a bubble and the pill).
            if let image = loaded?.picture(of: source) ?? ThumbnailCache.shared.cached(source)
                ?? ThumbnailCache.shared.firstFrame(standIn ?? source) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.secondary.opacity(0.2)
            }
        }
        .task(id: source.key) {
            let cache = ThumbnailCache.shared
            if let standIn, cache.cached(source) == nil, cache.cached(standIn) == nil,
               let small = await cache.image(standIn) {
                loaded = ThumbnailCache.Shown(small, of: source)
            }
            if let full = await cache.image(source) { loaded = ThumbnailCache.Shown(full, of: source) }
        }
    }
    #elseif os(macOS)
    var body: some View {
        if let image = NSImage(data: source.bytes()) {
            Image(nsImage: image).resizable().scaledToFill()
        } else {
            Color.secondary.opacity(0.2)
        }
    }
    #endif

    /// The image for teemoon's own bytes, or nil.
    static func image(_ data: Data) -> Image? {
        #if os(iOS) || os(visionOS)
        UIImage(data: data).map { Image(uiImage: $0) }
        #elseif os(macOS)
        NSImage(data: data).map { Image(nsImage: $0) }
        #endif
    }

    #if os(iOS) || os(visionOS)
    /// teemoon's own stored bytes as a UIImage (the photo viewer); never received bytes.
    nonisolated static func uiImage(_ data: Data) -> UIImage? { UIImage(data: data) }

    /// teemoon's own stored bytes, decoded at display size (ImageIO thumbnail), not at the stored 2048 px.
    nonisolated static func downsampled(_ data: Data, maxPixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: maxPixels] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options).map { UIImage(cgImage: $0) }
    }
    #endif
}

/// Decoded pictures, one per picture and size, made off the main thread.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    /// What to decode. `key` names it without reading its bytes; `bytes` is read only when the cache has no image.
    struct Source {
        let key: String
        let maxPixels: Int?
        let bytes: @MainActor () -> Data
        /// Held bytes are compared, not only hashed: a cached image is never shown for other bytes.
        var heldBytes: Data? = nil

        /// A stored attachment's picture at a size (a bubble's tile). `kind`: "data" or "thumb".
        static func stored(_ id: UUID, _ kind: String, maxPixels: Int?, bytes: @escaping @MainActor () -> Data) -> Source {
            Source(key: "\(id.uuidString)-\(kind)-\(maxPixels ?? 0)", maxPixels: maxPixels, bytes: bytes)
        }

        /// Small bytes held in memory (the composer's pill, ≤ 256 px): keyed by the bytes themselves.
        static func held(_ data: Data) -> Source {
            var tail = Hasher()
            data.suffix(256).withUnsafeBytes { tail.combine(bytes: $0) }
            return Source(key: "held-\(data.count)-\(data.hashValue)-\(tail.finalize())", maxPixels: nil, bytes: { data },
                          heldBytes: data)
        }
    }

    /// A decoded picture and the source it was decoded from. The transcript reuses a cell for another message and
    /// SwiftUI keeps the view's state with it: never draw a kept picture for any source but its own.
    struct Shown<Picture> {
        private let key: String
        private let heldBytes: Data?
        private let picture: Picture

        init(_ picture: Picture, of source: Source) {
            self.picture = picture
            key = source.key
            heldBytes = source.heldBytes
        }

        func picture(of source: Source) -> Picture? {
            key == source.key && heldBytes == source.heldBytes ? picture : nil
        }
    }

    #if os(iOS) || os(visionOS)
    private struct Entry { let image: UIImage; let heldBytes: Data? }
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var inFlight: [String: (task: Task<UIImage?, Never>, heldBytes: Data?)] = [:]
    private let capacity = 64

    /// Decodes made, and how many ran on the main thread: the count tests' (ThumbnailCacheTests), never the app's.
    /// `standInDecodes`: the small stand-ins decoded on the main thread for a first frame, once per picture.
    private(set) var decodes = 0
    private(set) var mainThreadDecodes = 0
    private(set) var standInDecodes = 0

    private var observers: [NSObjectProtocol] = []

    init() {
        // A deleted picture or chat never stays here: any save that deleted an attachment, and delete-all, empty the
        // cache (rare; what is on screen decodes again, its stand-in first). Synchronous on the posting thread.
        let center = NotificationCenter.default
        let forget: @Sendable (Notification) -> Void = { note in
            if note.name == ModelContext.didSave {
                let deleted = note.userInfo?[ModelContext.NotificationKey.deletedIdentifiers.rawValue]
                    as? [PersistentIdentifier] ?? []
                guard deleted.contains(where: { $0.entityName == String(describing: ImageAttachment.self) }) else { return }
            }
            if Foundation.Thread.isMainThread {
                MainActor.assumeIsolated { ThumbnailCache.shared.forgetAll() }
            } else {
                DispatchQueue.main.async { ThumbnailCache.shared.forgetAll() }
            }
        }
        // Memory is short: every decoded picture goes, and the bubbles' kept attachments with their stored bytes.
        let release: @Sendable (Notification) -> Void = { _ in
            DispatchQueue.main.async {
                ThumbnailCache.shared.releaseMemory()
                MessageImageIndex.forgetAll()
            }
        }
        observers = [center.addObserver(forName: ModelContext.didSave, object: nil, queue: nil, using: forget),
                     center.addObserver(forName: Self.allImagesDeleted, object: nil, queue: nil, using: forget),
                     center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil,
                                        queue: nil, using: release)]
    }

    /// Nothing was deleted: decodes running now are still kept and shown. Never use this for a deletion (`forgetAll`).
    func releaseMemory() { entries = [:]; order = [] }

    /// ThreadDeletion.deleteAll's notice (a batch delete's save may not list each attachment).
    nonisolated static let allImagesDeleted = MessageImageIndex.allImagesDeleted

    /// Every decoded picture goes; decodes running now are not kept.
    func forgetAll() {
        entries = [:]; order = []
        inFlight.values.forEach { $0.task.cancel() }
        inFlight = [:]
        generation += 1
    }
    private var generation = 0

    /// For a first frame: the picture if it is decoded, else, for small held bytes only (≤ 256 px: a stand-in or the
    /// composer's pill), a decode right now on the main thread, kept. A stored picture's large bytes are never read here.
    func firstFrame(_ source: Source) -> UIImage? {
        if let hit = cached(source) { return hit }
        guard let held = source.heldBytes, let image = ThumbnailImage.uiImage(held) else { return nil }
        standInDecodes += 1
        store(image, for: source)
        return image
    }

    func cached(_ source: Source) -> UIImage? {
        guard let entry = entries[source.key], entry.heldBytes == source.heldBytes else { return nil }
        return entry.image
    }

    /// The decoded picture: from the cache, from a decode already running, or from a new one off the main thread.
    func image(_ source: Source) async -> UIImage? {
        if let hit = cached(source) { return hit }
        let started = generation
        // A decode joined is held to the same rules as one begun: its own bytes, and nothing once forgotten.
        if let running = inFlight[source.key], running.heldBytes == source.heldBytes {
            let image = await running.task.value
            return started == generation ? image : nil
        }
        let data = source.bytes()
        let maxPixels = source.maxPixels
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            let onMain = pthread_main_np() != 0
            let image = maxPixels.flatMap { ThumbnailImage.downsampled(data, maxPixels: $0) }
                ?? ThumbnailImage.uiImage(data).map { $0.preparingForDisplay() ?? $0 }
            await ThumbnailCache.shared.counted(onMain: onMain)
            return image
        }
        inFlight[source.key] = (task, source.heldBytes)
        let image = await task.value
        // Forgotten meanwhile (a deletion): neither kept nor shown.
        guard started == generation else { return nil }
        inFlight[source.key] = nil
        if let image { store(image, for: source) }
        return image
    }

    private func counted(onMain: Bool) {
        decodes += 1
        if onMain { mainThreadDecodes += 1 }
        #if TEEMOON_FRAME_LOG
        RowFrameLog.transcript("decode", "main=\(onMain)")
        #endif
    }

    private func store(_ image: UIImage, for source: Source) {
        if entries[source.key] == nil { order.append(source.key) }
        entries[source.key] = Entry(image: image, heldBytes: source.heldBytes)
        while order.count > capacity { entries[order.removeFirst()] = nil }
    }

    /// Tests only: an empty cache and zero counts.
    func reset() { forgetAll(); decodes = 0; mainThreadDecodes = 0; standInDecodes = 0 }
    #endif
}
