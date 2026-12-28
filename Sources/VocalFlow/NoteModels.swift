import Foundation

// ============================================================
// Meeting-notes data model.
//
// Stored on this Mac by LocalNotesDatabase (JSON-encoded rows).
// Notes, transcript lines and folders.
// CodingKeys keep snake_case field names in the stored JSON.
// ============================================================

/// Who said a transcript line. `me` = the local microphone, `them` = system
/// audio (everyone else on the call). Two separate capture streams means the
/// label is known for certain — no diarization guesswork.
enum Speaker: String, Codable {
    case me
    case them

    var displayName: String {
        switch self {
        case .me:   return "Me"
        case .them: return "Them"
        }
    }
}

struct TranscriptSegment: Identifiable, Codable, Equatable {
    var id: UUID
    var noteID: UUID
    var speaker: Speaker
    var text: String
    /// Milliseconds from the start of the note's first recording.
    var startMs: Int
    var endMs: Int
    /// Who on the other side said it: a name from the browser extension (Google Meet), or
    /// "Speaker 2" from Deepgram's diarization. nil for the user's own lines and older notes.
    var speakerName: String? = nil

    /// "Priya", "Speaker 2", "Me" or "Them".
    var label: String { speakerName ?? speaker.displayName }

    enum CodingKeys: String, CodingKey {
        case id
        case noteID  = "note_id"
        case speaker
        case text
        case startMs = "start_ms"
        case endMs   = "end_ms"
        case speakerName = "speaker_name"
    }
}

struct Folder: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case createdAt = "created_at"
    }
}

struct Note: Identifiable, Codable, Equatable {
    static let untitled = "New note"

    var id: UUID
    var folderID: UUID?
    var title: String
    /// What the user typed themselves during the meeting (plain text).
    var userNotes: String
    /// AI-generated Markdown built from `userNotes` + transcript. nil until generated.
    var enhancedNotes: String?
    var calendarEventID: String?
    var startedAt: Date?
    var endedAt: Date?
    var createdAt: Date
    var updatedAt: Date
    /// Google Meet calls only, from the browser extension: the user's own name in the call, so
    /// the uploaded transcript can say who "Me" was. nil for other meetings and older notes.
    var selfName: String? = nil
    /// Google Meet calls only: everyone else Meet listed while this note was recording.
    var participants: [String]? = nil
    /// Who came to the call and when, worked out on this Mac from what the call showed. Never uploaded.
    var attendance: [Attendee]? = nil
    /// The workspace the note was made in (Mac: Workspaces.swift). nil for notes from before
    /// workspaces, which belong to the first personal workspace.
    var workspaceID: UUID? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case folderID        = "folder_id"
        case title
        case userNotes       = "user_notes"
        case enhancedNotes   = "enhanced_notes"
        case calendarEventID = "calendar_event_id"
        case startedAt       = "started_at"
        case endedAt         = "ended_at"
        case createdAt       = "created_at"
        case updatedAt       = "updated_at"
        case selfName        = "self_name"
        case participants
        case attendance
        case workspaceID     = "workspace_id"
    }

    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? Self.untitled : t
    }

    var hasEnhancedNotes: Bool {
        !(enhancedNotes ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The date a note is filed under in lists: when the meeting started, else when created.
    var listDate: Date { startedAt ?? createdAt }

    static func newLocal(title: String = untitled, folderID: UUID? = nil) -> Note {
        let now = Date()
        return Note(id: UUID(), folderID: folderID, title: title, userNotes: "",
                    enhancedNotes: nil, calendarEventID: nil, startedAt: nil, endedAt: nil,
                    createdAt: now, updatedAt: now)
    }
}

/// One person in a recorded call, and each stretch they were in it.
struct Attendee: Codable, Equatable {
    enum Ending: String, Codable {
        /// Still there when the recording (or the user's own call) ended.
        case stayed
        case left
        /// Dropped out of view while the call wasn't showing everyone: may have left, or not.
        case lastSeen = "last_seen"
    }

    struct Stay: Codable, Equatable {
        var start: Date
        var end: Date
        var ending: Ending
    }

    var name: String
    var isMe: Bool
    /// In time order, never empty.
    var stays: [Stay]

    /// `earlier` (saved from the note's last recording) with this recording's people added. A stay
    /// that goes on where the last one stopped is one stay.
    static func merge(_ earlier: [Attendee], _ later: [Attendee]) -> [Attendee] {
        var all = earlier
        for person in later {
            guard let i = all.firstIndex(where: { $0.name.caseInsensitiveCompare(person.name) == .orderedSame }) else {
                all.append(person)
                continue
            }
            all[i].isMe = all[i].isMe || person.isMe
            for stay in person.stays {
                if let last = all[i].stays.last, stay.start <= last.end.addingTimeInterval(60) {
                    guard stay.end >= last.end else { continue }
                    all[i].stays[all[i].stays.count - 1] = Stay(start: min(last.start, stay.start), end: stay.end, ending: stay.ending)
                } else {
                    all[i].stays.append(stay)
                }
            }
        }
        return sorted(all)
    }

    /// The user first, then by when each person came.
    static func sorted(_ people: [Attendee]) -> [Attendee] {
        people.sorted { a, b in
            if a.isMe != b.isMe { return a.isMe }
            let (x, y) = (a.stays.first?.start ?? .distantFuture, b.stays.first?.start ?? .distantFuture)
            return x == y ? a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending : x < y
        }
    }
}

/// What the user told us about themselves (Settings → Profile). Given to the LLM
/// so notes say "Asha (Product Manager)" instead of "Me", and use company context.
struct UserProfile: Equatable {
    var name = ""
    var jobTitle = ""
    var company = ""
    var companyAbout = ""

    /// One short paragraph for prompts, or nil when nothing is filled in.
    var promptContext: String? {
        func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        var who = clean(name)
        let role = [clean(jobTitle), clean(company)].filter { !$0.isEmpty }.joined(separator: " at ")
        if !role.isEmpty { who = who.isEmpty ? role : "\(who), \(role)" }
        var lines: [String] = []
        if !who.isEmpty { lines.append("\"Me\" in the transcript is \(who).") }
        let about = clean(companyAbout)
        if !about.isEmpty { lines.append("About their company: \(about)") }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
