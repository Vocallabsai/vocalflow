import AppKit
import SwiftUI

// notype's look, shared by every page (the user's requests, 2026-12-22): the landing page, sign-in
// and, through Theme.swift's fonts, the rest of the app. notype.io is an open-source (MIT) dictation
// app; its site is `website/index.html` in github.com/nishant-Tiwari24/notype. Its colours are turned
// into Panda's dark theme (`NotypePaper`); its three typefaces are bundled in Resources/Fonts
// (`NotypeFont`). Also here: its pill buttons, underlined links, blueprint lines and the hotkey stage
// (a keycap with app tiles flying out of it).

/// notype's paper palette turned into Panda's dark theme: the page is Panda's warm near-black,
/// "white" cards are a step lighter, the dark band is darker still, and the pale band is a
/// green-tinted ground.
enum NotypePaper {
    static let page = Color.vlWindowBg
    static let raised = Color(hex: 0x1C1B18)
    static let card = Color(hex: 0x211F1C)
    static let night = Color(hex: 0x0C0C0B)
    static let tint = Color(hex: 0x131913)
    static let tintBox = Color(hex: 0x1B241D)
    static let horizon = Color(hex: 0x1A1D17)
    static let ink = Color.vlTextPrimary
    static let muted = Color.vlTextSecondary
    static let line = Color.white.opacity(0.09)
    /// Construction lines, arrows and sticker frames.
    static let rule = Color.vlTextPrimary.opacity(0.5)
    static let accentInk = Color(hex: 0x6FC28E)
    static let stone = Color(hex: 0xDED6C5)
    static let graphite = Color(hex: 0x262521)
    static let charcoal = Color(hex: 0x2E2E2A)
    static let deepGreen = Color(hex: 0x2C6A44)
    static let keyCap = Color(hex: 0x2E2C28)
    static let keyFace = Color(hex: 0x22211E)
    static let keyLedge = Color(hex: 0x050505)
    static let macBar = Color(hex: 0x2A2925)
    static let giant = Color(hex: 0x23221E)
}

/// notype's three typefaces, bundled in Resources/Fonts (Courier Prime and EB Garamond under the SIL
/// OFL, Special Elite under Apache 2.0). The user asked for them exactly (2026-12-22), and the
/// whole app uses them: Theme.swift's `Font.vl`, `vlMono`, `vlHeading` and `vlLabel` map onto them.
enum NotypeFont {
    /// Courier Prime, notype's text face (`--sans`, `--mono`). CSS weights of 600 and up are Bold.
    static func sans(_ size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "CourierPrime-Bold" : "CourierPrime-Regular", size: size)
    }

    static func italic(_ size: CGFloat) -> Font {
        .custom("CourierPrime-Italic", size: size)
    }

    /// Special Elite, notype's typewriter headlines (`--type`). It has no italic, so `slanted` leans
    /// it by a quarter of its height, as Chrome fakes the italic on notype's site.
    static func type(_ size: CGFloat, slanted: Bool = false) -> Font {
        guard slanted else { return .custom("SpecialElite-Regular", size: size) }
        var lean = CGAffineTransform(a: 1, b: 0, c: 0.25, d: 1, tx: 0, ty: 0)
        return Font(CTFontCreateWithName("SpecialElite-Regular" as CFString, size, &lean))
    }

    /// EB Garamond (`--serif`): the name in the hero and the logo (Medium), the giant word (Regular).
    static func serif(_ size: CGFloat, medium: Bool = true) -> Font {
        .custom(medium ? "EBGaramond-Medium" : "EBGaramond-Regular", size: size)
    }

    /// Extra room between lines for notype's `line-height: 1.5` (Courier Prime sets 1.12 by itself).
    static func lineGap(_ size: CGFloat) -> CGFloat { size * 0.38 }
}

/// A notype headline in Special Elite: letters 2.5 % of an em closer and words 8 % closer (its
/// `letter-spacing` and `word-spacing`), with the `true` parts green and slanted.
func notypeHeadline(_ size: CGFloat, _ parts: [(String, Bool)],
                      letters: CGFloat = -0.025, words: CGFloat = -0.08) -> Text {
    typealias Kern = AttributeScopes.SwiftUIAttributes.KerningAttribute
    var text = AttributedString()
    for (string, green) in parts {
        var run = AttributedString(string)
        run[AttributeScopes.SwiftUIAttributes.FontAttribute.self] = NotypeFont.type(size, slanted: green)
        if green {
            run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Color.vlAccent
        }
        run[Kern.self] = size * letters
        if words != 0 {
            var index = run.startIndex
            while index < run.endIndex {
                let next = run.index(afterCharacter: index)
                if run.characters[index] == " " {
                    run[index..<next][Kern.self] = size * (letters + words)
                }
                index = next
            }
        }
        text += run
    }
    return Text(text)
}

extension Animation {
    /// notype's `--ease`, cubic-bezier(.32, .72, 0, 1): off quickly, then a long soft landing.
    static func landing(_ duration: Double) -> Animation {
        .timingCurve(0.32, 0.72, 0, 1, duration: duration)
    }
}

/// notype's `--ease-io` as a function, for motion worked out from the clock.
func notypeEase(_ x: Double) -> Double {
    let x = min(1, max(0, x))
    return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
}

/// 0 → 1 → 0 over `period` seconds, easing at both ends (CSS `alternate` animations).
func notypeSwing(_ t: Double, period: Double) -> Double {
    0.5 - 0.5 * cos(2 * .pi * t / period)
}

extension HotkeyOption {
    /// What the big keycap says.
    var keyGlyph: String {
        switch self {
        case .rightOption, .leftOption: return "⌥"
        case .rightCommand, .leftCommand: return "⌘"
        case .fn: return "fn"
        }
    }

    /// The key in words, for small print.
    var keyName: String {
        switch self {
        case .rightOption: return "right option"
        case .leftOption: return "left option"
        case .rightCommand: return "right command"
        case .leftCommand: return "left command"
        case .fn: return "fn"
        }
    }
}

/// notype's pill buttons, turned over for the dark page: light (`solid`, notype's dark button),
/// green (`accent`), outlined (`line`, fills on hover) and dark on the green banner (`onAccent`).
struct NotypeButton: View {
    enum Kind { case solid, accent, line, onAccent }
    let title: String
    var icon: String? = nil
    var kind: Kind = .solid
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if let icon {
                    Image(systemName: icon).font(NotypeFont.sans(15, bold: true))
                }
                Text(title).font(NotypeFont.sans(14.5, bold: true))
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 20)
            .frame(height: 44)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(kind == .line && !hovering ? NotypePaper.ink : .clear, lineWidth: 1))
            .shadow(color: .black.opacity(lifts && hovering ? 0.55 : 0), radius: 15, y: 14)
            .offset(y: lifts && hovering ? -2 : 0)
            .contentShape(Capsule())
        }
        .buttonStyle(NotypePress())
        .onHover { inside in withAnimation(.landing(0.45)) { hovering = inside } }
    }

    private var lifts: Bool { kind != .line }

    private var fill: Color {
        switch kind {
        case .solid: return NotypePaper.ink
        case .accent: return hovering ? .vlAccentHover : .vlAccent
        case .line: return hovering ? NotypePaper.ink : .clear
        case .onAccent: return NotypePaper.page
        }
    }

    private var foreground: Color {
        switch kind {
        case .solid, .accent: return .vlOnAccent
        case .line: return hovering ? .vlOnAccent : NotypePaper.ink
        case .onAccent: return NotypePaper.ink
        }
    }
}

/// notype's `.btn:active { transform: scale(.97) }`.
struct NotypePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.landing(0.3), value: configuration.isPressed)
    }
}

/// notype's underlined link: green, and the underline drops a little on hover.
struct NotypeLink: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(NotypeFont.sans(17, bold: true))
                .foregroundStyle(hovering ? NotypePaper.ink : NotypePaper.accentInk)
                .padding(.bottom, 4)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(hovering ? NotypePaper.ink : NotypePaper.accentInk)
                        .frame(height: 1.5)
                        .offset(y: hovering ? 2.5 : 0)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(.landing(0.35)) { hovering = inside } }
    }
}

/// notype's blueprint guides: thin lines that draw themselves across and down the name and the
/// tagline, plus one slanted stroke through the name.
struct ConstructionLines: View {
    enum Kind { case wordmark, tagline }
    let shown: Bool
    let kind: Kind

    private struct Line { let at: CGFloat; let delay: Double }

    private var horizontals: [Line] {
        kind == .wordmark ? [Line(at: 0.12, delay: 0.1), Line(at: 0.9, delay: 0.2)]
                          : [Line(at: 0, delay: 0.6), Line(at: 1, delay: 0.7)]
    }

    private var verticals: [Line] {
        kind == .wordmark ? [Line(at: 0.07, delay: 0.15), Line(at: 0.3, delay: 0.25),
                             Line(at: 0.62, delay: 0.3), Line(at: 0.94, delay: 0.35)]
                          : [Line(at: 0, delay: 0.65), Line(at: 0.22, delay: 0.7),
                             Line(at: 0.72, delay: 0.75), Line(at: 1, delay: 0.8)]
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack(alignment: .topLeading) {
                ForEach(Array(horizontals.enumerated()), id: \.offset) { _, line in
                    Rectangle().fill(NotypePaper.rule)
                        .frame(width: w, height: 1)
                        .scaleEffect(x: shown ? 1 : 0, y: 1)
                        .opacity(shown ? 0.5 : 0)
                        .position(x: w / 2, y: h * line.at)
                        .animation(.landing(1.2).delay(line.delay), value: shown)
                }
                ForEach(Array(verticals.enumerated()), id: \.offset) { _, line in
                    Rectangle().fill(NotypePaper.rule)
                        .frame(width: 1, height: h)
                        .scaleEffect(x: 1, y: shown ? 1 : 0)
                        .opacity(shown ? 0.5 : 0)
                        .position(x: w * line.at, y: h / 2)
                        .animation(.landing(1.2).delay(line.delay), value: shown)
                }
                if kind == .wordmark {
                    Rectangle().fill(NotypePaper.rule)
                        .frame(width: 1, height: h * 1.3)
                        .scaleEffect(x: 1, y: shown ? 1 : 0, anchor: .top)
                        .rotationEffect(.degrees(-32), anchor: .top)
                        .opacity(shown ? 0.4 : 0)
                        .position(x: w * 0.52, y: h * 0.5)
                        .animation(.landing(1.2).delay(0.5), value: shown)
                }
            }
        }
        .padding(kind == .wordmark ? EdgeInsets(top: -14, leading: -30, bottom: -14, trailing: -30)
                                   : EdgeInsets(top: 0, leading: -6, bottom: 0, trailing: -6))
        .allowsHitTesting(false)
    }
}

/// A horizon, the user's hotkey as a big keycap pressing itself, and eight app tiles that fly out of
/// it into an arc once `live` (hover one for what you might say). Under the landing page's poster,
/// and in the sign-in page's card. Everything scales with `width`, as notype's `cqw` units do.
struct KeyStage: View {
    let width: CGFloat
    let height: CGFloat
    let hotkey: HotkeyOption
    let live: Bool

    var body: some View {
        let cq = width / 100
        let tile = min(76, max(46, 7.2 * cq))
        let keyWidth = min(300, 42 * cq)
        let keyHeight = keyWidth * 0.78
        ZStack(alignment: .topLeading) {
            Horizon()
                .frame(width: width * 1.2, height: height * 1.2)
                .position(x: width / 2, y: height * 0.35 + height * 0.6)
            KeyCap(glyph: hotkey.keyGlyph, width: keyWidth)
                .frame(width: keyWidth, height: keyHeight)
                .position(x: width / 2, y: height - 18 - keyHeight / 2)
            ForEach(Array(KeyTile.all.enumerated()), id: \.offset) { _, item in
                KeyTileButton(item: item, size: tile)
                    .scaleEffect(live ? 1 : 0.2)
                    .rotationEffect(.degrees(live ? item.turn : 0))
                    .opacity(live ? 1 : 0)
                    .position(x: width / 2 + (live ? item.x * cq : 0),
                              y: height * 0.6 - tile / 2 + (live ? item.y * cq * 0.55 : 0))
                    .animation(.landing(1.3).delay(item.delay), value: live)
            }
        }
        .frame(width: width, height: height)
    }
}

/// A wide, low hill behind the key with a dashed arc along its top.
struct Horizon: View {
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Ellipse().fill(NotypePaper.horizon)
                Ellipse()
                    .stroke(Color.white.opacity(0.16), style: StrokeStyle(lineWidth: 1, dash: [4, 5]))
                    .padding(.vertical, geo.size.height * 0.08)
                    .padding(.horizontal, geo.size.width * 0.06)
                    .mask(alignment: .top) {
                        LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: geo.size.height * 0.3)
                    }
            }
        }
    }
}

/// The user's hotkey as a big dotted keycap on a dark ledge, pressing itself on notype's 2.8 s beat.
struct KeyCap: View {
    let glyph: String
    let width: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { timeline in
            let down = reduceMotion ? 0 : Self.press(timeline.date.timeIntervalSinceReferenceDate)
            let height = width * 0.78
            let cap = RoundedRectangle(cornerRadius: width * 0.2, style: .continuous)
            ZStack(alignment: .topLeading) {
                cap.fill(Color.black.opacity(0.55))
                    .blur(radius: 24)
                    .offset(y: 36 - 16 * down)
                cap.fill(NotypePaper.keyLedge).offset(y: 18)
                ZStack(alignment: .topLeading) {
                    cap.fill(NotypePaper.keyCap)
                    DotGrid().clipShape(cap)
                    RoundedRectangle(cornerRadius: width * 0.14, style: .continuous)
                        .fill(NotypePaper.keyFace)
                        .padding(.top, height * 0.09)
                        .padding(.horizontal, width * 0.10)
                        .padding(.bottom, height * 0.16)
                    Text(glyph)
                        .font(NotypeFont.sans(min(64, width * 0.21), bold: true))
                        .tracking(-min(64, width * 0.21) * 0.04)
                        .foregroundStyle(NotypePaper.ink)
                        .offset(x: width * 0.18, y: height * 0.15)
                    Text("hold")
                        .font(NotypeFont.sans(min(15, width * 0.05)))
                        .foregroundStyle(NotypePaper.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(.trailing, width * 0.16)
                        .padding(.bottom, height * 0.24)
                }
                .offset(y: 12 * down)
            }
            .frame(width: width, height: height)
        }
    }

    /// Up for the first 18 % of the beat, down by 26 %, held to 70 %, back up by the end.
    static func press(_ t: Double) -> Double {
        let p = t.truncatingRemainder(dividingBy: 2.8) / 2.8
        if p < 0.18 { return 0 }
        if p < 0.26 { return notypeEase((p - 0.18) / 0.08) }
        if p < 0.70 { return 1 }
        return 1 - notypeEase((p - 0.70) / 0.30)
    }
}

/// The keycap's dot texture.
struct DotGrid: View {
    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 6
            var dots = Path()
            var y: CGFloat = step / 2
            while y < size.height {
                var x: CGFloat = step / 2
                while x < size.width {
                    dots.addEllipse(in: CGRect(x: x - 1.1, y: y - 1.1, width: 2.2, height: 2.2))
                    x += step
                }
                y += step
            }
            context.fill(dots, with: .color(.white.opacity(0.13)))
        }
    }
}

/// One of the app tiles around the key: where it lands (in hundredths of the stage's width, as
/// notype's `cqw`), its tilt, and what you might say into that app.
struct KeyTile {
    enum Tone { case green, stone, graphite }
    let icon: String
    let tip: String
    let tone: Tone
    let x: CGFloat
    let y: CGFloat
    let turn: Double
    let delay: Double

    static let all: [KeyTile] = [
        KeyTile(icon: "text.bubble.fill", tip: "“Reply to Riya…”", tone: .green, x: -34, y: -2, turn: -14, delay: 0.05),
        KeyTile(icon: "envelope.fill", tip: "“Email the client…”", tone: .green, x: -25, y: -11, turn: -8, delay: 0.12),
        KeyTile(icon: "calendar", tip: "“Notes for the 10 am call”", tone: .stone, x: -15, y: -17, turn: -6, delay: 0.19),
        KeyTile(icon: "terminal.fill", tip: "“Prompt Claude in Cursor”", tone: .graphite, x: -5, y: -20, turn: -3, delay: 0.26),
        KeyTile(icon: "doc.text.fill", tip: "“Write up the meeting”", tone: .stone, x: 5, y: -20, turn: 3, delay: 0.33),
        KeyTile(icon: "checklist", tip: "“Action items, please”", tone: .green, x: 15, y: -17, turn: 6, delay: 0.40),
        KeyTile(icon: "globe", tip: "“Hinglish → English”", tone: .green, x: 25, y: -11, turn: 8, delay: 0.47),
        KeyTile(icon: "sparkles", tip: "“Fix my grammar”", tone: .graphite, x: 34, y: -2, turn: 14, delay: 0.54),
    ]

    var fill: Color {
        switch tone {
        case .green: return .vlAccent
        case .stone: return NotypePaper.stone
        case .graphite: return NotypePaper.graphite
        }
    }

    var glyph: Color { tone == .graphite ? NotypePaper.ink : .vlOnAccent }
}

struct KeyTileButton: View {
    let item: KeyTile
    let size: CGFloat
    @State private var hovering = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(item.fill)
                .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .strokeBorder(Color.white.opacity(item.tone == .graphite ? 0.1 : 0), lineWidth: 1))
            Image(systemName: item.icon)
                .font(NotypeFont.sans(size * 0.4, bold: true))
                .foregroundStyle(item.glyph)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.5), radius: 8, y: 8)
        .scaleEffect(hovering ? 1.12 : 1)
        .rotationEffect(.degrees(hovering ? -4 : 0))
        .offset(y: hovering ? -6 : 0)
        .overlay(alignment: .top) {
            Text(item.tip)
                .font(NotypeFont.sans(12.5))
                .foregroundStyle(Color.vlOnAccent)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 10).fill(NotypePaper.ink))
                .fixedSize()
                .offset(y: hovering ? -42 : -36)
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(.landing(0.5)) { hovering = inside } }
        .zIndex(hovering ? 2 : 0)
    }
}
