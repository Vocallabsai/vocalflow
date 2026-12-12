import SwiftUI

/// Zibi's pixel-art backdrop: a skep hive hanging from a branch, a fading honeycomb, pixel
/// flowers along the bottom, and pixel bees looping around the hive entrance. Drawn on a coarse
/// pixel grid with ordered dithering; the hive shimmers and the bees fly at a retro 12 fps.
/// Subtle on purpose — it sits behind content.
///
/// Pass `pointer` (the mouse, in this view's coordinates — track it with `onContinuousHover` on
/// a container, since this view ignores the mouse) and the pixels around it light up, revealing a
/// hidden honeycomb, with a short fading trail.
struct HiveBackground: View {
    /// Size of one "pixel" in points.
    var pixel: CGFloat = 4
    var animated: Bool = true
    var pointer: CGPoint? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var cache = HiveSceneCache()

    var body: some View {
        GeometryReader { geo in
            let scene = cache.scene(size: geo.size, pixel: pixel)
            if animated && !reduceMotion {
                // Smoother while the mouse is over it; a calm retro 12 fps otherwise.
                TimelineView(.periodic(from: .now, by: pointer != nil ? 1.0 / 30 : 1.0 / 12)) { timeline in
                    Canvas { context, _ in
                        let t = timeline.date.timeIntervalSinceReferenceDate
                        scene.draw(&context, time: t)
                        scene.drawGlow(&context, trail: cache.trail(at: t))
                    }
                }
            } else {
                Canvas { context, _ in
                    scene.draw(&context, time: 0)
                    if let pointer { scene.drawGlow(&context, trail: [(pointer, 1)]) }
                }
            }
        }
        .onChange(of: pointer) { cache.record($0) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Keeps the laid-out scene until the size changes (layout is the expensive part), and the
/// mouse trail.
final class HiveSceneCache: ObservableObject {
    private var scene: HiveScene?
    private var points: [(point: CGPoint, time: Double)] = []
    private static let trailLife = 0.45

    func scene(size: CGSize, pixel: CGFloat) -> HiveScene {
        if let scene, scene.size == size, scene.pixel == pixel { return scene }
        let fresh = HiveScene(size: size, pixel: pixel)
        scene = fresh
        return fresh
    }

    func record(_ point: CGPoint?) {
        guard let point else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if let last = points.last, hypot(last.point.x - point.x, last.point.y - point.y) < 10, now - last.time < 0.08 {
            points[points.count - 1] = (point, now) // still near the last one: move it
        } else {
            points.append((point, now))
        }
        if points.count > 8 { points.removeFirst(points.count - 8) }
    }

    /// Recent mouse positions with their strength (1 = now, fading to 0).
    func trail(at time: Double) -> [(CGPoint, Double)] {
        points.removeAll { time - $0.time > Self.trailLife }
        return points.map { ($0.point, max(0, 1 - (time - $0.time) / Self.trailLife)) }
    }
}

final class HiveScene {
    let size: CGSize
    let pixel: CGFloat
    private let cols: Int
    private let rows: Int

    private struct HiveCell { let x: Int; let y: Int; let density: Double; let light: Bool }
    private struct Twinkle { let x: Int; let y: Int; let phase: Double; let speed: Double }
    private struct Flight { let a: Double; let b: Double; let w: Double; let phase: Double; let lift: Double }

    private var staticLayers: [(Path, Color)] = []
    private var hiveCells: [HiveCell] = []
    private var twinkles: [Twinkle] = []
    private var flights: [Flight] = []
    private var entrance = (x: 0.0, y: 0.0)

    private static let honey = BeeColors.honey
    private static let honeyLight = BeeColors.rgb(0xFFD866)
    private static let cream = BeeColors.cream
    private static let olive = BeeColors.rgb(0x7C8A45)
    private static let bark = BeeColors.rgb(0x9A7444)

    init(size: CGSize, pixel: CGFloat) {
        self.size = size
        self.pixel = pixel
        cols = max(1, Int(size.width / pixel))
        rows = max(1, Int(size.height / pixel))
        var rng = SeededRandom(seed: 0x5A1B1)
        layoutHive()
        layoutStatic(&rng)
        layoutMotion(&rng)
    }

    // MARK: - Drawing

    func draw(_ context: inout GraphicsContext, time t: Double) {
        for (path, color) in staticLayers { context.fill(path, with: .color(color)) }

        // The hive: dither threshold ripples down it, so pixels come and go like light on wax.
        var body = Path(), light = Path()
        for c in hiveCells {
            let shimmer = 0.12 * sin(t * 1.3 - Double(c.y) * 0.21 + Double(c.x) * 0.06)
            guard c.density + shimmer > Self.bayer(c.x, c.y) else { continue }
            if c.light { light.addRect(cell(c.x, c.y)) } else { body.addRect(cell(c.x, c.y)) }
        }
        context.fill(body, with: .color(Self.honey.opacity(0.24)))
        context.fill(light, with: .color(Self.honeyLight.opacity(0.38)))

        // Twinkling pixels.
        for tw in twinkles {
            let v = max(0, sin(t * tw.speed + tw.phase))
            let alpha = (v * v * v * 4).rounded() / 4 * 0.4 // stepped, like a pixel blink
            if alpha > 0 { context.fill(Path(cell(tw.x, tw.y)), with: .color(Self.cream.opacity(alpha))) }
        }

        // Bees looping around the entrance; wings flick every other frame.
        let frame = Int(t * 12)
        for (i, f) in flights.enumerated() {
            let x = entrance.x + f.a * sin(f.w * t + f.phase)
            let y = entrance.y + f.lift + f.b * sin(2 * f.w * t + f.phase * 1.7)
            let dx = f.a * f.w * cos(f.w * t + f.phase) // direction of travel
            drawBee(&context, x: Int(x.rounded()), y: Int(y.rounded()), facingRight: dx >= 0,
                    wingsUp: (frame + i).isMultiple(of: 2))
        }
    }

    private func drawBee(_ context: inout GraphicsContext, x: Int, y: Int, facingRight: Bool, wingsUp: Bool) {
        // 5 × 3 sprite facing right; the gap at column 2 is the stripe.
        func at(_ dx: Int, _ dy: Int) -> CGRect { cell(x + (facingRight ? dx : 4 - dx), y + dy) }
        var bodyPath = Path()
        for (dx, dy) in [(0, 1), (1, 1), (3, 1), (1, 2), (3, 2)] { bodyPath.addRect(at(dx, dy)) }
        context.fill(bodyPath, with: .color(Self.honey.opacity(0.9)))
        context.fill(Path(at(4, 1)), with: .color(BeeColors.amber.opacity(0.9)))
        var wings = Path()
        for (dx, dy) in wingsUp ? [(1, 0), (2, 0)] : [(2, 0)] { wings.addRect(at(dx, dy)) }
        context.fill(wings, with: .color(Self.cream.opacity(0.6)))
    }

    /// Lights the pixels around the mouse trail: the hidden honeycomb glows brightest, with
    /// dithered warm dust in between. `trail`: positions in points with strength 0...1.
    func drawGlow(_ context: inout GraphicsContext, trail: [(CGPoint, Double)]) {
        guard !trail.isEmpty else { return }
        let radius = 72.0 / Double(pixel) // in cells: a small, soft pool of light
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
        let points = trail.map { (x: Double($0.0.x / pixel), y: Double($0.0.y / pixel), s: $0.1) }
        for p in points {
            minX = min(minX, Int(p.x - radius)); maxX = max(maxX, Int(p.x + radius))
            minY = min(minY, Int(p.y - radius)); maxY = max(maxY, Int(p.y + radius))
        }
        minX = max(0, minX); minY = max(0, minY); maxX = min(cols - 1, maxX); maxY = min(rows - 1, maxY)
        guard minX <= maxX, minY <= maxY else { return }

        var comb = [Path(), Path(), Path()], dust = Path()
        for y in minY...maxY {
            for x in minX...maxX {
                var intensity = 0.0
                for p in points {
                    let d = hypot(Double(x) + 0.5 - p.x, Double(y) + 0.5 - p.y) / radius
                    if d < 1 { intensity = max(intensity, p.s * (1 - d) * (1 - d)) }
                }
                guard intensity > 0.03 else { continue }
                if Self.isCombEdge(x, y) {
                    comb[intensity > 0.5 ? 2 : intensity > 0.2 ? 1 : 0].addRect(cell(x, y))
                } else if intensity * 0.3 > Self.bayer(x, y) {
                    dust.addRect(cell(x, y))
                }
            }
        }
        // Kept faint on purpose: a hint of honeycomb under the mouse, not a spotlight.
        context.fill(dust, with: .color(Self.honey.opacity(0.10)))
        context.fill(comb[0], with: .color(Self.honey.opacity(0.10)))
        context.fill(comb[1], with: .color(Self.honey.opacity(0.18)))
        context.fill(comb[2], with: .color(Self.honeyLight.opacity(0.28)))
    }

    /// Whether a cell lies on the edge of a flat-top hexagon grid (7 cells per side).
    static func isCombEdge(_ x: Int, _ y: Int) -> Bool {
        let r = 7.0, root3 = 3.0.squareRoot()
        let px = Double(x) + 0.5, py = Double(y) + 0.5
        // Pixel → axial (cube) coordinates, rounded to the nearest hexagon.
        let fq = (2.0 / 3.0 * px) / r, fr = (-1.0 / 3.0 * px + root3 / 3.0 * py) / r, fs = -fq - fr
        var q = fq.rounded(), rr = fr.rounded(), sCube = fs.rounded()
        let dq = abs(q - fq), dr = abs(rr - fr), ds = abs(sCube - fs)
        if dq > dr && dq > ds { q = -rr - sCube } else if dr > ds { rr = -q - sCube } else { sCube = -q - rr }
        let cx = r * 1.5 * q, cy = r * root3 * (rr + q / 2)
        let ax = abs(px - cx), ay = abs(py - cy)
        let norm = max(ay / (root3 / 2 * r), (root3 * ax + ay) / (root3 * r))
        return norm > 0.84
    }

    private func cell(_ x: Int, _ y: Int) -> CGRect {
        CGRect(x: CGFloat(x) * pixel, y: CGFloat(y) * pixel, width: pixel, height: pixel)
    }

    /// 4 × 4 ordered-dither threshold in 0..<1.
    private static func bayer(_ x: Int, _ y: Int) -> Double {
        let m = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
        return (Double(m[(y & 3) * 4 + (x & 3)]) + 0.5) / 16
    }

    // MARK: - Layout

    /// A skep (banded, egg-shaped) hive in the upper right, hanging under a branch.
    private func layoutHive() {
        let height = Double(min(max(rows / 3, 24), 54))
        let width = height * 0.86
        let cx = Double(cols) * 0.80
        let top = Double(rows) * 0.14 + 6
        entrance = (cx, top + height * 0.80)

        for r in 0..<Int(height) {
            let v = Double(r) / height
            let half = width / 2 * sqrt(max(0, 1 - pow((v - 0.58) / 0.6, 2)))
            guard half >= 1, v < 0.97 else { continue }
            let band = r % 6
            for x in Int(cx - half)...Int(cx + half) {
                let nx = (Double(x) - cx) / half
                // The entrance: a dark hole near the bottom.
                if pow((Double(x) - entrance.x) / 3.6, 2) + pow((Double(r) + top - entrance.y) / 2.4, 2) < 1 { continue }
                var density = 0.30 + 0.45 * pow(1 - abs(nx), 0.6)
                if band == 0 { density *= 0.35 } // the groove between straw coils
                let light = nx > -0.75 && nx < -0.25 && (band == 2 || band == 3)
                hiveCells.append(HiveCell(x: x, y: Int(top) + r, density: density, light: light))
            }
        }
    }

    private func layoutStatic(_ rng: inout SeededRandom) {
        var bark = Set<Int>(), leaves = Set<Int>(), comb = Set<Int>()
        var petals = Set<Int>(), centers = Set<Int>(), stems = Set<Int>(), ground = Set<Int>(), dust = Set<Int>()
        func key(_ x: Int, _ y: Int) -> Int? { (x >= 0 && y >= 0 && x < cols && y < rows) ? y * cols + x : nil }
        func add(_ set: inout Set<Int>, _ x: Int, _ y: Int, density: Double = 1) {
            guard density > Self.bayer(x, y), let k = key(x, y) else { return }
            set.insert(k)
        }

        // Branch across the top right, with a short stem down to the hive.
        let cx = Int(entrance.x)
        let hiveTop = Int(Double(rows) * 0.14 + 6)
        let branchY = hiveTop - 4
        let branchStart = Int(Double(cols) * 0.58)
        for x in branchStart..<cols {
            let sag = Int((sin(Double(x - branchStart) / 9) * 1.5).rounded())
            for dy in 0..<2 { add(&bark, x, branchY + sag + dy, density: 0.75) }
        }
        for y in branchY..<(hiveTop + 1) { for dx in 0..<2 { add(&bark, cx + dx, y, density: 0.8) } }
        for (lx, ly, flip) in [(branchStart + 8, branchY - 3, 1), (cols - 14, branchY + 3, -1), (branchStart + 26, branchY + 3, -1)] {
            for dx in -4...4 { for dy in -2...2 where pow(Double(dx) / 4.5, 2) + pow(Double(dy) / 2.2, 2) < 1 {
                add(&leaves, lx + dx, ly + dy * flip + dx / 3, density: 0.55)
            } }
        }

        // A honeycomb fading out from the top left of the content (same grid the glow reveals).
        let maxDistance = Double(min(cols, rows)) * 0.55
        for y in 0..<min(rows, Int(maxDistance)) {
            for x in 0..<min(cols, Int(maxDistance)) {
                let fade = 0.85 * (1 - hypot(Double(x), Double(y)) / maxDistance)
                if fade > 0.05 && Self.isCombEdge(x, y) { add(&comb, x, y, density: fade) }
            }
        }

        // Ground: a dithered band along the bottom, with pixel flowers and grass.
        for y in max(0, rows - 12)..<rows {
            let d = 0.32 * Double(y - (rows - 12)) / 12
            for x in 0..<cols { add(&ground, x, y, density: d) }
        }
        let flowerCount = max(3, cols / 20)
        for _ in 0..<flowerCount {
            let fx = rng.int(in: 2..<max(3, cols - 2))
            let height = rng.int(in: 7..<22)
            let topY = rows - height
            for y in topY..<rows { add(&stems, fx, y, density: 0.7) }
            let leafY = topY + height / 2
            add(&stems, fx - 1, leafY); add(&stems, fx - 2, leafY - 1); add(&stems, fx + 1, leafY + 2); add(&stems, fx + 2, leafY + 1)
            for (dx, dy) in [(-2, 0), (2, 0), (0, -2), (0, 2), (-1, -1), (1, -1), (-1, 1), (1, 1)] {
                add(&petals, fx + dx, topY - 2 + dy)
            }
            add(&centers, fx, topY - 2)
        }
        for _ in 0..<(cols / 6) {
            let gx = rng.int(in: 0..<cols)
            let h = rng.int(in: 2..<6)
            for y in (rows - h)..<rows { add(&stems, gx, y, density: 0.6) }
        }

        // Dust: a few still pixels everywhere.
        for _ in 0..<(cols * rows / 900) { add(&dust, rng.int(in: 0..<cols), rng.int(in: 0..<rows)) }

        func path(_ set: Set<Int>) -> Path {
            var p = Path()
            for k in set { p.addRect(cell(k % cols, k / cols)) }
            return p
        }
        staticLayers = [
            (path(ground), Self.olive.opacity(0.10)),
            (path(comb), Self.honey.opacity(0.10)),
            (path(dust), Self.cream.opacity(0.08)),
            (path(stems), Self.olive.opacity(0.20)),
            (path(petals), Self.cream.opacity(0.16)),
            (path(centers), Self.honey.opacity(0.32)),
            (path(leaves), Self.olive.opacity(0.22)),
            (path(bark), Self.bark.opacity(0.30)),
        ]
    }

    private func layoutMotion(_ rng: inout SeededRandom) {
        for _ in 0..<max(12, cols * rows / 1600) {
            twinkles.append(Twinkle(x: rng.int(in: 0..<cols), y: rng.int(in: 0..<max(1, rows - 12)),
                                    phase: rng.double() * 2 * .pi, speed: 0.6 + rng.double() * 1.6))
        }
        let reach = Double(min(cols, rows))
        for _ in 0..<5 {
            flights.append(Flight(a: reach * (0.10 + rng.double() * 0.16), b: reach * (0.05 + rng.double() * 0.07),
                                  w: 0.25 + rng.double() * 0.3, phase: rng.double() * 2 * .pi,
                                  lift: reach * (rng.double() * 0.10 - 0.02)))
        }
    }
}

/// Deterministic layout from run to run (SplitMix64).
private struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func double() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func int(in range: Range<Int>) -> Int {
        guard range.count > 0 else { return range.lowerBound }
        return range.lowerBound + Int(next() % UInt64(range.count))
    }
}
