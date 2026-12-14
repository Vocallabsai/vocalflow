import AppKit
import SwiftUI

/// The first step of `OnboardingFlow` while signed out: a scrolling landing page — header,
/// hero, a wall of app cards, cream feature panels, languages, a final call to action and a
/// footer. It draws no background of its own; the flow's pixel hive (lit by the mouse) shows
/// through. "Get started" moves on to sign-in.
struct LandingView: View {
    @ObservedObject var appState: AppState
    let onStart: () -> Void

    enum Anchor: String, CaseIterable {
        case how = "How it works", dictionary = "Dictionary", meetings = "Meetings", languages = "Languages"
    }

    static let headerHeight: CGFloat = 74
    static let contentWidth: CGFloat = 1100
    /// How far the page is scrolled, for the bee. A plain object the bee reads on every frame, so
    /// scrolling doesn't re-render the page.
    @State private var scroll = LandingScroll()

    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        LandingHero(hotkey: hotkey, minHeight: geo.size.height - Self.headerHeight,
                                    onStart: onStart, onScrollHint: { jump(proxy, .how) })
                            .id("top")
                        ShowcaseSection(hotkey: hotkey, viewport: geo.size.height).id(Anchor.how)
                        DictionarySection(viewport: geo.size.height).id(Anchor.dictionary)
                        MeetingsSection(viewport: geo.size.height).id(Anchor.meetings)
                        LanguagesSection(viewport: geo.size.height).id(Anchor.languages)
                        ReadySection(viewport: geo.size.height, onStart: onStart, onJump: { jump(proxy, $0) })
                        LandingFooter(onTop: { top(proxy) })
                    }
                    .padding(.top, Self.headerHeight)
                    .background(GeometryReader { content in
                        let top = content.frame(in: .named(LandingReveal.space)).minY
                        Color.clear
                            .onAppear { scroll.offset = max(0, -top) }
                            .onChange(of: top) { scroll.offset = max(0, -$0) }
                    })
                }
                .coordinateSpace(name: LandingReveal.space)
                .scrollIndicators(.never)
                .overlay(alignment: .top) {
                    LandingHeader(onJump: { jump(proxy, $0) }, onTop: { top(proxy) })
                }
                .overlay(alignment: .trailing) {
                    // The bee flies in the margin beside the page (a narrow strip at least).
                    LandingBee(hotkey: hotkey, scroll: scroll, onStart: onStart)
                        .frame(width: min(340, max(170, (geo.size.width - Self.contentWidth) / 2 + 40)))
                }
            }
        }
    }

    private var hotkey: String { appState.selectedHotkey.displayName }

    private func jump(_ proxy: ScrollViewProxy, _ anchor: Anchor) {
        withAnimation(.easeInOut(duration: 0.6)) { proxy.scrollTo(anchor, anchor: .top) }
    }

    private func top(_ proxy: ScrollViewProxy) {
        withAnimation(.easeInOut(duration: 0.6)) { proxy.scrollTo("top", anchor: .top) }
    }
}

/// Light "paper" colours for the cream panels and the app cards.
private enum Paper {
    static let bg = Color(hex: 0xF7F1E3)
    static let card = Color(hex: 0xFFFBF3)
    static let ink = Color(hex: 0x1B160C)
    static let inkSoft = Color(hex: 0x6E624C)
    static let line = Color(hex: 0xE7DDC8)
    static let honeyInk = Color(hex: 0xB37400)
}

// MARK: - Header

private struct LandingHeader: View {
    let onJump: (LandingView.Anchor) -> Void
    let onTop: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onTop) {
                HStack(spacing: 9) {
                    BeeMark(size: 26)
                    Text("Zibi").font(.system(size: 22, weight: .regular, design: .serif))
                        .foregroundStyle(Color.vlTextPrimary)
                }
            }
            .buttonStyle(.plain)
            Spacer()
            ForEach(LandingView.Anchor.allCases, id: \.self) { anchor in
                NavLink(title: anchor.rawValue) { onJump(anchor) }
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 28) // clear of the traffic lights
        .frame(height: LandingView.headerHeight)
        .background(Color.vlWindowBg.opacity(0.88))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.vlCardBorder).frame(height: 1) }
    }
}

private struct NavLink: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? Color.vlTextPrimary : Color.vlTextSecondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(Capsule().fill(hovering ? Color.vlAccent.opacity(0.12) : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
    }
}

// MARK: - Hero

private struct LandingHero: View {
    let hotkey: String
    let minHeight: CGFloat
    let onStart: () -> Void
    let onScrollHint: () -> Void
    @State private var appeared = false

    var body: some View {
        let scale = min(1, max(0.7, (minHeight - 100) / 600))
        VStack(spacing: 24 * scale) {
            Spacer(minLength: 16)
            // A big two-line headline with tight leading; it shrinks to fit a narrow window. The bee
            // sits in the window's corner instead (`LandingBee`).
            VStack(spacing: -16 * scale) {
                Text("Think out loud.").foregroundStyle(Color.vlTextPrimary).rise(appeared, 0.08)
                Text("Zibi does the typing.").foregroundStyle(Color.vlAccent).rise(appeared, 0.16)
            }
            .font(.system(size: 104 * scale, weight: .regular, design: .serif))
            .multilineTextAlignment(.center)
            .lineLimit(1)
            .minimumScaleFactor(0.4)

            GetStartedButton(action: onStart)
                .keyboardShortcut(.defaultAction)
                .padding(.top, 4)
                .rise(appeared, 0.32)

            HStack(spacing: 9) {
                Pill(icon: "mic.fill", text: "Dictate in any app")
                Pill(icon: "doc.text", text: "AI meeting notes")
                Pill(icon: "globe", text: "Multilingual")
            }
            .rise(appeared, 0.40)

            Spacer(minLength: 16)
            ScrollHint(action: onScrollHint).rise(appeared, 0.6).padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: minHeight)
        .padding(.horizontal, 32)
        .onAppear { appeared = true }
    }
}

/// How far the landing page is scrolled.
private final class LandingScroll {
    var offset: CGFloat = 0
}

/// The landing page's pixel bee (`PixelBee`, flying `BeeFlightPath`). At the top of the page it
/// sits on its flower in the bottom-right corner next to a speech bubble; clicking either starts,
/// like "Get started". Scroll and it takes off and flies with the page, wings flapping, facing the
/// way it flies and leaving a short dotted trail; back at the top it lands on the flower again.
/// Reduce Motion keeps it on the flower.
private struct LandingBee: View {
    let hotkey: String
    let scroll: LandingScroll
    let onStart: () -> Void
    @State private var flight = BeeFlight()
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { timeline in
                let pose = flight.pose(at: timeline.date.timeIntervalSinceReferenceDate,
                                       offset: reduceMotion ? 0 : scroll.offset,
                                       path: BeeFlightPath(column: geo.size),
                                       hovering: hovering, still: reduceMotion)
                Canvas { context, _ in pose.draw(&context) }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .overlay(alignment: .bottomTrailing) {
                        startTargets
                            .opacity(pose.bubble)
                            .allowsHitTesting(pose.bubble > 0.5)
                    }
            }
        }
    }

    /// The bubble and the resting bee (with its flower): both start, like "Get started".
    private var startTargets: some View {
        let bee = BeeFlightPath.beeSize
        return HStack(alignment: .bottom, spacing: 2) {
            Button(action: onStart) {
                BeeBubble(symbol: symbol, lit: hovering)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 50)
            .accessibilityLabel("Get started with Zibi")
            Button(action: onStart) {
                Color.clear
                    .frame(width: bee.width, height: bee.height + BeeFlightPath.flowerSize.height - 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
        .padding(.trailing, BeeFlightPath.flowerInset + BeeFlightPath.flowerSize.width / 2 + 2 * BeeFlightPath.cell
                 - bee.width / 2)
        .onHover { h in hovering = h }
    }

    /// "Right Option (⌥)" → "⌥"; a name without a symbol is used as it is.
    private var symbol: String {
        guard let open = hotkey.firstIndex(of: "("), let close = hotkey.lastIndex(of: ")"), open < close else { return hotkey }
        return String(hotkey[hotkey.index(after: open)..<close])
    }
}

/// The bee's speech bubble: dark, with a stepped pixel outline and a tail towards the bee.
private struct BeeBubble: View {
    let symbol: String
    let lit: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text("Hold")
                Text(symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.vlAccent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(PixelBox().fill(Color.vlControlBg))
                    .overlay(PixelBox().stroke(Color.vlAccent.opacity(0.6), lineWidth: 1))
                Text("and talk")
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.vlTextPrimary)
            Text("Click me to get started")
                .font(.system(size: 11))
                .foregroundStyle(Color.vlTextSecondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .padding(.trailing, PixelBox.tail)
        .background(PixelBox(withTail: true).fill(Color.vlCardBg))
        .overlay(PixelBox(withTail: true).stroke(lit ? Color.vlAccent : Color.vlControlBorder, lineWidth: 2))
        .fixedSize()
        .animation(.easeOut(duration: 0.2), value: lit)
    }
}

/// A box with stepped pixel corners and, optionally, a stepped tail on the right near the bottom.
private struct PixelBox: Shape {
    var withTail = false
    static let tail: CGFloat = 9
    private static let step: CGFloat = 3

    func path(in rect: CGRect) -> Path {
        let s = Self.step
        let right = withTail ? rect.maxX - Self.tail : rect.maxX
        let (left, top, bottom) = (rect.minX, rect.minY, rect.maxY)
        var p = Path()
        p.move(to: CGPoint(x: left + s, y: top))
        p.addLine(to: CGPoint(x: right - s, y: top))
        p.addLine(to: CGPoint(x: right - s, y: top + s))
        p.addLine(to: CGPoint(x: right, y: top + s))
        if withTail {
            // ▶ in three steps, pointing at the bee.
            let y = bottom - 24
            p.addLine(to: CGPoint(x: right, y: y))
            p.addLine(to: CGPoint(x: right + s, y: y))
            p.addLine(to: CGPoint(x: right + s, y: y + s))
            p.addLine(to: CGPoint(x: right + 2 * s, y: y + s))
            p.addLine(to: CGPoint(x: right + 2 * s, y: y + 2 * s))
            p.addLine(to: CGPoint(x: right + 3 * s, y: y + 2 * s))
            p.addLine(to: CGPoint(x: right + 3 * s, y: y + 3 * s))
            p.addLine(to: CGPoint(x: right + 2 * s, y: y + 3 * s))
            p.addLine(to: CGPoint(x: right + 2 * s, y: y + 4 * s))
            p.addLine(to: CGPoint(x: right + s, y: y + 4 * s))
            p.addLine(to: CGPoint(x: right + s, y: y + 5 * s))
            p.addLine(to: CGPoint(x: right, y: y + 5 * s))
        }
        p.addLine(to: CGPoint(x: right, y: bottom - s))
        p.addLine(to: CGPoint(x: right - s, y: bottom - s))
        p.addLine(to: CGPoint(x: right - s, y: bottom))
        p.addLine(to: CGPoint(x: left + s, y: bottom))
        p.addLine(to: CGPoint(x: left + s, y: bottom - s))
        p.addLine(to: CGPoint(x: left, y: bottom - s))
        p.addLine(to: CGPoint(x: left, y: top + s))
        p.addLine(to: CGPoint(x: left + s, y: top + s))
        p.closeSubpath()
        return p
    }
}

private struct ScrollHint: View {
    let action: () -> Void
    @State private var bob = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Text("Scroll to explore").font(.system(size: 12))
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).offset(y: bob ? 4 : 0)
            }
            .foregroundStyle(Color.vlTextSecondary)
        }
        .buttonStyle(.plain)
        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { bob = true } }
    }
}

// MARK: - Showcase: app cards around a headline

private struct ShowcaseSection: View {
    let hotkey: String
    let viewport: CGFloat
    /// The section's top edge in the scroll view, for the cards' scroll-linked motion.
    @State private var top: CGFloat = .infinity
    private static let height: CGFloat = 860

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let cardWidth = min(300, max(220, w * 0.24))
            ZStack {
                VStack(spacing: 14) {
                    VStack(spacing: 0) {
                        Text("Every app.").reveal(viewport)
                        Text("Every word.").reveal(viewport, delay: 0.12)
                    }
                    .font(.system(size: 50, weight: .regular, design: .serif))
                    .foregroundStyle(Color.vlTextPrimary)
                    Text("Hold \(hotkey) and talk in any app on your Mac. Zibi tidies it up as it types.")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.vlTextSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                        .reveal(viewport, delay: 0.24)
                }
                .position(x: w * 0.5, y: h * 0.5)

                ShowcaseCards(size: geo.size, cardWidth: cardWidth, progress: progress)
            }
        }
        .frame(height: Self.height)
        .frame(maxWidth: LandingView.contentWidth + 120)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .trackTop($top)
    }

    /// 0 while the section's top is still below the window, ½ when the section is centred, 1 once
    /// it has scrolled away at the top.
    private var progress: CGFloat {
        guard top.isFinite else { return 0 }
        return min(1, max(0, (viewport - top) / (viewport + Self.height + 60)))
    }
}

/// The cards. Scrolling in, they gather round the headline from further out (and turned a little
/// more), then drift at different speeds as the page moves, as if they floated at different
/// depths. Zibi "dictates" into one card at a time: the spoken words come in under it with a live
/// waveform, then its text types itself out. Each card also bobs gently on its own rhythm.
private struct ShowcaseCards: View {
    let size: CGSize
    let cardWidth: CGFloat
    /// `ShowcaseSection.progress`.
    let progress: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The order Zibi dictates into the cards, and how long each card's turn lasts.
    private static let order = [2, 0, 4, 1, 6, 3, 5]
    private static let turn = 3.4
    /// How far each card drifts with the scroll (nearer cards drift more).
    private static let depth: [CGFloat] = [0.6, 0.3, 0.8, 0.5, 0.9, 0.4, 0.7]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 30)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let turns = Int(t / Self.turn)
            let live = Self.order[turns % Self.order.count]
            let into = t - Double(turns) * Self.turn
            ZStack {
                ForEach(0..<ShowcaseCard.all.count, id: \.self) { i in
                    card(i, time: t, live: i == live ? into : nil)
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }

    private func card(_ i: Int, time t: Double, live: Double?) -> some View {
        let card = ShowcaseCard.all[i]
        let enter: CGFloat = reduceMotion ? 1 : min(1, max(0, (progress - 0.04) / 0.34))
        let gathered: CGFloat = 1 - pow(1 - enter, 3)
        let spread: CGFloat = (1 - gathered) * 0.5
        let drift: CGFloat = reduceMotion ? 0 : (0.5 - progress) * Self.depth[i] * 150
        let bob: CGFloat = reduceMotion ? 0 : CGFloat(6 * sin(t * (0.9 + 0.13 * Double(i % 4)) + Double(i) * 1.3))
        let x: CGFloat = size.width * card.x
        let y: CGFloat = size.height * card.y
        let turn: Double = Double(1 - gathered) * card.tilt * 4
        return FloatingCard(card: card, width: cardWidth, float: bob, live: live, time: t)
            .rotationEffect(.degrees(turn))
            .opacity(Double(gathered))
            .position(x: x + (x - size.width / 2) * spread, y: y + (y - size.height / 2) * spread + drift)
    }
}

/// One example: an app, what was said, what Zibi typed.
private struct ShowcaseCard {
    enum Body {
        case text(String)
        case bubble(String)
        case checklist([String])
        case code(String)
        case bullets(String, [String])
    }

    let app: String
    let context: String
    let icon: String
    let tint: Color
    let spoken: String
    let body: Body
    var badge: String? = nil
    var dark = false
    let x: CGFloat
    let y: CGFloat
    let tilt: Double

    static let all: [ShowcaseCard] = [
        .init(app: "Slack", context: "#design", icon: "number", tint: Color(hex: 0x4A154B),
              spoken: "pushed the new onboarding screens uh riya can you review before friday",
              body: .text("Pushed the new onboarding screens. @Riya, can you review them before Friday?"),
              x: 0.19, y: 0.16, tilt: -3),
        .init(app: "Notes", context: "To-do", icon: "note.text", tint: Color(hex: 0xE8B100),
              spoken: "book cab for the airport pay the electricity bill and call mom",
              body: .checklist(["Book cab for the airport", "Pay the electricity bill", "Call Mom"]),
              x: 0.48, y: 0.12, tilt: 2),
        .init(app: "WhatsApp", context: "College gang", icon: "message.fill", tint: Color(hex: 0x25D366),
              spoken: "bhai kal aath baje pakka i'll bring the speaker",
              body: .bubble("Bhai, kal 8 baje pakka? I'll bring the speaker."), badge: "Hinglish",
              x: 0.80, y: 0.17, tilt: 3),
        .init(app: "Editor", context: "auth.ts", icon: "chevron.left.forwardslash.chevron.right", tint: Color(hex: 0x2B2A33),
              spoken: "add a retry with back off to fetch profile and log the status code",
              body: .code("Add a retry with backoff to fetchProfile and log the status code."), dark: true,
              x: 0.15, y: 0.52, tilt: 2),
        .init(app: "Mail", context: "Draft", icon: "envelope.fill", tint: Color(hex: 0x1E88E5),
              spoken: "hi arjun the proposal is attached could you share feedback by monday thanks neha",
              body: .text("Hi Arjun,\n\nThe proposal is attached. Could you share feedback by Monday?\n\nThanks,\nNeha"),
              x: 0.85, y: 0.53, tilt: -2),
        .init(app: "Messages", context: "Ma", icon: "bubble.left.fill", tint: Color(hex: 0x34C759),
              spoken: "main das minute mein pahunch raha hoon",
              body: .bubble("I'll be there in ten minutes."), badge: "Translated",
              x: 0.30, y: 0.86, tilt: -2),
        .init(app: "Notes", context: "Standup", icon: "note.text", tint: Color(hex: 0xE8B100),
              spoken: "quick update design is done backend is waiting on auth should ship tomorrow",
              body: .bullets("Quick update:", ["Design is done", "Backend is waiting on auth", "Should ship tomorrow"]),
              x: 0.70, y: 0.86, tilt: 2),
    ]
}

private struct FloatingCard: View {
    let card: ShowcaseCard
    let width: CGFloat
    /// Vertical bob from the section's timeline.
    let float: CGFloat
    /// Seconds into this card's turn while Zibi dictates into it; nil otherwise.
    let live: Double?
    /// The section's timeline, for the live waveform.
    let time: Double
    @State private var hovering = false

    private var ink: Color { card.dark ? Color.vlTextPrimary : Paper.ink }
    private var inkSoft: Color { card.dark ? Color.vlTextSecondary : Paper.inkSoft }
    private var line: Color { card.dark ? Color(hex: 0x37322A) : Paper.line }

    // A turn: 1.1 s of listening (the spoken words come in), 0.9 s of typing, then a pause.
    private var listening: Bool { live.map { $0 < 1.1 } ?? false }
    private var heard: Double { live.map { min(1, $0 / 1.0) } ?? 1 }
    private var typed: Double { live.map { min(1, max(0, ($0 - 1.1) / 0.9)) } ?? 1 }
    private var lit: Bool { hovering || (live.map { $0 < 2.6 } ?? false) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(line).frame(height: 1)
            content
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle().fill(line).frame(height: 1)
            HStack(spacing: 6) {
                if listening {
                    LiveBars(time: time)
                } else {
                    Image(systemName: "waveform").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.vlAccent)
                }
                Text("“\(typedPart(card.spoken, heard))”")
                    .font(.system(size: 11))
                    .foregroundStyle(inkSoft)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(height: 13)
            .padding(.horizontal, 13).padding(.vertical, 8)
        }
        .frame(width: width)
        .background(card.dark ? Color(hex: 0x1D1A14) : Paper.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(lit ? Color.vlAccent.opacity(0.75) : line, lineWidth: lit ? 1.5 : 1))
        .shadow(color: .black.opacity(lit ? 0.5 : 0.35), radius: lit ? 26 : 16, y: 8)
        .rotationEffect(.degrees(hovering ? 0 : card.tilt))
        .scaleEffect(hovering ? 1.04 : lit ? 1.02 : 1)
        .offset(y: hovering ? -4 : float)
        .zIndex(hovering ? 1 : 0)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: lit)
        .onHover { h in withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { hovering = h } }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: card.icon)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(card.tint, in: RoundedRectangle(cornerRadius: 5))
            Text(card.app).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(ink)
            Text("·").foregroundStyle(inkSoft)
            Text(card.context).font(.system(size: 12)).foregroundStyle(inkSoft).lineLimit(1)
            Spacer(minLength: 4)
            if let badge = card.badge {
                Text(badge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Paper.honeyInk)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(Color.vlAccent.opacity(0.22)))
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
    }

    @ViewBuilder private var content: some View {
        switch card.body {
        case .text(let text):
            typing(text, size: 13.5)
        case .bubble(let text):
            ZStack(alignment: .topLeading) {
                Text(text).opacity(0)
                Text(typedPart(text, typed))
            }
            .font(.system(size: 13.5))
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color(hex: 0x2F80ED), in: RoundedRectangle(cornerRadius: 14))
            .scaleEffect(typed > 0 ? 1 : 0.6, anchor: .bottomTrailing)
            .opacity(typed > 0 ? 1 : 0)
            .animation(.spring(response: 0.35, dampingFraction: 0.65), value: typed > 0)
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .checklist(let items):
            VStack(alignment: .leading, spacing: 7) {
                ForEach(items.indices, id: \.self) { i in
                    HStack(spacing: 8) {
                        Circle().stroke(inkSoft, lineWidth: 1.2).frame(width: 13, height: 13)
                        Text(items[i]).font(.system(size: 13.5)).foregroundStyle(ink)
                    }
                    .opacity(appeared(i, of: items.count) ? 1 : 0)
                    .offset(x: appeared(i, of: items.count) ? 0 : -8)
                    .animation(.easeOut(duration: 0.25), value: appeared(i, of: items.count))
                }
            }
        case .code(let text):
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .trailing, spacing: 3) {
                    ForEach(["41", "42", "43"], id: \.self) { Text($0) }
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(inkSoft.opacity(0.7))
                typing(text, size: 13)
            }
        case .bullets(let title, let items):
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(ink)
                    .opacity(typed > 0 ? 1 : 0)
                ForEach(items.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").foregroundStyle(ink)
                        Text(items[i]).font(.system(size: 13.5)).foregroundStyle(ink)
                    }
                    .opacity(appeared(i, of: items.count) ? 1 : 0)
                    .offset(x: appeared(i, of: items.count) ? 0 : -8)
                    .animation(.easeOut(duration: 0.25), value: appeared(i, of: items.count))
                }
            }
        }
    }

    /// Text typing itself out, with a caret. The whole text, invisible, keeps the card's size.
    private func typing(_ text: String, size: CGFloat) -> some View {
        let caret: Text = live != nil && typed < 1 ? Text("▍").foregroundColor(Color.vlAccent) : Text("")
        return ZStack(alignment: .topLeading) {
            Text(text).opacity(0)
            Text(typedPart(text, typed)) + caret
        }
        .font(.system(size: size))
        .foregroundStyle(ink)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func typedPart(_ text: String, _ fraction: Double) -> String {
        fraction >= 1 ? text : String(text.prefix(Int(Double(text.count) * fraction)))
    }

    /// Lists come in item by item as the typing goes.
    private func appeared(_ i: Int, of count: Int) -> Bool {
        typed >= Double(i + 1) / Double(count + 1)
    }
}

/// A small live waveform: Zibi is listening.
private struct LiveBars: View {
    let time: Double

    var body: some View {
        HStack(alignment: .center, spacing: 1.5) {
            ForEach(0..<4, id: \.self) { i in
                Capsule()
                    .fill(Color.vlAccent)
                    .frame(width: 2, height: CGFloat(3 + 7 * abs(sin(time * 9 + Double(i) * 1.3))))
            }
        }
        .frame(width: 13, height: 11)
    }
}

// MARK: - Cream panels

/// A light panel inset in the dark page. As it scrolls up into view it opens out to its full width
/// (it starts a little narrower and rounder), and its content gets how far along that is (0...1)
/// to move with it.
private struct PaperPanel<Content: View>: View {
    let viewport: CGFloat
    @ViewBuilder let content: (CGFloat) -> Content
    @State private var top: CGFloat = .infinity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let open = opened
        content(open)
            .padding(.horizontal, 56)
            .padding(.vertical, 80)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 28 + 12 * (1 - open))
                    .fill(Paper.bg)
                    .padding(.horizontal, 24 * (1 - open))
                    .padding(.vertical, 10 * (1 - open))
            )
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .trackTop($top)
    }

    /// 0 while the panel's top is below the window, 1 once it's 60% of the way up.
    private var opened: CGFloat {
        if reduceMotion { return 1 }
        guard top.isFinite else { return 0 }
        let progress: CGFloat = min(1, max(0, (viewport - top) / (viewport * 0.6)))
        return 1 - pow(1 - progress, 3)
    }
}

/// Eyebrow, serif title and text, coming in one after another (the title line by line).
private struct PaperHeading: View {
    let eyebrow: String
    let title: String
    let text: String
    let viewport: CGFloat
    var delay: Double = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(eyebrow.uppercased())
                .font(.system(size: 11, weight: .semibold)).tracking(1.6)
                .foregroundStyle(Paper.honeyInk)
                .reveal(viewport, delay: delay)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(title.components(separatedBy: "\n").enumerated()), id: \.offset) { i, line in
                    Text(line).reveal(viewport, delay: delay + 0.08 + 0.1 * Double(i))
                }
            }
            .font(.system(size: 40, weight: .regular, design: .serif))
            .foregroundStyle(Paper.ink)
            .fixedSize(horizontal: false, vertical: true)
            Text(text)
                .font(.system(size: 16))
                .foregroundStyle(Paper.inkSoft)
                .frame(maxWidth: 420, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .reveal(viewport, delay: delay + 0.3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A light mock window with traffic lights and a title.
private struct PaperWindow<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                ForEach([Color(hex: 0xFF5F57), Color(hex: 0xFEBC2E), Color(hex: 0x28C840)], id: \.self) {
                    Circle().fill($0).frame(width: 11, height: 11)
                }
                Spacer()
                VStack(spacing: 1) {
                    Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Paper.ink)
                    Text(subtitle).font(.system(size: 10.5)).foregroundStyle(Paper.inkSoft)
                }
                Spacer()
                Color.clear.frame(width: 47, height: 1)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .overlay(alignment: .bottom) { Rectangle().fill(Paper.line).frame(height: 1) }
            content.padding(22)
        }
        .background(Paper.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Paper.line, lineWidth: 1))
        .shadow(color: Color(hex: 0x6E5A2E).opacity(0.18), radius: 24, y: 10)
    }
}

private struct DictionarySection: View {
    let viewport: CGFloat

    var body: some View {
        PaperPanel(viewport: viewport) { open in
            HStack(alignment: .center, spacing: 56) {
                PaperWindow(title: "Notes", subtitle: "Weekly plan") {
                    DictionaryDemo()
                }
                .frame(maxWidth: 480)
                .rotationEffect(.degrees(-2 * Double(1 - open)))
                .offset(x: -30 * (1 - open))
                .reveal(viewport)

                PaperHeading(eyebrow: "Your dictionary",
                             title: "Your words,\nspelled your way.",
                             text: "Names, places, team jargon. Correct a word right after Zibi types it, and the new spelling goes into your dictionary.",
                             viewport: viewport, delay: 0.1)
                    .offset(x: 20 * (1 - open))
            }
            .frame(maxWidth: LandingView.contentWidth)
        }
    }
}

/// "Kunal" gets corrected to "Kunaal", the spelling is saved, and it joins the dictionary — on a loop.
private struct DictionaryDemo: View {
    private let period = 7.0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 20)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
            let struck = t > 1.1
            let fixed = struck ? min(6, max(0, Int((t - 1.4) * 9))) : 0
            let saved = t > 2.5
            let added = t > 3.0
            let name: Text = struck ? Text("Kunal").strikethrough(color: Paper.inkSoft).foregroundColor(Paper.inkSoft) : Text("Kunal")
            let fix: Text = fixed > 0 ? Text(" " + String("Kunaal".prefix(fixed))).bold().underline(color: Color.vlAccent) : Text("")
            let caret: Text = struck && fixed < 6 ? Text("▍").foregroundColor(Color.vlAccent) : Text("")
            VStack(alignment: .leading, spacing: 16) {
                (Text("Lunch with ") + name + fix + caret + Text(" at Toit on Friday."))
                    .font(.system(size: 16))
                    .foregroundStyle(Paper.ink)
                    .frame(height: 22, alignment: .leading)
                HStack(spacing: 8) {
                    BeeMark(size: 18)
                    Text("Saved to your dictionary").font(.system(size: 12, weight: .semibold)).foregroundStyle(Paper.ink)
                    Text("Kunaal").font(.system(size: 12)).foregroundStyle(Paper.inkSoft)
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color(hex: 0x2E9E5B))
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(Color.white))
                .overlay(Capsule().stroke(Paper.line, lineWidth: 1))
                .opacity(saved ? 1 : 0)
                .scaleEffect(saved ? 1 : 0.85, anchor: .leading)
                .animation(.spring(response: 0.4, dampingFraction: 0.7), value: saved)

                HStack(spacing: 10) {
                    Rectangle().fill(Paper.line).frame(height: 1)
                    Text("YOUR DICTIONARY").font(.system(size: 10, weight: .semibold)).tracking(1.4)
                        .foregroundStyle(Paper.inkSoft).fixedSize()
                    Rectangle().fill(Paper.line).frame(height: 1)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        word("Kunaal", new: true)
                            .opacity(added ? 1 : 0)
                            .scaleEffect(added ? 1 : 0.5)
                            .animation(.spring(response: 0.45, dampingFraction: 0.55), value: added)
                        word("Zomato"); word("OKRs")
                    }
                    HStack(spacing: 8) { word("Bengaluru"); word("Riya Sharma"); word("Q3 roadmap") }
                }
            }
        }
    }

    private func word(_ text: String, new: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 12.5, weight: new ? .semibold : .regular))
            .foregroundStyle(new ? Paper.honeyInk : Paper.ink)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(new ? Color.vlAccent.opacity(0.22) : Color.white))
            .overlay(Capsule().stroke(new ? Color.vlAccent.opacity(0.6) : Paper.line, lineWidth: 1))
    }
}

private struct MeetingsSection: View {
    let viewport: CGFloat

    var body: some View {
        PaperPanel(viewport: viewport) { open in
            HStack(alignment: .center, spacing: 56) {
                VStack(alignment: .leading, spacing: 22) {
                    PaperHeading(eyebrow: "Meetings",
                                 title: "Meetings that\nwrite themselves.",
                                 text: "Start a meeting and keep talking. Zibi listens to both sides and writes the notes when you're done.",
                                 viewport: viewport)
                    VStack(alignment: .leading, spacing: 10) {
                        check("Works with Zoom, Google Meet and Teams").reveal(viewport, delay: 0.42)
                        check("A reminder from your calendar before each call").reveal(viewport, delay: 0.5)
                        check("Ask your notes anything, later").reveal(viewport, delay: 0.58)
                    }
                }
                .offset(x: -20 * (1 - open))

                PaperWindow(title: "Weekly sync", subtitle: "24 min") {
                    MeetingDemo()
                }
                .frame(maxWidth: 480)
                .rotationEffect(.degrees(2 * Double(1 - open)))
                .offset(x: 30 * (1 - open))
                .reveal(viewport, delay: 0.1)
            }
            .frame(maxWidth: LandingView.contentWidth)
        }
    }

    private func check(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color.vlOnAccent)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.vlAccent))
            Text(text).font(.system(size: 14.5)).foregroundStyle(Paper.ink)
        }
    }
}

/// Lines of a call appear one by one while recording, then the notes write themselves — on a loop.
private struct MeetingDemo: View {
    private let period = 9.0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 20)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            let t = time.truncatingRemainder(dividingBy: period)
            let lines = t > 2.4 ? 3 : t > 1.4 ? 2 : t > 0.4 ? 1 : 0
            let done = t > 3.4
            let bullets = t > 5.0 ? 3 : t > 4.5 ? 2 : t > 4.0 ? 1 : 0
            let pulse = 0.35 + 0.65 * abs(sin(time * 2.2))
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    if done {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(hex: 0x2E9E5B))
                        Text("Notes ready").foregroundStyle(Paper.ink)
                    } else {
                        Circle().fill(Color(hex: 0xE5484D)).frame(width: 8, height: 8).opacity(pulse)
                        Text("Recording").foregroundStyle(Paper.ink)
                        LiveBars(time: time)
                    }
                }
                .font(.system(size: 11.5, weight: .semibold))
                .padding(.bottom, 2)
                ForEach(0..<3, id: \.self) { i in
                    let (speaker, text, me) = [("Me", "Can we move the launch to Friday?", true),
                                               ("Them", "Friday works. Priya will finish the pricing page.", false),
                                               ("Me", "Great, let's check in Monday at ten.", true)][i]
                    line(speaker, text, me: me)
                        .opacity(i < lines ? 1 : 0)
                        .offset(y: i < lines ? 0 : 8)
                        .animation(.easeOut(duration: 0.35), value: lines)
                }
                HStack(spacing: 10) {
                    Rectangle().fill(Paper.line).frame(height: 1)
                    Text("ZIBI NOTES").font(.system(size: 10, weight: .semibold)).tracking(1.4)
                        .foregroundStyle(Paper.honeyInk).fixedSize()
                    Rectangle().fill(Paper.line).frame(height: 1)
                }
                .padding(.vertical, 4)
                .opacity(done ? 1 : 0.35)
                .animation(.easeOut(duration: 0.3), value: done)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(0..<3, id: \.self) { i in
                        bullet(["Launch moves to Friday", "Priya owns the pricing page", "Next check-in: Monday, 10 am"][i])
                            .opacity(i < bullets ? 1 : 0)
                            .offset(x: i < bullets ? 0 : -8)
                            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: bullets)
                    }
                }
            }
        }
    }

    private func line(_ speaker: String, _ text: String, me: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(speaker)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(me ? Color.vlOnAccent : Paper.ink)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(me ? Color.vlAccent : Paper.line))
                .frame(width: 48, alignment: .leading)
            Text(text).font(.system(size: 13.5)).foregroundStyle(Paper.ink)
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("•").foregroundStyle(Paper.honeyInk)
            Text(text).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Paper.ink)
        }
    }
}

// MARK: - Languages

/// Languages as type rather than chips. Left: the headline and Zibi's three ways with language,
/// the one in the current example marked. Right: the example, said and then typed. Below: every
/// language in its own script, then the mixes, with the example's one lit up. Examples take turns.
private struct LanguagesSection: View {
    let viewport: CGFloat

    /// The languages Settings offers for translation, each written in its own script.
    private static let names = ["English", "हिन्दी", "Español", "Français", "Deutsch", "Português", "日本語", "한국어",
                                "العربية", "বাংলা", "தமிழ்", "తెలుగు", "ಕನ್ನಡ", "मराठी", "ਪੰਜਾਬੀ", "Русский",
                                "中文", "Italiano", "Nederlands", "Kiswahili"]
    /// The code-mix styles Settings offers.
    private static let mixes = ["Hinglish", "Tanglish", "Benglish", "Kanglish", "Tenglish", "Minglish", "Punglish",
                                "Spanglish", "Franglais", "Portuñol", "Chinglish", "Japlish", "Konglish", "Arabizi", "Sheng"]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 30)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let turns = Int(t / LanguageExample.turn)
            let example = LanguageExample.all[turns % LanguageExample.all.count]
            let into = t - Double(turns) * LanguageExample.turn
            VStack(alignment: .leading, spacing: 64) {
                HStack(alignment: .top, spacing: 72) {
                    intro(example)
                        .frame(width: 400, alignment: .leading)
                    LanguageDemo(example: example, into: into, time: t)
                        .id(turns)
                        .transition(.opacity)
                        .reveal(viewport, delay: 0.25)
                }
                specimen(example)
                    .reveal(viewport, delay: 0.35)
            }
            .frame(maxWidth: LandingView.contentWidth, alignment: .leading)
            .animation(.easeInOut(duration: 0.35), value: turns)
        }
        .padding(.vertical, 120)
        .padding(.horizontal, 80) // the cream panels' content inset (24 + 56), so the columns line up
        .frame(maxWidth: .infinity)
    }

    private func intro(_ example: LanguageExample) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Speak the way").reveal(viewport)
                Text("you think.").reveal(viewport, delay: 0.1)
            }
            .font(.system(size: 46, weight: .regular, design: .serif))
            .foregroundStyle(Color.vlTextPrimary)
            Text("Pick a language, mix two in one sentence, or have Zibi translate as you speak.")
                .font(.system(size: 16))
                .foregroundStyle(Color.vlTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .reveal(viewport, delay: 0.18)
            VStack(spacing: 0) {
                ForEach(LanguageExample.Mode.allCases, id: \.self) { mode in
                    modeRow(mode, active: mode == example.mode)
                        .reveal(viewport, delay: 0.26 + 0.08 * Double(mode.rawValue))
                }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Color.vlCardBorder).frame(height: 1) }
            .padding(.top, 6)
        }
    }

    private func modeRow(_ mode: LanguageExample.Mode, active: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(String(format: "%02d", mode.rawValue + 1))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(active ? Color.vlAccent : Color.vlTextSecondary.opacity(0.6))
            VStack(alignment: .leading, spacing: 3) {
                Text(mode.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(active ? Color.vlAccent : Color.vlTextPrimary)
                Text(mode.detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.vlTextSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
        .overlay(alignment: .top) { Rectangle().fill(Color.vlCardBorder).frame(height: 1) }
    }

    /// Every language, then the mixes, as running text with the example's one lit up.
    private func specimen(_ example: LanguageExample) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Self.list(Self.names, lit: example.lit, separator: "  ·  ")
                .font(.system(size: 26, weight: .regular, design: .serif))
                .lineSpacing(8)
            (Text("And the mixes:  ").font(.system(size: 13, weight: .semibold)).foregroundColor(Color.vlTextSecondary)
             + Self.list(Self.mixes, lit: example.lit, separator: ", ").font(.system(size: 17, design: .serif).italic()))
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func list(_ items: [String], lit: String, separator: String) -> Text {
        var text = Text("")
        for (i, item) in items.enumerated() {
            if i > 0 { text = text + Text(separator).foregroundColor(Color.vlTextSecondary.opacity(0.35)) }
            // The left-to-right mark keeps the separators in place round right-to-left names.
            text = text + Text(item + "\u{200E}").foregroundColor(item == lit ? Color.vlAccent : Color.vlTextPrimary.opacity(0.5))
        }
        return text
    }
}

/// One turn of the languages section: what was said, what Zibi typed, and which way it went.
private struct LanguageExample {
    enum Mode: Int, CaseIterable {
        case asSaid, translated, yourLanguage

        var title: String {
            switch self {
            case .asSaid: return "As you said it"
            case .translated: return "Translated"
            case .yourLanguage: return "In your language"
            }
        }

        var detail: String {
            switch self {
            case .asSaid: return "Mix two in one sentence. Hinglish stays Hinglish."
            case .translated: return "Speak one language, type another."
            case .yourLanguage: return "Dictate in your own language, tidied up."
            }
        }
    }

    let said: String
    let typed: String
    let label: String
    let mode: Mode
    /// The name lit up below (from the languages or the mixes).
    let lit: String

    static let turn = 3.8
    static let all: [LanguageExample] = [
        .init(said: "bhai deck ready hai bas review baaki hai", typed: "Bhai, deck ready hai, bas review baaki hai.",
              label: "Hinglish, as you said it", mode: .asSaid, lit: "Hinglish"),
        .init(said: "ये रिपोर्ट शुक्रवार तक भेज देना", typed: "Please send this report by Friday.",
              label: "Hindi → English", mode: .translated, lit: "हिन्दी"),
        .init(said: "¿podemos mover la reunión al lunes?", typed: "¿Podemos mover la reunión al lunes?",
              label: "Spanish", mode: .yourLanguage, lit: "Español"),
        .init(said: "kal subah das baje call karte hain", typed: "Let's call tomorrow at 10 am.",
              label: "Hinglish → English", mode: .translated, lit: "Hinglish"),
        .init(said: "let's meet tomorrow at ten", typed: "चलो कल दस बजे मिलते हैं।",
              label: "English → Hindi", mode: .translated, lit: "हिन्दी"),
    ]
}

/// The example: the words coming in as they're said (with a live waveform), a rule, then Zibi's
/// text typing itself out in large type.
private struct LanguageDemo: View {
    let example: LanguageExample
    /// Seconds into this example's turn.
    let into: Double
    let time: Double

    var body: some View {
        let listening = into < 1.2
        let heard = min(1, into / 1.1)
        let typed = min(1, max(0, (into - 1.25) / 1.0))
        let caret: Text = typed < 1 && Int(time * 2.5) % 2 == 0 ? Text("▍").foregroundColor(Color.vlAccent) : Text("")
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                if listening {
                    LiveBars(time: time)
                } else {
                    Image(systemName: "waveform").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.vlAccent)
                }
                Text(example.label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.vlAccent)
            }
            Text("“\(part(example.said, heard))”")
                .font(.system(size: 18, design: .serif).italic())
                .foregroundStyle(Color.vlTextSecondary)
                .frame(height: 26, alignment: .leading)
            Rectangle().fill(Color.vlCardBorder).frame(height: 1)
            (Text(part(example.typed, typed)) + caret)
                .font(.system(size: 30, weight: .regular, design: .serif))
                .foregroundStyle(Color.vlTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 80, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 10)
    }

    private func part(_ text: String, _ fraction: Double) -> String {
        fraction >= 1 ? text : String(text.prefix(Int(Double(text.count) * fraction)))
    }
}

// MARK: - Ready

private struct ReadySection: View {
    let viewport: CGFloat
    let onStart: () -> Void
    let onJump: (LandingView.Anchor) -> Void

    var body: some View {
        VStack(spacing: 22) {
            TimelineView(.periodic(from: .now, by: 1.0 / 30)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                ZibiAppIcon(size: 120)
                    .scaleEffect(1 + 0.025 * sin(t * 1.6))
                    .offset(y: 4 * sin(t * 1.1))
                    .shadow(color: Color.vlAccent.opacity(0.18 + 0.14 * (1 + sin(t * 1.6)) / 2), radius: 26 + 12 * (1 + sin(t * 1.6)) / 2)
            }
            .frame(width: 140, height: 140)
            Text("Start talking.\nZibi's listening.")
                .font(.system(size: 46, weight: .regular, design: .serif))
                .foregroundStyle(Color.vlTextPrimary)
                .multilineTextAlignment(.center)
            GetStartedButton(action: onStart)
            HStack(spacing: 8) {
                ForEach(Array(LandingView.Anchor.allCases.enumerated()), id: \.offset) { i, anchor in
                    if i > 0 { Text("·").foregroundStyle(Color.vlTextSecondary) }
                    Button(anchor.rawValue) { onJump(anchor) }
                        .buttonStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.vlAccent)
                }
            }
        }
        .padding(.vertical, 110)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity)
        .reveal(viewport)
    }
}

// MARK: - Footer

private struct LandingFooter: View {
    let onTop: () -> Void

    var body: some View {
        HStack(alignment: .center) {
            Button(action: onTop) {
                HStack(spacing: 8) {
                    BeeMark(size: 22, animated: true)
                    Text("Zibi").font(.system(size: 18, weight: .regular, design: .serif))
                        .foregroundStyle(Color.vlTextPrimary)
                }
            }
            .buttonStyle(.plain)
            Text("Think out loud. Zibi does the typing.")
                .font(.system(size: 13, design: .serif).italic())
                .foregroundStyle(Color.vlTextSecondary)
                .padding(.leading, 10)
            Spacer()
            Text("© \(String(Calendar.current.component(.year, from: Date()))) Zibi · Made with 🐝 for Mac")
                .font(.system(size: 12))
                .foregroundStyle(Color.vlTextSecondary)
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity)
        .background(Color.vlWindowBg.opacity(0.92))
        .overlay(alignment: .top) { Rectangle().fill(Color.vlCardBorder).frame(height: 1) }
    }
}

// MARK: - Shared pieces

private struct GetStartedButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: "waveform").font(.system(size: 13, weight: .bold))
                Text("Get started").font(.system(size: 16, weight: .semibold))
                Image(systemName: "arrow.right").font(.system(size: 13, weight: .bold)).offset(x: hovering ? 3 : 0)
            }
            .foregroundStyle(Color.vlOnAccent)
            .padding(.horizontal, 28)
            .frame(height: 48)
            .background(LinearGradient.vlAccent, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: Color.vlAccent.opacity(hovering ? 0.5 : 0.28), radius: hovering ? 22 : 14, y: 5)
            .scaleEffect(hovering ? 1.03 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { hovering = h } }
    }
}

private struct Pill: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Color.vlAccent)
            Text(text).font(.system(size: 12.5)).foregroundStyle(Color.vlTextPrimary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.vlCardBg.opacity(0.85)))
        .overlay(Capsule().stroke(Color.vlControlBorder, lineWidth: 1))
    }
}

/// Comes into place when the view scrolls into sight (once): it fades in, rises, sharpens from a
/// slight blur and settles to full size, on a soft spring. Reduce Motion keeps only the fade.
private struct LandingReveal: ViewModifier {
    static let space = "landingScroll"
    let viewport: CGFloat
    let delay: Double
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let moving = !shown && !reduceMotion
        return content
            .opacity(shown ? 1 : 0)
            .blur(radius: moving ? 6 : 0)
            .scaleEffect(moving ? 0.97 : 1)
            .offset(y: moving ? 28 : 0)
            .background(GeometryReader { geo in
                let top = geo.frame(in: .named(Self.space)).minY
                Color.clear
                    .onAppear { check(top) }
                    .onChange(of: top) { check($0) }
            })
    }

    private func check(_ top: CGFloat) {
        guard !shown, top < viewport - 60 else { return }
        withAnimation(.spring(response: 0.85, dampingFraction: 0.88).delay(delay)) { shown = true }
    }
}

private extension View {
    /// The hero's staggered entrance.
    func rise(_ visible: Bool, _ delay: Double) -> some View {
        opacity(visible ? 1 : 0)
            .offset(y: visible ? 0 : 16)
            .animation(.easeOut(duration: 0.7).delay(delay), value: visible)
    }

    func reveal(_ viewport: CGFloat, delay: Double = 0) -> some View {
        modifier(LandingReveal(viewport: viewport, delay: delay))
    }

    /// Keeps `top` at this view's top edge in the landing scroll view (0 = the top of the scroll
    /// area), to the nearest point so small moves don't re-render.
    func trackTop(_ top: Binding<CGFloat>) -> some View {
        background(GeometryReader { geo in
            let y = geo.frame(in: .named(LandingReveal.space)).minY.rounded()
            Color.clear
                .onAppear { top.wrappedValue = y }
                .onChange(of: y) { top.wrappedValue = $0 }
        })
    }
}
