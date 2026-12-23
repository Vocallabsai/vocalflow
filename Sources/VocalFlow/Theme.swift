import SwiftUI

// ============================================================
// Panda brand theme for macOS: colours from agentropic.ai (the user's pick, 2026-12-16): a warm
// near-black ground (#141412), warm off-white text (#F3EFE4), muted stone secondary text
// (#B5AF9F), hairline borders, and one green accent with near-black text on it.
// Type and controls follow notype.io (the user's request, 2026-12-22, for the whole app after the
// landing page): Special Elite for headings, Courier Prime for text, labels and buttons, pill
// buttons and flat bordered cards. The fonts are bundled (Resources/Fonts) and loaded through
// Info.plist's ATSApplicationFontsPath; without them (tests, `swift run`) SwiftUI falls back to
// SF. `NotypeFont` and the rest of notype's pieces live in NotypeStyle.swift; the mascot in
// PandaMark.swift.
// ============================================================

extension Color {
    /// Build a Color from a 0xRRGGBB literal.
    init(hex: UInt32) {
        self.init(.sRGB,
                  red:   Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue:  Double(hex & 0xFF) / 255,
                  opacity: 1)
    }

    static let vlWindowBg      = Color(hex: 0x141412)
    static let vlSidebarBg     = Color(hex: 0x171715)
    static let vlCardBg        = Color(hex: 0x191917)
    static let vlControlBg     = Color(hex: 0x201F1C)
    static let vlControlBorder = Color(hex: 0x2F2E2A)
    static let vlCardBorder    = Color(hex: 0x252420)
    static let vlTextPrimary   = Color(hex: 0xF3EFE4)
    static let vlTextSecondary = Color(hex: 0xB5AF9F)
    static let vlAccent        = Color(hex: 0x5DB57C)
    static let vlAccentHover   = Color(hex: 0x70C28E)
    static let vlError         = Color(hex: 0xE5675A)
    static let vlSuccess       = Color(hex: 0x5DB57C)
    /// Text and icons on green (accent) surfaces.
    static let vlOnAccent      = Color(hex: 0x141412)
}

extension LinearGradient {
    /// Primary-button fill: flat green.
    static let vlAccent = LinearGradient(
        colors: [Color.vlAccent, Color.vlAccent],
        startPoint: .top, endPoint: .bottom
    )
}

// MARK: - Page layout

/// One set of margins for every page in the main window (Home, folders, My notes, Chat, the
/// settings pages, a note), so content starts at the same place wherever you go.
enum VLPage {
    static let horizontal: CGFloat = 40
    static let top: CGFloat = 40
    static let bottom: CGFloat = 40
    /// Lists, chat and settings.
    static let width: CGFloat = 820
    /// A note's text, a little narrower for reading.
    static let readingWidth: CGFloat = 760
    /// Every main-window page's title (Home's "Coming up", Chat, My notes, folders, settings pages),
    /// so they all start the same size (the user asked, 2026-12-19).
    static let titleSize: CGFloat = 28
}

// MARK: - Type

enum VLType {
    /// Courier Prime looks smaller than SF at the same size (its lowercase is short), so the app's
    /// text is set this much larger than the sizes written in the views (the user asked for a little
    /// bigger text, 2026-12-23). The landing page uses `NotypeFont` at notype's own sizes.
    static let scale: CGFloat = 1.1
}

extension Font {
    /// The app's text face: Courier Prime, notype's typewriter text. It has Regular and Bold, so
    /// semibold and heavier are Bold and the rest Regular, as notype's CSS weights fall. Falls back
    /// to SF when the font isn't loaded.
    static func vl(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        NotypeFont.sans(size * VLType.scale, bold: weight.isBoldFace)
    }

    /// Labels, buttons and code: also Courier Prime, which is monospaced already.
    static func vlMono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        NotypeFont.sans(size * VLType.scale, bold: weight.isBoldFace)
    }
}

private extension Font.Weight {
    /// Courier Prime's Bold stands in for CSS weights 600 and up.
    var isBoldFace: Bool { self == .semibold || self == .bold || self == .heavy || self == .black }
}

extension View {
    /// A heading: Special Elite, notype's typewriter headline face, letters a little closer. It has
    /// one weight, so `weight` is ignored.
    func vlHeading(_ size: CGFloat, weight: Font.Weight = .regular) -> some View {
        font(NotypeFont.type(size)).tracking(-size * 0.025)
    }

    /// A small label, uppercase and spaced like notype's kickers ("HOW NOTYPE WORKS").
    func vlLabel(_ size: CGFloat = 11) -> some View {
        let size = size * VLType.scale
        return font(NotypeFont.sans(size)).textCase(.uppercase).tracking(size * 0.14)
    }
}

// MARK: - Buttons

/// Primary button: notype's pill (its ink button, turned light for the dark theme), Courier Prime
/// Bold in sentence case.
struct VLAccentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.vl(12.5, .bold))
            .foregroundStyle(Color.vlOnAccent)
            .padding(.horizontal, 15)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.vlTextPrimary))
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .contentShape(Capsule())
    }
}

/// Secondary button: notype's outlined pill, filled in while pressed.
struct VLSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.vl(12.5, .bold))
            .foregroundStyle(configuration.isPressed ? Color.vlOnAccent : Color.vlTextPrimary)
            .padding(.horizontal, 13)
            .padding(.vertical, 5)
            .background(Capsule().fill(configuration.isPressed ? Color.vlTextPrimary : Color.clear))
            .overlay(Capsule().strokeBorder(Color.vlTextPrimary.opacity(0.55), lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .contentShape(Capsule())
    }
}

// MARK: - Layout primitives

/// A card, the unit of the dictation settings pages, laid out like the other settings pages'
/// groups: its title (and an optional button) above the card, then the card with the same padding.
struct VLCard<Content: View>: View {
    var title: String? = nil
    var actionLabel: String? = nil
    var isLoading = false
    var isDisabled = false
    var action: (() -> Void)? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(spacing: 8) {
                    Text(title).font(.vl(13)).foregroundStyle(Color.vlTextSecondary)
                    Spacer(minLength: 8)
                    if let actionLabel, let action {
                        Button(action: action) {
                            if isLoading { ProgressView().controlSize(.small) } else { Text(actionLabel) }
                        }
                        .buttonStyle(VLSecondaryButtonStyle())
                        .disabled(isDisabled || isLoading)
                    }
                }
                .padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 14) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color.vlCardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.vlCardBorder, lineWidth: 1))
        }
    }
}

/// A dropdown in the app's type. A native `Picker` draws its title in the system font, so this is a
/// `Menu` whose closed control is Courier Prime in a rounded box with a chevron (the user's request,
/// 2026-12-22); the list it opens is macOS's own menu. `options` are (title, value) pairs, in order.
struct VLPicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(title: String, value: Value)]

    var body: some View {
        Menu {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(options.first { $0.value == selection }?.title ?? "")
                    .font(.vl(13))
                    .foregroundStyle(Color.vlTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.vl(9, .bold))
                    .foregroundStyle(Color.vlTextSecondary)
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.vlControlBorder, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// "Label …… [control]" row — label hugs the left, the control sits at the
/// trailing edge at its natural size (capped so long menu items truncate
/// instead of blowing out the row). System Settings-style alignment.
struct VLField<Control: View>: View {
    let label: String
    @ViewBuilder var control: Control
    var body: some View {
        HStack(spacing: 12) {
            Text(label).foregroundStyle(Color.vlTextPrimary)
            Spacer(minLength: 16)
            control.frame(maxWidth: 300, alignment: .trailing)
        }
        .frame(maxWidth: .infinity)
    }
}

extension View {
    /// Muted, wrapping caption text (WPF Caption style).
    func vlCaption() -> some View {
        self.font(.vl(12))
            .foregroundStyle(Color.vlTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Wrap a text editor / field in the branded control surface.
    func vlControlSurface() -> some View {
        self.background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.vlControlBorder, lineWidth: 1))
    }
}
