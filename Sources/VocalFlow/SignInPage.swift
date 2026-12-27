import SwiftUI

/// What the panda on sign-in's green card is watching.
enum PandaMood { case pointer, number, code }

/// Sign-in: the form on the left and, on the right, a green card with a big panda rising from its
/// bottom edge. The panda looks at the pointer, then at the number being typed, and shuts its eyes
/// while the code goes in. The website's login page (berrikaai/agentpandalp) has the same layout.
struct SignInPage: View {
    @ObservedObject var account: AccountManager
    @State private var mood = PandaMood.pointer
    @State private var pointer: CGPoint?

    var body: some View {
        GeometryReader { geo in
            // Grows up to 30% on a big screen (a 27" monitor), so it doesn't sit small in the middle.
            let big = min(1.3, max(1, min(geo.size.width / 1710, geo.size.height / 980)))
            let half = geo.size.width / 2
            HStack(spacing: 0) {
                form
                    .frame(width: min(400 * big, half - 72), alignment: .leading)
                    .frame(width: half, height: geo.size.height)
                SignInCard(look: look(in: geo.size), eyesShut: mood == .code, width: half - 16)
                    .padding(EdgeInsets(top: 16, leading: 0, bottom: 16, trailing: 16))
                    .frame(width: half, height: geo.size.height)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard case .active(let point) = phase else { return }
                pointer = point
                if mood == .number { mood = .pointer }
            }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                AgentPandaMark(size: 28)
                Text("AgentPanda")
                    .font(NotypeFont.serif(25))
                    .tracking(-0.5)
                    .foregroundStyle(NotypePaper.ink)
            }
            .padding(.bottom, 44)
            SignInView(account: account, mood: $mood)
        }
    }

    /// Where the panda's eyes point, -1…1 on each axis.
    private func look(in size: CGSize) -> CGSize {
        if mood == .number { return CGSize(width: -1, height: -0.45) }
        guard let pointer else { return CGSize(width: -0.7, height: -0.3) }
        func toward(_ distance: CGFloat, _ reach: CGFloat) -> CGFloat { max(-1, min(1, distance / reach)) }
        return CGSize(width: toward(pointer.x - size.width * 0.75, size.width * 0.35),
                      height: toward(pointer.y - size.height * 0.8, size.height * 0.45))
    }
}

/// The green card: the line, a message typing itself, and the panda.
private struct SignInCard: View {
    let look: CGSize
    let eyesShut: Bool
    let width: CGFloat
    @State private var typed = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let lines = [
        "Deck 3 baje tak ready ho jayega.",
        "Pushed the fix for the login bug.",
        "Running five minutes late, start without me.",
    ]

    var body: some View {
        let side = min(56, width * 0.08)
        VStack(alignment: .leading, spacing: 0) {
            notypeHeadline(min(64, (width - 2 * side) / 9.6), [("You talk.\nAgentPanda writes.", false)], words: 0)
                .foregroundStyle(Color.vlOnAccent)
                .fixedSize()
            (Text(typed) + Text("▍").foregroundColor(.vlAccent))
                .font(NotypeFont.sans(16))
                .foregroundStyle(NotypePaper.ink)
                .lineSpacing(NotypeFont.lineGap(16))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(NotypePaper.page))
                .frame(maxWidth: 380, minHeight: 74, alignment: .topLeading)
                .padding(.top, 26)
            Spacer(minLength: 16)
            PandaPeek(look: look, eyesShut: eyesShut)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
                .layoutPriority(-1)
        }
        .padding(.top, side)
        .padding(.horizontal, side)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.vlAccent)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .accessibilityHidden(true)
        .task { await type() }
    }

    private func type() async {
        guard !reduceMotion else { typed = Self.lines[0]; return }
        var index = 0
        while !Task.isCancelled {
            let line = Self.lines[index]
            for count in 1...line.count {
                typed = String(line.prefix(count))
                try? await Task.sleep(nanoseconds: 32_000_000)
                if Task.isCancelled { return }
            }
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            index = (index + 1) % Self.lines.count
        }
    }
}
