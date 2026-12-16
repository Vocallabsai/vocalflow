// Renders the app icon (PandaAppIcon in Sources/VocalFlow/PandaMark.swift) into
// Resources/AppIcon.iconset and Resources/AppIcon.icns, so the icon is the same drawing
// as the in-app logo. Run from the repo root:
//
//   swiftc -parse-as-library scripts/make-app-icon.swift Sources/VocalFlow/PandaMark.swift -o /tmp/make-app-icon \
//     && /tmp/make-app-icon && iconutil -c icns Resources/AppIcon.iconset -o Resources/AppIcon.icns

import AppKit
import SwiftUI

@main
struct MakeAppIcon {
    @MainActor static func main() throws {
        let folder = URL(fileURLWithPath: "Resources/AppIcon.iconset", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                let renderer = ImageRenderer(content: PandaAppIcon(size: CGFloat(pixels)))
                renderer.scale = 1
                guard let image = renderer.cgImage,
                      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                try png.write(to: folder.appendingPathComponent(name))
                print("wrote \(name) (\(pixels) px)")
            }
        }
    }
}
