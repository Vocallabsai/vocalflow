import SwiftUI

// ============================================================
// Zibi brand theme for macOS — bee colours.
//
// Warm near-black ground, cream text and a honey accent, with charcoal text on
// honey surfaces (white on yellow doesn't read). The mascot lives in BeeMark.swift.
//
// We reuse stock SwiftUI controls (Toggle, Picker, TextField) and SF Pro, and only
// restyle the surfaces around them (cards, headers, buttons, colors).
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

/// Primary / accent button — honey gradient, charcoal semibold.
struct VLAccentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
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
            .font(.system(size: 12))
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
                LinearGradient(colors: [Color(hex: 0x231E13), Color(hex: 0x1A160E)],
                               startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(
                        LinearGradient(colors: [Color(hex: 0x4A3E25), Color.vlCardBorder],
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
                .font(.system(size: 14, weight: .semibold))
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
        self.font(.system(size: 11))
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
