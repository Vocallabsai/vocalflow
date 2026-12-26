import AppKit
import Combine
import SwiftUI

/// The main window until the user is signed in and set up, one step at a time:
/// welcome → sign in → microphone → accessibility → a practice run → the Chrome extension for
/// Google Meet names → ready.
/// Steps that are already done (granted permissions) are skipped. No API keys: speech-to-text
/// and AI run on AgentPanda's server for any signed-in user. Finishing sets
/// `appState.onboardingCompleted` and `MainView` switches to the dashboard. Signing out later
/// comes back to the welcome step (setup isn't repeated).
@MainActor
final class OnboardingFlowModel: ObservableObject {
    enum Step: Int, CaseIterable {
        case welcome, signIn, microphone, accessibility, practice, meetNames, ready
        static let setupSteps: [Step] = [.microphone, .accessibility, .practice, .meetNames, .ready]
    }

    @Published private(set) var step: Step = .welcome
    /// Direction of the last move, for the slide transition.
    @Published private(set) var forward = true

    /// Permission state, polled while visible.
    let setup: OnboardingViewModel
    private let appState: AppState
    private let account: AccountManager
    private var forwarding: AnyCancellable?

    init(appState: AppState, account: AccountManager, onPermissionsReady: @escaping () -> Void) {
        self.appState = appState
        self.account = account
        self.setup = OnboardingViewModel(onReady: onPermissionsReady)
        self.step = account.isSignedIn ? firstStep(after: .signIn) : .welcome
        // Views watch this model; re-render when key/permission state changes too.
        forwarding = setup.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    var isSetupStep: Bool { Step.setupSteps.contains(step) }
    var canGoBack: Bool { step == .signIn || (step.rawValue > Step.microphone.rawValue) }

    func isDone(_ s: Step) -> Bool {
        switch s {
        case .microphone:    return setup.micGranted
        case .accessibility: return setup.axGranted
        case .meetNames:     return MeetExtensionBridge.shared.isConnected
        default:             return false
        }
    }

    func advance() {
        if step == .ready { finish(); return }
        go(to: firstStep(after: step), forward: true)
    }

    func back() {
        guard canGoBack, let previous = Step(rawValue: step.rawValue - 1) else { return }
        go(to: previous, forward: false)
    }

    func didSignIn() {
        guard !appState.onboardingCompleted else { return } // MainView opens the dashboard
        go(to: firstStep(after: .signIn), forward: true)
    }

    func didSignOut() { go(to: .welcome, forward: false) }

    /// "Practice again" on the last step, past the extension step.
    func practiceAgain() { go(to: .practice, forward: false) }

    func finish() { appState.onboardingCompleted = true }

    private func firstStep(after s: Step) -> Step {
        var next = Step(rawValue: s.rawValue + 1) ?? .ready
        while next != .ready && next.rawValue > Step.signIn.rawValue && isDone(next) {
            next = Step(rawValue: next.rawValue + 1) ?? .ready
        }
        return next
    }

    private func go(to target: Step, forward: Bool) {
        self.forward = forward
        withAnimation(.spring(response: 0.5, dampingFraction: 0.9)) { step = target }
    }
}

struct OnboardingFlow: View {
    @ObservedObject var appState: AppState
    @ObservedObject var account: AccountManager
    @StateObject private var model: OnboardingFlowModel

    init(appState: AppState, account: AccountManager, onPermissionsReady: @escaping () -> Void) {
        self.appState = appState
        self.account = account
        _model = StateObject(wrappedValue: OnboardingFlowModel(appState: appState, account: account,
                                                               onPermissionsReady: onPermissionsReady))
    }

    var body: some View {
        ZStack {
            Color.vlWindowBg

            Group {
                switch model.step {
                case .welcome:       LandingView(appState: appState, onStart: model.advance)
                case .signIn:        SignInStep(account: account, hotkey: appState.selectedHotkey)
                case .microphone:    MicrophoneStep(setup: model.setup, hotkey: hotkey, next: model.advance)
                case .accessibility: AccessibilityStep(setup: model.setup, next: model.advance)
                case .practice:      PracticeStep(appState: appState, axGranted: model.setup.axGranted, hotkey: hotkey,
                                                  next: model.advance)
                case .meetNames:     MeetNamesStep(bridge: .shared, next: model.advance)
                case .ready:         ReadyStep(hotkey: hotkey, finish: model.finish, again: model.practiceAgain)
                }
            }
            .id(model.step)
            .transition(.asymmetric(
                insertion: .move(edge: model.forward ? .trailing : .leading).combined(with: .opacity),
                removal: .opacity))
            // The landing page and sign-in are full-bleed; the setup steps sit centred.
            .padding(.horizontal, fullBleed ? 0 : 40)
            .padding(.vertical, fullBleed ? 0 : 70)

            chrome
        }
        .onChange(of: account.isSignedIn) { signedIn in
            signedIn ? model.didSignIn() : model.didSignOut()
        }
        .onAppear {
            model.setup.onGrantDetected = { bringWindowForward() }
            model.setup.startPolling()
        }
        .onDisappear { model.setup.stopPolling() }
    }

    private var hotkey: String { appState.selectedHotkey.displayName }
    private var fullBleed: Bool { model.step == .welcome || model.step == .signIn }

    /// Progress dots on top, Back at the bottom left.
    private var chrome: some View {
        VStack {
            if model.isSetupStep {
                HStack(spacing: 7) {
                    ForEach(OnboardingFlowModel.Step.setupSteps, id: \.self) { s in
                        Capsule()
                            .fill(s == model.step ? Color.vlAccent
                                  : s.rawValue < model.step.rawValue ? Color.vlAccent.opacity(0.45) : Color.vlControlBorder)
                            .frame(width: s == model.step ? 22 : 7, height: 7)
                    }
                }
                .animation(.easeOut(duration: 0.25), value: model.step)
                .padding(.top, 26)
            }
            Spacer()
            HStack {
                if model.canGoBack {
                    Button(action: model.back) {
                        Label("Back", systemImage: "arrow.left").font(.vl(14))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.vlTextSecondary)
                }
                Spacer()
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 24)
        }
    }

    /// The user just granted a permission in System Settings: come back to the front.
    private func bringWindowForward() {
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        NSApp.windows.first { $0.title == "AgentPanda" && $0.isVisible }?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Steps

/// Sign-in in the landing page's notype style (the user's request, 2026-12-22): a card with a
/// typewriter headline in its blueprint box and the hotkey stage (the keycap with app tiles flying
/// out of it), and the phone form beside it, both centred in the window. No photos since then.
private struct SignInStep: View {
    @ObservedObject var account: AccountManager
    let hotkey: HotkeyOption

    var body: some View {
        GeometryReader { geo in
            // Grows up to 30% on a big screen (a 27" monitor), so it doesn't sit small in the middle.
            let big = min(1.3, max(1, min(geo.size.width / 1710, geo.size.height / 980)))
            let cardWidth = min(560 * big, geo.size.width * 0.42)
            let cardHeight = min(600 * big, geo.size.height - 150)
            let gap = min(80 * big, max(40, geo.size.width * 0.05))
            HStack(alignment: .center, spacing: gap) {
                SignInPoster(hotkey: hotkey, width: cardWidth, height: cardHeight)
                form
                    .frame(width: min(380 * big, geo.size.width - cardWidth - gap - 80), alignment: .leading)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                AgentPandaMark(size: 28)
                Text("AgentPanda")
                    .font(NotypeFont.serif(25))
                    .tracking(-0.5)
                    .foregroundStyle(NotypePaper.ink)
            }
            .padding(.bottom, 40)
            SignInView(account: account, showsMascot: false)
            Text("By continuing you agree to AgentPanda's [Terms](https://www.vocallabs.ai/terms-and-conditions) and [Privacy policy](https://www.vocallabs.ai/privacy-policy).")
                .font(NotypeFont.sans(12.5))
                .foregroundStyle(NotypePaper.muted)
                .tint(NotypePaper.accentInk)
                .lineSpacing(NotypeFont.lineGap(12.5))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 28)
        }
    }
}

/// The sign-in page's card: a kicker, "Sign in once. / Then just talk." drawn in with blueprint
/// lines, a line about what comes next, and the landing page's hotkey stage, whose tiles fly out of
/// the key a moment after the page opens.
private struct SignInPoster: View {
    let hotkey: HotkeyOption
    let width: CGFloat
    let height: CGFloat
    @State private var shown = false
    @State private var tilesOut = false

    /// The landing page's stage, drawn at its full size and scaled to the card's width.
    private static let stage = CGSize(width: 1100, height: 431)

    var body: some View {
        let scale = width / Self.stage.width
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            Text("Almost there")
                .font(NotypeFont.sans(13))
                .textCase(.uppercase)
                .tracking(13 * 0.14)
                .foregroundStyle(NotypePaper.muted)
                .opacity(shown ? 1 : 0)
                .animation(.landing(1).delay(0.05), value: shown)
            notypeHeadline(min(42, width * 0.075), [("Sign in once.\n", false), ("Then just talk.", true)],
                           letters: -0.02, words: 0)
                .foregroundStyle(NotypePaper.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(ConstructionLines(shown: shown, kind: .tagline))
                .padding(.top, 16)
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : 14)
                .animation(.landing(1).delay(0.2), value: shown)
            Text("Hold \(hotkey.displayName) and talk, in any app.")
                .font(NotypeFont.sans(15))
                .foregroundStyle(NotypePaper.muted)
                .multilineTextAlignment(.center)
                .lineSpacing(NotypeFont.lineGap(15))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: width - 80)
                .padding(.top, 18)
                .opacity(shown ? 1 : 0)
                .animation(.landing(1).delay(0.35), value: shown)
            Spacer(minLength: 24)
            KeyStage(width: Self.stage.width, height: Self.stage.height, hotkey: hotkey, live: tilesOut)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: width, height: Self.stage.height * scale, alignment: .topLeading)
                // The hill carries on below; the keycap and its ledge stay clear of the card's edge.
                .padding(.bottom, 30)
        }
        .frame(width: width, height: height)
        .background(NotypePaper.raised)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(NotypePaper.line, lineWidth: 1))
        .onAppear {
            shown = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { tilesOut = true }
        }
    }
}

private struct MicrophoneStep: View {
    @ObservedObject var setup: OnboardingViewModel
    let hotkey: String
    let next: () -> Void

    var body: some View {
        StepCard {
            HStack(spacing: 18) {
                ZStack {
                    Circle().fill(Color.vlControlBg).frame(width: 96, height: 96)
                    Image(systemName: setup.micGranted ? "mic.fill" : "mic")
                        .font(.vl(38))
                        .foregroundStyle(setup.micGranted ? Color.vlAccent : Color.vlTextPrimary)
                }
                SignalDots(active: setup.micGranted)
                PandaMark(size: 92, animated: true)
            }
            .padding(.bottom, 6)
            StepTitle(title: setup.micGranted ? "AgentPanda can hear you." : "Turn on your microphone.",
                      subtitle: "AgentPanda only listens while you hold \(hotkey). Your audio is never stored.")
            PillButton(title: setup.micGranted ? "Continue" : "Allow microphone") {
                setup.micGranted ? next() : setup.requestMic()
            }
        }
        .onChange(of: setup.micGranted) { granted in
            if granted { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: next) }
        }
    }
}

private struct AccessibilityStep: View {
    @ObservedObject var setup: OnboardingViewModel
    let next: () -> Void
    @State private var showHelp = false

    var body: some View {
        StepCard {
            // A small System Settings look-alike whose switch flips when the real one does.
            VStack(alignment: .leading, spacing: 0) {
                Text("Accessibility").font(.vl(13, .semibold)).foregroundStyle(Color.vlTextPrimary)
                    .padding(.bottom, 10)
                Rectangle().fill(Color.vlControlBorder).frame(height: 1)
                HStack(spacing: 12) {
                    PandaAppIcon(size: 44)
                    Text("AgentPanda").font(.vl(15)).foregroundStyle(Color.vlTextPrimary)
                    Spacer()
                    FakeSwitch(on: setup.axGranted)
                }
                .padding(.vertical, 12)
                Text("Privacy & Security").font(.vl(12)).foregroundStyle(Color.vlTextSecondary)
            }
            .frame(width: 360)
            .padding(.bottom, 6)

            StepTitle(title: setup.axGranted ? "AgentPanda can type for you." : "Let AgentPanda type for you.",
                      subtitle: "Switch on AgentPanda in System Settings → Privacy & Security → Accessibility, so it can type wherever your cursor is.")
            PillButton(title: setup.axGranted ? "Continue" : "Open System Settings") {
                setup.axGranted ? next() : setup.requestAccessibility()
            }
            Button(showHelp ? "Hide help" : "Already on but not working?") {
                withAnimation(.easeOut(duration: 0.2)) { showHelp.toggle() }
            }
            .buttonStyle(.plain)
            .font(.vl(13))
            .foregroundStyle(Color.vlAccent)
            if showHelp {
                Text("In that list, select AgentPanda and remove it with −, then add it again with +. A new version of the app sometimes needs this.")
                    .font(.vl(12))
                    .foregroundStyle(Color.vlTextSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                    .transition(.opacity)
            }
        }
        .onChange(of: setup.axGranted) { granted in
            if granted { DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: next) }
        }
    }
}

private struct PracticeStep: View {
    @ObservedObject var appState: AppState
    let axGranted: Bool
    let hotkey: String
    let next: () -> Void
    @State private var text = ""
    @State private var startCount = 0
    @FocusState private var focused: Bool

    private var succeeded: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.transcriptHistory.count > startCount
    }

    var body: some View {
        VStack(spacing: 22) {
            StepTitle(title: succeeded ? "Nice, that was all you." : "Try it now.",
                      subtitle: axGranted
                        ? "Click the box, hold \(hotkey) and say something. Let go and AgentPanda types it."
                        : "Turn on Accessibility first (go back one step), then hold \(hotkey) and speak.")

            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    ForEach([Color(hex: 0xFF5F57), Color(hex: 0xFEBC2E), Color(hex: 0x28C840)], id: \.self) {
                        Circle().fill($0).frame(width: 11, height: 11)
                    }
                    Spacer()
                    Text("Practice").font(.vl(13, .medium)).foregroundStyle(Color.vlTextSecondary)
                    Spacer()
                    Color.clear.frame(width: 47, height: 1)
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .overlay(alignment: .bottom) { Rectangle().fill(Color.vlCardBorder).frame(height: 1) }

                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Click here, then hold \(hotkey)", systemImage: "arrow.down.right")
                                .font(.vl(14, .semibold))
                                .foregroundStyle(Color.vlAccent)
                            Text("Try: “Remind me to send the deck tomorrow morning.”")
                                .font(.vl(14))
                                .foregroundStyle(Color.vlTextSecondary)
                        }
                        .padding(.horizontal, 20).padding(.vertical, 16)
                        .allowsHitTesting(false)
                    }
                    TextEditor(text: $text)
                        .font(.vl(15))
                        .foregroundStyle(Color.vlTextPrimary)
                        .scrollContentBackground(.hidden)
                        .focused($focused)
                        .padding(.horizontal, 15).padding(.vertical, 14)
                }
                .frame(height: 150)
            }
            .frame(maxWidth: 640)
            .background(Color.vlCardBg.opacity(0.95), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(
                succeeded ? Color.vlAccent.opacity(0.6) : Color.vlCardBorder, lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
            .overlay(alignment: .topTrailing) {
                PandaMark(size: 54, animated: true).offset(x: 14, y: -38)
            }

            HStack(spacing: 18) {
                PillButton(title: succeeded ? "Continue" : "Skip for now", secondary: !succeeded, action: next)
            }
        }
        .onAppear {
            startCount = appState.transcriptHistory.count
            focused = true
        }
    }
}

/// Real names in Google Meet need the AgentPanda extension in Chrome, so a new user is offered it here,
/// one click from the Web Store (the user's request, 2026-12-22). Skipped when the extension is
/// already talking to Panda; once it connects, the step moves on by itself.
private struct MeetNamesStep: View {
    @ObservedObject var bridge: MeetExtensionBridge
    let next: () -> Void

    var body: some View {
        StepCard {
            HStack(spacing: 22) {
                // The extension's own logo, blinking, linked by dots to Panda.
                AgentPandaMark(size: 92)
                SignalDots(active: bridge.isConnected)
                PandaMark(size: 92, animated: true)
            }
            .padding(.bottom, 6)
            StepTitle(title: bridge.isConnected ? "Names are on." : "Real names in Google Meet.",
                      subtitle: bridge.isConnected ? "Join a Meet call in Chrome." : "Add AgentPanda to Chrome. One click.")
            PillButton(title: bridge.isConnected ? "Continue" : "Add to Chrome") {
                bridge.isConnected ? next() : MeetExtensionBridge.openWebStore()
            }
            .keyboardShortcut(.defaultAction)
            if !bridge.isConnected {
                Button("Skip", action: next)
                    .buttonStyle(.plain)
                    .font(.vl(13))
                    .foregroundStyle(Color.vlAccent)
            }
        }
        .onChange(of: bridge.isConnected) { connected in
            if connected { DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: next) }
        }
    }
}

private struct ReadyStep: View {
    let hotkey: String
    let finish: () -> Void
    let again: () -> Void

    var body: some View {
        VStack(spacing: 22) {
            StepTitle(title: "You're all set.",
                      subtitle: "Hold \(hotkey) in any app and speak. Your notes, meetings and settings are waiting in AgentPanda.")
            PandaMark(size: 150, animated: true)
                .padding(.vertical, 10)
            PillButton(title: "Open AgentPanda", action: finish)
                .keyboardShortcut(.defaultAction)
            Button("Practice again", action: again)
                .buttonStyle(.plain)
                .font(.vl(13))
                .foregroundStyle(Color.vlAccent)
        }
    }
}

// MARK: - Pieces

private struct StepCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 20) { content }
            .padding(.horizontal, 48)
            .padding(.vertical, 44)
            .frame(width: 620)
            .background(Color.vlCardBg.opacity(0.94), in: RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.vlCardBorder, lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
    }
}

private struct StepTitle: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 10) {
            Text(title)
                .vlHeading(32)
                .foregroundStyle(Color.vlTextPrimary)
            Text(subtitle)
                .font(.vl(15))
                .foregroundStyle(Color.vlTextSecondary)
                .frame(maxWidth: 460)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
    }
}

/// Bamboo-green pill (or an outlined one with `secondary`), with a spinner while busy.
private struct PillButton: View {
    let title: String
    var loading = false
    var secondary = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if loading { ProgressView().controlSize(.small).tint(Color.vlOnAccent) }
                // notype's buttons: Courier Prime Bold in sentence case.
                Text(title).font(.vl(14.5, .bold))
            }
            .foregroundStyle(secondary ? Color.vlTextPrimary : Color.vlOnAccent)
            .frame(minWidth: 240)
            .frame(height: 46)
            .padding(.horizontal, 20)
            .background {
                if secondary {
                    // notype's outlined pill.
                    Capsule().fill(Color.clear).overlay(Capsule().strokeBorder(Color.vlTextPrimary.opacity(0.55), lineWidth: 1))
                } else {
                    // notype's ink button, turned light for the dark theme.
                    Capsule().fill(Color.vlTextPrimary)
                }
            }
            .shadow(color: .black.opacity(!secondary && hovering ? 0.55 : 0), radius: 15, y: 14)
            .offset(y: !secondary && hovering && isEnabled ? -2 : 0)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
    }
}

/// Three dots pulsing from the mic to the panda once the mic is on.
private struct SignalDots: View {
    let active: Bool
    @State private var phase = false

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(active ? Color.vlAccent : Color.vlControlBorder)
                    .frame(width: 8, height: 8)
                    .opacity(active ? (phase ? 1 : 0.3) : 1)
                    .animation(active ? .easeInOut(duration: 0.6).repeatForever().delay(Double(i) * 0.2) : .default,
                               value: phase)
            }
        }
        .onAppear { phase = true }
    }
}

private struct FakeSwitch: View {
    let on: Bool

    var body: some View {
        Capsule()
            .fill(on ? Color.vlAccent : Color.vlControlBorder)
            .frame(width: 42, height: 24)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(Color.white).frame(width: 20, height: 20).padding(2)
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: on)
    }
}
