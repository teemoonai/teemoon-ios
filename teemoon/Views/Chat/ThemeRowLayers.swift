//
//  ThemeRowLayers.swift
//  teemoon
//

#if os(iOS)
import QuartzCore
import SwiftUI
import UIKit

/// Where a character's layer goes for a row pose: the art box's foot at (x, foot), scaled and turned about the foot, as
/// the SwiftUI row placed it. The layer carries the padded bitmap, so its box is the art box plus `JumpArtRaster.pad`.
enum ThemeRowLayerGeometry {
    struct Placement: Equatable {
        var bounds: CGRect
        var anchor: CGPoint
        var position: CGPoint
        var transform: CATransform3D
        static func == (a: Placement, b: Placement) -> Bool {
            a.bounds == b.bounds && a.anchor == b.anchor && a.position == b.position && CATransform3DEqualToTransform(a.transform, b.transform)
        }
    }

    static func place(_ p: RowPose, pad: CGFloat = 0.25) -> Placement {
        let side = p.size * (1 + 2 * pad)
        let scale = CATransform3DMakeScale(p.scaleX, p.scaleY, 1)
        let turn = CATransform3DMakeRotation(p.rotation * .pi / 180, 0, 0, 1)
        return Placement(bounds: CGRect(x: 0, y: 0, width: side, height: side),
                         anchor: CGPoint(x: 0.5, y: (pad + 1) / (1 + 2 * pad)),
                         position: CGPoint(x: p.x, y: p.foot),
                         transform: CATransform3DConcat(scale, turn))
    }
}

/// The open row's characters as Core Animation layers: each bitmap is set once, and a frame only moves, scales, turns
/// and fades them. Never draw the row from a SwiftUI body per frame again (the maintainer 2026-12-06: "low frame rate").
struct ThemeRowLayers: UIViewRepresentable {
    let model: JumpCharacterModel
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> ThemeRowLayerView {
        let view = ThemeRowLayerView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ThemeRowLayerView, context: Context) {
        view.model = model
        view.dark = scheme == .dark
        view.step()
    }
}

private final class RowLinkProxy: NSObject {
    weak var owner: ThemeRowLayerView?
    @objc func step(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            #if TEEMOON_FRAME_LOG
            let begun = CACurrentMediaTime()
            #endif
            owner?.step(at: Date().addingTimeInterval(link.targetTimestamp - CACurrentMediaTime()))
            #if TEEMOON_FRAME_LOG
            RowFrameLog.frame(link, work: CACurrentMediaTime() - begun, slotChanges: owner?.model?.row?.slotChanges)
            #endif
        }
    }
}

final class ThemeRowLayerView: UIView {
    var model: JumpCharacterModel?
    var dark = false
    private(set) var characterLayers: [CALayer] = []
    private var link: CADisplayLink?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            link?.invalidate()
            link = nil
        } else if link == nil {
            let proxy = RowLinkProxy()
            proxy.owner = self
            let l = CADisplayLink(target: proxy, selector: #selector(RowLinkProxy.step(_:)))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            l.add(to: .main, forMode: .common)
            link = l
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        step()
    }

    func step(at date: Date = Date()) {
        guard let model, let row = model.row else {
            characterLayers.forEach { $0.isHidden = true }
            return
        }
        let t = model.rowTime(date)
        let scale = window?.screen.scale ?? traitCollection.displayScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while characterLayers.count < row.layout.count {
            let l = CALayer()
            l.contentsGravity = .resizeAspect
            layer.addSublayer(l)
            characterLayers.append(l)
        }
        for (i, l) in characterLayers.enumerated() {
            guard i < row.layout.count else { l.isHidden = true; continue }
            let character = row.layout.characters[i]
            let key = "\(character.asset)|\(dark)|\(scale)"
            if l.name != key, let image = JumpArtRaster.image(character, dark: dark, scale: max(scale, 1)) {
                l.contents = image.cgImage
                l.contentsScale = image.scale
                l.name = key
            }
            let p = row.pose(i, at: t)
            let g = ThemeRowLayerGeometry.place(p, pad: JumpArtRaster.pad)
            l.isHidden = false
            l.bounds = g.bounds
            l.anchorPoint = g.anchor
            l.position = g.position
            l.transform = g.transform
            l.opacity = Float(p.opacity)
        }
        CATransaction.commit()
    }
}
#endif
