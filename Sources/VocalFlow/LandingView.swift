import AppKit
import SwiftUI

/// The first step of `OnboardingFlow` while signed out: a scrolling landing page laid out like
/// granola.ai (the user's request, 2026-12-19; see "Granola's layout" below), in Panda's theme, on a
/// plain background (no pixel jungle or climbing panda since the user's review that day). "Get started"
/// moves on to sign-in.
struct LandingView: View {
    @ObservedObject var appState: AppState
    let onStart: () -> Void

    enum Anchor: String, CaseIterable {
        case how = "How it works", features = "Features", faq = "FAQ"
    }

    static let headerHeight: CGFloat = 74
    static let contentWidth: CGFloat = 1100
    /// How far the page is scrolled, for the panda. A plain object the panda reads on every frame,
    /// so scrolling doesn't re-render the page.
    @State private var scroll = LandingScroll()
    /// Past the top: the header becomes a floating pill.
    @State private var scrolled = false

    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        LandingHero(hotkey: hotkey, viewport: geo.size.height, scroll: scroll, onStart: onStart)
                            .id("top")
                        WorksWithStrip(viewport: geo.size.height)
                        MomentsSection(viewport: geo.size.height).id(Anchor.how)
                        StatementSection(viewport: geo.size.height)
                        AskStack(viewport: geo.size.height)
                        FeatureRows(hotkey: hotkey, viewport: geo.size.height).id(Anchor.features)
                        FAQSection(viewport: geo.size.height).id(Anchor.faq)
                        ClosingSection(viewport: geo.size.height, onStart: onStart)
                        LandingFooter(scroll: scroll, onTop: { top(proxy) })
                    }
                    .padding(.top, Self.headerHeight)
                    .background(GeometryReader { content in
                        let top = content.frame(in: .named(LandingReveal.space)).minY
                        let scrollable = max(1, content.size.height - geo.size.height)
                        Color.clear
                            .onAppear { scroll.offset = max(0, -top); scroll.maxOffset = scrollable }
                            .onChange(of: top) { value in
                                scroll.offset = max(0, -value)
                                // Only crossing the line re-renders the page (the header turns into a pill).
                                let past = scroll.offset > 24
                                if past != scrolled { scrolled = past }
                            }
                            .onChange(of: scrollable) { scroll.maxOffset = $0 }
                    })
                }
                .coordinateSpace(name: LandingReveal.space)
                .scrollIndicators(.never)
                .overlay(alignment: .top) {
                    LandingHeader(scrolled: scrolled, onJump: { jump(proxy, $0) }, onTop: { top(proxy) })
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

/// Colours for the feature panels and the app cards: warm dark surfaces a step above the page,
/// with hairline borders (the theme's agentropic.ai palette).
private enum Paper {
    static let bg = Color(hex: 0x191917)
    static let card = Color(hex: 0x1F1F1C)
    static let ink = Color(hex: 0xF3EFE4)
    static let inkSoft = Color(hex: 0xB5AF9F)
    static let line = Color(hex: 0x2F2E2A)
    /// Accent text (eyebrows, the new word, bullets): green, light enough for small type.
    static let accentInk = Color(hex: 0x6FC28E)
}

// MARK: - Header

private struct LandingHeader: View {
    let scrolled: Bool
    let onJump: (LandingView.Anchor) -> Void
    let onTop: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onTop) {
                HStack(spacing: 9) {
                    PandaMark(size: 26)
                    Text("Panda").vlHeading(22, weight: .medium)
                        .foregroundStyle(Color.vlTextPrimary)
                }
            }
            .buttonStyle(.plain)
            Spacer()
            ForEach(LandingView.Anchor.allCases, id: \.self) { anchor in
                NavLink(title: anchor.rawValue) { onJump(anchor) }
            }
        }
        .padding(.horizontal, scrolled ? 18 : 0)
        .padding(.vertical, scrolled ? 8 : 0)
        .background(Capsule().fill(Paper.card.opacity(scrolled ? 0.94 : 0)))
        .overlay(Capsule().stroke(Paper.line.opacity(scrolled ? 1 : 0), lineWidth: 1))
        .shadow(color: .black.opacity(scrolled ? 0.35 : 0), radius: 18, y: 6)
        // At the top the logo and links line up with the page's content; scrolled, a centred pill.
        .frame(maxWidth: scrolled ? 860 : Landing.readable)
        .padding(.horizontal, scrolled ? 24 : Landing.side)
        .padding(.top, 28) // clear of the traffic lights
        .frame(height: LandingView.headerHeight + (scrolled ? 8 : 0))
        .frame(maxWidth: .infinity)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: scrolled)
    }
}

private struct NavLink: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .vlLabel(12)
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

/// How far the landing page is scrolled, and how far it can scroll.
private final class LandingScroll {
    var offset: CGFloat = 0
    /// How far past the end the page is pulled (the scroll's bounce), for the footer's art strip.
    var overscroll: CGFloat { max(0, offset - maxOffset) }
    var maxOffset: CGFloat = 1
}

// MARK: - Showcase: app cards around a headline

/// A small live waveform: Panda is listening.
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

// MARK: - Feature panels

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
                    Text(title).font(.vl(12.5, .semibold)).foregroundStyle(Paper.ink)
                    Text(subtitle).font(.vl(10.5)).foregroundStyle(Paper.inkSoft)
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
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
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
                    .font(.vl(16))
                    .foregroundStyle(Paper.ink)
                    .frame(height: 22, alignment: .leading)
                HStack(spacing: 8) {
                    PandaMark(size: 18)
                    Text("Saved to your dictionary").font(.vl(12, .semibold)).foregroundStyle(Paper.ink)
                    Text("Kunaal").font(.vl(12)).foregroundStyle(Paper.inkSoft)
                    Image(systemName: "checkmark").font(.vl(10, .bold)).foregroundStyle(Color(hex: 0x2E9E5B))
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(Paper.card))
                .overlay(Capsule().stroke(Paper.line, lineWidth: 1))
                .opacity(saved ? 1 : 0)
                .scaleEffect(saved ? 1 : 0.85, anchor: .leading)
                .animation(.spring(response: 0.4, dampingFraction: 0.7), value: saved)

                HStack(spacing: 10) {
                    Rectangle().fill(Paper.line).frame(height: 1)
                    Text("YOUR DICTIONARY").font(.vlMono(10, .medium)).tracking(1.4)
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
            .font(.vl(12.5, new ? .semibold : .regular))
            .foregroundStyle(new ? Paper.accentInk : Paper.ink)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(new ? Color.vlAccent.opacity(0.16) : Paper.card))
            .overlay(Capsule().stroke(new ? Color.vlAccent.opacity(0.6) : Paper.line, lineWidth: 1))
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
                .font(.vl(11.5, .semibold))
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
                    Text("PANDA NOTES").font(.vlMono(10, .medium)).tracking(1.4)
                        .foregroundStyle(Paper.accentInk).fixedSize()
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
                .font(.vl(10.5, .semibold))
                .foregroundStyle(me ? Color.vlOnAccent : Paper.ink)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(me ? Color.vlAccent : Paper.line))
                .frame(width: 48, alignment: .leading)
            Text(text).font(.vl(13.5)).foregroundStyle(Paper.ink)
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("•").foregroundStyle(Paper.accentInk)
            Text(text).font(.vl(13.5, .medium)).foregroundStyle(Paper.ink)
        }
    }
}

// MARK: - Languages

/// One turn of the languages section: what was said, what Panda typed, and which way it went.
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

/// The example: the words coming in as they're said (with a live waveform), a rule, then Panda's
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
                    Image(systemName: "waveform").font(.vl(10, .semibold)).foregroundStyle(Color.vlAccent)
                }
                Text(example.label).font(.vl(12, .semibold)).foregroundStyle(Color.vlAccent)
            }
            Text("“\(part(example.said, heard))”")
                .font(.vl(18))
                .foregroundStyle(Color.vlTextSecondary)
                .frame(height: 26, alignment: .leading)
            Rectangle().fill(Color.vlCardBorder).frame(height: 1)
            (Text(part(example.typed, typed)) + caret)
                .vlHeading(30, weight: .medium)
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

// MARK: - Footer

// MARK: - Shared pieces

private struct GetStartedButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: "waveform").font(.vl(13, .bold))
                Text("Get started").font(.vlMono(14, .medium)).textCase(.uppercase).tracking(1)
                Image(systemName: "arrow.right").font(.vl(13, .bold)).offset(x: hovering ? 3 : 0)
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
            Image(systemName: icon).font(.vl(10.5, .semibold)).foregroundStyle(Color.vlAccent)
            Text(text).font(.vl(12.5)).foregroundStyle(Color.vlTextPrimary)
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

// MARK: - Granola's layout (2026-12-19)
//
// The user asked for granola.ai's landing page with the same scroll animations. This follows its
// layout and motion in Panda's dark theme, with Panda's own words, mockups and art (no Granola
// copy, logos or images):
// - Hero: announcement pill, headline, two-line subhead, CTA, value props, and a live note demo
//   (rough notes → "Transcribing" → "Enhancing" → enhanced notes) with art tiles drifting around it.
// - A "works with" marquee.
// - Before / During / After, pinned while the page scrolls through it.
// - "Ask / your / meetings." with a typed question.
// - Who it's for (use cases, not testimonials), feature rows, an FAQ accordion, a closing call
//   to action and the footer.

private enum Landing {
    /// Every section's content width, and its side and vertical padding, so edges line up.
    static let readable: CGFloat = 1240
    static let side: CGFloat = 40
    /// Above and below each section, so two sections sit twice this apart.
    static let section: CGFloat = 56
}

/// The page's photos (`Resources/Landing`): CC0 and public-domain photos from Wikimedia Commons,
/// with their sources in `CREDITS.txt`. The user asked for real images instead of drawn art.
@MainActor
enum LandingPhotos {
    /// For the footer strip: meetings and desks taking turns.
    static let names = ["meeting-laptop", "typing", "meeting-table", "notebook", "meeting-room", "desk-coffee",
                        "meeting-cafe", "laptop-notes", "conference-room", "teacup"]
    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String) -> NSImage? {
        if let cached = cache[name] { return cached }
        let bundled = Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: "Landing")
        // `swift run` / tests have no app bundle: read them from the repo.
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Landing/\(name).jpg")
        guard let image = NSImage(contentsOf: bundled ?? repo) else { return nil }
        cache[name] = image
        return image
    }
}

/// One of `LandingPhotos`, filling whatever frame it's given and cropped to it (a plain card if
/// it's missing). It takes the size it's offered, so a wide photo never pushes its row wider.
struct LandingPhoto: View {
    let name: String

    var body: some View {
        Color.clear
            .overlay {
                if let image = LandingPhotos.image(name) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Paper.card
                }
            }
            .clipped()
    }
}

// MARK: Hero

/// Two screens tall: on the left the headline, then "Effortless notes" as the page scrolls; on the
/// right the note demo stays put the whole way (Granola's hero in the user's recording).
private struct LandingHero: View {
    let hotkey: String
    let viewport: CGFloat
    let scroll: LandingScroll
    let onStart: () -> Void
    @State private var appeared = false
    @State private var top: CGFloat = .infinity

    var body: some View {
        let screen = max(560, viewport - LandingView.headerHeight)
        // The headline's screen, and the "Effortless notes" stretch the demo stays pinned through.
        let introHeight = min(screen, 680)
        let effortHeight = min(screen, 480)
        let pin = top.isFinite ? min(effortHeight, max(0, LandingView.headerHeight - top)) : 0
        HStack(alignment: .top, spacing: 56) {
            VStack(alignment: .leading, spacing: 0) {
                intro.frame(height: introHeight, alignment: .center)
                EffortlessPanel(viewport: viewport).frame(height: effortHeight, alignment: .center)
            }
            .frame(width: 520, alignment: .leading)

            GeometryReader { column in
                // Fills its column: smaller on a narrow window, up to a fifth bigger on a wide one.
                HeroDemoStage(scroll: scroll)
                    .scaleEffect(min(1.2, column.size.width / HeroDemoStage.width), anchor: .leading)
                    .frame(width: column.size.width, height: column.size.height, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            .frame(height: introHeight)
            .offset(y: pin)
            .rise(appeared, 0.30)
        }
        .frame(maxWidth: Landing.readable)
        .padding(.horizontal, Landing.side)
        .frame(maxWidth: .infinity)
        .trackTop($top)
        .onAppear { appeared = true }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 20) {
            AnnouncementPill().rise(appeared, 0.02)
            VStack(alignment: .leading, spacing: -8) {
                Text("The AI notepad").foregroundStyle(Color.vlTextPrimary)
                Text("that speaks").foregroundStyle(Color.vlTextPrimary)
                SpokenLanguage()
            }
            .vlHeading(70)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .rise(appeared, 0.10)
            Text("Panda writes up your meetings and types wherever you talk. No bots in your calls. No audio kept.")
                .font(.vl(19))
                .foregroundStyle(Color.vlTextSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .rise(appeared, 0.18)
            GetStartedButton(action: onStart)
                .keyboardShortcut(.defaultAction)
                .padding(.top, 4)
                .rise(appeared, 0.26)
            Text("Free for Mac · Hold \(hotkey) to dictate in any app")
                .font(.vl(12.5))
                .foregroundStyle(Color.vlTextSecondary)
                .rise(appeared, 0.30)
            HeroValueProps().padding(.top, 10).rise(appeared, 0.36)
        }
    }
}

/// The headline's last word: the languages Panda speaks, one after another, each rolling up into
/// place. The user pointed out it isn't only Hinglish (2026-12-19).
private struct SpokenLanguage: View {
    private static let names = ["Hinglish", "हिन्दी", "English", "Español", "Français", "Deutsch",
                                "Português", "Italiano", "Nederlands", "Русский", "日本語"]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2.2)) { timeline in
            let index = reduceMotion ? 0 : Int(timeline.date.timeIntervalSinceReferenceDate / 2.2) % Self.names.count
            Text(Self.names[index] + ".")
                .foregroundStyle(Color.vlAccent)
                .id(index)
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                        removal: .move(edge: .top).combined(with: .opacity)))
                .animation(.spring(response: 0.5, dampingFraction: 0.85), value: index)
        }
        .frame(height: 84, alignment: .leading)
        .clipped()
    }
}

private struct AnnouncementPill: View {
    var body: some View {
        HStack(spacing: 8) {
            Text("New").font(.vlMono(10.5, .medium)).textCase(.uppercase)
                .foregroundStyle(Color.vlOnAccent)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Capsule().fill(Color.vlAccent))
            Text("Real names from Google Meet in your transcripts").font(.vl(12.5)).foregroundStyle(Color.vlTextPrimary)
            Image(systemName: "arrow.right").font(.vl(10.5, .semibold)).foregroundStyle(Color.vlTextSecondary)
        }
        .padding(.leading, 5).padding(.trailing, 12).padding(.vertical, 5)
        .background(Capsule().fill(Paper.card))
        .overlay(Capsule().stroke(Paper.line, lineWidth: 1))
    }
}

private struct HeroValueProps: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            prop("person.crop.circle.badge.xmark", "**No bots** join your calls")
            prop("lock", "**Audio never stored**, only notes")
            prop("checkmark.seal", "**Real names** from Google Meet")
        }
    }

    private func prop(_ icon: String, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.vl(13)).foregroundStyle(Color.vlAccent)
            Text(text).font(.vl(13.5)).foregroundStyle(Color.vlTextSecondary)
        }
    }
}

/// The note demo on a photo of a panda in a tree, with a small call tile; the photo, the note and
/// the tile slide at different speeds as the page scrolls (parallax).
private struct HeroDemoStage: View {
    static let width: CGFloat = 590
    let scroll: LandingScroll
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let y = min(240, scroll.offset)
            ZStack(alignment: .topLeading) {
                LandingPhoto(name: "meeting-laptop")
                    .frame(width: 420, height: 520)
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .offset(x: 170, y: -y * 0.10)
                HeroNoteDemo()
                    .frame(width: 450)
                    .offset(x: 0, y: 70 - y * 0.22)
                CallTile()
                    .frame(width: 140)
                    .offset(x: 450, y: 300 + 5 * sin(t * 0.9) - y * 0.34)
            }
            .frame(width: Self.width, height: 560, alignment: .topLeading)
        }
    }
}

/// Two people on a call, as small tiles (initials, a speaking ring on one).
private struct CallTile: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 10)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let first = Int(t / 2.5) % 2 == 0
            VStack(spacing: 6) {
                face("PS", Color(hex: 0x7DD3FC), speaking: first)
                face("AM", Color(hex: 0xF9A8D4), speaking: !first)
                HStack(spacing: 6) {
                    Circle().fill(Color.vlError).frame(width: 7, height: 7)
                    Text("Recording").font(.vl(10.5)).foregroundStyle(Paper.inkSoft)
                }
                .padding(.top, 2)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 16).fill(Paper.card))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Paper.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
        }
    }

    private func face(_ initials: String, _ color: Color, speaking: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.18))
            Text(initials).font(.vl(20, .medium)).foregroundStyle(color)
        }
        .frame(height: 84)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(speaking ? Color.vlAccent : .clear, lineWidth: 2))
        .animation(.easeInOut(duration: 0.3), value: speaking)
    }
}

/// A meeting note on a loop: rough notes typed while "Transcribing", then "Enhancing notes", then
/// the enhanced notes come in line by line and the toggle moves to "Enhanced".
private struct HeroNoteDemo: View {
    private static let period = 13.0
    private static let rough = ["launch fri?", "pricing → arjun", "email list??"]
    private static let enhanced: [(String, Bool)] = [
        ("Decisions", true), ("Launch moves to Friday", false), ("Pricing page waits on final numbers", false),
        ("Next steps", true), ("Arjun sends the pricing sheet by noon", false), ("Priya drafts the announcement email", false),
    ]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 20)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period)
            let isEnhanced = t > 5.2
            PaperWindow(title: "Weekly launch sync", subtitle: "Today 10:00 · Priya, Arjun") {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        toggle(enhanced: isEnhanced)
                        Spacer()
                        status(t)
                    }
                    ZStack(alignment: .topLeading) {
                        roughNotes(t).opacity(isEnhanced ? 0 : 1)
                        enhancedNotes(t - 5.2).opacity(isEnhanced ? 1 : 0)
                    }
                    .frame(height: 190, alignment: .topLeading)
                    .animation(.easeInOut(duration: 0.35), value: isEnhanced)
                }
            }
        }
    }

    private func toggle(enhanced: Bool) -> some View {
        HStack(spacing: 2) {
            segment("My notes", "pencil", on: !enhanced)
            segment("Enhanced", "sparkles", on: enhanced)
        }
        .padding(3)
        .background(Color.vlSidebarBg, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Paper.line, lineWidth: 1))
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: enhanced)
    }

    private func segment(_ title: String, _ icon: String, on: Bool) -> some View {
        Label(title, systemImage: icon)
            .font(.vl(12, .medium))
            .foregroundStyle(on ? Paper.ink : Paper.inkSoft)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(on ? Paper.line : .clear))
    }

    @ViewBuilder private func status(_ t: Double) -> some View {
        if t < 3.4 {
            HStack(spacing: 6) { Circle().fill(Color.vlError).frame(width: 7, height: 7).opacity(0.5 + 0.5 * abs(sin(t * 3))); Text("Transcribing") }
                .font(.vl(12)).foregroundStyle(Paper.inkSoft)
        } else if t < 5.2 {
            HStack(spacing: 6) { Image(systemName: "sparkles").foregroundStyle(Paper.accentInk); Text("Enhancing notes…") }
                .font(.vl(12)).foregroundStyle(Paper.inkSoft)
        } else {
            HStack(spacing: 6) { Image(systemName: "checkmark").foregroundStyle(Paper.accentInk); Text("Notes ready") }
                .font(.vl(12)).foregroundStyle(Paper.inkSoft)
        }
    }

    private func roughNotes(_ t: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Self.rough.enumerated()), id: \.offset) { i, line in
                let start = 0.3 + Double(i) * 1.0
                let typed = max(0, min(line.count, Int((t - start) * 14)))
                Text(String(line.prefix(typed)) + (typed > 0 && typed < line.count ? "▍" : ""))
                    .font(.vl(15)).foregroundStyle(Paper.ink)
                    .frame(height: 20, alignment: .leading)
            }
        }
    }

    private func enhancedNotes(_ t: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.enhanced.enumerated()), id: \.offset) { i, item in
                let shown = t > Double(i) * 0.35
                Group {
                    if item.1 {
                        Text(item.0).font(.vl(14.5, .semibold)).foregroundStyle(Paper.ink).padding(.top, i == 0 ? 0 : 4)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle().fill(Paper.accentInk).frame(width: 5, height: 5).offset(y: -2)
                            Text(item.0).font(.vl(14)).foregroundStyle(Paper.ink)
                        }
                    }
                }
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : 6)
                .animation(.easeOut(duration: 0.4), value: shown)
            }
        }
    }
}

// MARK: Works with

/// A band a shade lighter than the page: "Works with every call on your Mac" and the call apps'
/// names sliding by, faded at both edges. It rises into place as it scrolls in.
private struct WorksWithStrip: View {
    let viewport: CGFloat
    private static let names = ["Google Meet", "Zoom", "Microsoft Teams", "Slack huddles", "Webex", "FaceTime",
                                "WhatsApp calls", "Discord", "Phone calls on your Mac"]
    @State private var rowWidth: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 28) {
            Text("Works with every call on your Mac").vlHeading(34).foregroundStyle(Color.vlTextPrimary)
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let shift = CGFloat((t * 36).truncatingRemainder(dividingBy: Double(max(1, rowWidth))))
                HStack(spacing: 0) {
                    row.background(GeometryReader { geo in
                        Color.clear.onAppear { rowWidth = geo.size.width }
                    })
                    row
                }
                .offset(x: -shift)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 30)
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                         .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
        }
        .frame(maxWidth: Landing.readable)
        .padding(.vertical, 52)
        .padding(.horizontal, Landing.side)
        .frame(maxWidth: .infinity)
        .background(Paper.card)
        .overlay(alignment: .top) { Rectangle().fill(Paper.line).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Paper.line).frame(height: 1) }
        .reveal(viewport)
    }

    private var row: some View {
        HStack(spacing: 0) {
            ForEach(Self.names, id: \.self) { name in
                HStack(spacing: 0) {
                    Text(name).font(.vl(19, .medium)).foregroundStyle(Color.vlTextPrimary.opacity(0.78))
                    Text("·").font(.vl(19)).foregroundStyle(Color.vlTextSecondary).padding(.horizontal, 22)
                }
                .fixedSize()
            }
        }
    }
}

// MARK: Before / During / After

/// Three moments of a meeting, pinned under the header while the page scrolls through them: the
/// words on the left change stage, and the note on the right grows with it.
private struct MomentsSection: View {
    let viewport: CGFloat
    @State private var top: CGFloat = .infinity

    private struct Moment { let eyebrow: String; let title: String; let text: String }
    private static let moments = [
        Moment(eyebrow: "Before", title: "Walk in prepared.",
               text: "Panda shows what's coming up from your calendar, with what you discussed last time."),
        Moment(eyebrow: "During", title: "Just listen.",
               text: "Jot a word or two. Panda transcribes both sides, puts names to voices and keeps your own notes as you type."),
        Moment(eyebrow: "After", title: "Know what's next.",
               text: "Clean notes in the language you spoke, decisions and owners on top, and the follow-up one click away."),
    ]

    var body: some View {
        let pinned = max(420, viewport - LandingView.headerHeight)
        let height = pinned * 3
        let travel = max(1, height - pinned)
        let pin = top.isFinite ? min(travel, max(0, LandingView.headerHeight - top)) : 0
        let progress = pin / travel
        let stage = min(2, Int(progress * 3))
        ZStack(alignment: .top) {
            Color.clear.frame(height: height)
            HStack(alignment: .center, spacing: 64) {
                stageWords(stage)
                    .frame(width: 420, alignment: .leading)
                MomentMock(stage: stage)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: Landing.readable)
            .frame(height: pinned)
            .offset(y: pin)
            .animation(.spring(response: 0.5, dampingFraction: 0.86), value: stage)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Landing.side)
        .trackTop($top)
    }

    private func stageWords(_ stage: Int) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { i in
                    Text(Self.moments[i].eyebrow)
                        .vlLabel(11.5)
                        .foregroundStyle(i == stage ? Color.vlOnAccent : Color.vlTextSecondary)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(i == stage ? Color.vlAccent : Paper.card))
                        .overlay(Capsule().stroke(i == stage ? Color.clear : Paper.line, lineWidth: 1))
                }
            }
            Text(Self.moments[stage].title)
                .vlHeading(56)
                .foregroundStyle(Color.vlTextPrimary)
                .id("title\(stage)")
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
            Text(Self.moments[stage].text)
                .font(.vl(19))
                .foregroundStyle(Color.vlTextSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .id("text\(stage)")
                .transition(.opacity)
        }
    }
}

/// The right side of Before / During / After: the note on a photo. Each stage's note slides up from
/// below as the last one leaves upward, and the photo behind cross-fades (Granola's stacked cards).
private struct MomentMock: View {
    let stage: Int
    /// Before: the meeting room; during: people meeting; after: the notes on the desk.
    private static let photos = ["meeting-room", "meeting-table", "notebook"]

    var body: some View {
        ZStack {
            LandingPhoto(name: Self.photos[stage])
                .overlay(Color.black.opacity(0.12))
                .id("photo\(stage)")
                .transition(.opacity)
            // A narrower note at the bottom, on the side away from the panda, so the panda shows.
            PaperWindow(title: "Weekly launch sync",
                        subtitle: stage == 0 ? "Starts in 5 min" : stage == 1 ? "Recording · 12:40" : "Ended · 28 min") {
                content.frame(minHeight: 200, alignment: .topLeading)
            }
            .frame(maxWidth: 360)
            .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
            .padding(22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: stage == 2 ? .bottomLeading : .bottomTrailing)
            .id(stage)
            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                    removal: .move(edge: .top).combined(with: .opacity)))
        }
        .frame(height: 600)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    @ViewBuilder private var content: some View {
        switch stage {
        case 0: brief
        case 1: during
        default: after
        }
    }

    private var brief: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Your brief", systemImage: "sparkles").font(.vl(13, .semibold)).foregroundStyle(Paper.accentInk)
            HStack(spacing: 6) {
                ForEach(["Priya Sharma", "Arjun Mehta", "You"], id: \.self) { name in
                    Text(name).font(.vl(12)).foregroundStyle(Paper.ink)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().fill(Paper.line))
                }
            }
            Text("From last time").font(.vl(12.5, .semibold)).foregroundStyle(Paper.inkSoft).padding(.top, 4)
            bullet("Pricing was still open")
            bullet("Landing page ready for review")
            bullet("Priya to share the launch checklist")
        }
    }

    private var during: some View {
        VStack(alignment: .leading, spacing: 10) {
            line("Priya Sharma", "The landing page is ready, we only need final pricing.", Color(hex: 0xF0ABFC))
            line("Arjun Mehta", "I'll send the pricing sheet by noon.", Color(hex: 0x7DD3FC))
            line("You", "Great, then Friday works for the launch.", Color.vlAccent)
            Text("My notes").font(.vl(12, .semibold)).foregroundStyle(Paper.inkSoft).padding(.top, 4)
            Text("launch fri?  ·  pricing → arjun").font(.vl(14)).foregroundStyle(Paper.ink)
        }
    }

    private var after: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Decisions").font(.vl(14, .semibold)).foregroundStyle(Paper.ink)
            bullet("Launch moves to Friday")
            Text("Next steps").font(.vl(14, .semibold)).foregroundStyle(Paper.ink).padding(.top, 2)
            bullet("Arjun: pricing sheet by noon")
            bullet("Priya: announcement email")
            HStack(spacing: 8) {
                ForEach(["Follow-up email", "Action items", "Ask Panda"], id: \.self) { action in
                    Text(action).font(.vl(12, .medium)).foregroundStyle(Paper.ink)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Paper.line))
                }
            }
            .padding(.top, 8)
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(Paper.accentInk).frame(width: 5, height: 5).offset(y: -2)
            Text(text).font(.vl(14)).foregroundStyle(Paper.ink)
        }
    }

    private func line(_ name: String, _ text: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.vl(11.5, .medium)).foregroundStyle(color)
            Text(text).font(.vl(13.5)).foregroundStyle(Paper.ink)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 9).fill(color.opacity(0.13)))
        }
    }
}

// MARK: Ask

/// "Ask / your / meetings." in big stacked words on a full-width green band, next to a question
/// being typed and answered.
private struct AskSection: View {
    let viewport: CGFloat

    var body: some View {
        HStack(alignment: .center, spacing: 70) {
            VStack(alignment: .leading, spacing: -10) {
                Text("Ask")
                Text("your")
                Text("meetings.")
            }
            .vlHeading(92)
            .foregroundStyle(Color.vlOnAccent)
            .reveal(viewport)
            Spacer(minLength: 0)
            AskDemo()
                .frame(maxWidth: 460)
                .reveal(viewport, delay: 0.15)
        }
        .frame(maxWidth: Landing.readable)
        .padding(.vertical, Landing.section)
        .padding(.horizontal, Landing.side)
        .frame(maxWidth: .infinity)
        .background(Color.vlAccent)
    }
}

private struct AskDemo: View {
    private static let period = 9.0
    private static let question = "What did we decide about pricing?"
    private static let answer = "Arjun sends the final pricing sheet by noon, and the launch moves to Friday."

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 20)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period)
            let typed = max(0, min(Self.question.count, Int(t * 18)))
            let answered = t > 2.8
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").foregroundStyle(Paper.accentInk)
                    Text(String(Self.question.prefix(typed)) + (typed < Self.question.count ? "▍" : ""))
                        .font(.vl(15)).foregroundStyle(Paper.ink)
                    Spacer()
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14).fill(Paper.card))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Paper.line, lineWidth: 1))
                HStack(spacing: 6) {
                    ForEach(["Team stand-ups", "This week", "With Priya"], id: \.self) { chip in
                        Text(chip).font(.vl(11.5, .medium)).foregroundStyle(Color.vlOnAccent.opacity(0.8))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Capsule().stroke(Color.vlOnAccent.opacity(0.35), lineWidth: 1))
                    }
                }
                Text(Self.answer)
                    .font(.vl(15)).foregroundStyle(Paper.ink).lineSpacing(3)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Paper.bg))
                    .opacity(answered ? 1 : 0)
                    .offset(y: answered ? 0 : 8)
                    .animation(.easeOut(duration: 0.45), value: answered)
            }
        }
    }
}

// MARK: Who it's for

private struct ForWhoSection: View {
    let viewport: CGFloat

    private struct UseCase { let icon: String; let title: String; let text: String }
    private static let cases = [
        UseCase(icon: "chart.line.uptrend.xyaxis", title: "Founders", text: "Investor and customer calls in Hinglish, written up before the next one starts."),
        UseCase(icon: "phone.arrow.up.right", title: "Sales", text: "Every call's next steps and who owns them, without typing during the call."),
        UseCase(icon: "person.2", title: "Recruiters", text: "Interview notes that say who said what, from Google Meet's own names."),
        UseCase(icon: "pencil.and.scribble", title: "Writers & students", text: "Hold a key and talk: essays, scripts and messages in any app."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Who it's for").vlLabel(11.5).foregroundStyle(Paper.accentInk)
                Text("For people who talk for a living").vlHeading(48).foregroundStyle(Color.vlTextPrimary)
            }
            .reveal(viewport)
            HStack(alignment: .top, spacing: 16) {
                ForEach(Array(Self.cases.enumerated()), id: \.offset) { i, item in
                    VStack(alignment: .leading, spacing: 12) {
                        Image(systemName: item.icon).font(.vl(18)).foregroundStyle(Paper.accentInk)
                            .frame(width: 40, height: 40)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Paper.line))
                        Text(item.title).font(.vl(19, .semibold)).foregroundStyle(Paper.ink)
                        Text(item.text).font(.vl(14)).foregroundStyle(Paper.inkSoft).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, minHeight: 210, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Paper.card))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Paper.line, lineWidth: 1))
                    .reveal(viewport, delay: 0.08 * Double(i))
                }
            }
        }
        .frame(maxWidth: Landing.readable)
        .padding(.vertical, Landing.section)
        .padding(.horizontal, Landing.side)
        .frame(maxWidth: .infinity)
    }
}

// MARK: Features

private struct FeatureRows: View {
    let hotkey: String
    let viewport: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Features").vlLabel(11.5).foregroundStyle(Paper.accentInk)
                Text("Small app. Big memory.").vlHeading(48).foregroundStyle(Color.vlTextPrimary)
            }
            .padding(.bottom, 36)
            .reveal(viewport)

            row("Dictation in any app",
                "Hold \(hotkey), speak, let go. Your words appear where the cursor is: mail, Slack, docs, code.", photo: "typing") {
                DictationMini(hotkey: hotkey)
            }
            row("Your words, spelled right",
                "Names, places and team jargon. Correct a word once and Panda remembers it.", photo: "laptop-notes") {
                PaperWindow(title: "Notes", subtitle: "Weekly plan") { DictionaryDemo() }
            }
            row("Real names from Google Meet",
                "With the free Chrome extension, every line says who said it. No bot joins the call.", photo: "meeting-laptop") {
                PaperWindow(title: "Weekly sync", subtitle: "Transcript") { MeetingDemo() }
            }
            row("Hinglish, Hindi and more languages",
                "Speak the way you speak. Notes come back in the language of the meeting.", photo: "meeting-cafe") {
                PaperWindow(title: "Notes", subtitle: "Any language") { LanguageLoop() }
            }
            row("Notes in your account",
                "Each meeting's notes and transcript go to your account, so your other tools can read them.",
                photo: "desk-coffee", last: true) {
                SyncMini()
            }
        }
        .frame(maxWidth: Landing.readable)
        .padding(.vertical, Landing.section)
        .padding(.horizontal, Landing.side)
        .frame(maxWidth: .infinity)
    }

    private func row<Visual: View>(_ title: String, _ text: String, photo: String, last: Bool = false,
                                   @ViewBuilder visual: () -> Visual) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(Paper.line).frame(height: 1)
            HStack(alignment: .center, spacing: 56) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).vlHeading(32).foregroundStyle(Color.vlTextPrimary)
                    Text(text).font(.vl(17.5)).foregroundStyle(Color.vlTextSecondary).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 420, alignment: .leading)
                // The product on a photo, as Granola's feature rows do.
                ZStack {
                    LandingPhoto(name: photo)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .overlay(Color.black.opacity(0.18))
                    visual()
                        .frame(maxWidth: 520)
                        .padding(28)
                        .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
                }
                .frame(maxWidth: .infinity, minHeight: 400)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 28)
            .reveal(viewport)
            if last { Rectangle().fill(Paper.line).frame(height: 1) }
        }
    }
}

/// Holding the hotkey and the words landing in a message field, on a loop.
private struct DictationMini: View {
    let hotkey: String
    private static let text = "Can we push the launch to Friday? Pricing will be final by noon."

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 20)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 8)
            let holding = t > 0.6 && t < 3.6
            let shown = t > 3.8 ? Self.text.count : 0
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Text(hotkey).font(.vlMono(13, .medium)).foregroundStyle(holding ? Color.vlOnAccent : Paper.ink)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(holding ? Color.vlAccent : Paper.line))
                        .scaleEffect(holding ? 0.96 : 1)
                    if holding {
                        HStack(spacing: 3) {
                            ForEach(0..<8, id: \.self) { i in
                                Capsule().fill(Color.vlAccent)
                                    .frame(width: 3, height: 6 + 14 * abs(sin(t * 6 + Double(i))))
                            }
                        }
                        Text("Listening…").font(.vl(12.5)).foregroundStyle(Paper.inkSoft)
                    }
                    Spacer()
                }
                .frame(height: 32)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Message #launch").font(.vl(11.5)).foregroundStyle(Paper.inkSoft)
                    Text(String(Self.text.prefix(shown)).isEmpty ? " " : String(Self.text.prefix(shown)))
                        .font(.vl(15)).foregroundStyle(Paper.ink)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                        .animation(.easeOut(duration: 0.3), value: shown)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12).fill(Paper.card))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Paper.line, lineWidth: 1))
            }
        }
    }
}

/// The language demo cycling through examples (as the old Languages section did).
private struct LanguageLoop: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 30)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let turns = Int(t / LanguageExample.turn)
            let example = LanguageExample.all[turns % LanguageExample.all.count]
            LanguageDemo(example: example, into: t - Double(turns) * LanguageExample.turn, time: t)
                .id(turns)
                .transition(.opacity)
                .animation(.easeInOut(duration: 0.35), value: turns)
        }
    }
}

/// A note going up to the account: a row with a check.
private struct SyncMini: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach([("Weekly launch sync", "Synced"), ("Investor call", "Synced"), ("Interview: design lead", "Syncing…")], id: \.0) { item in
                HStack(spacing: 12) {
                    Image(systemName: "doc.text").foregroundStyle(Paper.inkSoft)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Paper.line))
                    Text(item.0).font(.vl(14.5, .medium)).foregroundStyle(Paper.ink)
                    Spacer()
                    Label(item.1, systemImage: item.1 == "Synced" ? "checkmark.icloud" : "arrow.triangle.2.circlepath")
                        .font(.vl(12)).foregroundStyle(item.1 == "Synced" ? Paper.accentInk : Paper.inkSoft)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Paper.card))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Paper.line, lineWidth: 1))
            }
        }
    }
}

// MARK: FAQ

private struct FAQSection: View {
    let viewport: CGFloat
    @State private var open: Int? = 0

    private static let items: [(String, String)] = [
        ("Does Panda keep a recording of my meetings?",
         "No. Meetings are transcribed as they happen; only the transcript and the notes are kept, never the audio."),
        ("Do I have to add a bot to my calls?",
         "No. Panda listens on your Mac, so it works with any call app and nobody sees a bot join."),
        ("Which languages does it understand?",
         "English, Hindi and Hinglish, plus Spanish, French, German, Portuguese, Italian, Dutch, Russian and Japanese. Notes come back in the language you spoke."),
        ("How does Panda know who's speaking?",
         "In Google Meet, the free Panda extension for Chrome tells the app whose tile is lighting up, and Panda matches that to the transcript."),
        ("Is there a limit?",
         "Each account gets 12 hours of transcription and 1,000 AI requests a day, reset at midnight India time."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("Good questions").vlHeading(48).foregroundStyle(Color.vlTextPrimary).reveal(viewport)
            VStack(spacing: 0) {
                ForEach(Array(Self.items.enumerated()), id: \.offset) { i, item in
                    Rectangle().fill(Paper.line).frame(height: 1)
                    Button {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { open = open == i ? nil : i }
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(item.0).font(.vl(18, .medium)).foregroundStyle(Color.vlTextPrimary)
                                Spacer()
                                Image(systemName: "plus").font(.vl(14, .medium)).foregroundStyle(Color.vlTextSecondary)
                                    .rotationEffect(.degrees(open == i ? 45 : 0))
                            }
                            if open == i {
                                Text(item.1).font(.vl(15)).foregroundStyle(Color.vlTextSecondary).lineSpacing(3)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                        .padding(.vertical, 20)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Rectangle().fill(Paper.line).frame(height: 1)
            }
            .reveal(viewport, delay: 0.1)
        }
        .frame(maxWidth: Landing.readable)
        .padding(.vertical, Landing.section)
        .padding(.horizontal, Landing.side)
        .frame(maxWidth: .infinity)
    }
}

// MARK: Closing

/// The closing call to action on a card between two photos, rising into place as it scrolls in.
private struct ClosingSection: View {
    let viewport: CGFloat
    let onStart: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            LandingPhoto(name: "conference-room")
            card.frame(width: 580)
            LandingPhoto(name: "meeting-table")
        }
        .frame(height: 520)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Paper.line, lineWidth: 1))
        .frame(maxWidth: Landing.readable)
        .reveal(viewport)
        .padding(.vertical, Landing.section)
        .padding(.horizontal, Landing.side)
        .frame(maxWidth: .infinity)
    }

    private var card: some View {
        VStack(spacing: 18) {
            TimelineView(.periodic(from: .now, by: 1.0 / 30)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                PandaAppIcon(size: 78)
                    .offset(y: 4 * sin(t * 1.1))
                    .shadow(color: Color.vlAccent.opacity(0.25), radius: 22)
            }
            .frame(width: 90, height: 90)
            Text("Your next meeting\nwrites itself.")
                .vlHeading(48)
                .foregroundStyle(Color.vlTextPrimary)
                .multilineTextAlignment(.center)
            Text("Free for Mac. Takes a minute to set up.")
                .font(.vl(15)).foregroundStyle(Color.vlTextSecondary)
            GetStartedButton(action: onStart)
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Paper.bg)
    }
}

// MARK: Footer

/// The footer, after the recording the user sent (2026-12-19): link columns, then a giant
/// "panda" wordmark on the bottom edge. Pulling past the end of the page (the scroll's bounce), or
/// hovering the wordmark, brings up a strip of photos under it, and they change with every bit of
/// scroll.
private struct LandingFooter: View {
    let scroll: LandingScroll
    let onTop: () -> Void
    @State private var hovering = false

    private static let columns: [(String, [(String, String)])] = [
        ("Product", [("Dictation", "https://www.vocallabs.ai/vocalflow"), ("Meeting notes", "https://www.vocallabs.ai/vocalflow"),
                     ("Panda for Google Meet", "https://www.vocallabs.ai/vocalflow")]),
        ("Company", [("VocalLabs", "https://www.vocallabs.ai"), ("Contact", "https://www.vocallabs.ai/contact")]),
        ("Legal", [("Privacy policy", "https://www.vocallabs.ai/privacy-policy"),
                   ("Terms", "https://www.vocallabs.ai/terms-and-conditions")]),
        ("Help", [("Email support", "mailto:support@vocallabs.ai")]),
    ]

    var body: some View {
        VStack(spacing: 0) {
            links
                .frame(maxWidth: Landing.readable)
                .padding(.horizontal, Landing.side)
                .frame(maxWidth: .infinity)
            // Edge to edge, as wide as the window (the user's request).
            FooterWordmark(scroll: scroll, hovering: hovering)
                .padding(.top, 36)
                .onHover { hovering = $0 }
        }
        .padding(.top, 70)
        .frame(maxWidth: .infinity)
        .background(Color.vlWindowBg)
        .overlay(alignment: .top) { Rectangle().fill(Color.vlCardBorder).frame(height: 1) }
    }

    private var links: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 48) {
                VStack(alignment: .leading, spacing: 10) {
                    Button(action: onTop) {
                        HStack(spacing: 8) {
                            PandaMark(size: 22, animated: true)
                            Text("Panda").vlHeading(18, weight: .medium).foregroundStyle(Color.vlTextPrimary)
                        }
                    }
                    .buttonStyle(.plain)
                    Text("The AI notepad that speaks your language.").font(.vl(13)).foregroundStyle(Color.vlTextSecondary)
                }
                Spacer()
                ForEach(Self.columns, id: \.0) { column in
                    VStack(alignment: .leading, spacing: 9) {
                        Text(column.0).font(.vl(13, .semibold)).foregroundStyle(Color.vlTextPrimary)
                        ForEach(column.1, id: \.0) { link in
                            Button(link.0) { if let url = URL(string: link.1) { NSWorkspace.shared.open(url) } }
                                .buttonStyle(.plain)
                                .font(.vl(13))
                                .foregroundStyle(Color.vlTextSecondary)
                        }
                    }
                }
            }
            HStack {
                Text("© \(String(Calendar.current.component(.year, from: Date()))) VocalLabs")
                Spacer()
                Text("Made with ♥ in India")
            }
            .font(.vl(12))
            .foregroundStyle(Color.vlTextSecondary)
            .padding(.top, 40)
        }
    }
}

/// The giant wordmark across the whole window and, under it, a window-wide strip of photos. The strip
/// always has its room at the very end of the page, so one scroll to the bottom shows it: the photos
/// rise into place one after another over the last stretch, change with every bit of scroll after
/// that (the bounce too), and cycle while the mouse is over the footer. (It used to open only on the
/// bounce, and growing the page as it opened took the pull away again, so it needed many scrolls.)
/// Read every frame from `LandingScroll`, so scrolling doesn't re-render the page.
private struct FooterWordmark: View {
    let scroll: LandingScroll
    let hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let stripHeight: CGFloat = 180
    /// The wordmark's margin from the window's edges.
    static let margin: CGFloat = 24

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                // Sized to fill the window's width: the mark plus "panda" (about 2.4 em wide).
                let size = geo.size.width / 3.2
                HStack(alignment: .center, spacing: size * 0.08) {
                    PandaMark(size: size * 0.72)
                    // A touch too big on purpose, then shrunk to fit: "panda" ends at the margin
                    // whatever the font measures, never past it.
                    Text("panda")
                        .font(.vl(size * 1.15, .bold))
                        .tracking(-size * 0.03)
                        .foregroundStyle(Color.vlTextPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            }
            // As tall as the letters: the font size is the width / 3.2.
            .aspectRatio(2.7, contentMode: .fit)
            .padding(.horizontal, Self.margin)
            .padding(.bottom, 20)

            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                // 0 while the strip is still below the window, 1 at the end of the page.
                let left = scroll.maxOffset - scroll.offset
                let shown = reduceMotion ? 1 : min(1, max(0, 1 - left / (Self.stripHeight * 1.5)))
                // A new set of photos every ~24 pt of scrolling (and four times a second on hover).
                let tick = Int((scroll.offset + scroll.overscroll) / 24) + (hovering ? Int(t * 4) : 0)
                GeometryReader { geo in
                    // About 320 pt a tile, however wide the window is.
                    let count = max(4, Int((geo.size.width / 320).rounded()))
                    let names = LandingPhotos.names
                    HStack(spacing: 0) {
                        ForEach(0..<count, id: \.self) { i in
                            // Left to right, each a little after the last.
                            let mine = min(1, max(0, shown * 1.5 - Double(i) / Double(count) * 0.5))
                            // Neighbouring tiles are neighbours in the list, so no two match.
                            LandingPhoto(name: names[(tick * 7 + i) % names.count])
                                .frame(width: geo.size.width / CGFloat(count), height: Self.stripHeight)
                                .offset(y: (1 - mine) * Self.stripHeight * 0.6)
                                .opacity(mine)
                        }
                    }
                }
                .frame(height: Self.stripHeight)
                .clipped()
            }
            .frame(height: Self.stripHeight)
        }
    }
}

// MARK: Scroll pieces after the recording (2026-12-19)

/// The hero's second screen: three short promises, beside the pinned note demo.
private struct EffortlessPanel: View {
    let viewport: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Effortless notes,\nwritten for you.").vlHeading(48).foregroundStyle(Color.vlTextPrimary)
            item("pencil.and.outline", "Jot a word or two", "Panda fills in the rest from the conversation.")
            item("person.crop.circle.badge.xmark", "No bot joins your call", "It listens on your Mac, so any call app works.")
            item("globe", "In the language you spoke", "Hindi, English, Hinglish and more come back the same way.")
        }
        .reveal(viewport)
    }

    private func item(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.vl(15)).foregroundStyle(Paper.accentInk)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9).fill(Paper.card))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Paper.line, lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.vl(16, .semibold)).foregroundStyle(Color.vlTextPrimary)
                Text(text).font(.vl(14.5)).foregroundStyle(Color.vlTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A big statement whose words light up one after another as it scrolls through the window.
private struct StatementSection: View {
    let viewport: CGFloat
    @State private var top: CGFloat = .infinity
    private static let words = "Panda helps you before, during and after every meeting.".split(separator: " ").map(String.init)

    var body: some View {
        let progress = top.isFinite ? min(1, max(0, (viewport * 0.85 - top) / (viewport * 0.5))) : 0
        let lit = progress * Double(Self.words.count)
        FlowLayout(spacing: 14, lineSpacing: 2) {
            ForEach(Array(Self.words.enumerated()), id: \.offset) { i, word in
                Text(word)
                    .vlHeading(58)
                    .foregroundStyle(Color.vlTextPrimary)
                    .opacity(0.16 + 0.84 * min(1, max(0, lit - Double(i))))
            }
        }
        .frame(maxWidth: 1080, alignment: .leading)
        .frame(maxWidth: Landing.readable, alignment: .leading)
        .padding(.vertical, Landing.section)
        .padding(.horizontal, Landing.side)
        .frame(maxWidth: .infinity)
        .trackTop($top)
    }
}

/// The green "Ask your meetings" band holds still under the header while "Who it's for" slides up
/// over it like a card (the recording's green section and the dark one rising over it).
private struct AskStack: View {
    let viewport: CGFloat
    @State private var top: CGFloat = .infinity
    @State private var askHeight: CGFloat = 520

    var body: some View {
        let pin = top.isFinite ? min(askHeight * 0.9, max(0, LandingView.headerHeight - top)) : 0
        ZStack(alignment: .top) {
            AskSection(viewport: viewport)
                .background(GeometryReader { geo in
                    Color.clear
                        .onAppear { askHeight = geo.size.height }
                        .onChange(of: geo.size.height) { askHeight = $0 }
                })
                .offset(y: pin)
                .zIndex(0)
            ForWhoSection(viewport: viewport)
                .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Color.vlWindowBg))
                .shadow(color: .black.opacity(0.45), radius: 30, y: -8)
                .padding(.top, askHeight)
                .zIndex(1)
        }
        .clipped()
        .trackTop($top)
    }
}
