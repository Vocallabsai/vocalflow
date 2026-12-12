import SwiftUI

/// The Dictionary (focus words): add, edit, favorite and delete entries. A UI layer over the same
/// newline "word" / "trigger : replacement" string the Mac uses (`FocusWordsDictionary`):
/// plain words are sent to speech-to-text as keyterms; "trigger : replacement" lines are
/// expanded after each dictation.
struct DictionaryView: View {
    @ObservedObject var settings: AppSettings

    @State private var trigger = ""
    @State private var replacement = ""
    /// Original key of the entry being edited; nil = adding a new one.
    @State private var editingKey: String?
    @FocusState private var triggerFocused: Bool

    private var entries: [DictionaryEntry] { FocusWordsDictionary.parseEntries(settings.focusWords) }

    /// Favorites pinned first; original order kept within each group.
    private var displayed: [DictionaryEntry] {
        let favs = settings.favoriteFocusWords
        return entries.filter { favs.contains($0.key.lowercased()) } + entries.filter { !favs.contains($0.key.lowercased()) }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text(editingKey.map { "Edit “\($0)”" } ?? "Add a word")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.vlTextPrimary)
                    Text("A word on its own locks its spelling (names, brands). Add a replacement to expand what you say, like “my email” → your address.")
                        .vlCaption()
                    TextField("Word or phrase", text: $trigger)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($triggerFocused)
                        .padding(.horizontal, 12).frame(height: 46)
                        .vlControlSurface()
                    TextField("Replacement (optional)", text: $replacement)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12).frame(height: 46)
                        .vlControlSurface()
                        .onSubmit(commit)
                    HStack(spacing: 10) {
                        Button(editingKey == nil ? "Add" : "Save", action: commit)
                            .buttonStyle(VLAccentButtonStyle())
                            .disabled(trigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if editingKey != nil {
                            Button("Cancel", action: resetEditor)
                                .buttonStyle(VLSecondaryButtonStyle())
                        }
                    }
                }
                .padding(.vertical, 6)
                .listRowBackground(Color.vlCardBg)
            }

            Section {
                if entries.isEmpty {
                    Text("Nothing here yet. Words you add show up here.")
                        .vlCaption()
                        .listRowBackground(Color.vlCardBg)
                } else {
                    ForEach(displayed, id: \.key) { entry in
                        row(entry)
                            .listRowBackground(editingKey == entry.key ? Color.vlControlBg : Color.vlCardBg)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { delete(entry) } label: { Label("Delete", systemImage: "trash") }
                            }
                            .swipeActions(edge: .leading) {
                                Button { toggleFavorite(entry) } label: {
                                    Label(isFavorite(entry) ? "Unpin" : "Pin", systemImage: isFavorite(entry) ? "star.slash" : "star")
                                }
                                .tint(Color.vlAccent)
                            }
                    }
                }
            } header: {
                Text("Entries (\(entries.count))").foregroundStyle(Color.vlTextSecondary)
            } footer: {
                if !entries.isEmpty {
                    Text("Tap to edit. Swipe left to delete, right to pin.").foregroundStyle(Color.vlTextSecondary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Dictionary")
        .navigationBarTitleDisplayMode(.inline)
        .vlScreen()
    }

    private func row(_ entry: DictionaryEntry) -> some View {
        Button {
            beginEdit(entry)
        } label: {
            HStack(spacing: 10) {
                if isFavorite(entry) {
                    Image(systemName: "star.fill").font(.system(size: 12)).foregroundStyle(Color.vlAccent)
                }
                Text(entry.key).foregroundStyle(Color.vlTextPrimary)
                if entry.value != entry.key {
                    Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.vlTextSecondary)
                    Text(entry.value).foregroundStyle(Color.vlTextSecondary).lineLimit(1)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Editing (same rules as the Mac's Dictionary page)

    private func save(_ list: [DictionaryEntry]) {
        settings.focusWords = list
            .map { $0.key == $0.value ? $0.key : "\($0.key) : \($0.value)" }
            .joined(separator: "\n")
    }

    private func isFavorite(_ entry: DictionaryEntry) -> Bool {
        settings.favoriteFocusWords.contains(entry.key.lowercased())
    }

    private func toggleFavorite(_ entry: DictionaryEntry) {
        let key = entry.key.lowercased()
        if settings.favoriteFocusWords.contains(key) {
            settings.favoriteFocusWords.remove(key)
        } else {
            settings.favoriteFocusWords.insert(key)
        }
    }

    private func beginEdit(_ entry: DictionaryEntry) {
        editingKey = entry.key
        trigger = entry.key
        replacement = entry.value == entry.key ? "" : entry.value
        triggerFocused = true
    }

    private func delete(_ entry: DictionaryEntry) {
        save(entries.filter { $0.key != entry.key })
        settings.favoriteFocusWords.remove(entry.key.lowercased())
        if editingKey == entry.key { resetEditor() }
    }

    private func resetEditor() {
        editingKey = nil
        trigger = ""
        replacement = ""
    }

    private func commit() {
        let key = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let entry = DictionaryEntry(key: key, value: value.isEmpty ? key : value)
        var list = entries
        if let editing = editingKey, let index = list.firstIndex(where: { $0.key == editing }) {
            // Carry a favorite across a rename.
            if settings.favoriteFocusWords.contains(editing.lowercased()), editing.lowercased() != key.lowercased() {
                settings.favoriteFocusWords.remove(editing.lowercased())
                settings.favoriteFocusWords.insert(key.lowercased())
            }
            list[index] = entry
        } else if let index = list.firstIndex(where: { $0.key.lowercased() == key.lowercased() }) {
            list[index] = entry // re-adding an existing word updates it
        } else {
            list.append(entry)
        }
        save(list)
        resetEditor()
    }
}
