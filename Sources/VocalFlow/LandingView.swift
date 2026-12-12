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
                }
                .coordinateSpace(name: LandingReveal.space)
                .scrollIndicators(.never)
                .overlay(alignment: .top) {
                    LandingHeader(onJump: { jump(proxy, $0) }, onTop: { top(proxy) })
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
        VStack(spacing: 20 * scale) {
            Spacer(minLength: 16)
            BeeMark(size: 78 * scale, animated: true).rise(appeared, 0)
            VStack(spacing: 0) {
                Text("Think out loud.").foregroundStyle(Color.vlTextPrimary).rise(appeared, 0.08)
                Text("Zibi does the typing.").foregroundStyle(Color.vlAccent).rise(appeared, 0.16)
            }
            .font(.system(size: 54 * scale, weight: .regular, design: .serif))
            .multilineTextAlignment(.center)
            .lineLimit(1)
            .minimumScaleFactor(0.5)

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

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let cardWidth = min(300, max(220, w * 0.24))
            ZStack {
                VStack(spacing: 14) {
                    Text("Every app.\nEvery word.")
                        .font(.system(size: 50, weight: .regular, design: .serif))
                        .foregroundStyle(Color.vlTextPrimary)
                        .multilineTextAlignment(.center)
                    Text("Hold \(hotkey) and talk in any app on your Mac. Zibi tidies it up as it types.")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.vlTextSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
                .position(x: w * 0.5, y: h * 0.5)
                .reveal(viewport)

                ShowcaseCards(size: geo.size, cardWidth: cardWidth, viewport: viewport)
            }
        }
        .frame(height: 860)
        .frame(maxWidth: LandingView.contentWidth + 120)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }
}

/// The cards, each bobbing gently on its own rhythm off one shared timeline.
private struct ShowcaseCards: View {
    let size: CGSize
    let cardWidth: CGFloat
    let viewport: CGFloat

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 30)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<ShowcaseCard.all.count, id: \.self) { i in
                    card(i, time: t)
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }

    private func card(_ i: Int, time t: Double) -> some View {
        let card = ShowcaseCard.all[i]
        let phase: Double = t * (0.9 + 0.13 * Double(i % 4)) + Double(i) * 1.3
        let bob = CGFloat(6 * sin(phase))
        return FloatingCard(card: card, width: cardWidth, float: bob)
            .position(x: size.width * card.x, y: size.height * card.y)
            .reveal(viewport, delay: 0.05 * Double(i))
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
    @State private var hovering = false

    private var ink: Color { card.dark ? Color.vlTextPrimary : Paper.ink }
    private var inkSoft: Color { card.dark ? Color.vlTextSecondary : Paper.inkSoft }
    private var line: Color { card.dark ? Color(hex: 0x37322A) : Paper.line }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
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
            Rectangle().fill(line).frame(height: 1)
            content
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle().fill(line).frame(height: 1)
            HStack(spacing: 6) {
                Image(systemName: "waveform").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.vlAccent)
                Text("“\(card.spoken)”")
                    .font(.system(size: 11))
                    .foregroundStyle(inkSoft)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 13).padding(.vertical, 8)
        }
        .frame(width: width)
        .background(card.dark ? Color(hex: 0x1D1A14) : Paper.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(hovering ? Color.vlAccent.opacity(0.7) : line, lineWidth: 1))
        .shadow(color: .black.opacity(hovering ? 0.5 : 0.35), radius: hovering ? 26 : 16, y: 8)
        .rotationEffect(.degrees(hovering ? 0 : card.tilt))
        .scaleEffect(hovering ? 1.04 : 1)
        .offset(y: hovering ? -4 : float)
        .zIndex(hovering ? 1 : 0)
        .onHover { h in withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { hovering = h } }
    }

    @ViewBuilder private var content: some View {
        switch card.body {
        case .text(let text):
            Text(text).font(.system(size: 13.5)).foregroundStyle(ink).fixedSize(horizontal: false, vertical: true)
        case .bubble(let text):
            Text(text)
                .font(.system(size: 13.5))
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color(hex: 0x2F80ED), in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .checklist(let items):
            VStack(alignment: .leading, spacing: 7) {
                ForEach(items, id: \.self) { item in
                    HStack(spacing: 8) {
                        Circle().stroke(inkSoft, lineWidth: 1.2).frame(width: 13, height: 13)
                        Text(item).font(.system(size: 13.5)).foregroundStyle(ink)
                    }
                }
            }
        case .code(let text):
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .trailing, spacing: 3) {
                    ForEach(["41", "42", "43"], id: \.self) { Text($0) }
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(inkSoft.opacity(0.7))
                Text(text).font(.system(size: 13)).foregroundStyle(ink).fixedSize(horizontal: false, vertical: true)
            }
        case .bullets(let title, let items):
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(ink)
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").foregroundStyle(ink)
                        Text(item).font(.system(size: 13.5)).foregroundStyle(ink)
                    }
                }
            }
        }
    }
}

// MARK: - Cream panels

/// A light panel inset in the dark page.
private struct PaperPanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, 56)
            .padding(.vertical, 80)
            .frame(maxWidth: .infinity)
            .background(Paper.bg, in: RoundedRectangle(cornerRadius: 28))
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
    }
}

private struct PaperHeading: View {
    let eyebrow: String
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(eyebrow.uppercased())
                .font(.system(size: 11, weight: .semibold)).tracking(1.6)
                .foregroundStyle(Paper.honeyInk)
            Text(title)
                .font(.system(size: 40, weight: .regular, design: .serif))
                .foregroundStyle(Paper.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(text)
                .font(.system(size: 16))
                .foregroundStyle(Paper.inkSoft)
                .frame(maxWidth: 420, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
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
        PaperPanel {
            HStack(alignment: .center, spacing: 56) {
                PaperWindow(title: "Notes", subtitle: "Weekly plan") {
                    DictionaryDemo()
                }
                .frame(maxWidth: 480)
                .reveal(viewport)

                PaperHeading(eyebrow: "Your dictionary",
                             title: "Your words,\nspelled your way.",
                             text: "Names, places, team jargon. Correct a word right after Zibi types it, and the new spelling goes into your dictionary.")
                    .reveal(viewport, delay: 0.1)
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
            VStack(alignment: .leading, spacing: 16) {
                (Text("Lunch with ")
                 + (struck ? Text("Kunal").strikethrough(color: Paper.inkSoft).foregroundColor(Paper.inkSoft) : Text("Kunal"))
                 + (fixed > 0 ? Text(" " + String("Kunaal".prefix(fixed))).bold().underline(color: Color.vlAccent) : Text(""))
                 + Text(" at Toit on Friday."))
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
        PaperPanel {
            HStack(alignment: .center, spacing: 56) {
                VStack(alignment: .leading, spacing: 22) {
                    PaperHeading(eyebrow: "Meetings",
                                 title: "Meetings that\nwrite themselves.",
                                 text: "Start a meeting and keep talking. Zibi listens to both sides and writes the notes when you're done.")
                    VStack(alignment: .leading, spacing: 10) {
                        check("Works with Zoom, Google Meet and Teams")
                        check("A reminder from your calendar before each call")
                        check("Ask your notes anything, later")
                    }
                }
                .reveal(viewport)

                PaperWindow(title: "Weekly sync", subtitle: "24 min") {
                    MeetingDemo()
                }
                .frame(maxWidth: 480)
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

private struct LanguagesSection: View {
    let viewport: CGFloat

    // The same lists Settings offers (AI Polish → translate, code-mix).
    private let languages = ["English", "Hindi", "Spanish", "French", "German", "Portuguese", "Japanese", "Korean",
                             "Arabic", "Bengali", "Tamil", "Telugu", "Kannada", "Marathi", "Punjabi", "Russian",
                             "Chinese", "Italian", "Dutch", "Swahili"]
    private let mixes = ["Hinglish", "Tanglish", "Benglish", "Kanglish", "Tenglish", "Minglish", "Punglish",
                         "Spanglish", "Franglais", "Portuñol", "Chinglish", "Japlish", "Konglish", "Arabizi", "Sheng"]

    var body: some View {
        VStack(spacing: 36) {
            VStack(spacing: 12) {
                Text("MULTILINGUAL").font(.system(size: 11, weight: .semibold)).tracking(1.6)
                    .foregroundStyle(Color.vlAccent)
                Text("Speak the way you think.")
                    .font(.system(size: 40, weight: .regular, design: .serif))
                    .foregroundStyle(Color.vlTextPrimary)
                Text("Pick your language, mix two in one sentence, or have Zibi translate as you speak.")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.vlTextSecondary)
                    .multilineTextAlignment(.center)
            }
            .reveal(viewport)
            TranslateTicker()
                .reveal(viewport, delay: 0.05)
            VStack(spacing: 12) {
                Marquee(items: languages, reversed: false, highlight: false)
                Marquee(items: mixes, reversed: true, highlight: true)
            }
            .reveal(viewport, delay: 0.1)
        }
        .padding(.vertical, 100)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
    }
}

/// An endless row of pills drifting sideways, fading out at both edges. Driven by a timeline so
/// it always moves (an implicit repeat-forever animation didn't start reliably in a ScrollView).
private struct Marquee: View {
    let items: [String]
    let reversed: Bool
    let highlight: Bool
    /// Points per second.
    var speed: Double = 28
    @State private var rowWidth: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            TimelineView(.periodic(from: .now, by: 1.0 / 30)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let shift = rowWidth > 0 ? CGFloat((t * speed).truncatingRemainder(dividingBy: Double(rowWidth))) : 0
                HStack(spacing: 10) {
                    row.background(GeometryReader { g in
                        Color.clear
                            .onAppear { rowWidth = g.size.width + 10 }
                            .onChange(of: g.size.width) { rowWidth = $0 + 10 }
                    })
                    row
                }
                .offset(x: reversed ? shift - rowWidth : -shift)
                .frame(width: geo.size.width, alignment: .leading)
            }
        }
        .frame(height: 36)
        .clipped()
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                     .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
    }

    private var row: some View {
        HStack(spacing: 10) {
            ForEach(items, id: \.self) { item in
                Text(item)
                    .font(.system(size: 14, weight: highlight ? .semibold : .regular))
                    .foregroundStyle(highlight ? Color.vlAccent : Color.vlTextPrimary)
                    .padding(.horizontal, 15).padding(.vertical, 7)
                    .background(Capsule().fill(highlight ? Color.vlAccent.opacity(0.10) : Color.vlCardBg.opacity(0.9)))
                    .overlay(Capsule().stroke(highlight ? Color.vlAccent.opacity(0.4) : Color.vlControlBorder, lineWidth: 1))
                    .fixedSize()
            }
        }
        .fixedSize()
    }
}

/// Cycles through examples: what was said, then what Zibi typed, typing itself out.
private struct TranslateTicker: View {
    private let examples: [(said: String, typed: String, tag: String)] = [
        ("kal subah das baje call karte hain", "Let's call tomorrow at 10 am.", "Hinglish → English"),
        ("ये रिपोर्ट शुक्रवार तक भेज देना", "Please send this report by Friday.", "Hindi → English"),
        ("¿podemos mover la reunión al lunes?", "Can we move the meeting to Monday?", "Spanish → English"),
        ("bhai deck ready hai bas review baaki hai", "Bhai, deck ready hai, bas review baaki hai.", "Hinglish, as you said it"),
    ]
    private let period = 3.6

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 30)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let index = Int(t / period) % examples.count
            let local = t.truncatingRemainder(dividingBy: period)
            let example = examples[index]
            let typedCount = min(example.typed.count, max(0, Int((local - 0.5) * 34)))
            let caretOn = Int(t * 2.5).isMultiple(of: 2)
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.vlAccent)
                    Text("“\(example.said)”").font(.system(size: 14)).italic().foregroundStyle(Color.vlTextSecondary)
                }
                .id("said\(index)")
                .transition(.opacity)
                Image(systemName: "arrow.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.vlTextSecondary)
                HStack(spacing: 0) {
                    Text(String(example.typed.prefix(typedCount)))
                        .font(.system(size: 19, weight: .regular, design: .serif))
                        .foregroundStyle(Color.vlTextPrimary)
                    Rectangle().fill(Color.vlAccent).frame(width: 2, height: 20).opacity(caretOn ? 1 : 0)
                }
                .frame(height: 26)
                Text(example.tag)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.vlAccent)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Color.vlAccent.opacity(0.12)))
            }
            .padding(.horizontal, 30).padding(.vertical, 20)
            .frame(width: 560)
            .background(Color.vlCardBg.opacity(0.9), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.vlCardBorder, lineWidth: 1))
            .animation(.easeInOut(duration: 0.35), value: index)
        }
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

/// Fades and lifts into place when the view scrolls into sight (once).
private struct LandingReveal: ViewModifier {
    static let space = "landingScroll"
    let viewport: CGFloat
    let delay: Double
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 24)
            .background(GeometryReader { geo in
                let top = geo.frame(in: .named(Self.space)).minY
                Color.clear
                    .onAppear { check(top) }
                    .onChange(of: top) { check($0) }
            })
    }

    private func check(_ top: CGFloat) {
        guard !shown, top < viewport - 60 else { return }
        withAnimation(.easeOut(duration: 0.7).delay(delay)) { shown = true }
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
}
