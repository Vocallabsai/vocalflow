import SwiftUI
import AppKit

/// Chat with your meeting notes. Answers come from the configured LLM using the
/// notes as context (see `NotesChat`).
struct ChatPage: View {
    @ObservedObject var appState: AppState
    @ObservedObject var chat: NotesChatStore

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Chat")
                    .font(.system(size: 34, weight: .regular, design: .serif)) // like Home and the settings pages
                    .foregroundStyle(Color.vlTextPrimary)
                Spacer()
                Button {
                    chat.newChat()
                } label: {
                    Label("New chat", systemImage: "square.and.pencil")
                }
                .buttonStyle(VLSecondaryButtonStyle())
                .disabled(chat.messages.isEmpty || chat.isThinking)
            }
            .padding(.horizontal, 28)
            .padding(.top, 40)
            .padding(.bottom, 12)
            .frame(maxWidth: 820)

            if chat.messages.isEmpty {
                emptyState
            } else {
                conversation
            }

            VStack(spacing: 10) {
                if chat.messages.isEmpty {
                    RecipeChips { recipe in Task { await chat.ask(recipe: recipe) } }
                }
                AskBar(appState: appState, isBusy: chat.isThinking,
                       placeholder: chat.messages.isEmpty ? "Ask anything about your notes" : "Ask a follow-up") { question in
                    Task { await chat.ask(question) }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
            .frame(maxWidth: 820)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 30))
                .foregroundStyle(Color.vlAccentHover)
            Text("Ask about your meetings")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.vlTextPrimary)
            Text("“What did we decide about pricing?” · “What do I owe Rahul?” · “Summarize yesterday's calls”")
                .font(.system(size: 13))
                .foregroundStyle(Color.vlTextSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(chat.messages) { message in
                        ChatBubble(message: message)
                    }
                    if chat.isThinking {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Reading your notes…")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.vlTextSecondary)
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 8)
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: chat.messages.count) { _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: chat.isThinking) { _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }
}

private struct ChatBubble: View {
    let message: ChatMessage

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 80)
                Text(message.text)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.vlTextPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.vlAccent.opacity(0.28), in: RoundedRectangle(cornerRadius: 14))
                    .textSelection(.enabled)
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                if message.isError {
                    Label(message.text, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.vlError)
                } else {
                    MarkdownView(markdown: message.text)
                    Button {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(message.text, forType: .string)
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.vlTextSecondary)
                }
            }
            .padding(.trailing, 40)
        }
    }
}
