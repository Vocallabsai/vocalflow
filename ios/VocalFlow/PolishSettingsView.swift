import SwiftUI

/// AI Polish: what AgentPanda's server does to a dictation before the keyboard types it. Same steps as
/// the Mac (`LLMService.buildSystemPrompt`). Stored in App Group defaults (`AppSettings`).
struct PolishSettingsView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Runs on AgentPanda's server after each dictation. Nothing to set up. If it fails, AgentPanda types your words as you said them.")
                    .vlCaption()

                VLCard {
                    Toggle("Fix spelling", isOn: $settings.correctionModeEnabled)
                    VLInlineDivider()
                    Toggle("Fix grammar", isOn: $settings.grammarCorrectionEnabled)
                    VLInlineDivider()
                    Toggle("Mixed languages", isOn: $settings.codeMixEnabled)
                    if settings.codeMixEnabled {
                        Picker("Style", selection: $settings.selectedCodeMix) {
                            Text("Choose…").tag("")
                            ForEach(AppSettings.codeMixOptions, id: \.name) { option in
                                Text("\(option.name) (\(option.description))").tag(option.name)
                            }
                        }
                        Text("Writes words in other scripts in Roman letters, keeping the mix as you said it.")
                            .vlCaption()
                    }
                    VLInlineDivider()
                    Toggle("Translate", isOn: $settings.targetLanguageEnabled)
                    if settings.targetLanguageEnabled {
                        Picker("Into", selection: $settings.selectedTargetLanguage) {
                            ForEach(AppSettings.targetLanguages, id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
                .foregroundStyle(Color.vlTextPrimary)

                VLCard {
                    VLCardHeader(title: "Your instructions")
                    Text("Added to every polish, e.g. “Always formal English” or “Use British spelling”.")
                        .vlCaption()
                    TextEditor(text: $settings.customSystemPrompt)
                        .font(.system(size: 15))
                        .foregroundStyle(Color.vlTextPrimary)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(minHeight: 110)
                        .vlControlSurface()
                }
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("AI Polish")
        .navigationBarTitleDisplayMode(.inline)
        .vlScreen()
    }
}
