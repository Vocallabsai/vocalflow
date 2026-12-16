import AppKit
import SwiftUI

// Panda's mascot: an original panda face, drawn in code so it stays sharp at any size and can
// blink. Self-contained (SwiftUI + AppKit only): scripts/make-app-icon.swift compiles this file
// on its own to render the app icon, so the logo and the icon are always the same drawing.

enum PandaColors {
    static func rgb(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
    /// The face: warm white, so it reads on the near-black UI.
    static let fur = rgb(0xF4F3EF)
    /// Ears, eye patches, nose: a soft black a step above the window background.
    static let ink = rgb(0x1C1D20)
    /// A hairline round the black parts, so they don't vanish into a dark background.
    static let rim = rgb(0x3C3F45)
    /// Bamboo green, the brand accent (Theme.swift's `vlAccent`).
    static let bamboo = rgb(0x5DBB7A)
    static let bambooDark = rgb(0x3E8F58)
    static let blush = rgb(0xF2A7A0)
}

/// The panda's face. `animated`: it blinks now and then and bobs gently.
struct PandaMark: View {
    var size: CGFloat = 32
    var animated: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if animated && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                // A blink every ~4 s, lasting a tenth of a second.
                let blink = t.truncatingRemainder(dividingBy: 4.2) < 0.12
                drawing(blink: blink, bob: sin(t * 2 * .pi * 0.5))
            }
        } else {
            drawing(blink: false, bob: 0)
        }
    }

    private func drawing(blink: Bool, bob: Double) -> some View {
        Canvas { context, canvas in
            PandaFace.draw(&context, in: CGRect(origin: .zero, size: canvas), blink: blink)
        }
        .frame(width: size, height: size)
        .offset(y: CGFloat(bob) * size * 0.015)
        .accessibilityHidden(true)
    }
}

/// The face on a 100 × 100 grid, scaled into `rect`. Shared by the logo, the icon and the
/// landing page's climbing panda.
enum PandaFace {
    static func draw(_ context: inout GraphicsContext, in rect: CGRect, blink: Bool = false) {
        let s = min(rect.width, rect.height) / 100
        let o = CGPoint(x: rect.midX - 50 * s, y: rect.midY - 50 * s)
        func oval(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: o.x + (cx - rx) * s, y: o.y + (cy - ry) * s, width: 2 * rx * s, height: 2 * ry * s))
        }
        func tilted(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ degrees: CGFloat) -> Path {
            let center = CGPoint(x: o.x + cx * s, y: o.y + cy * s)
            return Path(ellipseIn: CGRect(x: -rx * s, y: -ry * s, width: 2 * rx * s, height: 2 * ry * s))
                .applying(CGAffineTransform(rotationAngle: degrees * .pi / 180).concatenating(
                    CGAffineTransform(translationX: center.x, y: center.y)))
        }
        let rimWidth = max(0.6, 1.6 * s)

        // Ears behind the head.
        for ear in [oval(22, 24, 15, 15), oval(78, 24, 15, 15)] {
            context.fill(ear, with: .color(PandaColors.ink))
            context.stroke(ear, with: .color(PandaColors.rim), lineWidth: rimWidth)
        }
        // Head.
        let head = oval(50, 56, 41, 37)
        context.fill(head, with: .color(PandaColors.fur))
        // Cheeks.
        context.fill(oval(27, 69, 7, 4.5), with: .color(PandaColors.blush.opacity(0.35)))
        context.fill(oval(73, 69, 7, 4.5), with: .color(PandaColors.blush.opacity(0.35)))
        // Eye patches, tilted down towards the nose.
        context.fill(tilted(33, 53, 11, 14.5, 35), with: .color(PandaColors.ink))
        context.fill(tilted(67, 53, 11, 14.5, -35), with: .color(PandaColors.ink))
        // Eyes.
        for x: CGFloat in [35, 65] {
            if blink {
                var lid = Path()
                lid.move(to: CGPoint(x: o.x + (x - 4.5) * s, y: o.y + 51 * s))
                lid.addQuadCurve(to: CGPoint(x: o.x + (x + 4.5) * s, y: o.y + 51 * s),
                                 control: CGPoint(x: o.x + x * s, y: o.y + 54 * s))
                context.stroke(lid, with: .color(PandaColors.fur), style: StrokeStyle(lineWidth: max(0.6, 1.8 * s), lineCap: .round))
            } else {
                context.fill(oval(x, 50, 4.6, 4.8), with: .color(PandaColors.fur))
                context.fill(oval(x + (x < 50 ? 1 : -1), 50.6, 2.7, 2.9), with: .color(PandaColors.ink))
                context.fill(oval(x + (x < 50 ? 2 : 0), 49.2, 0.9, 0.9), with: .color(PandaColors.fur))
            }
        }
        // Nose and mouth.
        context.fill(oval(50, 66, 6.5, 4.6), with: .color(PandaColors.ink))
        var mouth = Path()
        mouth.move(to: CGPoint(x: o.x + 50 * s, y: o.y + 70 * s))
        mouth.addLine(to: CGPoint(x: o.x + 50 * s, y: o.y + 73 * s))
        mouth.addQuadCurve(to: CGPoint(x: o.x + 44 * s, y: o.y + 75 * s), control: CGPoint(x: o.x + 48 * s, y: o.y + 77 * s))
        mouth.move(to: CGPoint(x: o.x + 50 * s, y: o.y + 73 * s))
        mouth.addQuadCurve(to: CGPoint(x: o.x + 56 * s, y: o.y + 75 * s), control: CGPoint(x: o.x + 52 * s, y: o.y + 77 * s))
        context.stroke(mouth, with: .color(PandaColors.ink), style: StrokeStyle(lineWidth: max(0.6, 1.8 * s), lineCap: .round))
    }
}

// MARK: - App icon

/// The app icon artwork: the panda on a graphite rounded square with a faint grid and a sprig of
/// bamboo. Rendered to Resources/AppIcon.icns by scripts/make-app-icon.swift.
struct PandaAppIcon: View {
    var size: CGFloat = 1024

    var body: some View {
        // macOS icon grid: the rounded square is ~80% of the canvas, centered.
        let tile = size * 0.805
        let shape = RoundedRectangle(cornerRadius: tile * 0.225, style: .continuous)
        ZStack {
            shape
                .fill(LinearGradient(colors: [PandaColors.rgb(0x222428), PandaColors.rgb(0x0D0E10)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(
                    IconGrid(step: tile / 8)
                        .stroke(Color.white.opacity(0.045), lineWidth: tile * 0.004)
                        .clipShape(shape)
                )
                .overlay(
                    RadialGradient(colors: [PandaColors.bamboo.opacity(0.22), .clear],
                                   center: .bottom, startRadius: 0, endRadius: tile * 0.7)
                        .clipShape(shape)
                )
                .overlay(shape.stroke(Color.white.opacity(0.10), lineWidth: tile * 0.006))
                .frame(width: tile, height: tile)
                .shadow(color: .black.opacity(0.35), radius: size * 0.02, y: size * 0.012)
            Canvas { context, canvas in
                BambooSprig.draw(&context, in: CGRect(x: canvas.width * 0.60, y: canvas.height * 0.10,
                                                      width: canvas.width * 0.30, height: canvas.height * 0.30))
            }
            .frame(width: tile, height: tile)
            PandaMark(size: tile * 0.70)
                .offset(y: tile * 0.04)
        }
        .frame(width: size, height: size)
    }
}

private struct IconGrid: Shape {
    let step: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path()
        var x = r.minX + step
        while x < r.maxX { p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY)); x += step }
        var y = r.minY + step
        while y < r.maxY { p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y)); y += step }
        return p
    }
}

/// Two bamboo leaves on a twig.
enum BambooSprig {
    static func draw(_ context: inout GraphicsContext, in rect: CGRect) {
        func leaf(from start: CGPoint, length: CGFloat, width: CGFloat, angle: CGFloat) -> Path {
            var p = Path()
            p.move(to: .zero)
            p.addQuadCurve(to: CGPoint(x: length, y: 0), control: CGPoint(x: length * 0.45, y: -width))
            p.addQuadCurve(to: .zero, control: CGPoint(x: length * 0.45, y: width))
            return p.applying(CGAffineTransform(rotationAngle: angle).concatenating(
                CGAffineTransform(translationX: start.x, y: start.y)))
        }
        let base = CGPoint(x: rect.minX + rect.width * 0.15, y: rect.maxY)
        var twig = Path()
        twig.move(to: base)
        twig.addQuadCurve(to: CGPoint(x: rect.minX + rect.width * 0.55, y: rect.minY + rect.height * 0.25),
                          control: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.45))
        context.stroke(twig, with: .color(PandaColors.bambooDark), style: StrokeStyle(lineWidth: rect.width * 0.045, lineCap: .round))
        let tip = CGPoint(x: rect.minX + rect.width * 0.5, y: rect.minY + rect.height * 0.32)
        context.fill(leaf(from: tip, length: rect.width * 0.62, width: rect.width * 0.13, angle: -0.55),
                     with: .color(PandaColors.bamboo))
        context.fill(leaf(from: CGPoint(x: rect.minX + rect.width * 0.32, y: rect.minY + rect.height * 0.62),
                          length: rect.width * 0.55, width: rect.width * 0.12, angle: 0.25),
                     with: .color(PandaColors.bamboo.opacity(0.85)))
    }
}

// MARK: - Menu bar icon

enum PandaMenuBarIcon {
    /// Stands in for an SF Symbol name where the menu bar picks its icon by name.
    static let name = "panda.face"
    /// A monochrome template panda face for the menu bar (macOS tints it for light/dark bars).
    static func image(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            let s = rect.width / 100
            func oval(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> NSBezierPath {
                NSBezierPath(ovalIn: NSRect(x: (cx - rx) * s, y: (cy - ry) * s, width: 2 * rx * s, height: 2 * ry * s))
            }
            func tilted(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ degrees: CGFloat) -> NSBezierPath {
                let path = oval(0, 0, rx, ry)
                var transform = AffineTransform(rotationByDegrees: degrees)
                transform.append(AffineTransform(translationByX: cx * s, byY: cy * s))
                path.transform(using: transform)
                return path
            }
            NSColor.black.setFill()
            NSColor.black.setStroke()
            // Ears, then the head as a ring with the eye patches and nose inside.
            oval(20, 22, 15, 15).fill()
            oval(80, 22, 15, 15).fill()
            NSGraphicsContext.current?.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .clear
            oval(50, 56, 42, 38).fill() // clear the ears where the head overlaps
            NSGraphicsContext.current?.restoreGraphicsState()
            let head = oval(50, 56, 39, 35)
            head.lineWidth = 8 * s
            head.stroke()
            tilted(33, 53, 10.5, 14, 35).fill()
            tilted(67, 53, 10.5, 14, -35).fill()
            oval(50, 69, 7, 5).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Panda"
        return image
    }
}
