import SwiftUI
import AppKit

/// The note toolbar's people button: how many came to the call, and on a click who and when.
/// Hidden when the call gave no names (no extension, or not a Meet, Zoom or Teams call).
struct AttendanceButton: View {
    let note: Note
    let recorder: MeetingRecorder
    let isRecording: Bool
    @State private var open = false

    var body: some View {
        // People come and go while recording; the recorder doesn't publish that.
        TimelineView(.periodic(from: .now, by: isRecording ? 3 : 3600)) { _ in
            if let people = recorder.attendance(for: note), !people.isEmpty {
                Button { open.toggle() } label: {
                    Label("\(people.count)", systemImage: "person.2")
                        .font(.vl(12))
                        .foregroundStyle(Color.vlTextSecondary)
                        .padding(.horizontal, 9)
                        .frame(height: 30)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlControlBorder, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("Attendance")
                .accessibilityLabel("Attendance, \(people.count) people")
                .popover(isPresented: $open, arrowEdge: .bottom) {
                    AttendanceList(people: people, isLive: isRecording)
                }
            }
        }
        .fixedSize()
    }
}

struct AttendanceList: View {
    let people: [Attendee]
    let isLive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Attendance").vlLabel()
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.table(people, isLive: isLive), forType: .string)
                }
                .buttonStyle(VLSecondaryButtonStyle())
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(people, id: \.name) { person in
                        HStack(alignment: .firstTextBaseline, spacing: 16) {
                            Text(person.isMe ? "\(person.name) (you)" : person.name)
                                .font(.vl(13))
                                .foregroundStyle(Color.vlTextPrimary)
                                .lineLimit(2)
                            Spacer(minLength: 0)
                            VStack(alignment: .trailing, spacing: 3) {
                                ForEach(Array(person.stays.enumerated()), id: \.offset) { _, stay in
                                    Text(Self.text(stay, isLive: isLive))
                                        .font(.vl(12))
                                        .foregroundStyle(Color.vlTextSecondary)
                                }
                            }
                            .fixedSize()
                        }
                    }
                }
            }
            .frame(height: min(CGFloat(people.map { max(1, $0.stays.count) }.reduce(0, +)) * 28, 320))
        }
        .padding(16)
        .frame(width: 380)
        .background(Color.vlCardBg)
    }

    /// "10:02 – 10:45", "10:02 – now", or "10:02, last seen 10:20" when the call wasn't showing
    /// everyone, so nobody can say they left.
    static func text(_ stay: Attendee.Stay, isLive: Bool) -> String {
        let start = stay.start.clockTime
        switch stay.ending {
        case .lastSeen: return "\(start), last seen \(stay.end.clockTime)"
        case .stayed where isLive && Date().timeIntervalSince(stay.end) < 10: return "\(start) – now"
        case .stayed, .left: return "\(start) – \(stay.end.clockTime)"
        }
    }

    /// Tab-separated, so it pastes into a spreadsheet as columns.
    static func table(_ people: [Attendee], isLive: Bool = false) -> String {
        (["Name\tTime"] + people.map { person in
            "\(person.name)\t" + person.stays.map { text($0, isLive: isLive) }.joined(separator: "; ")
        }).joined(separator: "\n")
    }
}
