#if TEEMOON_FRAME_LOG && os(iOS)
//
//  SendLagDriver.swift
//  teemoon
//
//  Frame-log builds only (TEEMOON_FRAME_LOG is set by no build configuration; RowFrameLogReleaseTests), and only with
//  --uitesting: 's send driver. ChatView sends from inside the app through the same path as the send button, so
//  the recorder's 2 s after a tap hold no XCUITest query (round 1 found those cost 40 to 70 ms on the main thread).
//
//  UITEST_SENDLAG="name,count,photoFrom,newChat,gap;…": per case, `count` sends; from send `photoFrom` on (1-based,
//  0 = never) each carries a camera-sized photo; `newChat` 1 opens a new chat before every send, 0 sends them all in
//  one new chat; `gap` seconds after each tap. Each tap is labelled "name#index" in sendframes.json.
//

import UIKit

@MainActor
enum SendLagDriver {
    struct Step { let label: String, index: Int, photo: Bool, newChat: Bool, gap: Double }

    static let plan: [Step]? = {
        let info = ProcessInfo.processInfo
        guard info.arguments.contains("--uitesting"), let raw = info.environment["UITEST_SENDLAG"] else { return nil }
        var steps: [Step] = []
        for spec in raw.split(separator: ";") {
            let f = spec.split(separator: ",").map(String.init)
            guard f.count == 5, let count = Int(f[1]), let from = Int(f[2]), let gap = Double(f[4]) else { continue }
            for i in 1...max(count, 1) {
                steps.append(Step(label: "\(f[0])#\(i)", index: i, photo: from > 0 && i >= from,
                                  newChat: f[3] == "1" || i == 1, gap: gap))
            }
        }
        return steps.isEmpty ? nil : steps
    }()

    static func finished() {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sendlag-done")
        try? Data("done\n".utf8).write(to: url, options: .atomic)
    }

    /// A 4032 × 3024 JPEG, a phone camera's size (the same picture as SendLagUITests.cameraPhoto), made off the main thread.
    static func cameraPhoto() async -> Data {
        await Task.detached(priority: .userInitiated) {
            let size = CGSize(width: 4032, height: 3024)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                let colors = [UIColor.systemTeal.cgColor, UIColor.systemOrange.cgColor] as CFArray
                let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil)!
                ctx.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
                var seed: UInt64 = 221
                for _ in 0..<1500 {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    let x = CGFloat(seed >> 40 & 0xFFF), y = CGFloat(seed >> 20 & 0xFFF), r = CGFloat(seed & 0x7F) + 8
                    UIColor(hue: CGFloat(seed >> 8 & 0xFF) / 255, saturation: 0.7, brightness: 0.9, alpha: 0.6).setFill()
                    ctx.cgContext.fillEllipse(in: CGRect(x: x, y: y * 0.75, width: r, height: r))
                }
            }
            return image.jpegData(compressionQuality: 0.85) ?? Data()
        }.value
    }
}
#endif
