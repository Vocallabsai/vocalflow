import AppKit
import SwiftUI

/// The first step of `OnboardingFlow` while signed out: a scrolling landing page laid out like
/// notype.io's and set in notype's typefaces (the user's requests, 2026-12-22; see "notype's layout"
/// below), in Panda's dark colours and with Panda's own words and demos. "Get started" moves on to
/// sign-in.
struct LandingView: View {
    @ObservedObject var appState: AppState
    let onStart: () -> Void

    /// Where the nav, the hero's buttons and the footer jump to.
    enum Anchor: Hashable {
        case top, voice, how, notes, languages, privacy, faq
    }

    /// How far the green bar on top has scrolled away. The nav sits under the bar at first and then
    /// sticks to the top of the window (notype's sticky nav). It only changes over the bar's 52 pt,
    /// so scrolling further down doesn't re-render the page.
    @State private var barGone: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let page = LandingPage(width: geo.size.width, viewport: geo.size.height)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        Starbar { jump(proxy, .notes) }.id(Anchor.top)
                        Color.clear.frame(height: LandingNav.height)
                        HeroPoster(page: page, hotkey: hotkey, onStart: onStart, onJump: { jump(proxy, $0) })
                        VoiceSection(page: page, hotkey: hotkey).id(Anchor.voice)
                        HowSection(page: page, hotkey: hotkey, onStart: onStart).id(Anchor.how)
                        NotesSection(page: page).id(Anchor.notes)
                        LanguagesSection(page: page).id(Anchor.languages)
                        PrivacySection(page: page).id(Anchor.privacy)
                        FAQSection(page: page).id(Anchor.faq)
                        ClosingBanner(page: page, onStart: onStart)
                        LandingFooter(page: page, onJump: { jump(proxy, $0) })
                    }
                    .background(GeometryReader { content in
                        let top = content.frame(in: .named(LandingReveal.space)).minY
                        Color.clear
                            .onAppear { follow(top) }
                            .onChange(of: top) { follow($0) }
                    })
                }
                .coordinateSpace(name: LandingReveal.space)
                .scrollIndicators(.never)
                .overlay(alignment: .top) {
                    LandingNav(page: page, hotkey: hotkey, onJump: { jump(proxy, $0) }, onStart: onStart)
                        .offset(y: Starbar.height - barGone)
                }
            }
        }
        .background(NotypePaper.page)
    }

    private var hotkey: HotkeyOption { appState.selectedHotkey }

    private func follow(_ top: CGFloat) {
        let gone = min(Starbar.height, max(0, -top))
        if gone != barGone { barGone = gone }
    }

    private func jump(_ proxy: ScrollViewProxy, _ anchor: Anchor) {
        withAnimation(.easeInOut(duration: 0.7)) { proxy.scrollTo(anchor, anchor: .top) }
    }
}

// MARK: - notype's layout (2026-12-22)
//
// The user sent a screen recording of notype.io (an open-source, MIT-licensed dictation app for the
// Mac) and asked for the same landing page. Asked about the look, they kept Panda's dark colours;
// then they asked for notype's fonts exactly (`NotypeFont`). So this follows notype's sections,
// layout, type and motion, with Panda's words and demos:
// - A green bar on top, then a sticky nav with hover menus.
// - A poster hero: "MEET / AGENTPANDA" drawn in with construction lines and a live voice ring, "You talk.
//   Panda writes.", stickers and hand-drawn arrows, and app tiles that fly out of a big keycap of
//   the user's hotkey.
// - A darker band: "Every app. One key." with a live dictation demo in a Mac window and ribbons.
// - "Four parts. One keypress.": a dial that puts Hold, Speak, Polish and Paste together.
// - Meeting notes as flip tiles: tap one, and what Panda gives you for that call types itself out.
// - A wall of the languages Panda speaks, privacy cards, an FAQ, a green closing banner, and the
//   footer with a giant "panda".

/// The window the page is laid out in.
private struct LandingPage: Equatable {
    let width: CGFloat
    let viewport: CGFloat

    /// notype's content column: 1180 pt, or the window less 40 pt a side.
    var content: CGFloat { max(320, min(Landing.wrap, width - 2 * Landing.side)) }
    /// Below this, two-column rows stack (notype's 960 px breakpoint).
    var narrow: Bool { content < 940 }
    /// Section titles: notype's clamp(42px, 6vw, 80px).
    var titleSize: CGFloat { min(80, max(42, width * 0.06)) }
}

private enum Landing {
    static let wrap: CGFloat = 1180
    static let side: CGFloat = 40
    /// Above and below each section.
    static let section: CGFloat = 120
}

/// Waits, and says whether to go on (false once the view has gone and its task was cancelled).
private func pause(_ seconds: Double) async -> Bool {
    do {
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        return true
    } catch {
        return false
    }
}

// MARK: - Shared pieces

/// Comes into place once, when it scrolls into sight: notype's `.reveal` (fades in and rises 26 pt).
private struct LandingReveal: ViewModifier {
    static let space = "landingScroll"
    let viewport: CGFloat
    let delay: Double
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 26)
            .background(GeometryReader { geo in
                let top = geo.frame(in: .named(Self.space)).minY
                Color.clear
                    .onAppear { check(top) }
                    .onChange(of: top) { check($0) }
            })
    }

    private func check(_ top: CGFloat) {
        guard !shown, top < viewport - 80 else { return }
        withAnimation(.landing(1.1).delay(delay)) { shown = true }
    }
}

private extension View {
    func reveal(_ viewport: CGFloat, delay: Double = 0) -> some View {
        modifier(LandingReveal(viewport: viewport, delay: delay))
    }

    /// The hero's entrance (notype's `fadeUp`): rises 14 pt into place after `delay`.
    func fadeUp(_ shown: Bool, _ delay: Double) -> some View {
        opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 14)
            .animation(.landing(1).delay(delay), value: shown)
    }

    /// Keeps `top` at this view's top edge in the landing scroll view (0 = the top of the window),
    /// to the nearest point so small moves don't re-render.
    func trackTop(_ top: Binding<CGFloat>) -> some View {
        background(GeometryReader { geo in
            let y = geo.frame(in: .named(LandingReveal.space)).minY.rounded()
            Color.clear
                .onAppear { top.wrappedValue = y }
                .onChange(of: y) { top.wrappedValue = $0 }
        })
    }

    /// notype's `.wrap`: the content column, centred in the window.
    func wrap(_ page: LandingPage) -> some View {
        frame(width: page.content).frame(maxWidth: .infinity)
    }

    /// notype's small uppercase labels: Courier Prime, spaced out.
    func kicker(_ size: CGFloat, spacing: CGFloat = 0.14) -> some View {
        font(NotypeFont.sans(size)).textCase(.uppercase).tracking(size * spacing)
    }
}

/// A section's kicker, title and lede, centred, each rising in a little after the last.
private struct SectionHead: View {
    let kicker: String
    let title: [(String, Bool)]
    var lede: String? = nil
    let page: LandingPage

    var body: some View {
        VStack(spacing: 0) {
            Text(kicker)
                .kicker(13)
                .foregroundStyle(NotypePaper.muted)
                .reveal(page.viewport)
            notypeHeadline(page.titleSize, title)
                .foregroundStyle(NotypePaper.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
                .reveal(page.viewport, delay: 0.08)
            if let lede {
                Text(lede)
                    .font(NotypeFont.sans(18))
                    .foregroundStyle(NotypePaper.muted)
                    .multilineTextAlignment(.center)
                    .lineSpacing(NotypeFont.lineGap(18))
                    .frame(maxWidth: 560)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 16)
                    .reveal(page.viewport, delay: 0.16)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Green bar and nav

/// notype's green bar over the nav ("Like Notype? Star it on GitHub"), here with Panda's news.
private struct Starbar: View {
    static let height: CGFloat = 52
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 22) {
                Text("New: real names from Google Meet.")
                    .font(NotypeFont.sans(15))
                HStack(spacing: 6) {
                    Text("See how it works")
                    Text("→").offset(x: hovering ? 4 : 0)
                }
                .font(NotypeFont.sans(15, bold: true))
            }
            .foregroundStyle(Color.vlOnAccent)
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .background(Color.vlAccent)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(.landing(0.35)) { hovering = inside } }
    }
}

/// The two nav menus, each opening a panel of four links (notype's mega menu).
private enum NavMenu: CaseIterable {
    case product, useCases

    struct Item: Identifiable {
        let icon: String
        let title: String
        let detail: String
        let anchor: LandingView.Anchor
        var id: String { title }
    }

    var title: String { self == .product ? "Product" : "Use cases" }

    func items(_ hotkey: HotkeyOption) -> [Item] {
        switch self {
        case .product:
            return [Item(icon: "waveform", title: "Dictation", detail: "Hold \(hotkey.keyGlyph), talk, done.", anchor: .voice),
                    Item(icon: "doc.text", title: "Meeting notes", detail: "Both sides of the call, written up.", anchor: .notes),
                    Item(icon: "globe", title: "Languages", detail: "Hinglish, Hindi, English and more.", anchor: .languages),
                    Item(icon: "lock", title: "Privacy", detail: "No audio kept. No bot in the call.", anchor: .privacy)]
        case .useCases:
            return [Item(icon: "chevron.left.forwardslash.chevron.right", title: "Developers",
                         detail: "Prompts, PRs and commit messages.", anchor: .voice),
                    Item(icon: "chart.line.uptrend.xyaxis", title: "Founders", detail: "Investor calls and updates.", anchor: .notes),
                    Item(icon: "phone.arrow.up.right", title: "Sales", detail: "Next steps from every call.", anchor: .notes),
                    Item(icon: "graduationcap", title: "Students", detail: "Notes and essays, hands-free.", anchor: .voice)]
        }
    }
}

/// notype's nav: a bordered bar with the logo, the menus in the middle and the main button on the
/// right, on a strip of page colour so the page scrolls away under it.
private struct LandingNav: View {
    static let height: CGFloat = 92
    let page: LandingPage
    let hotkey: HotkeyOption
    let onJump: (LandingView.Anchor) -> Void
    let onStart: () -> Void
    @State private var open: NavMenu?
    /// Bumped on every hover change, so a late close doesn't shut a menu the mouse came back to.
    @State private var hoverTicket = 0

    var body: some View {
        HStack(spacing: 20) {
            Button { onJump(.top) } label: {
                HStack(spacing: 9) {
                    AgentPandaMark(size: 28)
                    Text("AgentPanda")
                        .font(NotypeFont.serif(25))
                        .tracking(-0.5)
                        .foregroundStyle(NotypePaper.ink)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, logoInset)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                ForEach(NavMenu.allCases, id: \.self) { menu in
                    menuButton(menu).zIndex(open == menu ? 1 : 0)
                }
                // A narrow window (down to the app's 860 pt) has no room for all four on one line;
                // the hero's "See how it works" still goes there.
                if page.content >= 900 {
                    NavItem(title: "How it works") { onJump(.how) }
                }
                NavItem(title: "FAQ") { onJump(.faq) }
            }
            .zIndex(1)
            Spacer(minLength: 0)
            NotypeButton(title: "Get started", kind: .solid, action: onStart)
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .frame(height: 64)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(NotypePaper.page))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(NotypePaper.line, lineWidth: 1.5))
        .frame(width: page.content)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(NotypePaper.page)
    }

    /// Keeps the logo clear of the window's traffic lights when the window is narrow.
    private var logoInset: CGFloat {
        let boxLeft = (page.width - page.content) / 2
        return max(0, 84 - boxLeft - 18)
    }

    private func menuButton(_ menu: NavMenu) -> some View {
        NavItem(title: menu.title, chevron: true, open: open == menu) {
            withAnimation(.landing(0.45)) { open = open == menu ? nil : menu }
        }
        .onHover { hover(menu, $0) }
        .overlay(alignment: .top) {
            if open == menu {
                MegaPanel(items: menu.items(hotkey)) { anchor in
                    withAnimation(.landing(0.3)) { open = nil }
                    onJump(anchor)
                }
                .onHover { hover(menu, $0) }
                .offset(y: 38)
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8))
                                            .combined(with: .scale(scale: 0.98, anchor: .top)),
                                        removal: .opacity))
            }
        }
    }

    private func hover(_ menu: NavMenu, _ inside: Bool) {
        hoverTicket += 1
        if inside {
            if open != menu { withAnimation(.landing(0.45)) { open = menu } }
        } else {
            let ticket = hoverTicket
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                if ticket == hoverTicket { withAnimation(.landing(0.3)) { open = nil } }
            }
        }
    }
}

private struct NavItem: View {
    let title: String
    var chevron = false
    var open = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(NotypeFont.sans(14.5)).lineLimit(1).fixedSize()
                if chevron {
                    Image(systemName: "chevron.down")
                        .font(NotypeFont.sans(10, bold: true))
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
            }
            .foregroundStyle(NotypePaper.ink)
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10).fill(hovering || open ? Color.white.opacity(0.06) : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(.landing(0.35)) { hovering = inside } }
    }
}

/// The menu's panel: four links in two columns, each with an icon, a name and a line.
private struct MegaPanel: View {
    let items: [NavMenu.Item]
    let onPick: (LandingView.Anchor) -> Void

    var body: some View {
        VStack(spacing: 6) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(items[(row * 2)..<min(items.count, row * 2 + 2)]) { item in
                        MegaRow(item: item) { onPick(item.anchor) }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 520)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(NotypePaper.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(NotypePaper.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 35, y: 30)
        // A see-through strip above the panel, so the mouse can cross from the menu to it.
        .padding(.top, 12)
        .contentShape(Rectangle())
    }
}

private struct MegaRow: View {
    let item: NavMenu.Item
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: item.icon)
                    .font(NotypeFont.sans(18))
                    .foregroundStyle(NotypePaper.accentInk)
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(NotypePaper.raised))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(NotypeFont.sans(14, bold: true)).foregroundStyle(NotypePaper.ink)
                    Text(item.detail).font(NotypeFont.sans(12.5)).foregroundStyle(NotypePaper.muted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(hovering ? Color.white.opacity(0.05) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(.easeOut(duration: 0.2)) { hovering = inside } }
    }
}

// MARK: - Hero

/// notype's poster: "MEET" over the name drawn in with construction lines, the tagline in its own
/// box, the buttons, and below them the stage where app tiles fly out of a big keycap.
private struct HeroPoster: View {
    let page: LandingPage
    let hotkey: HotkeyOption
    let onStart: () -> Void
    let onJump: (LandingView.Anchor) -> Void
    @State private var shown = false
    @State private var tilesOut = false

    var body: some View {
        // "AGENTPANDA" is about 7.3 em wide with its ring: at 116 it leaves notype's 980 pt poster
        // some room on both sides, and the stickers sit out in the page's wider column.
        let wordSize = min(116, max(60, page.width * 0.068))
        let tagSize = min(50, max(26, page.width * 0.04))
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                Text("MEET")
                    .kicker(14)
                    .foregroundStyle(NotypePaper.ink)
                    .fadeUp(shown, 0.05)
                HeroWordmark(size: wordSize, shown: shown)
                    .padding(.top, 12)
                notypeHeadline(tagSize, [("You talk. ", false), ("AgentPanda writes.", true)], letters: -0.02, words: 0)
                    .foregroundStyle(NotypePaper.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                    .background(ConstructionLines(shown: shown, kind: .tagline))
                    .fadeUp(shown, 0.55)
                    .padding(.top, 42)
                buttons
                    .padding(.top, 20)
                    .fadeUp(shown, 0.7)
                Text("Free for macOS 13 and later.")
                    .font(NotypeFont.sans(12.5))
                    .foregroundStyle(NotypePaper.muted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 14)
                    .fadeUp(shown, 0.7)
            }
            .frame(width: min(980, page.content))
            .overlay {
                if !page.narrow {
                    PosterDecor(shown: shown).frame(width: max(min(980, page.content), page.content))
                }
            }
            KeyStage(width: min(1100, page.width), height: min(440, max(300, page.viewport * 0.44)),
                     hotkey: hotkey, live: tilesOut)
                .padding(.top, 36)
        }
        .padding(.top, 26)
        .frame(maxWidth: .infinity)
        .clipped()
        .onAppear {
            shown = true
            // notype: the tiles leave the key 0.9 s in.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { tilesOut = true }
        }
    }

    private var buttons: some View {
        HStack(spacing: 22) {
            NotypeButton(title: "Get started free", icon: "applelogo", kind: .solid, action: onStart)
            if !page.narrow {
                NotypeButton(title: "Dictation", icon: "keyboard", kind: .line) { onJump(.voice) }
            }
            NotypeButton(title: "Meeting notes", icon: "doc.text", kind: .line) { onJump(.notes) }
            NotypeLink(title: "See how it works") { onJump(.how) }
        }
    }
}

/// "AGENTPANDA" as notype draws its name, in EB Garamond: each letter rises and turns into place after
/// the last, inside construction lines that draw themselves, and a green ring with a live waveform
/// lands as the full stop (notype's "O"; Panda's name has none).
private struct HeroWordmark: View {
    let size: CGFloat
    let shown: Bool
    /// "AGENT" in the page's ink, "PANDA" in green.
    private static let letters = Array("AGENTPANDA").map(String.init)

    var body: some View {
        // EB Garamond's line is 1.305 em tall with the baseline 1.007 em down. notype sets the name
        // on a 0.9 em line, which puts the baseline 0.8 em down, so the letters are lifted to match.
        HStack(alignment: .lastTextBaseline, spacing: -size * 0.03) {
            ForEach(Array(Self.letters.enumerated()), id: \.offset) { i, letter in
                Text(letter)
                    .font(NotypeFont.serif(size))
                    .foregroundStyle(i < 5 ? NotypePaper.ink : Color.vlAccent)
                    .fixedSize()
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown ? 0 : 30)
                    .rotationEffect(.degrees(shown ? 0 : 4))
                    .animation(.landing(1).delay(0.15 + 0.07 * Double(i)), value: shown)
            }
            VoiceRing(diameter: size * 0.3, shown: shown)
                .padding(.leading, size * 0.07)
                .alignmentGuide(.lastTextBaseline) { $0[.bottom] }
        }
        .frame(height: size * 1.305, alignment: .top)
        .offset(y: -size * 0.207)
        .frame(height: size * 0.9, alignment: .top)
        .padding(.horizontal, size * 0.12)
        .background(ConstructionLines(shown: shown, kind: .wordmark))
    }
}

/// A green ring around five bars that rise and fall like a voice (notype's "O").
private struct VoiceRing: View {
    let diameter: CGFloat
    let shown: Bool
    private static let delays: [Double] = [-0.2, -0.6, -0.1, -0.8, -0.4]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().fill(Color.vlAccent)
            Circle().fill(NotypePaper.page).padding(diameter * 0.19)
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                HStack(spacing: diameter * 0.047) {
                    ForEach(0..<5, id: \.self) { i in
                        let wave = notypeSwing(t - Self.delays[i], period: 1.4)
                        Capsule()
                            .fill(i == 2 ? Color.vlAccent : NotypePaper.ink)
                            .frame(width: diameter * 0.06, height: diameter * 0.405 * (0.28 + 0.72 * wave))
                    }
                }
                .frame(height: diameter * 0.405)
            }
        }
        .frame(width: diameter, height: diameter)
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown ? 1 : 0.6)
        .rotationEffect(.degrees(shown ? 0 : -40))
        .animation(.landing(1.1).delay(0.5), value: shown)
    }
}

/// The poster's extras around the name: two framed stickers, two hand-drawn arrows and a paper plane
/// (notype's positions, spread over the page's column so the long name stays clear).
private struct PosterDecor: View {
    let shown: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .topLeading) {
                Sticker(shown: shown, delay: 0.8, flipped: false) {
                    AgentPandaMark(size: 54)
                }
                .position(x: w * 0.02 + 42, y: 215 + 42)
                Sticker(shown: shown, delay: 0.95, flipped: true) {
                    ChatWaveArt().frame(width: 58, height: 58)
                }
                .position(x: w * 0.98 - 42, y: 40 + 42)
                HandArrow(kind: .left, shown: shown)
                    .frame(width: 70, height: 50)
                    .position(x: w * 0.09 + 35, y: 160 + 25)
                HandArrow(kind: .right, shown: shown)
                    .frame(width: 70, height: 50)
                    .position(x: w * 0.91 - 35, y: 135 + 25)
                PaperPlane()
                    .frame(width: 34, height: 34)
                    .position(x: w * 0.05 + 17, y: 96 + 17)
                    .opacity(shown ? 1 : 0)
                    .animation(.landing(1).delay(0.8), value: shown)
            }
        }
        .allowsHitTesting(false)
    }
}

/// A sticker in a tilted frame whose lines run past its corners, with two handles, its art bobbing.
private struct Sticker<Art: View>: View {
    let shown: Bool
    let delay: Double
    /// Handles on the other two corners.
    let flipped: Bool
    @ViewBuilder var art: Art
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            ZStack {
                Rectangle().strokeBorder(NotypePaper.rule, lineWidth: 1)
                Path { path in
                    let e: CGFloat = 9, s: CGFloat = 84
                    path.move(to: CGPoint(x: -e, y: 0)); path.addLine(to: CGPoint(x: s + e, y: 0))
                    path.move(to: CGPoint(x: -e, y: s)); path.addLine(to: CGPoint(x: s + e, y: s))
                    path.move(to: CGPoint(x: 0, y: -e)); path.addLine(to: CGPoint(x: 0, y: s + e))
                    path.move(to: CGPoint(x: s, y: -e)); path.addLine(to: CGPoint(x: s, y: s + e))
                }
                .stroke(NotypePaper.rule.opacity(0.6), lineWidth: 1)
            }
            .rotationEffect(.degrees(-4))
            handle.position(x: flipped ? 84 : 0, y: 0)
            handle.position(x: flipped ? 0 : 84, y: 84)
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
                let p = notypeSwing(timeline.date.timeIntervalSinceReferenceDate, period: 10)
                art
                    .rotationEffect(.degrees(-4 + 7 * p))
                    .offset(y: -6 * p)
            }
        }
        .frame(width: 84, height: 84)
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown ? 1 : 0.7)
        .rotationEffect(.degrees(shown ? 0 : -10))
        .animation(.landing(1).delay(delay), value: shown)
    }

    private var handle: some View {
        Circle()
            .fill(NotypePaper.page)
            .overlay(Circle().strokeBorder(NotypePaper.ink, lineWidth: 1))
            .frame(width: 6, height: 6)
    }
}

/// A green speech bubble with a voice line through it.
private struct ChatWaveArt: View {
    var body: some View {
        Canvas { context, size in
            let s = size.width / 64
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
            var bubble = Path(roundedRect: CGRect(x: 8 * s, y: 8 * s, width: 48 * s, height: 36 * s), cornerRadius: 6 * s)
            bubble.move(to: point(26, 43))
            bubble.addLine(to: point(14, 54))
            bubble.addLine(to: point(14, 43))
            bubble.closeSubpath()
            context.fill(bubble, with: .color(.vlAccent))
            context.drawLayer { layer in
                layer.clip(to: bubble)
                layer.fill(Path(CGRect(x: 0, y: 0, width: 64 * s, height: 18 * s)), with: .color(NotypePaper.deepGreen))
            }
            var wave = Path()
            wave.move(to: point(16, 27))
            for (x, y) in [(22.0, 27.0), (25, 20), (30, 35), (34, 23), (37, 29), (48, 29)] {
                wave.addLine(to: point(x, y))
            }
            context.stroke(wave, with: .color(NotypePaper.page),
                           style: StrokeStyle(lineWidth: 2.6 * s, lineCap: .round, lineJoin: .round))
        }
    }
}

/// A hand-drawn arrow that draws itself in, pointing at the name.
private struct HandArrow: View {
    enum Kind { case left, right }
    let kind: Kind
    let shown: Bool

    var body: some View {
        GeometryReader { geo in
            let s = geo.size.width / 70
            Path { path in
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
                switch kind {
                case .left:
                    path.move(to: point(66, 6))
                    path.addCurve(to: point(12, 38), control1: point(40, 2), control2: point(22, 14))
                    path.move(to: point(12, 38)); path.addLine(to: point(10, 26))
                    path.move(to: point(12, 38)); path.addLine(to: point(23, 32))
                case .right:
                    path.move(to: point(4, 46))
                    path.addCurve(to: point(52, 8), control1: point(24, 44), control2: point(40, 32))
                    path.move(to: point(52, 8)); path.addLine(to: point(41, 13))
                    path.move(to: point(52, 8)); path.addLine(to: point(54, 20))
                }
            }
            .trim(from: 0, to: shown ? 1 : 0)
            .stroke(NotypePaper.ink.opacity(0.85), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            .animation(.landing(1.2).delay(1.2), value: shown)
        }
    }
}

/// notype's paper plane, drifting back and forth.
private struct PaperPlane: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            let p = notypeSwing(timeline.date.timeIntervalSinceReferenceDate, period: 14)
            Canvas { context, size in
                let s = size.width / 40
                func shape(_ points: [(CGFloat, CGFloat)]) -> Path {
                    var path = Path()
                    path.addLines(points.map { CGPoint(x: $0.0 * s, y: $0.1 * s) })
                    path.closeSubpath()
                    return path
                }
                context.fill(shape([(3, 20), (37, 5), (28, 36), (19, 24)]), with: .color(.vlAccent))
                context.fill(shape([(19, 24), (37, 5), (14, 22)]), with: .color(NotypePaper.stone))
                context.fill(shape([(19, 24), (17, 33), (22, 27)]), with: .color(NotypePaper.muted))
            }
            .rotationEffect(.degrees(8 * p))
            .offset(x: 18 * p, y: -10 * p)
        }
    }
}

// MARK: - Every app, one key

/// notype's dark band: a Mac window where the hotkey is held, the pill listens, and a message types
/// itself into Slack, with ribbons of things to say sliding in on both sides.
private struct VoiceSection: View {
    let page: LandingPage
    let hotkey: HotkeyOption
    @State private var top: CGFloat = .infinity
    @State private var started = false
    @State private var focus = false
    @State private var keyDown = false
    @State private var live = false
    @State private var hint = "Hold to talk"
    @State private var typed = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let lines = [
        "Deck 3 baje tak ready ho jayega. Arjun numbers bhej raha hai, call se pehle share kar dunga.",
        "Pushed the fix for the login bug. Can someone review the PR before stand-up?",
        "Running five minutes late, start without me. AgentPanda is taking the notes.",
    ]

    private static let ribbons: [(icon: String, text: String, tone: Ribbon.Tone)] = [
        ("bubble.left.fill", "Reply to Riya on Slack", .green),
        ("envelope.fill", "Draft the investor update", .alt),
        ("command", "Write the commit message", .gold),
        ("brain.head.profile", "Prompt Claude in Cursor", .alt),
        ("globe", "Hinglish in, English out", .gold),
        ("iphone", "Answer the family group", .green),
    ]

    /// notype's ribbon spots: from the left or right edge (fraction of the width), from the top,
    /// the tilt, which way it slides in from, and when.
    private static let spots: [(left: Bool, x: CGFloat, y: CGFloat, turn: Double, delay: Double)] = [
        (true, 0, 40, -4, 0.1), (true, 0.04, 190, 3, 0.2), (true, 0.01, 340, -2, 0.3),
        (false, 0, 70, 4, 0.15), (false, 0.03, 230, -3, 0.25), (false, 0.01, 380, 2, 0.35),
    ]

    var body: some View {
        VStack(spacing: 0) {
            SectionHead(kicker: "Works in every text field",
                        title: [("Every app. ", false), ("One key.", true)],
                        lede: "If it has a cursor, AgentPanda types there.",
                        page: page)
            Group {
                if page.narrow { stacked } else { campaign }
            }
            .padding(.top, 60)
            .trackTop($top)
        }
        .wrap(page)
        .padding(.vertical, Landing.section)
        .frame(maxWidth: .infinity)
        .background(NotypePaper.night)
        .clipped()
        .onChange(of: top) { value in
            if !started && value < page.viewport * 0.75 { started = true }
        }
        .task(id: started) { await runDemo() }
    }

    private var window: some View {
        MacDemo(live: live, focus: focus, typed: typed)
            .frame(width: min(500, page.content * 0.92))
    }

    private var keyHint: some View {
        HStack(spacing: 10) {
            Text(hotkey.keyGlyph)
                .font(NotypeFont.sans(13, bold: true))
                .foregroundStyle(keyDown ? Color.vlAccent : NotypePaper.ink)
                .frame(minWidth: 36)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 9).fill(NotypePaper.keyCap))
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.black).offset(y: keyDown ? 0 : 3))
                .offset(y: keyDown ? 3 : 0)
                .animation(.easeOut(duration: 0.12), value: keyDown)
            Text(hint).font(NotypeFont.sans(13)).foregroundStyle(NotypePaper.muted)
        }
    }

    private var campaign: some View {
        ZStack(alignment: .top) {
            ForEach(Array(Self.ribbons.enumerated()), id: \.offset) { i, item in
                let spot = Self.spots[i]
                Ribbon(icon: item.icon, text: item.text, tone: item.tone)
                    .rotationEffect(.degrees(spot.turn))
                    .offset(x: started ? 0 : (spot.left ? -40 : 40))
                    .opacity(started ? 1 : 0)
                    .animation(.landing(1.2).delay(spot.delay), value: started)
                    .padding(spot.left ? .leading : .trailing, page.content * spot.x)
                    .padding(.top, spot.y)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: spot.left ? .topLeading : .topTrailing)
            }
            window.padding(.top, 10)
            keyHint.padding(.top, 440)
        }
        .frame(height: 520)
    }

    private var stacked: some View {
        VStack(spacing: 24) {
            window
            keyHint
            FlowLayout(spacing: 10, lineSpacing: 10) {
                ForEach(Array(Self.ribbons.enumerated()), id: \.offset) { _, item in
                    Ribbon(icon: item.icon, text: item.text, tone: item.tone)
                }
            }
            .opacity(started ? 1 : 0)
            .animation(.landing(1), value: started)
        }
    }

    /// notype's loop: hold the key (listening, 2.2 s), let go (cleaning up), the text types itself
    /// out, "Done", then the next message.
    private func runDemo() async {
        guard started else { return }
        var index = 0
        while !Task.isCancelled {
            withAnimation(.landing(0.4)) { focus = true; keyDown = true; live = true }
            hint = "Listening…"
            guard await pause(2.2) else { return }
            withAnimation(.landing(0.4)) { keyDown = false; live = false }
            hint = "Cleaning up…"
            guard await pause(0.42) else { return }
            let line = Self.lines[index]
            if reduceMotion {
                typed = line
            } else {
                for count in 1...line.count {
                    typed = String(line.prefix(count))
                    guard await pause(0.013 + Double.random(in: 0...0.016)) else { return }
                }
            }
            hint = "Done"
            guard await pause(3) else { return }
            typed = ""
            withAnimation(.landing(0.4)) { focus = false }
            hint = "Hold to talk"
            index = (index + 1) % Self.lines.count
            guard await pause(0.9) else { return }
        }
    }
}

private struct Ribbon: View {
    enum Tone { case green, alt, gold }
    let icon: String
    let text: String
    let tone: Tone

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(NotypeFont.sans(13, bold: true))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(0.16)))
            Text(text).font(NotypeFont.sans(15))
        }
        .padding(.leading, 9)
        .padding(.trailing, 18)
        .padding(.vertical, 9)
        .foregroundStyle(tone == .alt ? NotypePaper.ink : Color.vlOnAccent)
        .background(Capsule().fill(fill))
        .overlay(Capsule().strokeBorder(Color.white.opacity(tone == .alt ? 0.14 : 0), lineWidth: 1))
        .shadow(color: .black.opacity(0.6), radius: 15, y: 16)
        .fixedSize()
    }

    private var fill: Color {
        switch tone {
        case .green: return .vlAccent
        case .alt: return NotypePaper.charcoal
        case .gold: return NotypePaper.stone
        }
    }
}

/// A Mac window with a Slack-like channel: two messages and the message box, and on top the pill
/// that widens and shows a waveform while the key is held.
private struct MacDemo: View {
    let live: Bool
    let focus: Bool
    let typed: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                ForEach([Color(hex: 0x4A4842), Color(hex: 0x6B6458), Color(hex: 0x3A3934)], id: \.self) {
                    Circle().fill($0).frame(width: 11, height: 11)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(NotypePaper.macBar)
            .overlay(alignment: .bottom) { Rectangle().fill(NotypePaper.line).frame(height: 1) }
            VStack(alignment: .leading, spacing: 14) {
                message(Color.vlAccent, "Riya", "10:42", "Deck kab tak ready hoga? Client 4 baje call pe hai.")
                message(NotypePaper.stone, "Aarav", "10:44", "Design final hai, bas numbers baaki hain.")
                Spacer(minLength: 12)
                composer
            }
            .padding(EdgeInsets(top: 20, leading: 22, bottom: 22, trailing: 22))
            // notype's chat is 330 pt tall with the message box at its foot.
            .frame(height: 330, alignment: .top)
        }
        .background(NotypePaper.card)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .overlay(alignment: .top) { Notch(live: live) }
        .shadow(color: .black.opacity(0.7), radius: 45, y: 40)
    }

    private func message(_ color: Color, _ name: String, _ time: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(color).frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name).font(NotypeFont.sans(13.5, bold: true)).foregroundStyle(NotypePaper.ink)
                    Text(time).font(NotypeFont.sans(11.5)).foregroundStyle(NotypePaper.muted)
                }
                Text(text).font(NotypeFont.sans(14)).foregroundStyle(NotypePaper.ink.opacity(0.9))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var composer: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            let blink = Int(timeline.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
            Group {
                if typed.isEmpty {
                    Text("Message #launch").foregroundStyle(NotypePaper.muted.opacity(0.7))
                } else {
                    (Text(typed) + Text(blink ? "▍" : " ").foregroundColor(.vlAccent))
                        .foregroundStyle(NotypePaper.ink)
                }
            }
            .font(NotypeFont.sans(14.5))
            .lineSpacing(3)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .topLeading)
            .padding(.horizontal, 15)
            .padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(NotypePaper.page))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(focus ? Color.vlAccent : NotypePaper.line, lineWidth: focus ? 1.5 : 1))
            .background(RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.vlAccent.opacity(focus ? 0.16 : 0), lineWidth: 6))
            .animation(.landing(0.4), value: focus)
        }
    }
}

/// The pill at the top of the demo window: widens while the key is held, with bars and a stop dot.
private struct Notch: View {
    let live: Bool
    private static let delays: [Double] = [0, -0.2, -0.5, -0.1, -0.7, -0.35]

    var body: some View {
        HStack(spacing: 3) {
            if live {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    HStack(spacing: 3) {
                        ForEach(0..<6, id: \.self) { i in
                            Capsule()
                                .fill(NotypePaper.ink)
                                .frame(width: 3, height: 4 + 11 * notypeSwing(t - Self.delays[i], period: 1))
                        }
                    }
                    .frame(height: 16)
                }
                .transition(.opacity)
                Spacer(minLength: 8)
                ZStack {
                    Circle().fill(Color.vlAccent)
                    RoundedRectangle(cornerRadius: 1).fill(Color.white).frame(width: 5, height: 5)
                }
                .frame(width: 16, height: 16)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .frame(width: live ? 190 : 110, height: 26)
        .background(BottomRounded(radius: 14).fill(Color.black))
        .animation(.landing(0.6), value: live)
    }
}

/// A rectangle with only its bottom corners rounded.
private struct BottomRounded: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.height, rect.width / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

// MARK: - How it works

/// notype's dial: the four parts of one dictation around Panda's icon, drawn together as the orbit
/// fills, with the steps lighting up beside it. It runs once on its own when it scrolls in.
private struct HowSection: View {
    let page: LandingPage
    let hotkey: HotkeyOption
    let onStart: () -> Void
    @State private var on = false
    @State private var lit = 0
    @State private var running = false
    @State private var ranOnce = false
    @State private var dialTop: CGFloat = .infinity
    @State private var autoStarted = false

    var body: some View {
        let dialWidth = page.narrow ? min(560, page.content) : (page.content - 40) / 2.15
        VStack(spacing: 0) {
            SectionHead(kicker: "How AgentPanda works", title: [("Four parts. ", false), ("One keypress.", true)], page: page)
            Group {
                if page.narrow {
                    VStack(spacing: 40) { dial(dialWidth); result }
                } else {
                    HStack(alignment: .center, spacing: 40) {
                        dial(dialWidth)
                        result.frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.top, 40)
        }
        .wrap(page)
        .padding(.vertical, Landing.section)
        .onChange(of: dialTop) { top in
            // notype: when half the dial is in sight, after half a second.
            guard !autoStarted, top < page.viewport - dialWidth / 1.15 * 0.5 else { return }
            autoStarted = true
            Task {
                guard await pause(0.5) else { return }
                await assemble()
            }
        }
    }

    private func dial(_ width: CGFloat) -> some View {
        Dial(on: on, hotkey: hotkey)
            .frame(width: width, height: width / 1.15)
            .trackTop($dialTop)
            .reveal(page.viewport, delay: 0.08)
    }

    private var steps: [Text] {
        [Text("Hold ") + Text(hotkey.displayName).font(NotypeFont.sans(15, bold: true)) + Text(" in any app."),
         Text("Talk. AgentPanda writes it down."),
         Text("AI fixes the words."),
         Text("It lands at your cursor.")]
    }

    private var result: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("“Launch Friday tak shift kar dein, agar QA ko ek din aur chahiye?”")
                .font(NotypeFont.type(26))
                .tracking(-0.26)
                .foregroundStyle(NotypePaper.ink)
                .lineSpacing(26 * 0.15)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, text in
                    let isLit = i < lit
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(i + 1)")
                            .font(NotypeFont.sans(11))
                            .foregroundStyle(isLit ? Color.vlOnAccent : NotypePaper.muted)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(isLit ? Color.vlAccent : NotypePaper.card))
                            .overlay(Circle().strokeBorder(NotypePaper.line, lineWidth: 1))
                        text
                            .font(NotypeFont.sans(15))
                            .foregroundStyle(isLit ? NotypePaper.ink : NotypePaper.muted)
                            .lineSpacing(NotypeFont.lineGap(15))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .opacity(isLit ? 1 : 0.4)
                    .animation(.easeOut(duration: 0.5), value: isLit)
                }
            }
            .padding(.top, 18)
            HStack(spacing: 18) {
                NotypeButton(title: ranOnce ? "Run it again" : "Assemble the parts", kind: .solid) {
                    Task { await assemble() }
                }
                NotypeLink(title: "Try it yourself", action: onStart)
            }
            .padding(.top, 24)
        }
        .padding(30)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(NotypePaper.raised))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(NotypePaper.line, lineWidth: 1))
        .reveal(page.viewport, delay: 0.16)
    }

    /// Takes the dial apart, then puts it together again and lights the steps one by one.
    private func assemble() async {
        guard !running else { return }
        running = true
        on = false
        lit = 0
        guard await pause(0.3) else { return }
        on = true
        for step in 1...4 {
            lit = step
            guard await pause(0.52) else { return }
        }
        ranOnce = true
        running = false
    }
}

/// The dial itself: two orbits, a green arc that fills, Panda's icon in the middle, and the four
/// parts drawing in toward it.
private struct Dial: View {
    let on: Bool
    let hotkey: HotkeyOption

    private struct Part {
        let icon: String?
        let title: String
        let detail: String
        let dx: CGFloat
        let dy: CGFloat
        let green: Bool
    }

    private var parts: [Part] {
        [Part(icon: nil, title: "Hold", detail: hotkey.keyName, dx: 0, dy: -0.37, green: false),
         Part(icon: "mic", title: "Speak", detail: "transcribe", dx: 0.36, dy: 0, green: false),
         Part(icon: "sparkles", title: "Polish", detail: "AI clean-up", dx: 0, dy: 0.37, green: true),
         Part(icon: "doc.on.clipboard", title: "Paste", detail: "at your cursor", dx: -0.36, dy: 0, green: true)]
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let s = w / 460
            ZStack {
                Circle().stroke(NotypePaper.line, lineWidth: 1)
                    .frame(width: 300 * s, height: 300 * s)
                Circle().stroke(NotypePaper.line, style: StrokeStyle(lineWidth: 1, dash: [3, 6]))
                    .frame(width: 220 * s, height: 220 * s)
                Circle()
                    .trim(from: 0, to: on ? 1 : 0)
                    .stroke(Color.vlAccent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 300 * s, height: 300 * s)
                    .animation(.landing(2), value: on)
                PandaAppIcon(size: h * 0.26 / 0.805, animated: true)
                    .scaleEffect(on ? 1.1 : 0.8)
                    .shadow(color: .black.opacity(on ? 0.5 : 0), radius: 30, y: 24)
                    .animation(.landing(1.1).delay(on ? 0.5 : 0), value: on)
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    partView(part, h: h)
                        .offset(x: part.dx * w * (on ? 0.78 : 1), y: part.dy * h * (on ? 0.78 : 1))
                        .animation(.landing(1.2), value: on)
                }
            }
            .frame(width: w, height: h)
        }
    }

    private func partView(_ part: Part, h: CGFloat) -> some View {
        VStack(spacing: 6) {
            Group {
                if let icon = part.icon {
                    Image(systemName: icon).font(NotypeFont.sans(h * 0.065))
                } else {
                    Text(hotkey.keyGlyph).font(NotypeFont.sans(h * 0.055, bold: true))
                }
            }
            .foregroundStyle(part.green ? NotypePaper.accentInk : NotypePaper.ink)
            .frame(width: h * 0.14, height: h * 0.14)
            .background(RoundedRectangle(cornerRadius: h * 0.042, style: .continuous).fill(NotypePaper.card))
            .overlay(RoundedRectangle(cornerRadius: h * 0.042, style: .continuous).strokeBorder(NotypePaper.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 14, y: 12)
            // A patch of page behind the words, so the orbit doesn't run through them.
            VStack(spacing: 2) {
                Text(part.title).font(NotypeFont.sans(13.5, bold: true)).foregroundStyle(NotypePaper.ink)
                Text(part.detail).font(NotypeFont.sans(11.5)).foregroundStyle(NotypePaper.muted)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(NotypePaper.page))
        }
        .frame(width: h * 0.3)
    }
}

// MARK: - Meeting notes

/// What one meeting gives you, as notype's flip tiles: tap one and it turns over, and what Panda
/// writes for it types itself out in the panel beside.
private struct NoteTile: Identifiable {
    let id: String
    let icon: String
    let title: String
    let ask: String
    let short: String
    let output: String

    static let all: [NoteTile] = [
        NoteTile(id: "notes", icon: "doc.text", title: "Notes", ask: "“write it up”", short: "Notes",
                 output: "Weekly launch sync\n• Landing page ready hai, sirf pricing baaki hai\n• Arjun kal noon tak pricing sheet bhejega\n• Launch Friday ko hoga"),
        NoteTile(id: "actions", icon: "checklist", title: "Action items", ask: "“who does what?”", short: "To-dos",
                 output: "• Arjun: final pricing sheet, tomorrow by noon\n• Priya: pricing on the landing page\n• Everyone: launch on Friday"),
        NoteTile(id: "decisions", icon: "target", title: "Decisions", ask: "“what did we decide?”", short: "Decisions",
                 output: "• The launch moves to Friday\n• The landing page goes live once pricing is final"),
        NoteTile(id: "email", icon: "envelope", title: "Follow-up", ask: "“draft the email”", short: "Email",
                 output: "Hi team, thanks for today. We launch on Friday. Arjun sends the final pricing by noon tomorrow, and Priya adds it to the landing page."),
        NoteTile(id: "names", icon: "tag", title: "Names", ask: "“who said that?”", short: "Names",
                 output: "Priya Sharma: Landing page ready hai, bas pricing final karni hai.\nArjun Mehta: Pricing sheet main kal noon tak bhej dunga.\nYou: Theek hai, toh launch Friday ko karte hain."),
        NoteTile(id: "english", icon: "character.bubble", title: "In English", ask: "“notes in English”", short: "English",
                 output: "• The landing page is ready; only pricing is left\n• Arjun sends the pricing sheet by noon tomorrow\n• The launch is on Friday"),
        NoteTile(id: "ask", icon: "bubble.left.and.bubble.right", title: "Ask anything", ask: "“when do we launch?”", short: "Ask",
                 output: "Friday. The team agreed to it once Arjun promised the final pricing by noon tomorrow."),
        NoteTile(id: "line", icon: "bolt", title: "One line", ask: "“sum it up”", short: "Summary",
                 output: "Launch on Friday, as soon as Arjun's pricing lands tomorrow noon."),
    ]

    /// The call as Deepgram heard it, before Google Meet's names come in.
    static let transcript = "Speaker 1: Landing page ready hai, bas pricing final karni hai.\nSpeaker 2: Pricing sheet main kal noon tak bhej dunga.\nYou: Theek hai, toh launch Friday ko karte hain."
}

private struct NotesSection: View {
    let page: LandingPage
    @State private var picked: String?
    @State private var output = ""
    @State private var dim = false
    @State private var token = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let gridWidth = page.narrow ? page.content : (page.content - 48) * 1.1 / 2.1
        VStack(spacing: 0) {
            SectionHead(kicker: "Meeting notes",
                        title: [("Your call. ", false), ("Your notes.", true), (" Your way.", false)],
                        lede: "Both sides of the call, written up. Tap a tile.",
                        page: page)
            Group {
                if page.narrow {
                    VStack(spacing: 30) { tiles(gridWidth); preview }
                } else {
                    HStack(alignment: .center, spacing: 48) {
                        tiles(gridWidth)
                        preview.frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.top, 50)
        }
        .wrap(page)
        .padding(.vertical, Landing.section)
        .frame(maxWidth: .infinity)
        .background(NotypePaper.tint)
        .onAppear { if output.isEmpty { output = placeholder } }
    }

    private var placeholder: String { page.narrow ? "Tap a tile above ↑" : "Tap a tile on the left →" }

    private func tiles(_ width: CGFloat) -> some View {
        let side = (width - 36) / 4
        return VStack(spacing: 12) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 12) {
                    ForEach(NoteTile.all[(row * 4)..<(row * 4 + 4)]) { tile in
                        FlipTile(tile: tile, flipped: picked == tile.id) { pick(tile.id) }
                            .frame(width: side, height: side)
                    }
                }
            }
        }
        .frame(width: width)
        .reveal(page.viewport, delay: 0.08)
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("From the call · Weekly launch sync").kicker(11.5, spacing: 0.12).foregroundStyle(NotypePaper.muted)
            Text(NoteTile.transcript)
                .font(NotypeFont.italic(15.5))
                .foregroundStyle(NotypePaper.muted)
                .lineSpacing(NotypeFont.lineGap(15.5))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
                .padding(.bottom, 18)
            Text("AgentPanda writes").kicker(11.5, spacing: 0.12).foregroundStyle(NotypePaper.accentInk)
            Text(output)
                .font(NotypeFont.sans(19))
                .tracking(-19 * 0.015)
                .foregroundStyle(NotypePaper.ink)
                .lineSpacing(NotypeFont.lineGap(19))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 19 * 1.5 * 5.4 / 1.5, alignment: .topLeading)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(NotypePaper.tintBox))
                .opacity(dim ? 0.4 : 1)
                .padding(.top, 10)
            HStack(spacing: 10) {
                NotypeButton(title: "Replay", kind: .solid) { pick(picked ?? NoteTile.all[0].id) }
                NotypeButton(title: "Show the transcript", kind: .line) {
                    token += 1
                    withAnimation(.landing(0.9)) { picked = nil }
                    output = NoteTile.transcript
                }
            }
            .padding(.top, 18)
        }
        .padding(26)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(NotypePaper.card))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(NotypePaper.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 22, y: 14)
        .reveal(page.viewport, delay: 0.16)
    }

    /// Turns the tile over and types its text out; a newer tap stops an older one mid-word.
    private func pick(_ id: String) {
        guard let tile = NoteTile.all.first(where: { $0.id == id }) else { return }
        token += 1
        let mine = token
        withAnimation(.landing(0.9)) { picked = id }
        Task {
            dim = true
            guard await pause(0.16), mine == token else { return }
            dim = false
            if reduceMotion {
                output = tile.output
                return
            }
            for count in 1...tile.output.count {
                guard mine == token else { return }
                output = String(tile.output.prefix(count))
                guard await pause(0.010 + Double.random(in: 0...0.012)) else { return }
            }
        }
    }
}

private struct FlipTile: View {
    let tile: NoteTile
    let flipped: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            front
                .modifier(Flip(angle: flipped ? 180 : 0, back: back))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(.easeOut(duration: 0.3)) { hovering = inside } }
    }

    private var front: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: tile.icon).font(NotypeFont.sans(22)).foregroundStyle(NotypePaper.accentInk)
            Spacer(minLength: 0)
            Text(tile.title).font(NotypeFont.sans(14, bold: true)).tracking(-0.14).foregroundStyle(NotypePaper.ink)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(NotypePaper.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(hovering ? Color.vlAccent : NotypePaper.line, lineWidth: hovering ? 1.5 : 1))
        .shadow(color: .black.opacity(hovering ? 0.45 : 0), radius: 15, y: 14)
    }

    private var back: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tile.ask).font(NotypeFont.sans(11)).opacity(0.85)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(tile.short).font(NotypeFont.sans(14, bold: true))
        }
        .foregroundStyle(Color.vlOnAccent)
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.vlAccent))
    }
}

/// Turns a view over around its vertical axis, showing `back` once it's past halfway.
private struct Flip<Back: View>: ViewModifier, Animatable {
    var angle: Double
    let back: Back

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        ZStack {
            content.opacity(angle < 90 ? 1 : 0)
            back
                .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
                .opacity(angle < 90 ? 0 : 1)
        }
        .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
    }
}

// MARK: - Languages

/// notype's wall of AI providers, here the languages Panda speaks: a bento of cards fading out at
/// the bottom.
private struct LanguagesSection: View {
    let page: LandingPage

    private struct Card {
        let col: CGFloat, row: CGFloat, span: CGFloat, rows: CGFloat
        let label: String
        let name: String
        var note: String? = nil
        let fill: Color
        let dark: Bool
    }

    private static let cards: [Card] = [
        Card(col: 0, row: 0, span: 4, rows: 2, label: "DEFAULT", name: "Hinglish", note: "Hindi + English",
             fill: .vlAccent, dark: true),
        Card(col: 4, row: 0, span: 4, rows: 1, label: "HINDI", name: "हिन्दी", fill: NotypePaper.graphite, dark: false),
        Card(col: 8, row: 0, span: 4, rows: 1, label: "ENGLISH", name: "English", fill: NotypePaper.stone, dark: true),
        Card(col: 4, row: 1, span: 5, rows: 1, label: "SPANISH", name: "Español", fill: NotypePaper.deepGreen, dark: false),
        Card(col: 9, row: 1, span: 3, rows: 2, label: "JAPANESE", name: "日本語", fill: NotypePaper.graphite, dark: false),
        Card(col: 0, row: 2, span: 4, rows: 2, label: "FRENCH", name: "Français", fill: NotypePaper.stone, dark: true),
        Card(col: 4, row: 2, span: 5, rows: 1, label: "GERMAN", name: "Deutsch", fill: .vlAccent, dark: true),
        Card(col: 4, row: 3, span: 3, rows: 1, label: "PORTUGUESE", name: "Português", fill: NotypePaper.charcoal, dark: false),
        Card(col: 7, row: 3, span: 4, rows: 1, label: "ITALIAN", name: "Italiano", fill: NotypePaper.stone, dark: true),
        Card(col: 0, row: 4, span: 5, rows: 1, label: "AND", name: "Русский · Nederlands", fill: NotypePaper.graphite, dark: false),
    ]

    var body: some View {
        VStack(spacing: 0) {
            SectionHead(kicker: "Speaks your language",
                        title: [("Your language. ", false), ("Mix it up.", true)],
                        lede: "Hinglish, Hindi, English and eight more.",
                        page: page)
            wall
                .frame(height: 430, alignment: .top)
                .clipped()
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                                             .init(color: .black, location: 0.74), .init(color: .black.opacity(0.45), location: 0.88),
                                             .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .padding(.top, 50)
                .reveal(page.viewport, delay: 0.16)
        }
        .wrap(page)
        .padding(.vertical, Landing.section)
    }

    private var wall: some View {
        let gap: CGFloat = 12
        let rowHeight: CGFloat = 92
        let column = (page.content - 11 * gap) / 12
        return ZStack(alignment: .topLeading) {
            ForEach(Array(Self.cards.enumerated()), id: \.offset) { _, card in
                LanguageCard(label: card.label, name: card.name, note: card.note, fill: card.fill, dark: card.dark)
                    .frame(width: card.span * column + (card.span - 1) * gap,
                           height: card.rows * rowHeight + (card.rows - 1) * gap)
                    .offset(x: card.col * (column + gap), y: card.row * (rowHeight + gap))
            }
        }
        .frame(width: page.content, height: 5 * rowHeight + 4 * gap, alignment: .topLeading)
    }
}

private struct LanguageCard: View {
    let label: String
    let name: String
    let note: String?
    let fill: Color
    let dark: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(NotypeFont.sans(11.5)).tracking(0.46).opacity(0.8)
            Spacer(minLength: 0)
            Text(name).font(NotypeFont.type(26)).tracking(-0.26).lineLimit(1).minimumScaleFactor(0.6)
            if let note {
                Spacer(minLength: 0)
                Text(note).font(NotypeFont.sans(11.5)).tracking(0.46).opacity(0.8)
            }
        }
        .foregroundStyle(dark ? Color.vlOnAccent : NotypePaper.ink)
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(alignment: .topTrailing) {
            Circle().fill(Color.white.opacity(0.08)).frame(width: 140, height: 140).offset(x: 40, y: -40)
        }
        .background(fill)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .strokeBorder(Color.white.opacity(dark ? 0 : 0.06), lineWidth: 1))
        .rotationEffect(.degrees(hovering ? -0.5 : 0))
        .offset(y: hovering ? -4 : 0)
        .onHover { inside in withAnimation(.landing(0.6)) { hovering = inside } }
    }
}

// MARK: - Privacy

private struct PrivacySection: View {
    let page: LandingPage

    private static let cards = [
        ("01", "No audio kept", "Only the words."),
        ("02", "No bot in the call", "It listens on your Mac."),
        ("03", "Your notes, your account", "Sync off any time."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            SectionHead(kicker: "Privacy",
                        title: [("Your calls. Your notes. ", false), ("Your Mac.", true)],
                        page: page)
            HStack(alignment: .top, spacing: 16) {
                ForEach(Array(Self.cards.enumerated()), id: \.offset) { i, card in
                    PrivacyCard(number: card.0, title: card.1, text: card.2)
                        .reveal(page.viewport, delay: 0.08 * Double(i + 1))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 50)
        }
        .wrap(page)
        .padding(.top, 40)
        .padding(.bottom, Landing.section)
    }
}

private struct PrivacyCard: View {
    let number: String
    let title: String
    let text: String
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(number).font(NotypeFont.sans(12)).foregroundStyle(NotypePaper.accentInk)
            Text(title)
                .font(NotypeFont.type(26))
                .tracking(-0.26)
                .foregroundStyle(NotypePaper.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 26)
                .padding(.bottom, 6)
            Text(text)
                .font(NotypeFont.sans(15))
                .foregroundStyle(NotypePaper.muted)
                .lineSpacing(NotypeFont.lineGap(15))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(NotypePaper.raised))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(NotypePaper.line, lineWidth: 1))
        .shadow(color: .black.opacity(hovering ? 0.5 : 0), radius: 25, y: 30)
        .offset(y: hovering ? -5 : 0)
        .onHover { inside in withAnimation(.landing(0.6)) { hovering = inside } }
    }
}

// MARK: - FAQ

private struct FAQSection: View {
    let page: LandingPage
    @State private var open: Set<Int> = []

    private static let items: [(String, String)] = [
        ("Does AgentPanda keep a recording of my meetings?",
         "No. Only the transcript and notes are kept."),
        ("Do I have to add a bot to my calls?",
         "No. AgentPanda listens on your Mac."),
        ("Which languages does it understand?",
         "Hinglish, Hindi, English and eight more."),
        ("How does AgentPanda know who's speaking?",
         "In Google Meet, the free AgentPanda Chrome extension tells it."),
        ("Is there a limit?",
         "12 hours of transcription a day, reset at midnight India time."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            SectionHead(kicker: "FAQ", title: [("Questions, answered.", false)], page: page)
            VStack(spacing: 0) {
                ForEach(Array(Self.items.enumerated()), id: \.offset) { i, item in
                    FAQRow(question: item.0, answer: item.1, open: open.contains(i)) {
                        withAnimation(.landing(0.6)) {
                            if open.contains(i) { open.remove(i) } else { open.insert(i) }
                        }
                    }
                }
            }
            .frame(maxWidth: 780)
            .padding(.top, 46)
            .reveal(page.viewport, delay: 0.16)
        }
        .wrap(page)
        .padding(.top, 40)
        .padding(.bottom, Landing.section)
    }
}

private struct FAQRow: View {
    let question: String
    let answer: String
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 16) {
                    Text(question)
                        .font(NotypeFont.type(24))
                        .tracking(-0.24)
                        .foregroundStyle(NotypePaper.ink)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    PlusMark(open: open)
                }
                .padding(.vertical, 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(answer)
                    .font(NotypeFont.sans(16))
                    .foregroundStyle(NotypePaper.muted)
                    .lineSpacing(NotypeFont.lineGap(16))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, 40)
                    .padding(.bottom, 22)
                    .transition(.opacity.combined(with: .offset(y: 14)))
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(NotypePaper.line).frame(height: 1) }
    }
}

/// A plus in a ring that turns into a cross when its answer is open.
private struct PlusMark: View {
    let open: Bool

    var body: some View {
        ZStack {
            Circle().fill(open ? NotypePaper.raised : .clear)
            Circle().strokeBorder(NotypePaper.line, lineWidth: 1)
            Rectangle().fill(NotypePaper.ink).frame(width: 11, height: 1.6)
            Rectangle().fill(NotypePaper.ink).frame(width: 1.6, height: 11)
        }
        .frame(width: 28, height: 28)
        .rotationEffect(.degrees(open ? 45 : 0))
        .animation(.landing(0.5), value: open)
    }
}

// MARK: - Closing banner

private struct ClosingBanner: View {
    let page: LandingPage
    let onStart: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
                let p = notypeSwing(timeline.date.timeIntervalSinceReferenceDate, period: 10)
                PandaAppIcon(size: 108, animated: true)
                    .rotationEffect(.degrees(-4 + 7 * p))
                    .offset(y: -6 * p)
            }
            .frame(width: 108, height: 108)
            .padding(.bottom, 12)
            notypeHeadline(page.titleSize, [("Your calls, chats and mail.\nWritten by your voice.", false)])
                .foregroundStyle(Color.vlOnAccent)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            NotypeButton(title: "Open AgentPanda. It's free.", kind: .onAccent, action: onStart)
                .padding(.top, 30)
        }
        .padding(.vertical, 80)
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(Color.vlAccent))
        .reveal(page.viewport)
        .wrap(page)
    }
}

// MARK: - Footer

/// notype's footer: the logo and a line, four columns of links, the small print, and the name in
/// giant faded letters cut off by the bottom of the page.
private struct LandingFooter: View {
    let page: LandingPage
    let onJump: (LandingView.Anchor) -> Void

    private enum Link {
        case jump(LandingView.Anchor)
        case web(String)
    }

    private static let columns: [(String, [(String, Link)])] = [
        ("Product", [("How it works", .jump(.how)), ("Meeting notes", .jump(.notes)),
                     ("Languages", .jump(.languages)), ("Privacy", .jump(.privacy))]),
        ("Use cases", [("Developers", .jump(.voice)), ("Founders", .jump(.notes)),
                       ("Sales", .jump(.notes)), ("Students", .jump(.voice))]),
        ("Resources", [("VocalLabs", .web("https://www.vocallabs.ai")), ("Email support", .web("mailto:support@vocallabs.ai")),
                       ("Contact", .web("https://www.vocallabs.ai/contact"))]),
        ("Legal", [("Privacy policy", .web("https://www.vocallabs.ai/privacy-policy")),
                   ("Terms", .web("https://www.vocallabs.ai/terms-and-conditions"))]),
    ]

    var body: some View {
        let giant = min(330, max(90, page.width * 0.23))
        // notype's grid: the logo's column 1.4 shares, each link column one.
        let unit = (page.content - 4 * 30) / 5.4
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 30) {
                VStack(alignment: .leading, spacing: 14) {
                    Button { onJump(.top) } label: {
                        HStack(spacing: 9) {
                            AgentPandaMark(size: 28)
                            Text("AgentPanda")
                                .font(NotypeFont.serif(25))
                                .tracking(-0.5)
                                .foregroundStyle(NotypePaper.ink)
                        }
                    }
                    .buttonStyle(.plain)
                    Text("You talk. AgentPanda writes.")
                        .font(NotypeFont.sans(14.5))
                        .foregroundStyle(NotypePaper.muted)
                        .lineSpacing(NotypeFont.lineGap(14.5))
                        .frame(maxWidth: 260, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: unit * 1.4, alignment: .leading)
                ForEach(Self.columns, id: \.0) { column in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(column.0)
                            .font(NotypeFont.sans(13, bold: true))
                            .textCase(.uppercase)
                            .tracking(13 * 0.08)
                            .foregroundStyle(NotypePaper.ink)
                            .padding(.bottom, 6)
                        ForEach(column.1, id: \.0) { link in
                            FooterLink(title: link.0) { open(link.1) }
                        }
                    }
                    .frame(width: unit, alignment: .leading)
                }
            }
            HStack {
                Text("© \(String(Calendar.current.component(.year, from: Date()))) VocalLabs. AgentPanda for Mac.")
                Spacer()
                Text("Made in India.")
            }
            .font(NotypeFont.sans(13))
            .foregroundStyle(NotypePaper.muted)
            .padding(.top, 22)
            .overlay(alignment: .top) { Rectangle().fill(NotypePaper.line).frame(height: 1) }
            .padding(.top, 60)
            // notype sets the word on a 0.78 em line, so with EB Garamond (1.305 em tall, baseline
            // 1.007 em down) the baseline sits 0.745 em into its box, and the page ends 40 pt below
            // the box, cutting off the "p"'s tail. Same here, so nothing empty is left below it.
            Text("agentpanda")
                .font(NotypeFont.serif(giant, medium: false))
                .tracking(-giant * 0.04)
                .foregroundStyle(NotypePaper.giant)
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .frame(maxWidth: .infinity)
                .frame(height: giant * 1.305, alignment: .top)
                .offset(y: -giant * 0.2625)
                .frame(height: giant * 0.78 + 40, alignment: .top)
                .clipped()
                .padding(.top, 40)
        }
        .wrap(page)
        .padding(.top, 80)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) { Rectangle().fill(NotypePaper.line).frame(height: 1) }
        .padding(.top, Landing.section)
    }

    private func open(_ link: Link) {
        switch link {
        case .jump(let anchor): onJump(anchor)
        case .web(let address): if let url = URL(string: address) { NSWorkspace.shared.open(url) }
        }
    }
}

private struct FooterLink: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title).font(NotypeFont.sans(14.5)).foregroundStyle(hovering ? NotypePaper.accentInk : NotypePaper.muted)
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(.easeOut(duration: 0.2)) { hovering = inside } }
    }
}
