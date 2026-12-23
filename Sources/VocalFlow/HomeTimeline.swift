import AppKit
import SwiftUI

// The Home page in Granola's layout (the user's screenshot, 2026-12-19): a "Coming up" card with a
// row per day (big date on the left, that day's meetings on the right, ‹ › to page through days),
// then the meetings as a plain list under day headings. Our own colours and type.

/// Which days the "Coming up" card shows. Pure, tested in `ComingUpTests`.
enum ComingUp {
    struct Day: Equatable {
        /// Midnight of the day.
        let date: Date
        let meetings: [UpcomingMeeting]
    }

    /// Rows a page of the card shows.
    static let daysPerPage = 5

    /// Today first, even when nothing is left today, then every later day that has meetings.
    static func days(_ upcoming: [UpcomingMeeting], now: Date, calendar: Calendar = .current) -> [Day] {
        let today = calendar.startOfDay(for: now)
        var byDay: [Date: [UpcomingMeeting]] = [:]
        for meeting in upcoming where meeting.end > now {
            byDay[calendar.startOfDay(for: meeting.start), default: []].append(meeting)
        }
        let later = byDay.keys.filter { $0 > today }.sorted()
        return [Day(date: today, meetings: (byDay[today] ?? []).sorted { $0.start < $1.start })]
            + later.map { Day(date: $0, meetings: (byDay[$0] ?? []).sorted { $0.start < $1.start }) }
    }

    /// "Today", "Yesterday", "Mon 14 Dec" (with the year when it isn't this year): the meetings
    /// list's day headings.
    static func dayTitle(_ day: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        formatter.dateFormat = sameYear ? "EEE d MMM" : "EEE d MMM yyyy"
        return formatter.string(from: day)
    }
}

// MARK: - Coming up

/// The next meetings from the Mac's calendar, a row per day, with one-click notes on hover.
struct ComingUpCard: View {
    @ObservedObject var calendar: CalendarService
    @ObservedObject var store: NotesStore
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var router: MainWindowRouter
    let startEventNotes: (UpcomingMeeting) -> Void
    /// Shown at the right of the heading (Home's New note / Start meeting).
    var accessory: AnyView?

    var body: some View {
        ComingUpDays(days: ComingUp.days(calendar.upcoming, now: Date()), isAuthorized: calendar.isAuthorized,
                     store: store, recorder: recorder, router: router, startEventNotes: startEventNotes,
                     accessory: accessory)
    }
}

/// The "Coming up" heading and card for given days (`ComingUpCard` feeds it the calendar).
struct ComingUpDays: View {
    let days: [ComingUp.Day]
    let isAuthorized: Bool
    @ObservedObject var store: NotesStore
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var router: MainWindowRouter
    let startEventNotes: (UpcomingMeeting) -> Void
    var accessory: AnyView?

    @State private var page = 0

    var body: some View {
        let pages = max(1, Int((Double(days.count) / Double(ComingUp.daysPerPage)).rounded(.up)))
        let shown = Array(days.dropFirst(min(page, pages - 1) * ComingUp.daysPerPage).prefix(ComingUp.daysPerPage))
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 6) {
                Text("Coming up").vlHeading(VLPage.titleSize).foregroundStyle(Color.vlTextPrimary)
                pageButton("gearshape", enabled: true) { router.route = .settings(.calendar) }
                    .help("Calendar settings: which calendars, or disconnect")
                Spacer()
                if isAuthorized && pages > 1 {
                    pageButton("chevron.left", enabled: page > 0) { page -= 1 }
                    pageButton("chevron.right", enabled: page < pages - 1) { page += 1 }
                }
                if let accessory {
                    accessory.padding(.leading, 6)
                }
            }
            VStack(spacing: 0) {
                if !isAuthorized {
                    HStack(spacing: 12) {
                        Image(systemName: "calendar").foregroundStyle(Color.vlTextSecondary)
                        Text("Connect your calendar to see what's coming up")
                            .font(.vl(13.5)).foregroundStyle(Color.vlTextSecondary)
                        Spacer()
                        Button("Connect") { router.route = .settings(.calendar) }
                            .buttonStyle(VLSecondaryButtonStyle())
                    }
                    .padding(18)
                } else {
                    ForEach(Array(shown.enumerated()), id: \.element.date) { index, day in
                        if index > 0 { DashedLine().stroke(Color.vlCardBorder, style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(height: 1) }
                        dayRow(day)
                    }
                }
            }
            .background(Color.vlCardBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.vlCardBorder, lineWidth: 1))
        }
    }

    private func pageButton(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.vl(12, .medium)).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Color.vlTextPrimary : Color.vlTextSecondary.opacity(0.4))
        .disabled(!enabled)
    }

    private func dayRow(_ day: ComingUp.Day) -> some View {
        let isToday = Calendar.current.isDateInToday(day.date)
        return HStack(alignment: .top, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Text(Self.format(day.date, "d"))
                    .font(.vl(26, .light))
                    .monospacedDigit()
                    .foregroundStyle(Color.vlTextPrimary)
                    .frame(minWidth: 38, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(Self.format(day.date, "MMMM")).font(.vl(12, .medium)).foregroundStyle(Color.vlTextPrimary)
                        if isToday { Circle().fill(Color.vlError).frame(width: 5, height: 5) }
                    }
                    Text(Self.format(day.date, "EEE")).font(.vl(11.5)).foregroundStyle(Color.vlTextSecondary)
                }
            }
            .frame(width: 180, alignment: .leading)

            VStack(alignment: .leading, spacing: 8) {
                if day.meetings.isEmpty {
                    HStack(spacing: 14) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.vlControlBorder).frame(width: 3, height: 22)
                        Text("No more events today").font(.vl(14)).foregroundStyle(Color.vlTextSecondary)
                    }
                }
                ForEach(day.meetings) { meeting in
                    ComingUpMeetingLine(meeting: meeting, store: store, recorder: recorder, router: router,
                                        startEventNotes: startEventNotes)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private static func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

/// One meeting in a "Coming up" day: its calendar's colour bar, title and time; on hover (or
/// while it's on), join / take notes / open notes.
private struct ComingUpMeetingLine: View {
    let meeting: UpcomingMeeting
    @ObservedObject var store: NotesStore
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var router: MainWindowRouter
    let startEventNotes: (UpcomingMeeting) -> Void
    @State private var hovering = false

    var body: some View {
        let existing = store.notes.first { $0.calendarEventID == meeting.id }
        let isLive = meeting.start <= Date() && meeting.end > Date()
        let isRecordingThis = existing.map { recorder.activeNoteID == $0.id } ?? false
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(cgColor: meeting.calendarColor ?? CGColor(gray: 0.55, alpha: 1)))
                .frame(width: 3, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.title).font(.vl(14, .medium)).foregroundStyle(Color.vlTextPrimary).lineLimit(1)
                Text("\(Self.time(meeting.start)) – \(Self.time(meeting.end))")
                    .font(.vl(12)).monospacedDigit().foregroundStyle(Color.vlTextSecondary)
            }
            Spacer(minLength: 8)
            if isRecordingThis {
                HStack(spacing: 5) { PulsingDot(); Text("Recording") }
                    .font(.vl(12)).foregroundStyle(Color.vlError)
            } else if hovering || isLive {
                if let link = meeting.videoLink {
                    Button { NSWorkspace.shared.open(link) } label: { Image(systemName: "video") }
                        .buttonStyle(VLSecondaryButtonStyle())
                        .help("Join the call")
                }
                if let existing {
                    Button("Open notes") { router.openNoteID = existing.id }
                        .buttonStyle(VLSecondaryButtonStyle())
                }
                if recorder.state == .idle {
                    Button { startEventNotes(meeting) } label: {
                        Label(existing == nil ? "Take notes" : "Resume", systemImage: "record.circle")
                    }
                    .buttonStyle(VLAccentButtonStyle())
                }
            }
        }
        .frame(minHeight: 32)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private static func time(_ date: Date) -> String {
        date.clockTime
    }
}

extension Date {
    /// "09:05", "17:28": 24-hour like Granola. The system's 12-hour clock without am/pm read
    /// 3 pm as "03:00".
    var clockTime: String { Self.clockFormatter.string(from: self) }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

/// A horizontal line for dashed separators.
struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

// MARK: - Meetings list

/// One meeting in the Home list: a document icon, the title, who was in it (or that it's
/// recording / being written up), and the time; copy and move/delete on hover.
struct NoteRow: View {
    let note: Note
    let isRecording: Bool
    let isEnhancing: Bool
    let folderName: String?
    let folders: [Folder]
    let onOpen: () -> Void
    let onMove: (UUID?) -> Void
    let onDelete: () -> Void
    /// A teammate's note (team workspace): whose it is. Such a row only opens; it can't be
    /// moved, copied or deleted from here.
    var owner: String? = nil
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.vlControlBg)
                RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.vlCardBorder, lineWidth: 1)
                Image(systemName: "doc.text").font(.vl(13)).foregroundStyle(Color.vlTextSecondary)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 3) {
                Text(note.displayTitle).font(.vl(14.5, .medium)).foregroundStyle(Color.vlTextPrimary).lineLimit(1)
                subtitle
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if hovering && owner == nil {
                HStack(spacing: 6) {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(note.enhancedNotes ?? note.userNotes, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.plain)
                        .help("Copy notes")
                    Menu {
                        Menu("Move to Folder") {
                            Button("None") { onMove(nil) }
                            ForEach(folders) { folder in Button(folder.name) { onMove(folder.id) } }
                        }
                        Divider()
                        Button("Delete Note…", role: .destructive, action: onDelete).disabled(isRecording)
                    } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(width: 22)
                }
                .font(.vl(13))
                .foregroundStyle(Color.vlTextSecondary)
            }
            Text(note.listDate.clockTime)
                .font(.vl(12.5)).monospacedDigit()
                .foregroundStyle(Color.vlTextSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(hovering ? Color.vlControlBg.opacity(0.6) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onOpen)
    }

    @ViewBuilder
    private var subtitle: some View {
        Group {
            if isRecording {
                HStack(spacing: 5) { PulsingDot(); Text("Recording") }.foregroundStyle(Color.vlError)
            } else if isEnhancing {
                Label("Writing notes…", systemImage: "sparkles").foregroundStyle(Color.vlTextSecondary)
            } else if let owner {
                Label(owner, systemImage: "person.2").foregroundStyle(Color.vlTextSecondary)
            } else {
                Text(Self.people(note, folderName: folderName)).foregroundStyle(Color.vlTextSecondary)
            }
        }
        .font(.vl(12))
        .lineLimit(1)
    }

    /// "Me", "Me, Mritunjoy Das" (Google Meet's list), and the folder when on Home.
    static func people(_ note: Note, folderName: String?) -> String {
        var parts = ["Me"] + (note.participants ?? [])
        if parts.count > 4 { parts = Array(parts.prefix(3)) + ["+\(parts.count - 3)"] }
        var text = parts.joined(separator: ", ")
        if let folderName { text += " · \(folderName)" }
        return text
    }
}
