//
//  JumpArtRaster.swift
//  teemoon
//

#if os(iOS)
import SwiftUI
import UIKit

/// A jump character drawn once as a bitmap (its glow and part included), for the row's layers to scale every frame.
/// Never hand the row a vector Image again: each new size re-rendered the SVG on the main thread (ThemeRowFeelTests).
@MainActor
enum JumpArtRaster {
    /// The largest any character is drawn (its 76 pt peek; 44 hopped and scaled 1.3 in the row), with room to spare.
    static let points: CGFloat = 104
    /// The share of the art box added on each side, so the dark glow's blur isn't cut off.
    static let pad: CGFloat = 0.25
    private(set) static var renders = 0
    private static var cache: [String: UIImage] = [:]

    static func reset() { cache = [:]; renders = 0 }

    /// One drawing (a character's body or its part) on a transparent `points` square, aspect-fit like `scaledToFit`.
    static func asset(_ name: String, dark: Bool, scale: CGFloat) -> UIImage? {
        let key = "asset|\(name)|\(dark)|\(scale)"
        if let hit = cache[key] { return hit }
        let traits = UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: dark ? .dark : .light),
                                                    UITraitCollection(displayScale: scale)])
        guard let vector = UIImage(named: name, in: .main, compatibleWith: traits),
              vector.size.width > 0, vector.size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat(for: traits)
        format.opaque = false
        let box = CGSize(width: points, height: points)
        let fit = min(box.width / vector.size.width, box.height / vector.size.height)
        let drawn = CGSize(width: vector.size.width * fit, height: vector.size.height * fit)
        let image = UIGraphicsImageRenderer(size: box, format: format).image { _ in
            vector.draw(in: CGRect(x: (box.width - drawn.width) / 2, y: (box.height - drawn.height) / 2,
                                   width: drawn.width, height: drawn.height))
        }
        renders += 1
        cache[key] = image
        return image
    }

    static func image(_ character: ThemeMascot, dark: Bool, scale: CGFloat) -> UIImage? {
        let key = "\(character.asset)|\(character.part ?? "")|\(dark)|\(scale)"
        if let hit = cache[key] { return hit }
        let art = JumpCharacterArt(character: character, size: points)
            .padding(points * pad)
            .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: art)
        renderer.scale = scale
        renderer.isOpaque = false
        guard let image = renderer.uiImage else { return nil }
        renders += 1
        cache[key] = image
        return image
    }
}
#endif
