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
        status = "Sent to \(PhoneCountries.masked(digits, country))."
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
            status = "Signing you in…"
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
    /// What the page's panda should watch.
    @Binding var mood: PandaMood
    @StateObject private var model: SignInModel
    @FocusState private var focus: Field?

    private enum Field { case phone, code }

    init(account: AccountManager, mood: Binding<PandaMood>) {
        self.account = account
        _mood = mood
        _model = StateObject(wrappedValue: SignInModel(account: account))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // notype's headline: the second half green and slanted.
            // The longer line is set smaller: shrinking it to fit would lose the slant.
            notypeHeadline(model.step == .otp && !model.verified ? 37 : 48, headline, letters: -0.025, words: 0)
                .foregroundStyle(Color.vlTextPrimary)
                .lineLimit(1)
                .fixedSize()
                .frame(height: 56, alignment: .bottomLeading)
            HStack(spacing: 8) {
                Text(model.step == .phone ? "Sign in with your phone number." : model.status)
                    .foregroundStyle(Color.vlTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.step == .otp && !model.verified {
                    Button("Change") { model.back() }
                        .buttonStyle(.plain)
                        .underline()
                        .foregroundStyle(NotypePaper.accentInk)
                        .disabled(model.verifying)
                }
            }
            .font(.vl(14.5))
            .padding(.top, 12)
            if let reason = account.signedOutReason, model.step == .phone {
                Text(reason).font(.vl(12, .medium)).foregroundStyle(Color.vlError).padding(.top, 10)
            }

            Group {
                switch model.step {
                case .phone: phoneStep
                case .otp:   codeStep
                }
            }
            .padding(.top, 30)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .topLeading) {
            CapCaptchaHost(captcha: model.captcha)
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onAppear {
            model.onAppear()
            focus = model.step == .phone ? .phone : .code
            mood = model.step == .phone ? .pointer : .code
        }
        .onChange(of: model.step) { step in
            focus = step == .phone ? .phone : .code
            mood = step == .phone ? .pointer : .code
        }
        .onChange(of: model.digits) { _ in mood = .number }
        .onChange(of: model.verified) { if $0 { mood = .pointer } }
        .onChange(of: model.codeError) { error in
            if error != nil { focus = .code }
        }
    }

    private var headline: [(String, Bool)] {
        if model.verified { return [("You’re ", false), ("in.", true)] }
        return model.step == .phone ? [("Let’s ", false), ("talk.", true)] : [("Check your ", false), ("phone.", true)]
    }

    // MARK: - Phone

    private var phoneStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            // One box: the calling code, a line, the number.
            HStack(spacing: 0) {
                Menu {
                    ForEach(PhoneCountries.all) { c in
                        Button("\(c.name)  +\(c.dial)") { model.setCountry(c.iso) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text("+\(model.country.dial)").font(.vl(15.5).monospacedDigit())
                        Image(systemName: "chevron.down").font(.vl(9, .bold))
                    }
                    .foregroundStyle(Color.vlTextSecondary)
                    .padding(.leading, 18)
                    .padding(.trailing, 14)
                    .frame(height: 54)
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(model.sending)
                .accessibilityLabel("Country calling code, \(model.country.name) +\(model.country.dial)")
                Rectangle().fill(Color.vlControlBorder).frame(width: 1, height: 54)
                TextField("", text: Binding(get: { model.digits }, set: { model.setDigits($0) }))
                    .textFieldStyle(.plain)
                    .font(.vl(17).monospacedDigit())
                    .foregroundStyle(Color.vlTextPrimary)
                    .focused($focus, equals: .phone)
                    .background(alignment: .leading) {
                        // The field's own prompt comes out as dark as a typed number.
                        if model.digits.isEmpty {
                            Text(model.country.example).font(.vl(17)).foregroundStyle(Color.vlTextSecondary.opacity(0.5))
                        }
                    }
                    .padding(.horizontal, 18)
                    .frame(height: 54)
                    .disabled(model.sending)
                    .onSubmit { Task { await model.submitPhone() } }
                    .accessibilityLabel("Phone number")
            }
            .signInBox(focused: focus == .phone, wrong: model.phoneError != nil)
            fieldError(model.phoneError ?? model.sendError)
            PrimaryWideButton(title: "Continue", loadingTitle: "Sending code…", loading: model.sending) {
                Task { await model.submitPhone() }
            }
            .disabled(!model.phoneValid)
            .padding(.top, 6)
            Text("By continuing you agree to the [Terms](https://www.vocallabs.ai/terms-and-conditions) and [Privacy policy](https://www.vocallabs.ai/privacy-policy).")
                .font(NotypeFont.sans(12.5))
                .foregroundStyle(NotypePaper.muted)
                .tint(NotypePaper.accentInk)
                .lineSpacing(NotypeFont.lineGap(12.5))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        }
    }

    // MARK: - Code

    private var codeStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            codeBoxes
            fieldError(model.codeError)
            PrimaryWideButton(title: model.verified ? "You’re in" : "Verify",
                              loadingTitle: "Verifying…", loading: model.verifying,
                              systemImage: model.verified ? "checkmark" : "arrow.right") {
                Task { await model.verify() }
            }
            .disabled(!model.codeComplete || model.verified)
            .padding(.top, 6)
            Group {
                if model.secondsLeft > 0 {
                    Text(String(format: "Resend in %d:%02d", model.secondsLeft / 60, model.secondsLeft % 60))
                        .monospacedDigit()
                        .foregroundStyle(Color.vlTextSecondary)
                } else {
                    Button(model.resending ? "Sending…" : "Resend code") { Task { await model.resend() } }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.vlTextPrimary)
                        .disabled(model.resending || model.verifying || model.verified)
                }
            }
            .font(.vl(13))
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
        }
    }

    /// Six boxes, one per digit, the next one marked. One text field lies over them, unseen, so
    /// typing, pasting and the code macOS offers from Messages all work.
    private var codeBoxes: some View {
        let typed = Array(model.code)
        return HStack(spacing: 8) {
            ForEach(0..<SignInModel.codeLength, id: \.self) { i in
                let isNext = focus == .code && i == typed.count
                ZStack {
                    if i < typed.count {
                        Text(String(typed[i])).font(.vlMono(23, .semibold)).foregroundStyle(Color.vlTextPrimary)
                    } else if isNext {
                        Rectangle().fill(Color.vlAccent).frame(width: 2, height: 26)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .signInBox(focused: isNext, wrong: model.codeError != nil)
            }
        }
        .accessibilityHidden(true)
        .overlay {
            TextField("", text: Binding(get: { model.code }, set: { model.setCode($0) }))
                .textFieldStyle(.plain)
                .textContentType(.oneTimeCode)
                .focused($focus, equals: .code)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .opacity(0.02)
                .disabled(model.verifying || model.verified)
                .onSubmit { Task { await model.verify() } }
                .accessibilityLabel("Verification code, 6 digits")
        }
        .contentShape(Rectangle())
        .onTapGesture { focus = .code }
    }

    // MARK: - Bits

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

private extension View {
    /// Sign-in's input box: rounded, with a green edge and glow while it has the focus.
    func signInBox(focused: Bool, wrong: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        return background(shape.fill(Color.vlControlBg))
            .overlay(shape.strokeBorder(wrong ? Color.vlError : focused ? Color.vlAccent : Color.vlControlBorder,
                                        lineWidth: focused ? 1.5 : 1))
            .background(shape.stroke(Color.vlAccent.opacity(focused ? 0.18 : 0), lineWidth: 8))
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
            .font(.vl(15, .bold))
            .foregroundStyle(active ? Color.vlOnAccent : Color.vlTextSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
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
