import SwiftUI

/// Panda's backdrop: a colourful pixel-art bamboo jungle at night in dotted halftone, behind the
/// landing page, the setup flow and the Home banner: plants, flowers, mushrooms and butterflies
/// frame the edges under an indigo sky with a moon, fireflies blink, and the centre stays dark so
/// text stays readable. Given `pointer` (the mouse in this view's coordinates; track
/// it with `onContinuousHover` on a container, since this view ignores the mouse) the mouse is a
/// torch: the jungle's pixels light up in a pool of light around it, with a short fading trail.
struct JungleBackdrop: View {
    /// Size of one "pixel" in points.
    var pixel: CGFloat = 3
    var pointer: CGPoint? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var cache = JungleSceneCache()

    var body: some View {
        GeometryReader { geo in
            let scene = cache.scene(size: geo.size, pixel: pixel)
            if reduceMotion {
                Canvas { context, _ in
                    scene.draw(&context, time: 0)
                    if let pointer { scene.drawTorch(&context, trail: [(pointer, 1)]) }
                }
            } else {
                // Smooth while the torch moves; a calm 12 fps for the fireflies otherwise.
                TimelineView(.periodic(from: .now, by: pointer != nil ? 1.0 / 30 : 1.0 / 12)) { timeline in
                    Canvas { context, _ in
                        let t = timeline.date.timeIntervalSinceReferenceDate
                        scene.draw(&context, time: t)
                        // The torch stays lit where the mouse is; where it was fades out.
                        let here = pointer.map { [($0, 1.0)] } ?? []
                        scene.drawTorch(&context, trail: cache.trail(at: t) + here)
                    }
                }
            }
        }
        .onChange(of: pointer) { cache.record($0) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Keeps the laid-out scene until the size changes (layout is the expensive part), and the
/// torch's trail.
final class JungleSceneCache: ObservableObject {
    private var scene: JungleScene?
    private var points: [(point: CGPoint, time: Double)] = []
    private static let trailLife = 0.5

    func scene(size: CGSize, pixel: CGFloat) -> JungleScene {
        if let scene, scene.size == size, scene.pixel == pixel { return scene }
        let fresh = JungleScene(size: size, pixel: pixel)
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

/// The jungle on a fine pixel grid, in ordered-dither halftone: every cell has a kind (leaf,
/// bamboo, flower, moon…) and a density, and is drawn where its density beats the 4 × 4 Bayer
/// threshold, so shapes have soft, dotted edges. Plants, flowers, mushrooms and butterflies frame
/// the left and right edges under an indigo night sky; the centre stays clear for text. Everything
/// is dim until the torch (the mouse) fills it in and shows its real colours.
final class JungleScene {
    let size: CGSize
    let pixel: CGFloat
    private let cols: Int
    private let rows: Int
    /// The torch's reach in points.
    static let torchRadius: CGFloat = 90

    private enum Kind: UInt8, CaseIterable {
        case halo = 1, ground, distant, bamboo, node, leaf, leafTeal, leafLime, grass,
             stem, mushroom, flowerPink, flowerOrange, flowerViolet, wing, moon, dust
    }

    // Dim colours: dark, but each with its own hue, so the jungle reads as colourful at a glance
    // and the text over it stays readable.
    private static let dim: [Kind: Color] = [
        .halo: rgb(0x1B1D2B), .ground: rgb(0x151E17), .distant: rgb(0x15241F), .bamboo: rgb(0x22391F),
        .node: rgb(0x2E4729), .leaf: rgb(0x1E3B27), .leafTeal: rgb(0x173838), .leafLime: rgb(0x2E3B19),
        .grass: rgb(0x22351E), .stem: rgb(0x2A2A30), .mushroom: rgb(0x173B47), .flowerPink: rgb(0x4D2139),
        .flowerOrange: rgb(0x4D2C19), .flowerViolet: rgb(0x33234F), .wing: rgb(0x3D2A4A),
        .moon: rgb(0x5C5843), .dust: rgb(0x2A2F3E),
    ]
    // Lit colours: what the torch shows.
    private static let lit: [Kind: Color] = [
        .halo: rgb(0x8C86B0), .ground: rgb(0x4D7043), .distant: rgb(0x52957A), .bamboo: rgb(0x7ACB90),
        .node: rgb(0xA4DDB1), .leaf: rgb(0x5DCB7E), .leafTeal: rgb(0x4FD1C0), .leafLime: rgb(0xB0DC5C),
        .grass: rgb(0x84C46F), .stem: rgb(0xEDE7DA), .mushroom: rgb(0x6FE8F5), .flowerPink: rgb(0xFF7EB6),
        .flowerOrange: rgb(0xFFA552), .flowerViolet: rgb(0xB48CFF), .wing: rgb(0xF2A0FF),
        .moon: rgb(0xF6EFD3), .dust: rgb(0xF3EBD2),
    ]
    private static let fireflyColors = [rgb(0xD6F7C4), rgb(0xFFE38A), rgb(0x9AF0F5), rgb(0xFFB3D9)]

    private var kinds: [UInt8]
    private var densities: [Float]
    private var dimLayers: [(Path, Color)] = []
    private struct Firefly { let x: Int; let y: Int; let phase: Double; let speed: Double; let color: Int }
    private var fireflies: [Firefly] = []
    /// Sizes given in cells at 4-pt pixels are scaled by this, so the art keeps its size at finer pixels.
    private let k: Double

    init(size: CGSize, pixel: CGFloat) {
        self.size = size
        self.pixel = pixel
        cols = max(1, Int(size.width / pixel))
        rows = max(1, Int(size.height / pixel))
        k = 4 / Double(pixel)
        kinds = Array(repeating: 0, count: cols * rows)
        densities = Array(repeating: 0, count: cols * rows)
        var rng = SeededRandom(seed: 0xBA4B00)
        layout(&rng)
        buildDimLayers()
    }

    // MARK: - Drawing

    func draw(_ context: inout GraphicsContext, time t: Double) {
        // Night sky: indigo at the top, through deep teal, to a jungle-green floor.
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
            Gradient(stops: [.init(color: Self.rgb(0x0E0C1E), location: 0),
                             .init(color: Self.rgb(0x0A1216), location: 0.5),
                             .init(color: Self.rgb(0x0D160F), location: 1)]),
            startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        for (path, color) in dimLayers { context.fill(path, with: .color(color)) }
        guard t > 0 else { return }
        // Fireflies blink in steps, like pixels switching on, each in its own colour.
        var on = Array(repeating: [Path(), Path()], count: Self.fireflyColors.count)
        for f in fireflies {
            let v = max(0, sin(t * f.speed + f.phase))
            if v > 0.85 { on[f.color][1].addRect(cell(f.x, f.y)) } else if v > 0.55 { on[f.color][0].addRect(cell(f.x, f.y)) }
        }
        for (i, paths) in on.enumerated() {
            context.fill(paths[0], with: .color(Self.fireflyColors[i].opacity(0.3)))
            context.fill(paths[1], with: .color(Self.fireflyColors[i].opacity(0.75)))
        }
    }

    /// The torch: near the mouse trail, cells fill in more densely and are drawn lit (brightest
    /// at the centre, in steps), and the air gets a dotted haze. `trail`: points with strength 0…1.
    func drawTorch(_ context: inout GraphicsContext, trail: [(CGPoint, Double)]) {
        guard !trail.isEmpty else { return }
        let radius = Double(Self.torchRadius / pixel)
        let points = trail.map { (x: Double($0.0.x / pixel), y: Double($0.0.y / pixel), s: $0.1) }
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
        for p in points {
            minX = min(minX, Int(p.x - radius)); maxX = max(maxX, Int(p.x + radius))
            minY = min(minY, Int(p.y - radius)); maxY = max(maxY, Int(p.y + radius))
        }
        minX = max(0, minX); minY = max(0, minY); maxX = min(cols - 1, maxX); maxY = min(rows - 1, maxY)
        guard minX <= maxX, minY <= maxY else { return }

        let levels = 4
        var lit: [UInt8: [Path]] = [:]
        var haze = Path()
        for y in minY...maxY {
            for x in minX...maxX {
                var light = 0.0
                for p in points {
                    let d = hypot(Double(x) + 0.5 - p.x, Double(y) + 0.5 - p.y) / radius
                    if d < 1 { light = max(light, p.s * pow(1 - d, 1.2)) }
                }
                guard light > 0.04 else { continue }
                let i = y * cols + x
                let threshold = Self.bayer(x, y)
                if kinds[i] != 0 {
                    // The light fills shapes in: more of their pixels show, and brighter.
                    guard Double(densities[i]) + light * 0.6 > threshold else { continue }
                    let level = min(levels - 1, Int(light * Double(levels)))
                    lit[kinds[i], default: Array(repeating: Path(), count: levels)][level].addRect(cell(x, y))
                } else if light * 0.3 > threshold {
                    haze.addRect(cell(x, y))
                }
            }
        }
        context.fill(haze, with: .color(Self.lit[.dust]!.opacity(0.08)))
        for (raw, paths) in lit {
            guard let kind = Kind(rawValue: raw), let color = Self.lit[kind] else { continue }
            for (level, path) in paths.enumerated() {
                context.fill(path, with: .color(color.opacity(0.32 + 0.22 * Double(level))))
            }
        }
    }

    // MARK: - Layout

    private func layout(_ rng: inout SeededRandom) {
        let w = Double(cols), h = Double(rows), unit = Double(min(cols, rows))

        // Far away: faint bamboo all across, fainter in the middle where the text is.
        let far = max(5, Int(w / (20 * k)))
        for i in 0..<far {
            let x = Int(Double(i) / Double(far) * w) + rng.int(in: 0..<Int(6 * k))
            let centre = abs(Double(x) / w - 0.5) < 0.22
            bamboo(x: x, top: rng.int(in: 0..<rows / 3), width: 1, density: centre ? 0.07 : 0.13,
                   leaves: false, &rng, kind: .distant)
        }

        // The moon, upper right, with a soft bluish halo.
        moon(cx: w * 0.72, cy: h * 0.17, r: unit * 0.07)

        // Left: a bamboo clump, banana leaves rising from the corner, leaves hanging from the top.
        bamboo(x: Int(w * 0.07), top: Int(h * 0.05), width: 3, density: 0.62, leaves: true, &rng)
        bamboo(x: Int(w * 0.115), top: Int(h * 0.30), width: 2, density: 0.5, leaves: true, &rng)
        let rising: [(Double, Double, Double, Kind)] = [(-78, 0.62, 0.075, .leaf), (-55, 0.55, 0.07, .leafTeal),
                                                       (-32, 0.42, 0.06, .leafLime), (-95, 0.48, 0.06, .leafTeal)]
        for (angle, length, width, kind) in rising {
            let tip = leaf(from: (0, h * 1.02), angle: angle, length: unit * length, halfWidth: unit * width,
                           bend: unit * 0.05, density: 0.55, kind: kind)
            if rng.double() < 0.7 { blossom(at: tip, &rng) }
        }
        for (angle, length, kind) in [(38.0, 0.30, Kind.leafLime), (62.0, 0.36, .leaf), (14.0, 0.24, .leafTeal)] {
            let tip = leaf(from: (w * 0.02, -h * 0.02), angle: angle, length: unit * length, halfWidth: unit * 0.045,
                           bend: -unit * 0.03, density: 0.45, kind: kind)
            blossom(at: tip, &rng)
        }

        // Right: a bamboo grove (the panda's stalk stands in front of it) and leaves both ends.
        bamboo(x: Int(w * 0.83), top: Int(h * 0.18), width: 2, density: 0.5, leaves: true, &rng)
        bamboo(x: Int(w * 0.90), top: 0, width: 3, density: 0.6, leaves: true, &rng)
        for (angle, length, kind) in [(142.0, 0.32, Kind.leafTeal), (118.0, 0.40, .leaf), (165.0, 0.26, .leafLime)] {
            let tip = leaf(from: (w, h * 0.04), angle: angle, length: unit * length, halfWidth: unit * 0.045,
                           bend: unit * 0.03, density: 0.45, kind: kind)
            blossom(at: tip, &rng)
        }
        let rightRising: [(Double, Double, Double, Kind)] = [(-118, 0.50, 0.065, .leafLime), (-140, 0.40, 0.06, .leaf),
                                                            (-100, 0.36, 0.05, .leafTeal)]
        for (angle, length, width, kind) in rightRising {
            let tip = leaf(from: (w * 1.01, h * 1.02), angle: angle, length: unit * length, halfWidth: unit * width,
                           bend: -unit * 0.04, density: 0.5, kind: kind)
            if rng.double() < 0.7 { blossom(at: tip, &rng) }
        }

        // Ground: a dotted band that thickens towards the bottom, grass, flowers and mushrooms.
        let band = max(10, rows / 14)
        for y in max(0, rows - band)..<rows {
            let d = 0.42 * pow(Double(y - (rows - band)) / Double(band), 1.3)
            for x in 0..<cols { put(.ground, x, y, d) }
        }
        var x = rng.int(in: 0..<5)
        while x < cols {
            let height = Int(Double(rng.int(in: 2..<7)) * k)
            for dy in 0..<height { put(.grass, x, rows - 1 - dy, 0.75 - Double(dy) / Double(height) * 0.4) }
            if rng.double() < 0.5 { put(.grass, x - 1, rows - height, 0.5); put(.grass, x + 1, rows - height + 1, 0.5) }
            let edge = Double(x) / w < 0.3 || Double(x) / w > 0.7
            if edge && rng.double() < 0.12 { blossom(at: (Double(x), Double(rows - height - 2)), &rng, small: true) }
            if edge && rng.double() < 0.05 { mushroom(x: x, &rng) }
            x += max(2, Int(Double(rng.int(in: 3..<9)) * k))
        }

        // Butterflies near the plants.
        for _ in 0..<4 {
            let left = rng.double() < 0.5
            let bx = left ? w * (0.02 + rng.double() * 0.15) : w * (0.82 + rng.double() * 0.12)
            butterfly(x: Int(bx), y: Int(h * (0.3 + rng.double() * 0.45)), &rng)
        }

        // Dust: single pixels here and there.
        for _ in 0..<(cols * rows / 700) { put(.dust, rng.int(in: 0..<cols), rng.int(in: 0..<rows), 0.4) }

        // Fireflies, mostly low and towards the sides, in four colours.
        for _ in 0..<max(14, Int(Double(cols * rows) / (2200 * k * k))) {
            let side = rng.double() < 0.5 ? rng.int(in: 0..<max(1, cols / 4)) : rng.int(in: cols * 3 / 4..<cols)
            fireflies.append(Firefly(x: rng.double() < 0.7 ? side : rng.int(in: 0..<cols),
                                     y: rng.int(in: rows / 3..<max(rows / 3 + 1, rows - 4)),
                                     phase: rng.double() * 2 * .pi, speed: 0.5 + rng.double() * 1.5,
                                     color: rng.int(in: 0..<Self.fireflyColors.count)))
        }
    }

    /// A stalk from `top` to the ground: a lit edge, nodes, and (if `leaves`) narrow leaves angling
    /// up from some nodes. Widths are in 4-pt pixels.
    private func bamboo(x: Int, top: Int, width: Int, density: Double, leaves: Bool,
                        _ rng: inout SeededRandom, kind: Kind = .bamboo) {
        let wide = max(1, Int((Double(width) * k).rounded()))
        let spacing = max(6, Int(Double(rng.int(in: 11..<17)) * k))
        for y in top..<rows {
            for dx in 0..<wide { put(kind, x + dx, y, density * (dx == 0 ? 1.15 : 0.9)) }
            if kind == .bamboo && (rows - y) % spacing == 0 {
                for dx in -1...wide { put(.node, x + dx, y, min(1, density * 1.4)) }
                if leaves && rng.double() < 0.6 {
                    let right = rng.double() < 0.5
                    for n in 0..<rng.int(in: 2..<4) {
                        let angle = (right ? -35.0 : -145.0) + Double(n) * (right ? -14 : 14)
                        leaf(from: (Double(x + (right ? wide : 0)), Double(y)), angle: angle,
                             length: Double(rng.int(in: 7..<13)) * k, halfWidth: 1.6 * k, bend: 0,
                             density: density * 0.9, kind: n == 1 ? .leafLime : .leaf)
                    }
                }
            }
        }
    }

    /// A long pointed leaf from `origin`, at `angle` degrees (0 = right, -90 = up), slightly
    /// curved, densest along the midrib and fading to its edges, with faint cross veins.
    /// Returns its tip.
    @discardableResult
    private func leaf(from origin: (Double, Double), angle: Double, length: Double, halfWidth: Double,
                      bend: Double, density: Double, kind: Kind = .leaf) -> (Double, Double) {
        let a = angle * .pi / 180
        let dir = (cos(a), sin(a)), normal = (-sin(a), cos(a))
        let reach = length + halfWidth + abs(bend)
        let minX = Int(origin.0 - reach), maxX = Int(origin.0 + reach)
        let minY = Int(origin.1 - reach), maxY = Int(origin.1 + reach)
        if minX <= cols - 1, maxX >= 0, minY <= rows - 1, maxY >= 0 {
            for y in max(0, minY)...min(rows - 1, maxY) {
                for x in max(0, minX)...min(cols - 1, maxX) {
                    let px = Double(x) + 0.5 - origin.0, py = Double(y) + 0.5 - origin.1
                    let along = px * dir.0 + py * dir.1
                    guard along >= 0, along <= length else { continue }
                    let t = along / length
                    let across = px * normal.0 + py * normal.1 - bend * sin(.pi * t)
                    let half = halfWidth * pow(sin(.pi * min(1, 0.12 + 0.88 * t)), 0.75)
                    guard half > 0.3, abs(across) < half else { continue }
                    let edge = abs(across) / half
                    var d = density * (1 - 0.6 * edge)
                    if abs(across) < 0.7 * k { d = min(1, density * 1.25) } // midrib
                    if Int(along / (2.6 * k)) % 2 == 0 { d *= 0.82 }        // veins
                    put(kind, x, y, d)
                }
            }
        }
        return (origin.0 + dir.0 * length * 0.92, origin.1 + dir.1 * length * 0.92)
    }

    /// A five-petal flower (pink, orange or violet) with a contrasting centre.
    private func blossom(at point: (Double, Double), _ rng: inout SeededRandom, small: Bool = false) {
        // Never in the middle, where the headline is.
        let across = point.0 / Double(cols)
        guard across < 0.2 || across > 0.8 else { return }
        let kinds: [Kind] = [.flowerPink, .flowerOrange, .flowerViolet]
        let kind = kinds[rng.int(in: 0..<kinds.count)]
        let petal = (small ? 1.3 : 2.2) * k, spread = (small ? 1.6 : 2.8) * k
        for n in 0..<5 {
            let a = Double(n) / 5 * 2 * .pi + rng.double() * 0.3
            disc(kind, point.0 + cos(a) * spread, point.1 + sin(a) * spread, petal, density: 0.75)
        }
        disc(kind == .flowerOrange ? .flowerViolet : .flowerOrange, point.0, point.1, petal * 0.7, density: 0.85)
    }

    /// A glowing mushroom on the ground: a domed cap on a pale stem.
    private func mushroom(x: Int, _ rng: inout SeededRandom) {
        let height = Int(Double(rng.int(in: 3..<6)) * k), capR = Double(rng.int(in: 2..<4)) * k
        for dy in 1...height { put(.stem, x, rows - dy, 0.7) }
        let capY = Double(rows - height)
        for dy in 0...Int(capR) {
            let half = (capR * capR - Double(dy * dy)).squareRoot()
            for dx in Int(-half)...Int(half) { put(.mushroom, x + dx, Int(capY) - dy, 0.8) }
        }
    }

    /// A butterfly: two pairs of wings either side of a thin body.
    private func butterfly(x: Int, y: Int, _ rng: inout SeededRandom) {
        let kinds: [Kind] = [.wing, .flowerOrange, .leafTeal]
        let kind = kinds[rng.int(in: 0..<kinds.count)]
        let s = 1.4 * k
        disc(kind, Double(x) - 1.6 * s, Double(y) - 1.0 * s, 1.5 * s, density: 0.7)
        disc(kind, Double(x) + 1.6 * s, Double(y) - 1.0 * s, 1.5 * s, density: 0.7)
        disc(kind, Double(x) - 1.2 * s, Double(y) + 1.1 * s, 1.0 * s, density: 0.6)
        disc(kind, Double(x) + 1.2 * s, Double(y) + 1.1 * s, 1.0 * s, density: 0.6)
        for dy in -1...1 { put(.stem, x, y + dy, 0.8) }
    }

    private func disc(_ kind: Kind, _ cx: Double, _ cy: Double, _ r: Double, density: Double) {
        guard r > 0 else { return }
        for y in Int(cy - r)...Int(cy + r) {
            for x in Int(cx - r)...Int(cx + r) where hypot(Double(x) + 0.5 - cx, Double(y) + 0.5 - cy) <= r {
                put(kind, x, y, density)
            }
        }
    }

    /// A dithered moon lit from the upper left, with a couple of darker craters and a faint halo.
    private func moon(cx: Double, cy: Double, r: Double) {
        let halo = r * 1.7
        let light = (-0.55, -0.45, 0.70)
        for y in max(0, Int(cy - halo))...min(rows - 1, Int(cy + halo)) {
            for x in max(0, Int(cx - halo))...min(cols - 1, Int(cx + halo)) {
                let dx = (Double(x) + 0.5 - cx) / r, dy = (Double(y) + 0.5 - cy) / r
                let dist = (dx * dx + dy * dy).squareRoot()
                if dist <= 1 {
                    let dz = (1 - dist * dist).squareRoot()
                    var d = 0.12 + 0.78 * max(0, dx * light.0 + dy * light.1 + dz * light.2)
                    for (ox, oy, cr) in [(0.25, -0.2, 0.22), (-0.3, 0.35, 0.16), (0.4, 0.4, 0.12)] {
                        if hypot(dx - ox, dy - oy) < cr { d *= 0.7 }
                    }
                    put(.moon, x, y, d)
                } else if dist * r < halo {
                    put(.halo, x, y, 0.18 * (1 - (dist * r - r) / (halo - r)))
                }
            }
        }
    }

    /// Paints a cell: the denser of what's there and what's new wins.
    private func put(_ kind: Kind, _ x: Int, _ y: Int, _ density: Double) {
        guard x >= 0, y >= 0, x < cols, y < rows, density > 0 else { return }
        let i = y * cols + x
        if Float(density) > densities[i] {
            densities[i] = Float(min(1, density))
            kinds[i] = kind.rawValue
        }
    }

    private func buildDimLayers() {
        var paths: [UInt8: Path] = [:]
        for y in 0..<rows {
            for x in 0..<cols {
                let i = y * cols + x
                guard kinds[i] != 0, Double(densities[i]) > Self.bayer(x, y) else { continue }
                paths[kinds[i], default: Path()].addRect(cell(x, y))
            }
        }
        dimLayers = Kind.allCases.compactMap { kind in
            guard let path = paths[kind.rawValue], let color = Self.dim[kind] else { return nil }
            return (path, color)
        }
    }

    private func cell(_ x: Int, _ y: Int) -> CGRect {
        CGRect(x: CGFloat(x) * pixel, y: CGFloat(y) * pixel, width: pixel, height: pixel)
    }

    /// 4 × 4 ordered-dither threshold in 0..<1.
    private static func bayer(_ x: Int, _ y: Int) -> Double {
        let m = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
        return (Double(m[(y & 3) * 4 + (x & 3)]) + 0.5) / 16
    }

    private static func rgb(_ hex: UInt32) -> Color { PandaColors.rgb(hex) }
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
