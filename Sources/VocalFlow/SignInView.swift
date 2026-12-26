import SwiftUI

// Phone sign-in, step for step the JetMail / EazyReach sign-in (JetMail: components/login-form.tsx):
// phone with a calling-code picker → the 6-digit code (resend after 30 seconds) → signed in.
// JetMail's third step (name, company, work email) saves into JetMail's own profile, so it isn't
// here; AgentPanda keeps those details on its Profile page.

@MainActor
final class SignInModel: ObservableObject {
    enum Step { case phone, otp }

    static let resendAfter = 30
    static let codeLength = 6

    @Published var step: Step = .phone
    @Published var status = ""

    // Phone
    @Published var iso = PhoneCountries.defaultISO
    @Published var digits = ""
    @Published var submitted = false
    @Published var sendError: String?
    @Published var sending = false

    // Code
    @Published var code = ""
    @Published var codeError: String?
    @Published var verifying = false
    @Published var verified = false
    @Published var resending = false
    @Published var secondsLeft = 0

    let captcha = CapCaptcha()
    private let account: AccountManager
    private var countdown: Timer?

    init(account: AccountManager) {
        self.account = account
    }

    var country: PhoneCountry { PhoneCountries.country(iso: iso) }
    var phone: String { PhoneCountries.e164(digits, country) }
    var phoneValid: Bool { PhoneCountries.check(digits, country, submitting: true).valid }
    var phoneError: String? { PhoneCountries.check(digits, country, submitting: submitted).error }
    var codeComplete: Bool { code.count == Self.codeLength }

    func onAppear() {
        captcha.prepare() // solved in the background while the number is typed
    }

    func setDigits(_ raw: String) {
        digits = PhoneCountries.sanitizeInput(raw, country)
        sendError = nil
    }

    func setCountry(_ newISO: String) {
        iso = newISO
        digits = PhoneCountries.sanitizeInput(digits, country)
        sendError = nil
    }

    func setCode(_ raw: String) {
        let clean = PhoneCountries.sanitizeCode(raw, length: Self.codeLength)
        guard clean != code else { return }
        code = clean
        codeError = nil
        if codeComplete { Task { await verify() } }
    }

    // MARK: - Steps

    func submitPhone() async {
        submitted = true
        sendError = nil
        guard phoneValid, !sending else { return }
        sending = true
        let error = await send()
        sending = false
        if let error {
            sendError = error
            return
        }
        code = ""
        codeError = nil
        step = .otp
    }

    /// nil when the code went out, else what to show.
    private func send() async -> String? {
        do {
            let token = try await captcha.token()
            try await account.auth.sendOtp(phone: phone, captchaToken: token)
        } catch {
            return error.localizedDescription
        }
        startCountdown()
        status = "Verification code sent to \(PhoneCountries.masked(digits, country))."
        return nil
    }

    func verify() async {
        guard codeComplete, !verifying, !verified else { return }
        verifying = true
        codeError = nil
        do {
            let session = try await account.auth.verifyOtp(phone: phone, otp: code)
            verifying = false
            verified = true
            status = "Verified. Signing you in…"
            // The short pause only shows "Verified".
            try? await Task.sleep(nanoseconds: 400_000_000)
            account.completeSignIn(session)
        } catch {
            verifying = false
            codeError = error.localizedDescription
            code = ""
        }
    }

    func resend() async {
        guard !resending else { return }
        resending = true
        codeError = nil
        code = ""
        let error = await send()
        resending = false
        if let error { codeError = error }
    }

    func back() {
        step = .phone
        code = ""
        codeError = nil
        status = ""
    }

    private func startCountdown() {
        secondsLeft = Self.resendAfter
        countdown?.invalidate()
        countdown = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else { timer.invalidate(); return }
                self.secondsLeft = max(0, self.secondsLeft - 1)
                if self.secondsLeft == 0 { timer.invalidate() }
            }
        }
    }
}

struct SignInView: View {
    @ObservedObject var account: AccountManager
    /// The panda above the title (off where the page shows its own mascot).
    var showsMascot = true
    @StateObject private var model: SignInModel
    @FocusState private var focus: Field?

    private enum Field { case phone, code }

    init(account: AccountManager, showsMascot: Bool = true) {
        self.account = account
        self.showsMascot = showsMascot
        _model = StateObject(wrappedValue: SignInModel(account: account))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsMascot {
                PandaMark(size: 44, animated: true)
                    .padding(.bottom, 12)
            }
            Text(model.step == .phone ? "Sign in" : "Verify")
                .vlLabel(13)
                .foregroundStyle(Color.vlTextSecondary)
            // notype's headline: the second half green and slanted.
            notypeHeadline(36, model.step == .phone ? [("Sign in to ", false), ("AgentPanda.", true)]
                                                    : [("Check your ", false), ("phone.", true)],
                           letters: -0.02, words: 0)
                .foregroundStyle(Color.vlTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
            Text(model.step == .phone ? "Sign in with your phone number." : "Enter the 6-digit code we just sent you.")
                .font(.vl(15))
                .foregroundStyle(Color.vlTextSecondary)
                .lineSpacing(NotypeFont.lineGap(15))
                .padding(.top, 10)
            if let reason = account.signedOutReason, model.step == .phone {
                Text(reason).font(.vl(12, .medium)).foregroundStyle(Color.vlError).padding(.top, 10)
            }
            if !model.status.isEmpty {
                Text(model.status)
                    .font(.vl(12, .medium))
                    .foregroundStyle(model.verified ? Color.vlSuccess : Color.vlTextSecondary)
                    .padding(.top, 10)
            }

            Group {
                switch model.step {
                case .phone: phoneStep
                case .otp:   codeStep
                }
            }
            .padding(.top, 26)
        }
        .frame(maxWidth: 380, alignment: .leading)
        .background(alignment: .topLeading) {
            CapCaptchaHost(captcha: model.captcha)
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onAppear {
            model.onAppear()
            focus = .phone
        }
        .onChange(of: model.step) { step in
            focus = step == .phone ? .phone : .code
        }
        .onChange(of: model.codeError) { error in
            if error != nil { focus = .code }
        }
    }

    // MARK: - Phone

    private var phoneStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            fieldLabel("Phone number")
            HStack(spacing: 8) {
                Menu {
                    ForEach(PhoneCountries.all) { c in
                        Button("\(c.name)  +\(c.dial)") { model.setCountry(c.iso) }
                    }
                } label: {
                    Text("+\(model.country.dial)")
                        .font(.vl(14).monospacedDigit())
                        .foregroundStyle(Color.vlTextPrimary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: 44)
                .vlControlSurface()
                .disabled(model.sending)
                .accessibilityLabel("Country calling code, \(model.country.name) +\(model.country.dial)")

                TextField(model.country.example, text: Binding(get: { model.digits }, set: { model.setDigits($0) }))
                    .textFieldStyle(.plain)
                    .font(.vl(15).monospacedDigit())
                    .foregroundStyle(Color.vlTextPrimary)
                    .focused($focus, equals: .phone)
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(model.phoneError != nil ? Color.vlError
                                    : focus == .phone ? Color.vlAccent : Color.vlControlBorder,
                                lineWidth: focus == .phone ? 1.5 : 1))
                    .disabled(model.sending)
                    .onSubmit { Task { await model.submitPhone() } }
            }
            fieldError(model.phoneError ?? model.sendError)
            PrimaryWideButton(title: "Continue", loadingTitle: "Sending code…", loading: model.sending) {
                Task { await model.submitPhone() }
            }
            .disabled(!model.phoneValid)
            .padding(.top, 8)
        }
    }

    // MARK: - Code

    private var codeStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                fieldLabel("Verification code")
                Spacer()
                Button("Change number") { model.back() }
                    .buttonStyle(.plain)
                    .font(.vl(12))
                    .underline()
                    .foregroundStyle(Color.vlTextSecondary)
                    .disabled(model.verifying)
            }
            TextField("••••••", text: Binding(get: { model.code }, set: { model.setCode($0) }))
                .textFieldStyle(.plain)
                .font(.vlMono(24, .semibold))
                .tracking(12)
                .multilineTextAlignment(.center)
                .foregroundStyle(Color.vlTextPrimary)
                .textContentType(.oneTimeCode)
                .focused($focus, equals: .code)
                .frame(height: 54)
                .background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(model.codeError != nil ? Color.vlError
                                : focus == .code ? Color.vlAccent : Color.vlControlBorder,
                            lineWidth: focus == .code ? 1.5 : 1))
                .disabled(model.verifying || model.verified)
                .onSubmit { Task { await model.verify() } }
                .accessibilityLabel("Verification code, 6 digits")
            fieldError(model.codeError)
            PrimaryWideButton(title: model.verified ? "Verified" : "Verify and continue",
                              loadingTitle: "Verifying…", loading: model.verifying,
                              systemImage: model.verified ? "checkmark" : "arrow.right") {
                Task { await model.verify() }
            }
            .disabled(!model.codeComplete || model.verified)
            .padding(.top, 8)

            HStack {
                Button {
                    model.back()
                } label: {
                    Label("Back", systemImage: "arrow.left").font(.vl(12, .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.vlTextSecondary)
                .disabled(model.verifying || model.verified)
                Spacer()
                if model.secondsLeft > 0 {
                    Text(String(format: "Resend in %d:%02d", model.secondsLeft / 60, model.secondsLeft % 60))
                        .font(.vl(12).monospacedDigit())
                        .foregroundStyle(Color.vlTextSecondary)
                } else {
                    Button {
                        Task { await model.resend() }
                    } label: {
                        Label(model.resending ? "Sending…" : "Resend code", systemImage: "arrow.clockwise")
                            .font(.vl(12, .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.vlTextPrimary)
                    .disabled(model.resending || model.verifying || model.verified)
                }
            }
            .padding(.top, 10)
        }
    }

    // MARK: - Bits

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .vlLabel(11.5)
            .foregroundStyle(Color.vlTextSecondary)
    }

    @ViewBuilder
    private func fieldError(_ message: String?) -> some View {
        if let message {
            Text(message)
                .font(.vl(12))
                .foregroundStyle(Color.vlError)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Full-width button with a spinner while busy (JetMail's PrimaryButton), as notype's light pill.
private struct PrimaryWideButton: View {
    let title: String
    let loadingTitle: String
    let loading: Bool
    var systemImage = "arrow.right"
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    private var active: Bool { isEnabled || loading }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if loading {
                    ProgressView().controlSize(.small).tint(Color.vlOnAccent)
                    Text(loadingTitle)
                } else {
                    Text(title)
                    Image(systemName: systemImage).font(.vl(12, .semibold))
                }
            }
            .font(.vl(14.5, .bold))
            .foregroundStyle(active ? Color.vlOnAccent : Color.vlTextSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            // Off (nothing typed yet): an outlined pill whose words still read, not a faded fill.
            .background {
                if active {
                    Capsule().fill(Color.vlTextPrimary)
                } else {
                    Capsule().fill(Color.vlControlBg)
                        .overlay(Capsule().stroke(Color.vlControlBorder, lineWidth: 1))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(loading)
    }
}
