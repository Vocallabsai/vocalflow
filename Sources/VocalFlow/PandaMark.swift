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

/// The app icon artwork: the AgentPanda logo, the same drawing as the Chrome extension's
/// (extension/icons/agentpanda.svg; the user's pick when the app became AgentPanda, 2026-12-23), on
/// the macOS icon grid with a soft shadow. Rendered to Resources/AppIcon.icns by
/// scripts/make-app-icon.swift, and shown in the app wherever its icon appears.
struct PandaAppIcon: View {
    var size: CGFloat = 1024
    /// Blinking, for the landing page; still for the icon file and pictures of system lists.
    var animated = false

    var body: some View {
        // macOS icon grid: the rounded square is ~80% of the canvas; the logo's tile is 120/128 of
        // its frame.
        AgentPandaMark(size: size * 0.805 * 128 / 120, animated: animated)
            .shadow(color: .black.opacity(0.35), radius: size * 0.02, y: size * 0.012)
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
        image.accessibilityDescription = "AgentPanda"
        return image
    }
}

// MARK: - AgentPanda

/// The AgentPanda Chrome extension's logo (extension/icons/agentpanda.svg, the user's design request,
/// 2026-12-23): a dark tile, the panda's face rising from the bottom with black ears, a nose and a
/// small mouth, and green "agent" eyes that blink every 2 seconds, as in the extension's popup.
struct AgentPandaMark: View {
    var size: CGFloat = 92
    /// Off for still pictures (the app icon) and with Reduce Motion: the eyes stay open.
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if animated && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.blinkPeriod)
                    Canvas { context, canvas in
                        Self.draw(in: &context, scale: canvas.width / 128, eyesOpen: Self.openness(t))
                    }
                }
            } else {
                Canvas { context, canvas in
                    Self.draw(in: &context, scale: canvas.width / 128, eyesOpen: 1)
                }
            }
        }
        .frame(width: size, height: size)
    }

    /// The eyes blink once every this many seconds (the user asked for 2 s, 2026-12-23), as in the
    /// extension's popup.
    static let blinkPeriod: Double = 2
    /// How long the eyes take to shut and open again.
    static let blinkLength: Double = 0.28

    /// 1 with the eyes open; down to 0.08 and back over a blink that ends `blinkLength / 2` before
    /// the period does. `t` is the time into the period, in seconds.
    static func openness(_ t: Double) -> CGFloat {
        let middle = blinkPeriod - blinkLength
        let distance = abs(t - middle) / (blinkLength / 2)
        return distance >= 1 ? 1 : max(0.08, CGFloat(distance))
    }

    private static func draw(in context: inout GraphicsContext, scale s: CGFloat, eyesOpen: CGFloat) {
        let ink = PandaColors.rgb(0x141412)
        let fur = PandaColors.rgb(0xF3EFE4)
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: x * s, y: y * s, width: w * s, height: h * s)
        }
        let tile = Path(roundedRect: rect(4, 4, 120, 120), cornerRadius: 30 * s, style: .continuous)
        context.fill(tile, with: .color(ink))
        context.drawLayer { layer in
            layer.clip(to: tile)
            layer.fill(Path(ellipseIn: rect(0, 36, 128, 124)), with: .color(fur))
            // A panda's black ears, sitting on the face's edge, with a light rim so they show on the
            // dark tile (the user asked for a more panda-like logo, 2026-12-23).
            for x in [CGFloat(30), 98] {
                let ear = Path(ellipseIn: rect(x - 15, 27, 30, 30))
                layer.fill(ear, with: .color(ink))
                layer.stroke(ear, with: .color(fur), lineWidth: 3.5 * s)
            }
        }
        context.stroke(Path(roundedRect: rect(4.5, 4.5, 119, 119), cornerRadius: 29.5 * s, style: .continuous),
                       with: .color(.white.opacity(0.16)), lineWidth: max(0.5, s))
        drawFeatures(in: &context, scale: s, eyesOpen: eyesOpen)
    }

    /// The eye patches, eyes, nose and mouth, on the logo's 128-point grid. `look` moves the eyes.
    fileprivate static func drawFeatures(in context: inout GraphicsContext, scale s: CGFloat, eyesOpen: CGFloat,
                                         look: CGSize = .zero) {
        let ink = PandaColors.rgb(0x141412)
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: x * s, y: y * s, width: w * s, height: h * s)
        }
        func turned(_ path: Path, _ degrees: CGFloat, around x: CGFloat, _ y: CGFloat) -> Path {
            let c = CGPoint(x: x * s, y: y * s)
            return path.applying(CGAffineTransform(translationX: c.x, y: c.y)
                .rotated(by: degrees * .pi / 180)
                .translatedBy(x: -c.x, y: -c.y))
        }
        context.fill(turned(Path(roundedRect: rect(35, 58, 21, 34), cornerRadius: 10.5 * s), 28, around: 45.5, 75),
                     with: .color(ink))
        context.fill(turned(Path(roundedRect: rect(72, 58, 21, 34), cornerRadius: 10.5 * s), -28, around: 82.5, 75),
                     with: .color(ink))
        // The eyes squeeze shut about their middles when they blink.
        let eyeHeight = 13 * eyesOpen
        let eye = PandaColors.rgb(0x5DB57C)
        var eyes = context
        eyes.translateBy(x: look.width * s, y: look.height * s)
        eyes.fill(turned(Path(roundedRect: rect(44.5, 70.5 - eyeHeight / 2, 6, eyeHeight), cornerRadius: min(3, eyeHeight / 2) * s),
                            28, around: 47.5, 70.5), with: .color(eye))
        eyes.fill(turned(Path(roundedRect: rect(77.5, 70.5 - eyeHeight / 2, 6, eyeHeight), cornerRadius: min(3, eyeHeight / 2) * s),
                            -28, around: 80.5, 70.5), with: .color(eye))
        // The nose and a small "w" of a mouth.
        context.fill(Path(ellipseIn: rect(57.5, 85.5, 13, 9)), with: .color(ink))
        var mouth = Path()
        mouth.move(to: CGPoint(x: 57.5 * s, y: 97 * s))
        mouth.addQuadCurve(to: CGPoint(x: 64 * s, y: 97 * s), control: CGPoint(x: 60.75 * s, y: 100.5 * s))
        mouth.addQuadCurve(to: CGPoint(x: 70.5 * s, y: 97 * s), control: CGPoint(x: 67.25 * s, y: 100.5 * s))
        context.stroke(mouth, with: .color(ink),
                       style: StrokeStyle(lineWidth: 2.4 * s, lineCap: .round, lineJoin: .round))
    }
}

/// The logo's panda, big and without its tile, rising from the bottom edge of sign-in's green card.
/// It blinks like the logo, points its eyes at `look` (-1…1 on each axis), and can shut them.
struct PandaPeek: View {
    let look: CGSize
    let eyesShut: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: AgentPandaMark.blinkPeriod)
            PandaPeekFace(look: reduceMotion ? .zero : look, lids: eyesShut ? 1 : 0,
                          blink: reduceMotion ? 1 : AgentPandaMark.openness(t))
                .animation(.easeOut(duration: 0.25), value: look)
                .animation(.easeInOut(duration: 0.18), value: eyesShut)
        }
        .aspectRatio(128.0 / 84, contentMode: .fit)
    }
}

/// `PandaPeek` at one moment: the logo's grid from 24 to 108 points down.
private struct PandaPeekFace: View, Animatable {
    var look: CGSize
    /// 0 with the eyes open, 1 with them shut.
    var lids: CGFloat
    let blink: CGFloat

    var animatableData: AnimatablePair<CGSize.AnimatableData, CGFloat> {
        get { AnimatablePair(look.animatableData, lids) }
        set { look.animatableData = newValue.first; lids = newValue.second }
    }

    var body: some View {
        Canvas { context, canvas in
            let s = canvas.width / 128
            let ink = PandaColors.rgb(0x141412), fur = PandaColors.rgb(0xF3EFE4)
            context.translateBy(x: 0, y: -24 * s)
            context.fill(Path(ellipseIn: CGRect(x: 0, y: 36 * s, width: 128 * s, height: 124 * s)), with: .color(fur))
            for x in [CGFloat(30), 98] {
                let ear = Path(ellipseIn: CGRect(x: (x - 15) * s, y: 27 * s, width: 30 * s, height: 30 * s))
                context.fill(ear, with: .color(ink))
                context.stroke(ear, with: .color(fur), lineWidth: 3.5 * s)
            }
            context.translateBy(x: look.width * 1.6 * s, y: look.height * 1.2 * s)
            AgentPandaMark.drawFeatures(in: &context, scale: s, eyesOpen: min(blink, 1 - 0.86 * lids),
                                        look: CGSize(width: look.width * 2.6, height: look.height * 2.6))
        }
    }
}
