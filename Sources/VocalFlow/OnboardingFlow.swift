import AppKit
import Combine
import SwiftUI

/// The main window until the user is signed in and set up, one step at a time:
/// welcome → sign in → microphone → accessibility → a practice run → ready.
/// Steps that are already done (granted permissions) are skipped. No API keys: speech-to-text
/// and AI run on Zibi's server for any signed-in user. Finishing sets
/// `appState.onboardingCompleted` and `MainView` switches to the dashboard. Signing out later
/// comes back to the welcome step (setup isn't repeated).
@MainActor
final class OnboardingFlowModel: ObservableObject {
    enum Step: Int, CaseIterable {
        case welcome, signIn, microphone, accessibility, practice, ready
        static let setupSteps: [Step] = [.microphone, .accessibility, .practice, .ready]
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
                case .signIn:        SignInStep(account: account)
                case .microphone:    MicrophoneStep(setup: model.setup, hotkey: hotkey, next: model.advance)
                case .accessibility: AccessibilityStep(setup: model.setup, next: model.advance)
                case .practice:      PracticeStep(appState: appState, axGranted: model.setup.axGranted, hotkey: hotkey,
                                                  next: model.advance)
                case .ready:         ReadyStep(hotkey: hotkey, finish: model.finish, again: model.back)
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
        NSApp.windows.first { $0.title == "Panda" && $0.isVisible }?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Steps

/// Sign-in: a meeting photo with the note Panda would write about it, and the phone form beside it,
/// both centred in the window at a size that stays moderate on a big screen. The user asked for a
/// nicer login page (2026-12-19), then for a smaller picture, tidier spacing and a meeting photo.
private struct SignInStep: View {
    @ObservedObject var account: AccountManager

    var body: some View {
        GeometryReader { geo in
            let photoWidth = min(500, geo.size.width * 0.4)
            let photoHeight = min(600, geo.size.height - 150)
            let gap = min(80, max(40, geo.size.width * 0.05))
            HStack(alignment: .center, spacing: gap) {
                SignInPhotoPanel()
                    .frame(width: photoWidth, height: photoHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.vlCardBorder, lineWidth: 1))
                form
                    .frame(width: min(380, geo.size.width - photoWidth - gap - 80), alignment: .leading)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                PandaMark(size: 26, animated: true)
                Text("Panda").vlHeading(21, weight: .medium).foregroundStyle(Color.vlTextPrimary)
            }
            .padding(.bottom, 40)
            SignInView(account: account, showsMascot: false)
            Text("By continuing you agree to Panda's [Terms](https://www.vocallabs.ai/terms-and-conditions) and [Privacy policy](https://www.vocallabs.ai/privacy-policy).")
                .font(.vl(12))
                .foregroundStyle(Color.vlTextSecondary)
                .tint(Color.vlTextPrimary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 28)
        }
    }
}

/// Meeting photos that cross-fade every few seconds and drift in slowly, the note Panda wrote about
/// the meeting floating near the top, and a line about Panda at the bottom.
private struct SignInPhotoPanel: View {
    static let photos = ["meeting-laptop", "meeting-table"]
    private static let slot = 7.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let index = reduceMotion ? 0 : Int(t / Self.slot) % Self.photos.count
            let into = t.truncatingRemainder(dividingBy: Self.slot) / Self.slot
            ZStack {
                LandingPhoto(name: Self.photos[index])
                    .scaleEffect(reduceMotion ? 1 : 1.03 + 0.05 * into)
                    .id(index)
                    .transition(.opacity)
                LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0),
                                       .init(color: .clear, location: 0.3),
                                       .init(color: .clear, location: 0.5),
                                       .init(color: .black.opacity(0.8), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 0) {
                    SignInNoteCard()
                        .frame(maxWidth: 310)
                        .offset(y: reduceMotion ? 0 : 4 * sin(t * 0.9))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    Spacer(minLength: 20)
                    Text("Every meeting,\nwritten up for you.")
                        .vlHeading(30)
                        .foregroundStyle(Color.vlTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Notes in the language you spoke, and typing by voice in any app.")
                        .font(.vl(14))
                        .foregroundStyle(Color.vlTextPrimary.opacity(0.8))
                        .lineSpacing(2)
                        .padding(.top, 10)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(26)
            }
            .animation(.easeInOut(duration: 1.2), value: index)
        }
    }
}

/// A note as Panda leaves it after a call: the title, "Notes ready" and what was decided.
private struct SignInNoteCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text").font(.vl(12)).foregroundStyle(Color.vlTextSecondary)
                Text("Weekly launch sync").font(.vl(13.5, .semibold)).foregroundStyle(Color.vlTextPrimary)
                Spacer(minLength: 8)
                Label("Notes ready", systemImage: "checkmark")
                    .font(.vl(11.5, .medium))
                    .foregroundStyle(Color.vlAccent)
            }
            Text("Me, Priya, Arjun · 28 min").font(.vl(11.5)).foregroundStyle(Color.vlTextSecondary)
            VStack(alignment: .leading, spacing: 6) {
                bullet("Launch moves to Friday")
                bullet("Arjun sends pricing by noon")
                bullet("Priya drafts the announcement")
            }
            .padding(.top, 2)
        }
        .padding(16)
        .background(Color.vlWindowBg.opacity(0.88), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.vlCardBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(Color.vlAccent).frame(width: 4.5, height: 4.5).offset(y: -2)
            Text(text).font(.vl(13)).foregroundStyle(Color.vlTextPrimary)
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
            StepTitle(title: setup.micGranted ? "Panda can hear you." : "Turn on your microphone.",
                      subtitle: "Panda only listens while you hold \(hotkey). Your audio is never stored.")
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
                    Text("Panda").font(.vl(15)).foregroundStyle(Color.vlTextPrimary)
                    Spacer()
                    FakeSwitch(on: setup.axGranted)
                }
                .padding(.vertical, 12)
                Text("Privacy & Security").font(.vl(12)).foregroundStyle(Color.vlTextSecondary)
            }
            .frame(width: 360)
            .padding(.bottom, 6)

            StepTitle(title: setup.axGranted ? "Panda can type for you." : "Let Panda type for you.",
                      subtitle: "Switch on Panda in System Settings → Privacy & Security → Accessibility, so it can type wherever your cursor is.")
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
                Text("In that list, select Panda and remove it with −, then add it again with +. A new version of the app sometimes needs this.")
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
                        ? "Click the box, hold \(hotkey) and say something. Let go and Panda types it."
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

private struct ReadyStep: View {
    let hotkey: String
    let finish: () -> Void
    let again: () -> Void

    var body: some View {
        VStack(spacing: 22) {
            StepTitle(title: "You're all set.",
                      subtitle: "Hold \(hotkey) in any app and speak. Your notes, meetings and settings are waiting in Panda.")
            PandaMark(size: 150, animated: true)
                .padding(.vertical, 10)
            PillButton(title: "Open Panda", action: finish)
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
                Text(title).font(.vlMono(13, .medium)).textCase(.uppercase).tracking(1)
            }
            .foregroundStyle(secondary ? Color.vlTextPrimary : Color.vlOnAccent)
            .frame(minWidth: 240)
            .frame(height: 46)
            .padding(.horizontal, 20)
            .background {
                if secondary {
                    Capsule().fill(Color.vlControlBg).overlay(Capsule().stroke(Color.vlControlBorder, lineWidth: 1))
                } else {
                    Capsule().fill(LinearGradient.vlAccent)
                }
            }
            .shadow(color: secondary ? .clear : Color.vlAccent.opacity(hovering ? 0.4 : 0.2), radius: hovering ? 18 : 10, y: 4)
            .scaleEffect(hovering && isEnabled ? 1.02 : 1)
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
