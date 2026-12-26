import SwiftUI

// ============================================================
// AgentPanda brand theme — bee colours. iOS copy of Sources/VocalFlow/Theme.swift:
// the palette and gradient are identical; controls are sized for touch
// (bigger text and padding) instead of the Mac's 12 pt settings controls.
//
// Warm near-black ground, cream text and a honey accent, with charcoal text on
// honey surfaces (white on yellow doesn't read). The mascot lives in BeeMark.swift.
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

    static let vlWindowBg      = Color(hex: 0x12100B)
    static let vlSidebarBg     = Color(hex: 0x17140D)
    static let vlCardBg        = Color(hex: 0x1E1A11)
    static let vlControlBg     = Color(hex: 0x29231A)
    static let vlControlBorder = Color(hex: 0x43392A)
    static let vlCardBorder    = Color(hex: 0x30291B)
    static let vlTextPrimary   = Color(hex: 0xFFF6E3)
    static let vlTextSecondary = Color(hex: 0xBDB198)
    static let vlAccent        = Color(hex: 0xFFB800)
    static let vlAccentHover   = Color(hex: 0xFFCB3D)
    static let vlError         = Color(hex: 0xFF6B5E)
    static let vlSuccess       = Color(hex: 0x7DDB8F)
    /// Text and icons on honey (accent) surfaces.
    static let vlOnAccent      = Color(hex: 0x1B160C)
}

extension LinearGradient {
    /// Primary-button gradient: honey to amber.
    static let vlAccent = LinearGradient(
        colors: [Color(hex: 0xFFD23F), Color(hex: 0xF5A300)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
}

// MARK: - Buttons

/// Primary / accent button — honey gradient, charcoal semibold, full width.
struct VLAccentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Color.vlOnAccent)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 50)
            .padding(.horizontal, 16)
            .background(LinearGradient.vlAccent, in: RoundedRectangle(cornerRadius: 14))
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

/// Secondary button — control fill, subtle border.
struct VLSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Color.vlTextPrimary)
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
            .background(configuration.isPressed ? Color.vlControlBorder : Color.vlControlBg,
                        in: RoundedRectangle(cornerRadius: 11))
            .overlay(
                RoundedRectangle(cornerRadius: 11)
                    .stroke(configuration.isPressed ? Color.vlAccent : Color.vlControlBorder, lineWidth: 1)
            )
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }
}

// MARK: - Layout primitives

/// A branded card. Vertical gradient + hairline border give it gentle depth on the dark ground.
struct VLCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(
                LinearGradient(colors: [Color(hex: 0x231E13), Color(hex: 0x1A160E)],
                               startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 16)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(
                        LinearGradient(colors: [Color(hex: 0x4A3E25), Color.vlCardBorder],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 1
                    )
            )
    }
}

/// Card title row with an optional trailing action.
struct VLCardHeader: View {
    let title: String
    var actionLabel: String? = nil
    var isLoading: Bool = false
    var isDisabled: Bool = false
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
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

/// Thin in-card divider in the brand border colour.
struct VLInlineDivider: View {
    var body: some View {
        Rectangle().fill(Color.vlCardBorder).frame(height: 1).padding(.vertical, 2)
    }
}

extension View {
    /// Muted, wrapping caption text.
    func vlCaption() -> some View {
        self.font(.system(size: 13))
            .foregroundStyle(Color.vlTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Wrap a text editor / field in the branded control surface.
    func vlControlSurface() -> some View {
        self.background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.vlControlBorder, lineWidth: 1))
    }

    /// The app's dark bee ground behind a screen, with honey controls.
    func vlScreen() -> some View {
        self.background(Color.vlWindowBg.ignoresSafeArea())
            .tint(.vlAccent)
            .preferredColorScheme(.dark)
    }
}
