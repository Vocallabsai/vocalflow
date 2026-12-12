import AppKit
import SwiftUI

// Zibi's mascot: an original bee, drawn in code so it stays sharp at any size and can move.
// Self-contained (SwiftUI + AppKit only) — scripts/make-app-icon.swift compiles this file on
// its own to render the app icon, so the logo and the icon are always the same drawing.

/// The bee, facing right. `animated`: wings flutter and the bee gently hovers.
struct BeeMark: View {
    var size: CGFloat = 32
    var animated: Bool = false
    var palette: Palette = .honey

    struct Palette {
        var body: Color
        var stripe: Color
        var wing: Color
        var wingEdge: Color
        var eye: Color
        /// Antennae and stinger.
        var accent: Color
        /// Rim around the head, so a dark head still reads on a dark surface.
        var rim: Color

        /// Honey body, charcoal stripes, cream wings — for dark surfaces.
        static let honey = Palette(body: BeeColors.honey, stripe: BeeColors.charcoal,
                                   wing: BeeColors.cream.opacity(0.92), wingEdge: BeeColors.charcoal.opacity(0.35),
                                   eye: BeeColors.cream, accent: BeeColors.amber, rim: BeeColors.honey)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if animated && !reduceMotion {
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                drawing(flap: sin(t * 2 * .pi * 7), hover: sin(t * 2 * .pi * 0.7))
            }
        } else {
            drawing(flap: 0, hover: 0)
        }
    }

    private func drawing(flap: Double, hover: Double) -> some View {
        let unit = size / 100
        return ZStack {
            // Wings sit behind the body and flutter around their base on the back.
            BeeWing(center: CGPoint(x: 42, y: 30), radii: CGSize(width: 15, height: 21), tilt: -28)
                .fill(palette.wing.opacity(0.75))
                .overlay(BeeWing(center: CGPoint(x: 42, y: 30), radii: CGSize(width: 15, height: 21), tilt: -28)
                    .stroke(palette.wingEdge, lineWidth: max(0.5, 2.2 * unit)))
                .rotationEffect(.degrees(-14 * flap), anchor: UnitPoint(x: 0.5, y: 0.46))
            BeeWing(center: CGPoint(x: 57, y: 27), radii: CGSize(width: 15, height: 23), tilt: 18)
                .fill(palette.wing)
                .overlay(BeeWing(center: CGPoint(x: 57, y: 27), radii: CGSize(width: 15, height: 23), tilt: 18)
                    .stroke(palette.wingEdge, lineWidth: max(0.5, 2.2 * unit)))
                .rotationEffect(.degrees(16 * flap), anchor: UnitPoint(x: 0.54, y: 0.46))

            BeeAntennae().stroke(palette.accent, style: StrokeStyle(lineWidth: max(0.8, 3.4 * unit), lineCap: .round))
            BeeAntennaTips().fill(palette.accent)

            BeeStinger().fill(palette.accent)
            BeeBody().fill(palette.body)
            BeeStripes().fill(palette.stripe).clipShape(BeeBody())
            BeeHead().fill(palette.stripe)
            BeeHead().stroke(palette.rim, lineWidth: max(0.6, 2.6 * unit))
            BeeEye().fill(palette.eye)
            BeeSmile().stroke(palette.eye, style: StrokeStyle(lineWidth: max(0.6, 2 * unit), lineCap: .round))
        }
        .frame(width: size, height: size)
        .offset(y: CGFloat(hover) * 3 * unit)
        .accessibilityHidden(true)
    }
}

enum BeeColors {
    static func rgb(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
    static let honey = rgb(0xFFC21A)
    static let amber = rgb(0xF59E0B)
    static let charcoal = rgb(0x1B160C)
    static let cream = rgb(0xFFF6DD)
}

// MARK: - Shapes (drawn on a 100 × 100 grid, scaled to the frame)

private func pt(_ x: CGFloat, _ y: CGFloat, _ r: CGRect) -> CGPoint {
    CGPoint(x: r.minX + x / 100 * r.width, y: r.minY + y / 100 * r.height)
}

private func beeEllipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ r: CGRect) -> Path {
    Path(ellipseIn: CGRect(x: r.minX + (cx - rx) / 100 * r.width, y: r.minY + (cy - ry) / 100 * r.height,
                           width: 2 * rx / 100 * r.width, height: 2 * ry / 100 * r.height))
}

private struct BeeBody: Shape {
    func path(in r: CGRect) -> Path { beeEllipse(47, 62, 31, 22, r) }
}

private struct BeeStripes: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        for x: CGFloat in [33, 50] {
            p.addRect(CGRect(x: r.minX + x / 100 * r.width, y: r.minY,
                             width: 8.5 / 100 * r.width, height: r.height))
        }
        return p
    }
}

private struct BeeHead: Shape {
    func path(in r: CGRect) -> Path { beeEllipse(80, 57, 14, 14, r) }
}

private struct BeeEye: Shape {
    func path(in r: CGRect) -> Path { beeEllipse(84.5, 53, 3.6, 3.6, r) }
}

private struct BeeSmile: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: pt(80, 62.5, r))
        p.addQuadCurve(to: pt(88.5, 61, r), control: pt(84.5, 66.5, r))
        return p
    }
}

private struct BeeStinger: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: pt(19, 57, r))
        p.addLine(to: pt(7, 63, r))
        p.addLine(to: pt(19, 68, r))
        p.closeSubpath()
        return p
    }
}

private struct BeeAntennae: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: pt(79, 45, r))
        p.addQuadCurve(to: pt(82, 27, r), control: pt(76, 34, r))
        p.move(to: pt(85, 46, r))
        p.addQuadCurve(to: pt(95, 31, r), control: pt(87, 36, r))
        return p
    }
}

private struct BeeAntennaTips: Shape {
    func path(in r: CGRect) -> Path {
        var p = beeEllipse(82, 26, 4, 4, r)
        p.addPath(beeEllipse(95.5, 30, 4, 4, r))
        return p
    }
}

/// A wing: an ellipse tilted by `tilt` degrees.
private struct BeeWing: Shape {
    let center: CGPoint
    let radii: CGSize
    let tilt: Double

    func path(in r: CGRect) -> Path {
        let c = pt(center.x, center.y, r)
        return beeEllipse(center.x, center.y, radii.width, radii.height, r)
            .applying(CGAffineTransform(translationX: -c.x, y: -c.y)
                .concatenating(CGAffineTransform(rotationAngle: tilt * .pi / 180))
                .concatenating(CGAffineTransform(translationX: c.x, y: c.y)))
    }
}

// MARK: - App icon

/// The app icon artwork: the bee on a warm charcoal rounded square with a faint honeycomb.
/// Rendered to Resources/AppIcon.icns by scripts/make-app-icon.swift.
struct ZibiAppIcon: View {
    var size: CGFloat = 1024

    var body: some View {
        // macOS icon grid: the rounded square is ~80% of the canvas, centered.
        let tile = size * 0.805
        ZStack {
            RoundedRectangle(cornerRadius: tile * 0.225, style: .continuous)
                .fill(LinearGradient(colors: [BeeColors.rgb(0x2B2214), BeeColors.rgb(0x15110A)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(
                    Honeycomb(cell: tile / 7)
                        .stroke(BeeColors.honey.opacity(0.09), lineWidth: tile * 0.006)
                        .clipShape(RoundedRectangle(cornerRadius: tile * 0.225, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: tile * 0.225, style: .continuous)
                        .stroke(BeeColors.honey.opacity(0.25), lineWidth: tile * 0.006)
                )
                .frame(width: tile, height: tile)
                .shadow(color: .black.opacity(0.35), radius: size * 0.02, y: size * 0.012)
            BeeMark(size: tile * 0.74)
                .offset(x: -tile * 0.02, y: tile * 0.02)
        }
        .frame(width: size, height: size)
    }
}

/// Flat-topped hexagon grid filling the frame.
private struct Honeycomb: Shape {
    let cell: CGFloat

    func path(in r: CGRect) -> Path {
        var p = Path()
        let radius = cell / 2
        let w = radius * 1.5, h = radius * sqrt(3)
        var col = 0
        var x = r.minX - radius
        while x < r.maxX + radius {
            var y = r.minY - h + (col.isMultiple(of: 2) ? 0 : h / 2)
            while y < r.maxY + h {
                for i in 0..<6 {
                    let a = Double(i) * .pi / 3
                    let point = CGPoint(x: x + radius * 0.92 * CGFloat(Darwin.cos(a)), y: y + radius * 0.92 * CGFloat(Darwin.sin(a)))
                    if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
                }
                p.closeSubpath()
                y += h
            }
            x += w
            col += 1
        }
        return p
    }
}

// MARK: - Menu bar icon

enum BeeMenuBarIcon {
    /// Stands in for an SF Symbol name where the menu bar picks its icon by name.
    static let name = "zibi.bee"
    /// A monochrome template bee for the menu bar (macOS tints it for light/dark menu bars).
    static func image(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            let s = rect.width / 100
            func oval(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> NSBezierPath {
                NSBezierPath(ovalIn: NSRect(x: (cx - rx) * s, y: (cy - ry) * s, width: 2 * rx * s, height: 2 * ry * s))
            }
            NSColor.black.setFill()
            NSColor.black.setStroke()

            // Wings, lighter than the body.
            NSGraphicsContext.current?.saveGraphicsState()
            NSColor.black.withAlphaComponent(0.55).setFill()
            for (cx, cy, rx, ry, tilt) in [(42.0, 30.0, 15.0, 21.0, -28.0), (57.0, 27.0, 15.0, 23.0, 18.0)] {
                let wing = oval(cx, cy, rx, ry)
                let t = AffineTransform(translationByX: cx * s, byY: cy * s)
                var rotate = AffineTransform(rotationByDegrees: tilt)
                rotate.prepend(AffineTransform(translationByX: -cx * s, byY: -cy * s))
                rotate.append(t)
                wing.transform(using: rotate)
                wing.fill()
            }
            NSGraphicsContext.current?.restoreGraphicsState()

            // Body with the stripes cut out, so they read at 18 pt.
            let body = oval(47, 62, 31, 22)
            NSGraphicsContext.current?.saveGraphicsState()
            body.addClip()
            body.fill()
            NSGraphicsContext.current?.compositingOperation = .clear
            for x: CGFloat in [33, 50] {
                NSBezierPath(rect: NSRect(x: x * s, y: 0, width: 7 * s, height: rect.height)).fill()
            }
            NSGraphicsContext.current?.restoreGraphicsState()

            // Stinger, head, antennae.
            let stinger = NSBezierPath()
            stinger.move(to: NSPoint(x: 19 * s, y: 57 * s))
            stinger.line(to: NSPoint(x: 7 * s, y: 63 * s))
            stinger.line(to: NSPoint(x: 19 * s, y: 68 * s))
            stinger.close()
            stinger.fill()
            oval(80, 57, 14, 14).fill()
            let antennae = NSBezierPath()
            antennae.lineWidth = 5 * s
            antennae.lineCapStyle = .round
            antennae.move(to: NSPoint(x: 79 * s, y: 45 * s))
            antennae.curve(to: NSPoint(x: 82 * s, y: 27 * s), controlPoint1: NSPoint(x: 76 * s, y: 36 * s),
                           controlPoint2: NSPoint(x: 77 * s, y: 30 * s))
            antennae.move(to: NSPoint(x: 85 * s, y: 46 * s))
            antennae.curve(to: NSPoint(x: 95 * s, y: 31 * s), controlPoint1: NSPoint(x: 87 * s, y: 38 * s),
                           controlPoint2: NSPoint(x: 90 * s, y: 33 * s))
            antennae.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Zibi"
        return image
    }
}
