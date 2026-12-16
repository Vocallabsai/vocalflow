import SwiftUI

// The top of the dashboard's Home: a banner with a greeting, then quick-access cards for asking
// your notes, your dictionary and AI Polish.

/// Banner: graphite with the backdrop's grid and glow, the panda, and a greeting.
struct HomeBanner: View {
    @ObservedObject var appState: AppState

    var body: some View {
        ZStack(alignment: .leading) {
            LinearGradient(colors: [Color(hex: 0x1B1B19), Color(hex: 0x121210)], startPoint: .topLeading, endPoint: .bottomTrailing)
            JungleBackdrop(pixel: 2)
            // The panda on the right, like the landing page's mascot.
            GeometryReader { geo in
                PandaMark(size: 96, animated: true)
                    .position(x: geo.size.width * 0.78, y: geo.size.height * 0.56)
            }
            VStack(alignment: .leading, spacing: 14) {
                Text(greeting)
                    .vlHeading(46)
                    .foregroundStyle(Color.vlTextPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: 560, alignment: .leading) // clear of the panda
        }
        .frame(height: 270)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vlCardBorder, lineWidth: 1))
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 12 ? "Good morning" : hour < 17 ? "Good afternoon" : "Good evening"
        let first = appState.profileName.split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? "\(part)." : "\(part), \(first)."
    }
}

/// Three cards under the banner.
struct QuickAccessRow: View {
    @ObservedObject var appState: AppState
    @ObservedObject var router: MainWindowRouter

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quick access")
                .font(.vl(13, .semibold))
                .foregroundStyle(Color.vlTextPrimary)
            HStack(alignment: .top, spacing: 14) {
                QuickCard(eyebrow: "Chat", title: "Ask your notes",
                          action: ("Open chat", { router.route = .chat })) {
                    EmptyView()
                }
                QuickCard(eyebrow: "Dictionary", title: "Your words",
                          action: ("Add word", { router.route = .settings(.voice(.focusWords)) })) {
                    let words = Array(appState.focusWordTerms.prefix(4))
                    if words.isEmpty {
                        Text("No words yet")
                            .font(.vl(12)).foregroundStyle(Color.vlTextSecondary)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(words, id: \.self) { word in
                                Text(word)
                                    .font(.vl(12, .medium))
                                    .foregroundStyle(Color.vlTextPrimary)
                                    .padding(.horizontal, 9).padding(.vertical, 4)
                                    .background(Capsule().fill(Color.vlControlBg))
                            }
                        }
                    }
                }
                QuickCard(eyebrow: "AI Polish", title: "Clean it up",
                          action: ("Open AI Polish", { router.route = .settings(.voice(.aiPolish)) })) {
                    VStack(alignment: .leading, spacing: 7) {
                        setting("Fix spelling", appState.correctionModeEnabled ? "On" : "Off", on: appState.correctionModeEnabled)
                        setting("Grammar", appState.grammarCorrectionEnabled ? "On" : "Off", on: appState.grammarCorrectionEnabled)
                        setting("Code-mix", appState.codeMixEnabled && !appState.selectedCodeMix.isEmpty
                                ? appState.selectedCodeMix : "Off", on: appState.codeMixEnabled)
                        setting("Translate", appState.targetLanguageEnabled && !appState.selectedTargetLanguage.isEmpty
                                ? appState.selectedTargetLanguage : "Off", on: appState.targetLanguageEnabled)
                    }
                }
            }
        }
    }

    private func setting(_ name: String, _ value: String, on: Bool) -> some View {
        HStack(spacing: 7) {
            Circle().fill(on ? Color.vlAccent : Color.vlControlBorder).frame(width: 7, height: 7)
            Text(name).font(.vl(12.5)).foregroundStyle(Color.vlTextPrimary)
            Spacer(minLength: 6)
            Text(value).font(.vl(12)).foregroundStyle(Color.vlTextSecondary).lineLimit(1)
        }
    }
}

private struct QuickCard<Content: View>: View {
    let eyebrow: String
    let title: String
    let action: (String, () -> Void)
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(eyebrow).font(.vl(12, .medium)).foregroundStyle(Color.vlTextSecondary)
            Text(title).vlHeading(24)
                .foregroundStyle(Color.vlTextPrimary)
                .padding(.top, 6)
            content.padding(.top, 12)
            Spacer(minLength: 14)
            Button(action: action.1) {
                Text(action.0)
                    .font(.vl(12, .medium))
                    .foregroundStyle(Color.vlTextPrimary)
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.vlControlBg))
                    .contentShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .topLeading)
        .background(Color.vlCardBg.opacity(0.92), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(hovering ? Color.vlAccent.opacity(0.45) : Color.vlCardBorder, lineWidth: 1))
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
    }
}
