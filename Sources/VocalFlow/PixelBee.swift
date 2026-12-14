import SwiftUI

// The landing page's bee as pixel art. It flies through the pixel hive (`HiveBackground`) on the
// same 4-pt grid, so it's drawn the same way: hand-placed pixels, a few flat colours. It is the
// `BeeMark` bee (honey body, two dark stripes, dark head with a honey rim, cream wings), not a
// new character. Self-contained apart from `BeeColors` (BeeMark.swift).

/// The bee sprite, facing right, with an outline one pixel wide all round so it still reads when
/// it flies over the light panels.
enum PixelBee {
    enum Wings { case up, down }

    /// Sprite size in pixels, outline included.
    static let columns = art[0].count + 2
    static let rows = art.count + 2

    static func size(cell: CGFloat) -> CGSize {
        CGSize(width: CGFloat(columns) * cell, height: CGFloat(rows) * cell)
    }

    /// Draws the bee with its top-left corner at `origin`.
    static func draw(_ context: inout GraphicsContext, at origin: CGPoint, cell: CGFloat,
                     facingRight: Bool, wings: Wings, blink: Bool = false) {
        let sprite = wings == .up ? up : down
        var paths: [Character: Path] = [:]
        for (y, row) in sprite.enumerated() {
            for (x, code) in row.enumerated() where code != "." {
                let column = facingRight ? x : columns - 1 - x
                let code: Character = blink && code == "E" ? "D" : code
                paths[code, default: Path()].addRect(CGRect(x: origin.x + CGFloat(column) * cell,
                                                            y: origin.y + CGFloat(y) * cell,
                                                            width: cell, height: cell))
            }
        }
        for code in paint where paths[code] != nil {
            context.fill(paths[code]!, with: .color(color(code)))
        }
    }

    // MARK: - Art

    /// The body and head, 16 × 11. H honey, L lit honey, O shaded honey, S stripe, R rim,
    /// D head, E eye, e smile, a antennae and stinger.
    private static let art = [
        "................",
        "................",
        ".............a.a",
        "............a.a.",
        "...........RRRR.",
        "....LSLLSLRDDEDR",
        "...LHSHHSHRDDEDR",
        "..HHHSHHSHRDDDDR",
        ".aHHHSHHSHRDDeeR",
        "...OOSOOSOORRRR.",
        "....OSOOSO......",
    ]
    /// Wings over the top rows: w the far wing, W the near one.
    private static let wingsUp = [
        "...ww....WW.....",
        "...www..WWW.....",
        "....wwwWWW......",
        ".....wwWW.......",
        "......wW........",
    ]
    private static let wingsDown = [
        "................",
        "................",
        "................",
        "..www.WWW.......",
        ".wwwwWWWWW......",
    ]

    private static let up = compose(wingsUp)
    private static let down = compose(wingsDown)

    /// Back to front.
    private static let paint: [Character] = ["#", "w", "W", "O", "H", "L", "S", "R", "D", "a", "E", "e"]

    private static func color(_ code: Character) -> Color {
        switch code {
        case "H", "R": return BeeColors.honey
        case "L": return BeeColors.rgb(0xFFD866)
        case "O": return BeeColors.amber
        case "S": return BeeColors.rgb(0x2B2010)
        case "D": return BeeColors.rgb(0x3A2C16)
        case "E": return BeeColors.cream
        case "e": return BeeColors.cream.opacity(0.85)
        case "a": return BeeColors.amber
        case "W": return BeeColors.cream.opacity(0.92)
        case "w": return BeeColors.cream.opacity(0.55)
        default: return BeeColors.rgb(0x0E0B06) // "#": the outline
        }
    }

    /// Body + wings, padded by one pixel, with the outline ("#") on every empty pixel next to the
    /// bee (but not round the thin antennae and stinger).
    private static func compose(_ wings: [String]) -> [[Character]] {
        let width = art[0].count + 2, height = art.count + 2
        var grid = Array(repeating: Array(repeating: Character("."), count: width), count: height)
        for (y, row) in art.enumerated() {
            for (x, code) in row.enumerated() where code != "." { grid[y + 1][x + 1] = code }
        }
        for (y, row) in wings.enumerated() {
            for (x, code) in row.enumerated() where code != "." && grid[y + 1][x + 1] == "." { grid[y + 1][x + 1] = code }
        }
        let filled = grid
        for y in 0..<height {
            for x in 0..<width where filled[y][x] == "." {
                let near = [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)].contains { nx, ny in
                    nx >= 0 && ny >= 0 && nx < width && ny < height && !["." as Character, "a"].contains(filled[ny][nx])
                }
                if near { grid[y][x] = "#" }
            }
        }
        return grid
    }
}

/// The flower the bee rests on at the top of the landing page, in the hive's flower style.
enum PixelFlower {
    static let columns = art[0].count
    static let rows = art.count

    static func size(cell: CGFloat) -> CGSize {
        CGSize(width: CGFloat(columns) * cell, height: CGFloat(rows) * cell)
    }

    /// Draws the flower with its top-left corner at `origin`.
    static func draw(_ context: inout GraphicsContext, at origin: CGPoint, cell: CGFloat) {
        var paths: [Character: Path] = [:]
        for (y, row) in art.enumerated() {
            for (x, code) in row.enumerated() where code != "." {
                paths[code, default: Path()].addRect(CGRect(x: origin.x + CGFloat(x) * cell, y: origin.y + CGFloat(y) * cell,
                                                            width: cell, height: cell))
            }
        }
        let olive = BeeColors.rgb(0x7C8A45)
        let colors: [(Character, Color)] = [("s", olive.opacity(0.75)), ("l", olive.opacity(0.6)),
                                            ("P", BeeColors.rgb(0xEADBB8).opacity(0.85)), ("C", BeeColors.honey)]
        for (code, color) in colors where paths[code] != nil { context.fill(paths[code]!, with: .color(color)) }
    }

    /// P petals, C centre, s stem, l leaves.
    private static let art = [
        ".P.P.P.",
        "PPPPPPP",
        ".PPCPP.",
        "PPCCCPP",
        ".PPCPP.",
        "PPPPPPP",
        ".P.P.P.",
        "...s...",
        "...sll.",
        ".lls...",
        "...s...",
        "...s...",
    ]
}

/// Where the landing page's bee is, in the column it flies in along the page's right edge. At the
/// top of the page it sits on its flower in the bottom-right corner; scrolling lifts it off over
/// the first 200 pt, then it flies a figure-of-eight (a bee's waggle loop) that moves on with the
/// page. Pure maths, so it's tested; `LandingBee` draws it.
struct BeeFlightPath {
    static let cell: CGFloat = 4
    static var beeSize: CGSize { PixelBee.size(cell: cell) }
    static var flowerSize: CGSize { PixelFlower.size(cell: cell) }
    /// The flower's distance from the column's right edge.
    static let flowerInset: CGFloat = 42
    /// Scrolling it takes to lift off the flower.
    static let takeOff: CGFloat = 200

    /// The column the bee flies in.
    let column: CGSize

    var flowerOrigin: CGPoint {
        CGPoint(x: column.width - Self.flowerInset - Self.flowerSize.width, y: column.height - Self.flowerSize.height)
    }

    /// The bee's top-left corner while it sits on the flower, its body over the petals.
    var rest: CGPoint {
        CGPoint(x: flowerOrigin.x + Self.flowerSize.width / 2 - Self.beeSize.width / 2 - 2 * Self.cell,
                y: flowerOrigin.y - Self.beeSize.height + 2 * Self.cell)
    }

    /// The bee's top-left corner when the page is scrolled `offset` points down.
    func origin(at offset: CGFloat) -> CGPoint {
        let progress: CGFloat = min(1, max(0, offset / Self.takeOff))
        let lift: CGFloat = progress * progress * (3 - 2 * progress)
        guard lift > 0 else { return rest }
        let cruise = loop(at: offset)
        return CGPoint(x: rest.x + (cruise.x - rest.x) * lift, y: rest.y + (cruise.y - rest.y) * lift)
    }

    /// The figure-of-eight, as the bee's top-left corner. It's as wide as the column allows (the
    /// free margin beside the page, at least a narrow strip) and sits in the lower third, near the
    /// flower.
    private func loop(at offset: CGFloat) -> CGPoint {
        let size = Self.beeSize
        let reachX: CGFloat = min(110, max(24, (column.width - size.width - 48) / 2))
        let reachY: CGFloat = min(70, max(28, column.height * 0.1))
        let centerX: CGFloat = column.width - 20 - size.width / 2 - reachX
        let centerY: CGFloat = column.height * 0.64
        let angle: Double = Double(offset / 240)
        let x: CGFloat = centerX + reachX * CGFloat(sin(angle))
        let drift: CGFloat = 0.35 * reachY * CGFloat(sin(angle / 2.3))
        let y: CGFloat = centerY - reachY * CGFloat(sin(2 * angle)) + drift
        return CGPoint(x: x - size.width / 2, y: y - size.height / 2)
    }
}

/// Where the bee is drawn this frame.
struct BeePose {
    var flower: CGPoint
    var bee: CGPoint
    var facingRight: Bool
    var wings: PixelBee.Wings
    var blink: Bool
    /// Dots left behind, with their strength (1 = new).
    var trail: [(CGPoint, Double)]
    /// The bubble's opacity: shown on the flower, gone once the bee flies.
    var bubble: Double

    func draw(_ context: inout GraphicsContext) {
        let cell = BeeFlightPath.cell
        PixelFlower.draw(&context, at: flower, cell: cell)
        for (point, strength) in trail {
            let dot = CGRect(x: (point.x / cell).rounded(.down) * cell, y: (point.y / cell).rounded(.down) * cell,
                             width: cell, height: cell)
            context.fill(Path(dot), with: .color(BeeColors.honey.opacity(0.5 * strength)))
        }
        PixelBee.draw(&context, at: bee, cell: cell, facingRight: facingRight, wings: wings, blink: blink)
    }
}

/// The bee's motion from frame to frame: it eases after the scroll position (so it trails the
/// page a little, like it's flying to keep up), turns to face the way it moves, and remembers
/// where it has been for the trail.
final class BeeFlight {
    private var shown: CGFloat = 0
    private var time: Double?
    /// Where the bee last picked a way to face; it turns once it has moved 2 pt the other way.
    private var turnX: CGFloat?
    private var facingRight = false
    private var trail: [(point: CGPoint, time: Double)] = []
    /// Where the last dot went, kept after it fades: a dot every 7 pt flown.
    private var lastDot: CGPoint?
    static let trailLife = 0.8

    func pose(at t: Double, offset: CGFloat, path: BeeFlightPath, hovering: Bool, still: Bool) -> BeePose {
        let dt = min(0.1, max(0, t - (time ?? t)))
        time = t
        if still {
            shown = 0
        } else {
            shown += (offset - shown) * CGFloat(1 - exp(-dt * 9))
            if abs(offset - shown) < 0.5 { shown = offset }
        }
        let resting = shown < 1

        // Where the path puts it. The way it faces and the trail follow this, not the bob below.
        let flown = path.origin(at: shown)
        if resting {
            facingRight = false // towards the bubble and the page
            turnX = flown.x
        } else if let from = turnX {
            if abs(flown.x - from) > 2 {
                facingRight = flown.x > from
                turnX = flown.x
            }
        } else {
            turnX = flown.x
        }

        let size = BeeFlightPath.beeSize
        let center = CGPoint(x: flown.x + size.width / 2, y: flown.y + size.height / 2)
        if lastDot.map({ hypot($0.x - center.x, $0.y - center.y) >= 7 }) ?? true {
            if !resting { trail.append((center, t)) }
            lastDot = center
        }
        trail.removeAll { t - $0.time > Self.trailLife }

        var origin = flown
        if !still {
            if resting {
                if hovering { origin.y -= BeeFlightPath.cell } // ready to go
            } else {
                origin.y += sin(t * 2 * .pi * 1.4) > 0 ? -2 : 2 // a little bob in flight
            }
        }
        origin = CGPoint(x: origin.x.rounded(), y: origin.y.rounded())

        let flapping = !still && (!resting || hovering || t.truncatingRemainder(dividingBy: 3.6) < 0.3)
        let wings: PixelBee.Wings = flapping && Int(t * 14) % 2 == 1 ? .down : .up
        let blink = !still && (t + 0.7).truncatingRemainder(dividingBy: 4.3) < 0.13
        return BeePose(flower: path.flowerOrigin, bee: origin, facingRight: facingRight, wings: wings, blink: blink,
                       trail: trail.map { ($0.point, pow(1 - (t - $0.time) / Self.trailLife, 2)) },
                       bubble: still ? 1 : Double(max(0, 1 - shown / 60)))
    }
}
