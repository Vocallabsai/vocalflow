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
    @State private var pointer: CGPoint?

    init(appState: AppState, account: AccountManager, onPermissionsReady: @escaping () -> Void) {
        self.appState = appState
        self.account = account
        _model = StateObject(wrappedValue: OnboardingFlowModel(appState: appState, account: account,
                                                               onPermissionsReady: onPermissionsReady))
    }

    var body: some View {
        ZStack {
            Color.vlWindowBg
            HiveBackground(pointer: pointer)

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
            // The landing page is full-bleed (it scrolls); the setup steps sit centred.
            .padding(.horizontal, model.step == .welcome ? 0 : 40)
            .padding(.vertical, model.step == .welcome ? 0 : 70)

            chrome
        }
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let location): pointer = location
            case .ended: pointer = nil
            }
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
                        Label("Back", systemImage: "arrow.left").font(.system(size: 14))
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
        NSApp.windows.first { $0.title == "Zibi" && $0.isVisible }?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Steps

private struct SignInStep: View {
    @ObservedObject var account: AccountManager

    var body: some View {
        HStack(spacing: 56) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    BeeMark(size: 26)
                    Text("Zibi").font(.system(size: 28, weight: .regular, design: .serif))
                        .foregroundStyle(Color.vlTextPrimary)
                }
                .padding(.top, 38)
                Spacer()
                BeeMark(size: 170, animated: true)
                Spacer()
                Text("Hold a key. Say it. Done.")
                    .font(.system(size: 15, design: .serif).italic())
                    .foregroundStyle(Color.vlTextSecondary)
                    .padding(.bottom, 34)
            }
            .frame(width: 330, height: 470)
            .background(
                LinearGradient(colors: [Color.vlAccent.opacity(0.14), Color.vlCardBg.opacity(0.95)],
                               startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 28))
            .overlay(RoundedRectangle(cornerRadius: 28).stroke(Color.vlAccent.opacity(0.25), lineWidth: 1))

            SignInView(account: account, showsMascot: false)
                .frame(width: 380)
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
                        .font(.system(size: 38))
                        .foregroundStyle(setup.micGranted ? Color.vlAccent : Color.vlTextPrimary)
                }
                SignalDots(active: setup.micGranted)
                BeeMark(size: 92, animated: true)
            }
            .padding(.bottom, 6)
            StepTitle(title: setup.micGranted ? "Zibi can hear you." : "Turn on your microphone.",
                      subtitle: "Zibi only listens while you hold \(hotkey). Your audio is never stored.")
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
                Text("Accessibility").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.vlTextPrimary)
                    .padding(.bottom, 10)
                Rectangle().fill(Color.vlControlBorder).frame(height: 1)
                HStack(spacing: 12) {
                    ZibiAppIcon(size: 44)
                    Text("Zibi").font(.system(size: 15)).foregroundStyle(Color.vlTextPrimary)
                    Spacer()
                    FakeSwitch(on: setup.axGranted)
                }
                .padding(.vertical, 12)
                Text("Privacy & Security").font(.system(size: 12)).foregroundStyle(Color.vlTextSecondary)
            }
            .frame(width: 360)
            .padding(.bottom, 6)

            StepTitle(title: setup.axGranted ? "Zibi can type for you." : "Let Zibi type for you.",
                      subtitle: "Switch on Zibi in System Settings → Privacy & Security → Accessibility, so it can type wherever your cursor is.")
            PillButton(title: setup.axGranted ? "Continue" : "Open System Settings") {
                setup.axGranted ? next() : setup.requestAccessibility()
            }
            Button(showHelp ? "Hide help" : "Already on but not working?") {
                withAnimation(.easeOut(duration: 0.2)) { showHelp.toggle() }
            }
            .buttonStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(Color.vlAccent)
            if showHelp {
                Text("In that list, select Zibi and remove it with −, then add it again with +. A new version of the app sometimes needs this.")
                    .font(.system(size: 12))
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
                        ? "Click the box, hold \(hotkey) and say something. Let go and Zibi types it."
                        : "Turn on Accessibility first (go back one step), then hold \(hotkey) and speak.")

            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    ForEach([Color(hex: 0xFF5F57), Color(hex: 0xFEBC2E), Color(hex: 0x28C840)], id: \.self) {
                        Circle().fill($0).frame(width: 11, height: 11)
                    }
                    Spacer()
                    Text("Practice").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.vlTextSecondary)
                    Spacer()
                    Color.clear.frame(width: 47, height: 1)
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .overlay(alignment: .bottom) { Rectangle().fill(Color.vlCardBorder).frame(height: 1) }

                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Click here, then hold \(hotkey)", systemImage: "arrow.down.right")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.vlAccent)
                            Text("Try: “Remind me to send the deck tomorrow morning.”")
                                .font(.system(size: 14))
                                .foregroundStyle(Color.vlTextSecondary)
                        }
                        .padding(.horizontal, 20).padding(.vertical, 16)
                        .allowsHitTesting(false)
                    }
                    TextEditor(text: $text)
                        .font(.system(size: 15))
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
                BeeMark(size: 54, animated: true).offset(x: 14, y: -38)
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
                      subtitle: "Hold \(hotkey) in any app and speak. Your notes, meetings and settings are waiting in Zibi.")
            BeeMark(size: 150, animated: true)
                .padding(.vertical, 10)
            PillButton(title: "Open Zibi", action: finish)
                .keyboardShortcut(.defaultAction)
            Button("Practice again", action: again)
                .buttonStyle(.plain)
                .font(.system(size: 13))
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
                .font(.system(size: 32, weight: .regular, design: .serif))
                .foregroundStyle(Color.vlTextPrimary)
            Text(subtitle)
                .font(.system(size: 15))
                .foregroundStyle(Color.vlTextSecondary)
                .frame(maxWidth: 460)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
    }
}

/// Honey pill (or an outlined one with `secondary`), with a spinner while busy.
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
                Text(title).font(.system(size: 15, weight: .semibold))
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

/// Three dots pulsing from the mic to the bee once the mic is on.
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
