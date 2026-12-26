import AVFoundation
import Combine
import SwiftUI

/// First run, one step at a time: welcome → sign in → microphone → the AgentPanda keyboard (+ Full
/// Access) → ready → Home. Steps that are already done are skipped. Signing out later comes
/// back to welcome → sign in only (setup isn't repeated).
@MainActor
final class OnboardingModel: ObservableObject {
    enum Step: Int, CaseIterable {
        case welcome, signIn, microphone, keyboard, ready
        static let setupSteps: [Step] = [.microphone, .keyboard, .ready]
    }

    @Published private(set) var step: Step = .welcome
    @Published private(set) var micPermission = AVAudioApplication.shared.recordPermission
    /// When the AgentPanda keyboard last appeared with Full Access (it writes this to the App Group).
    @Published private(set) var keyboardSeen: Date?

    private let account: AccountManager
    private let settings: AppSettings

    init(account: AccountManager, settings: AppSettings) {
        self.account = account
        self.settings = settings
        refresh()
        step = account.isSignedIn ? firstStep(after: .signIn) : .welcome
    }

    var isSetupStep: Bool { Step.setupSteps.contains(step) }
    var micGranted: Bool { micPermission == .granted }

    /// Re-read what may have changed in Settings while we were away.
    func refresh() {
        micPermission = AVAudioApplication.shared.recordPermission
        keyboardSeen = SharedTranscript.keyboardLastSeen()
    }

    func advance() {
        if step == .ready { finish(); return }
        go(to: firstStep(after: step))
    }

    func back() {
        guard step == .signIn || step.rawValue > Step.microphone.rawValue,
              let previous = Step(rawValue: step.rawValue - 1) else { return }
        go(to: previous)
    }

    func didSignIn() {
        guard !settings.onboardingCompleted else { return } // RootView opens Home
        go(to: firstStep(after: .signIn))
    }

    func didSignOut() { go(to: .welcome) }

    func requestMic() {
        AVAudioApplication.requestRecordPermission { _ in
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }
    }

    func finish() { settings.onboardingCompleted = true }

    private func isDone(_ s: Step) -> Bool {
        switch s {
        case .signIn:     return account.isSignedIn
        case .microphone: return micGranted
        default:          return false
        }
    }

    private func firstStep(after s: Step) -> Step {
        var next = Step(rawValue: s.rawValue + 1) ?? .ready
        while next != .ready && isDone(next) {
            next = Step(rawValue: next.rawValue + 1) ?? .ready
        }
        return next
    }

    private func go(to target: Step) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.9)) { step = target }
    }
}

struct OnboardingView: View {
    @ObservedObject var account: AccountManager
    @ObservedObject var settings: AppSettings
    @StateObject private var model: OnboardingModel
    @Environment(\.scenePhase) private var scenePhase

    init(account: AccountManager, settings: AppSettings) {
        self.account = account
        self.settings = settings
        _model = StateObject(wrappedValue: OnboardingModel(account: account, settings: settings))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                Group {
                    switch model.step {
                    case .welcome:    WelcomeStep(start: model.advance)
                    case .signIn:     SignInView(account: account)
                    case .microphone: MicrophoneStep(model: model)
                    case .keyboard:   KeyboardStep(model: model)
                    case .ready:      ReadyStep(finish: model.finish)
                    }
                }
                .id(model.step)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .opacity))
                .padding(.horizontal, 24)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(
            LinearGradient(colors: [Color(hex: 0x231B0E), Color.vlWindowBg], startPoint: .top, endPoint: .center)
                .ignoresSafeArea()
        )
        .onChange(of: account.isSignedIn) { _, signedIn in
            signedIn ? model.didSignIn() : model.didSignOut()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refresh() }
        }
    }

    /// Progress dots for the setup steps; Back on sign-in and later setup steps.
    private var topBar: some View {
        HStack {
            if model.step == .signIn || model.step.rawValue > OnboardingModel.Step.microphone.rawValue {
                Button(action: model.back) {
                    Label("Back", systemImage: "chevron.left").font(.system(size: 15))
                }
                .foregroundStyle(Color.vlTextSecondary)
            }
            Spacer()
            if model.isSetupStep {
                HStack(spacing: 7) {
                    ForEach(OnboardingModel.Step.setupSteps, id: \.self) { s in
                        Capsule()
                            .fill(s == model.step ? Color.vlAccent
                                  : s.rawValue < model.step.rawValue ? Color.vlAccent.opacity(0.45) : Color.vlControlBorder)
                            .frame(width: s == model.step ? 22 : 7, height: 7)
                    }
                }
                .animation(.easeOut(duration: 0.25), value: model.step)
            }
        }
        .frame(height: 44)
        .padding(.horizontal, 20)
    }
}

// MARK: - Steps

private struct WelcomeStep: View {
    let start: () -> Void

    var body: some View {
        VStack(spacing: 22) {
            BeeMark(size: 150, animated: true)
                .padding(.top, 30)
            Text("AgentPanda")
                .font(.system(size: 46, weight: .regular, design: .serif))
                .foregroundStyle(Color.vlTextPrimary)
            Text("Tap. Say it. Done.")
                .font(.system(size: 18, design: .serif).italic())
                .foregroundStyle(Color.vlTextSecondary)
            VStack(alignment: .leading, spacing: 14) {
                feature("keyboard", "Speak in any app with the AgentPanda keyboard.")
                feature("sparkles", "AI Polish fixes spelling and grammar, or translates.")
                feature("book.closed", "Your Dictionary keeps names spelled right.")
                feature("waveform", "Meeting notes, written for you.")
            }
            .padding(.vertical, 10)
            Button("Get started", action: start)
                .buttonStyle(VLAccentButtonStyle())
        }
        .frame(maxWidth: 460)
    }

    private func feature(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17))
                .foregroundStyle(Color.vlAccent)
                .frame(width: 26)
            Text(text).font(.system(size: 16)).foregroundStyle(Color.vlTextPrimary)
        }
    }
}

private struct MicrophoneStep: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 22) {
            ZStack {
                Circle().fill(Color.vlControlBg).frame(width: 110, height: 110)
                Image(systemName: model.micGranted ? "mic.fill" : "mic")
                    .font(.system(size: 44))
                    .foregroundStyle(model.micGranted ? Color.vlAccent : Color.vlTextPrimary)
            }
            .padding(.top, 30)
            StepTitle(title: model.micGranted ? "AgentPanda can hear you." : "Turn on your microphone.",
                      subtitle: "AgentPanda listens only while you dictate or record a meeting. Audio is never stored.")
            switch model.micPermission {
            case .granted:
                Button("Continue", action: model.advance).buttonStyle(VLAccentButtonStyle())
            case .denied:
                Text("The microphone is off for AgentPanda. Turn it on in Settings.").vlCaption()
                    .multilineTextAlignment(.center)
                Button("Open Settings") { openAppSettings() }.buttonStyle(VLAccentButtonStyle())
                Button("Skip for now", action: model.advance)
                    .foregroundStyle(Color.vlTextSecondary)
            default:
                Button("Allow microphone", action: model.requestMic).buttonStyle(VLAccentButtonStyle())
            }
        }
        .frame(maxWidth: 460)
        .onChange(of: model.micGranted) { _, granted in
            guard granted else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                if model.step == .microphone { model.advance() }
            }
        }
    }
}

private struct KeyboardStep: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Spacer()
                BeeMark(size: 84, animated: true)
                Spacer()
            }
            .padding(.top, 10)
            StepTitle(title: "Add the AgentPanda keyboard.",
                      subtitle: "You dictate from the AgentPanda keyboard in any app. AgentPanda records here, in the background.")
            VLCard {
                stepRow(1, "Tap Open Settings, then Keyboards.")
                stepRow(2, "Turn on AgentPanda and Allow Full Access.")
                stepRow(3, "In any app, tap 🌐 to switch to AgentPanda, then tap the mic.")
            }
            Text("Full Access lets the keyboard get your words from the AgentPanda app. The keyboard has no letter keys, so it never sees what you type.")
                .vlCaption()
            if model.keyboardSeen != nil {
                Label("The AgentPanda keyboard is on, with Full Access.", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.vlSuccess)
            }
            Button("Open Settings") { openAppSettings() }
                .buttonStyle(VLAccentButtonStyle())
            Button(model.keyboardSeen != nil ? "Continue" : "I'll do this later", action: model.advance)
                .buttonStyle(VLSecondaryButtonStyle())
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: 460)
    }

    private func stepRow(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(n)")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.vlOnAccent)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.vlAccent))
            Text(text).font(.system(size: 16)).foregroundStyle(Color.vlTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ReadyStep: View {
    let finish: () -> Void

    var body: some View {
        VStack(spacing: 22) {
            BeeMark(size: 140, animated: true)
                .padding(.top, 30)
            StepTitle(title: "You're all set.",
                      subtitle: "In any app, switch to the AgentPanda keyboard and tap the mic. Your Dictionary, AI Polish and meeting notes are in AgentPanda.")
            Button("Open AgentPanda", action: finish)
                .buttonStyle(VLAccentButtonStyle())
        }
        .frame(maxWidth: 460)
    }
}

// MARK: - Pieces

struct StepTitle: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.system(size: 30, weight: .regular, design: .serif))
                .foregroundStyle(Color.vlTextPrimary)
            Text(subtitle)
                .font(.system(size: 16))
                .foregroundStyle(Color.vlTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

/// AgentPanda's page in the Settings app (microphone switch; Keyboards → AgentPanda, Allow Full Access).
@MainActor
func openAppSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(url)
    }
}
