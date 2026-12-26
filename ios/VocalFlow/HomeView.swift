import SwiftUI

/// Home: dictation status, meetings, AI Polish, the Dictionary and the account.
struct HomeView: View {
    let app: AppModel
    @ObservedObject var dictation: DictationController
    @ObservedObject var settings: AppSettings
    @ObservedObject var account: AccountManager
    @State private var path: [HomeRoute] = []
    @State private var confirmSignOut = false
    @State private var keyboardSeen = SharedTranscript.keyboardLastSeen()
    @Environment(\.scenePhase) private var scenePhase

    init(app: AppModel) {
        self.app = app
        dictation = app.dictation
        settings = app.settings
        account = app.account
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    dictationCard
                    MeetingsCard(recorder: app.recorder, store: app.store,
                                 open: { path.append(.note($0)) },
                                 openAll: { path.append(.notes) })
                    linksCard
                    accountCard
                }
                .padding(20)
            }
            .vlScreen()
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: HomeRoute.self) { route in
                switch route {
                case .polish:     PolishSettingsView(settings: settings)
                case .dictionary: DictionaryView(settings: settings)
                case .notes:      NotesListView(recorder: app.recorder, store: app.store)
                case .note(let id): NoteDetailView(recorder: app.recorder, store: app.store, noteID: id)
                }
            }
        }
        .tint(.vlAccent)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { keyboardSeen = SharedTranscript.keyboardLastSeen() }
        }
        .alert("Sign out of AgentPanda?", isPresented: $confirmSignOut) {
            Button("Sign out", role: .destructive) { account.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll need your phone number and a code to sign in again. Your notes stay on this iPhone.")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            BeeMark(size: 46, animated: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(greeting)
                    .font(.system(size: 28, weight: .regular, design: .serif))
                    .foregroundStyle(Color.vlTextPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("AgentPanda").font(.system(size: 13, weight: .semibold)).tracking(1.4)
                    .foregroundStyle(Color.vlAccent)
            }
        }
        .padding(.top, 8)
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 12 ? "Good morning" : hour < 17 ? "Good afternoon" : "Good evening"
        let first = account.session?.name?.split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? "\(part)." : "\(part), \(first)."
    }

    // MARK: - Dictation

    private var dictationCard: some View {
        VLCard {
            VLCardHeader(title: "Dictation")
            statusRow(icon: dictationIcon, tint: dictationTint, text: dictationStatus)
            if dictation.micHot {
                Text("The mic stays on for 3 minutes after a dictation, so the next one starts at once. That's why the mic indicator is on.")
                    .vlCaption()
                Button("Turn off the mic now") { dictation.coolDown() }
                    .buttonStyle(VLSecondaryButtonStyle())
            }
            VLInlineDivider()
            if keyboardSeen != nil {
                statusRow(icon: "keyboard", tint: .vlSuccess, text: "AgentPanda keyboard is on, with Full Access.")
            } else {
                statusRow(icon: "keyboard", tint: .vlTextSecondary, text: "AgentPanda keyboard not used yet.")
                Text("Settings → AgentPanda → Keyboards: turn on AgentPanda and Allow Full Access. Then tap 🌐 in any app to switch to it.")
                    .vlCaption()
                Button("Open Settings") { openAppSettings() }
                    .buttonStyle(VLSecondaryButtonStyle())
            }
        }
    }

    private var dictationStatus: String {
        if dictation.isActive, case .recording = dictation.phase { return "Listening…" }
        if dictation.isActive, case .transcribing = dictation.phase { return "Finishing your words…" }
        if dictation.micHot { return "Ready: the next dictation starts instantly." }
        if let last = dictation.lastDictationAt {
            return "Last dictation \(last.formatted(.relative(presentation: .named)))."
        }
        return "Tap the mic on the AgentPanda keyboard in any app."
    }

    private var dictationIcon: String {
        if dictation.micHot { return "mic.fill" }
        return "mic"
    }

    private var dictationTint: Color { dictation.micHot ? .vlAccent : .vlTextSecondary }

    private func statusRow(icon: String, tint: Color, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint).frame(width: 22)
            Text(text).font(.system(size: 15)).foregroundStyle(Color.vlTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - AI Polish + Dictionary

    private var linksCard: some View {
        VLCard {
            NavigationLink(value: HomeRoute.polish) {
                linkRow(icon: "sparkles", title: "AI Polish", detail: polishSummary)
            }
            VLInlineDivider()
            NavigationLink(value: HomeRoute.dictionary) {
                linkRow(icon: "book.closed", title: "Dictionary", detail: dictionarySummary)
            }
        }
    }

    private var polishSummary: String {
        var on: [String] = []
        if settings.correctionModeEnabled { on.append("spelling") }
        if settings.grammarCorrectionEnabled { on.append("grammar") }
        if settings.codeMixEnabled && !settings.selectedCodeMix.isEmpty { on.append(settings.selectedCodeMix) }
        if settings.targetLanguageEnabled { on.append("to \(settings.selectedTargetLanguage)") }
        if !settings.customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { on.append("your instructions") }
        return on.isEmpty ? "Off" : on.joined(separator: ", ").capitalizedFirst
    }

    private var dictionarySummary: String {
        let words = settings.focusWordTerms
        if words.isEmpty { return "No words yet" }
        let shown = words.prefix(3).joined(separator: ", ")
        return words.count > 3 ? "\(shown) +\(words.count - 3)" : shown
    }

    private func linkRow(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundStyle(Color.vlOnAccent)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 9).fill(LinearGradient.vlAccent))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.vlTextPrimary)
                Text(detail).font(.system(size: 13)).foregroundStyle(Color.vlTextSecondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.vlTextSecondary)
        }
        .contentShape(Rectangle())
    }

    // MARK: - Account

    @ViewBuilder
    private var accountCard: some View {
        if let session = account.session {
            VLCard {
                VLCardHeader(title: "Account")
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(Color.vlAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.name ?? "Your account")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.vlTextPrimary)
                        Text(maskedPhone(session.phone))
                            .font(.system(size: 14).monospacedDigit())
                            .foregroundStyle(Color.vlTextSecondary)
                    }
                    Spacer()
                }
                VLInlineDivider()
                Toggle("Send AI notes to your account", isOn: $settings.syncNotesToAccount)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.vlTextPrimary)
                Text("Each meeting's title and AI notes go to your account, so Oplo can read them. Transcripts and audio stay on this iPhone.")
                    .vlCaption()
                VLInlineDivider()
                Button("Sign out") { confirmSignOut = true }
                    .buttonStyle(VLSecondaryButtonStyle())
                    .foregroundStyle(Color.vlError)
            }
        }
    }
}

enum HomeRoute: Hashable {
    case polish, dictionary
    case notes
    case note(UUID)
}

/// "+91 98765 4••••" from "+919876543210": the account's number without showing all of it.
func maskedPhone(_ e164: String) -> String {
    let digits = e164.filter(\.isNumber)
    // Longest calling code first, so "+971…" isn't read as "+9…".
    for c in PhoneCountries.all.sorted(by: { $0.dial.count > $1.dial.count }) where digits.hasPrefix(c.dial) {
        let national = String(digits.dropFirst(c.dial.count))
        if national.count >= c.min && national.count <= c.max {
            return PhoneCountries.masked(national, c)
        }
    }
    return String(e164.dropLast(4)) + String(repeating: "•", count: min(4, e164.count))
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
