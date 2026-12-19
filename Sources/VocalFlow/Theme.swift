import SwiftUI

// ============================================================
// Panda brand theme for macOS: colours and type taken from agentropic.ai (the user's pick):
// a warm near-black ground (#141412), warm off-white text (#F3EFE4), muted stone secondary
// text (#B5AF9F), hairline borders, and one green accent with near-black text on it.
// Type: Space Grotesk for headings and text, IBM Plex Mono (uppercase, spaced) for labels and
// buttons. Both are bundled (Resources/Fonts, SIL OFL) and loaded through Info.plist's
// ATSApplicationFontsPath; without them (tests, `swift run`) SwiftUI falls back to SF.
// The mascot lives in PandaMark.swift.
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

extension Font {
    /// Space Grotesk at a weight (it ships Light, Regular, Medium and Bold; semibold maps to
    /// Medium). Falls back to SF when the font isn't loaded.
    static func vl(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let face: String
        switch weight {
        case .ultraLight, .thin, .light: face = "SpaceGrotesk-Light"
        case .medium, .semibold: face = "SpaceGrotesk-Medium"
        case .bold, .heavy, .black: face = "SpaceGrotesk-Bold"
        default: face = "SpaceGrotesk-Regular"
        }
        return .custom(face, size: size)
    }

    /// IBM Plex Mono, for labels, buttons and code.
    static func vlMono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        let face: String
        switch weight {
        case .semibold, .bold, .heavy, .black: face = "IBMPlexMono-SemiBold"
        case .medium: face = "IBMPlexMono-Medium"
        default: face = "IBMPlexMono-Regular"
        }
        return .custom(face, size: size)
    }
}

extension View {
    /// A heading: Space Grotesk, regular by default, slightly tight.
    func vlHeading(_ size: CGFloat, weight: Font.Weight = .regular) -> some View {
        font(.vl(size, weight)).tracking(-size * 0.012)
    }

    /// A small label in the mono face, uppercase and spaced ("APPLIED AI").
    func vlLabel(_ size: CGFloat = 11) -> some View {
        font(.vlMono(size, .medium)).textCase(.uppercase).tracking(size * 0.12)
    }
}

// MARK: - Buttons

/// Primary / accent button — green, near-black uppercase mono.
struct VLAccentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.vlMono(11.5, .medium))
            .textCase(.uppercase)
            .tracking(0.8)
            .foregroundStyle(Color.vlOnAccent)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(LinearGradient.vlAccent, in: RoundedRectangle(cornerRadius: 8))
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

/// Secondary / default button — control fill, subtle border (WPF default Button).
struct VLSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.vlMono(11.5, .regular))
            .textCase(.uppercase)
            .tracking(0.8)
            .foregroundStyle(Color.vlTextPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(configuration.isPressed ? Color.vlControlBorder : Color.vlControlBg,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(configuration.isPressed ? Color.vlAccent : Color.vlControlBorder, lineWidth: 1)
            )
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }
}

// MARK: - Layout primitives

/// A branded card — the unit of the settings layout (WPF Card style).
/// Vertical gradient + drop shadow give the card gentle depth against the
/// darker window ground; a hairline top highlight sells the "lit from above" look.
struct VLCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 11) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(
                LinearGradient(colors: [Color(hex: 0x1B1B19), Color(hex: 0x171715)],
                               startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(
                        LinearGradient(colors: [Color(hex: 0x33322D), Color.vlCardBorder],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 1
                    )
            )
            .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }
}

/// Card title row with an optional trailing action (WPF DockPanel header + button).
struct VLCardHeader: View {
    let title: String
    var actionLabel: String? = nil
    var isLoading: Bool = false
    var isDisabled: Bool = false
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.vl(14, .semibold))
                .foregroundStyle(Color.vlTextPrimary)
            Spacer(minLength: 8)
            if let actionLabel, let action {
                Button(action: action) {
                    if isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(actionLabel)
                    }
                }
                .buttonStyle(VLSecondaryButtonStyle())
                .disabled(isDisabled || isLoading)
            }
        }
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
        self.font(.vl(11))
            .foregroundStyle(Color.vlTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Wrap a text editor / field in the branded control surface.
    func vlControlSurface() -> some View {
        self.background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlControlBorder, lineWidth: 1))
    }
}
