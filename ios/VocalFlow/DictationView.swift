import SwiftUI

/// Shown while a dictation runs with the app in front (cold start from the keyboard, or after
/// switching back to AgentPanda). Usually the app bounces straight back and the keyboard is the UI.
struct DictationView: View {
    @ObservedObject var controller: DictationController

    var body: some View {
        VStack(spacing: 22) {
            HStack {
                Button("Cancel") { controller.cancel() }
                    .foregroundStyle(Color.vlTextSecondary)
                Spacer()
            }
            Spacer()

            switch controller.phase {
            case .starting:
                BeeMark(size: 90, animated: true)
                Text("Starting the microphone…").foregroundStyle(Color.vlTextSecondary)

            case .recording:
                BeeMark(size: 90, animated: true)
                Text(controller.liveText.isEmpty ? "Listening… speak now" : controller.liveText)
                    .font(.title3)
                    .foregroundStyle(Color.vlTextPrimary)
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 80)
                Text("Tap ‹ (top left) to go back to your app and keep talking. The keyboard shows your words.")
                    .font(.footnote)
                    .foregroundStyle(Color.vlTextSecondary)
                    .multilineTextAlignment(.center)
                Button("Done") { controller.finish() }
                    .buttonStyle(VLAccentButtonStyle())

            case .transcribing:
                ProgressView().controlSize(.large)
                Text("Finishing your words…").foregroundStyle(Color.vlTextSecondary)

            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(Color.vlSuccess)
                Text(controller.finalText)
                    .font(.title3)
                    .foregroundStyle(Color.vlTextPrimary)
                    .multilineTextAlignment(.center)
                VLCard {
                    Label("Tap ‹ in the top left to go back. The AgentPanda keyboard types this for you.",
                          systemImage: "arrow.uturn.backward.circle")
                        .font(.callout)
                        .foregroundStyle(Color.vlTextPrimary)
                }
                Button("Copy instead") { UIPasteboard.general.string = controller.finalText }
                    .font(.callout)
                    .foregroundStyle(Color.vlTextSecondary)

            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Color.vlAccent)
                Text(message)
                    .foregroundStyle(Color.vlTextPrimary)
                    .multilineTextAlignment(.center)
                Button("Try again") { controller.retry() }
                    .buttonStyle(VLAccentButtonStyle())
            }

            Spacer()
        }
        .padding(24)
    }
}
