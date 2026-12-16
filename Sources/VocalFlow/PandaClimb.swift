import SwiftUI

// The landing page's panda: it sits at the foot of a bamboo stalk in the window's bottom-right
// corner and climbs the stalk as the page scrolls down (back down as it scrolls up). The maths
// (`PandaClimbPath`, `PandaClimb`) is pure and tested in `LandingPandaTests`; `PandaClimber` draws it.

/// Where things are in the column the stalk stands in, along the window's right edge.
struct PandaClimbPath {
    /// The drawing's box.
    static let pandaSize = CGSize(width: 64, height: 86)
    /// The stalk's centre, from the column's right edge.
    static let stalkInset: CGFloat = 52
    static let stalkWidth: CGFloat = 14
    /// The highest the panda climbs: below the landing page's header.
    static let top: CGFloat = 96
    /// Scrolling it takes to step from sitting onto the stalk.
    static let stepOn: CGFloat = 120

    let column: CGSize

    var stalkX: CGFloat { column.width - Self.stalkInset }

    /// The panda's top-left while it sits at the foot of the stalk, just left of it.
    var rest: CGPoint {
        CGPoint(x: stalkX - 26 - Self.pandaSize.width / 2,
                y: column.height - Self.pandaSize.height - 8)
    }

    /// The panda's top-left when the page is scrolled `offset` of `maxOffset` points.
    func origin(offset: CGFloat, maxOffset: CGFloat) -> CGPoint {
        let offset = max(0, offset)
        let progress = maxOffset > 0 ? min(1, offset / maxOffset) : 0
        let t = min(1, offset / Self.stepOn)
        let step = t * t * (3 - 2 * t)
        let onStalk = stalkX - Self.pandaSize.width / 2
        // Stepping on lifts it a little off the ground; then it climbs with the page.
        let bottom = rest.y - 6
        let highest = min(bottom, Self.top)
        return CGPoint(x: rest.x + (onStalk - rest.x) * step,
                       y: rest.y + (bottom - rest.y) * step - (bottom - highest) * progress)
    }
}

/// What to draw this frame.
struct PandaPose: Equatable {
    var origin: CGPoint
    var sitting: Bool
    /// Which limbs are up while climbing (0 or 1).
    var stride: Int
    var blink: Bool
    /// The speech bubble's opacity: shown while it sits, gone once it climbs.
    var bubble: Double
}

/// The panda's motion from frame to frame: it eases after the scroll position (so it trails the
/// page a little, like it's climbing to keep up) and moves its arms and legs in turn as it goes.
final class PandaClimb {
    private var shown: CGFloat = 0
    private var time: Double?
    private var lastY: CGFloat?
    private var travel: CGFloat = 0
    /// How far it climbs per change of grip.
    static let strideLength: CGFloat = 22

    func pose(at t: Double, offset: CGFloat, maxOffset: CGFloat, path: PandaClimbPath, still: Bool) -> PandaPose {
        let dt = min(0.1, max(0, t - (time ?? t)))
        time = t
        if still {
            shown = 0
        } else {
            shown += (offset - shown) * CGFloat(1 - exp(-dt * 9))
            if abs(offset - shown) < 0.5 { shown = offset }
        }
        let sitting = shown < 8
        var origin = path.origin(offset: shown, maxOffset: maxOffset)
        origin = CGPoint(x: origin.x.rounded(), y: origin.y.rounded())
        if let lastY { travel += abs(origin.y - lastY) }
        lastY = origin.y
        if sitting { travel = 0 }
        let blink = !still && (t + 1.3).truncatingRemainder(dividingBy: 4.7) < 0.12
        return PandaPose(origin: origin, sitting: sitting,
                         stride: Int(travel / Self.strideLength) % 2, blink: blink,
                         bubble: still ? 1 : Double(max(0, 1 - shown / 60)))
    }
}

/// Draws the stalk and the panda.
enum PandaClimber {
    static func draw(_ context: inout GraphicsContext, pose: PandaPose, path: PandaClimbPath) {
        drawStalk(&context, path: path)
        var panda = context
        panda.translateBy(x: pose.origin.x, y: pose.origin.y)
        if pose.sitting { drawSitting(&panda, blink: pose.blink) } else { drawClimbing(&panda, stride: pose.stride, blink: pose.blink) }
    }

    // MARK: - Bamboo

    private static func drawStalk(_ context: inout GraphicsContext, path: PandaClimbPath) {
        let w = PandaClimbPath.stalkWidth
        let x = path.stalkX - w / 2
        let top = PandaClimbPath.top - 30
        let height = path.column.height - top
        guard height > 0 else { return }
        let stalk = Path(roundedRect: CGRect(x: x, y: top, width: w, height: height), cornerRadius: w / 2)
        context.fill(stalk, with: .linearGradient(
            Gradient(colors: [PandaColors.bambooDark, PandaColors.bamboo, PandaColors.bambooDark.opacity(0.9)]),
            startPoint: CGPoint(x: x, y: 0), endPoint: CGPoint(x: x + w, y: 0)))
        // Nodes every 64 pt from the ground up, and a sprig of leaves on every other one.
        var y = path.column.height - 40
        var index = 0
        while y > top + 20 {
            let node = Path(roundedRect: CGRect(x: x - 1.5, y: y - 2, width: w + 3, height: 4), cornerRadius: 2)
            context.fill(node, with: .color(PandaColors.bambooDark))
            if index % 2 == 1 {
                let left = index % 4 == 1
                drawLeaves(&context, at: CGPoint(x: left ? x : x + w, y: y - 2), left: left)
            }
            y -= 64
            index += 1
        }
    }

    private static func drawLeaves(_ context: inout GraphicsContext, at base: CGPoint, left: Bool) {
        let direction: CGFloat = left ? -1 : 1
        for (length, angle, opacity) in [(26.0, -0.5, 1.0), (20.0, -0.05, 0.8)] {
            var leaf = Path()
            leaf.move(to: .zero)
            leaf.addQuadCurve(to: CGPoint(x: length, y: 0), control: CGPoint(x: length * 0.45, y: -5))
            leaf.addQuadCurve(to: .zero, control: CGPoint(x: length * 0.45, y: 5))
            let transform = CGAffineTransform(scaleX: direction, y: 1)
                .concatenating(CGAffineTransform(rotationAngle: CGFloat(angle) * direction))
                .concatenating(CGAffineTransform(translationX: base.x, y: base.y))
            context.fill(leaf.applying(transform), with: .color(PandaColors.bamboo.opacity(opacity)))
        }
    }

    // MARK: - Panda (in its 64 × 86 box)

    private static func oval(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: 2 * rx, height: 2 * ry))
    }

    /// A black limb: a thick round-capped line with a faint rim so it reads on the dark page.
    private static func limb(_ context: inout GraphicsContext, _ from: CGPoint, _ to: CGPoint, width: CGFloat = 10) {
        var line = Path()
        line.move(to: from)
        line.addLine(to: to)
        context.stroke(line, with: .color(PandaColors.rim), style: StrokeStyle(lineWidth: width + 2, lineCap: .round))
        context.stroke(line, with: .color(PandaColors.ink), style: StrokeStyle(lineWidth: width, lineCap: .round))
    }

    private static func blackPart(_ context: inout GraphicsContext, _ shape: Path) {
        context.fill(shape, with: .color(PandaColors.ink))
        context.stroke(shape, with: .color(PandaColors.rim), lineWidth: 1)
    }

    /// Facing you, hugging the stalk behind it: one arm and the other leg up, then the other pair.
    private static func drawClimbing(_ context: inout GraphicsContext, stride: Int, blink: Bool) {
        let leftUp = stride == 0
        blackPart(&context, oval(20, leftUp ? 70 : 77, 9, 11))
        blackPart(&context, oval(44, leftUp ? 77 : 70, 9, 11))
        context.fill(oval(32, 54, 17, 20), with: .color(PandaColors.fur))
        blackPart(&context, oval(32, 40, 18, 7))
        limb(&context, CGPoint(x: 18, y: 42), leftUp ? CGPoint(x: 25, y: 14) : CGPoint(x: 25, y: 58))
        limb(&context, CGPoint(x: 46, y: 42), leftUp ? CGPoint(x: 39, y: 58) : CGPoint(x: 39, y: 14))
        PandaFace.draw(&context, in: CGRect(x: 13, y: 1, width: 38, height: 38), blink: blink)
    }

    /// Sitting at the foot of the stalk (on its right), one paw on the bamboo.
    private static func drawSitting(_ context: inout GraphicsContext, blink: Bool) {
        context.fill(oval(32, 60, 21, 20), with: .color(PandaColors.fur))
        blackPart(&context, oval(32, 45, 20, 7))
        blackPart(&context, oval(13, 77, 11, 8))
        blackPart(&context, oval(51, 77, 11, 8))
        context.fill(oval(13, 78, 4.5, 3.5), with: .color(PandaColors.rim))
        context.fill(oval(51, 78, 4.5, 3.5), with: .color(PandaColors.rim))
        limb(&context, CGPoint(x: 15, y: 48), CGPoint(x: 22, y: 63))
        limb(&context, CGPoint(x: 49, y: 47), CGPoint(x: 58, y: 37))
        PandaFace.draw(&context, in: CGRect(x: 11, y: 0, width: 42, height: 42), blink: blink)
    }
}
