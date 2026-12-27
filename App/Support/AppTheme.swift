import AppKit
import SwiftUI

enum AppTheme {
    enum Spacing {
        static let xSmall: CGFloat = 4
        static let small: CGFloat = 8
        static let compact: CGFloat = 10
        static let medium: CGFloat = 12
        static let large: CGFloat = 16
    }

    enum TypeSize {
        static let body: CGFloat = 14
        static let cardTitle: CGFloat = 13
        static let caption: CGFloat = 12
        static let small: CGFloat = 11
    }

    enum Motion {
        static let quick: TimeInterval = 0.18
        static let refresh: TimeInterval = 0.40
    }

    static let quotaCriticalUpperBound = 20
    static let quotaAttentionUpperBound = 50
    static let separator = adaptiveColor(
        light: NSColor(white: 0.0, alpha: 0.12),
        dark: NSColor(white: 1.0, alpha: 0.13)
    )
    static let track = adaptiveColor(
        light: NSColor(white: 0.0, alpha: 0.08),
        dark: NSColor(white: 1.0, alpha: 0.12)
    )
    static let primaryText = Color.primary
    /// Fixed instead of `.secondary`, which is too faint for small text on the
    /// raised card in the dark appearance.
    static let secondaryText = adaptiveColor(
        light: NSColor(white: 0.0, alpha: 0.58),
        dark: NSColor(white: 1.0, alpha: 0.64)
    )
    static let hintText = adaptiveColor(
        light: NSColor(white: 0.0, alpha: 0.32),
        dark: NSColor(white: 1.0, alpha: 0.38)
    )
    static let historyFill = adaptiveColor(
        light: NSColor(srgbRed: 0.77, green: 0.84, blue: 0.95, alpha: 1),
        dark: NSColor(srgbRed: 0.22, green: 0.29, blue: 0.40, alpha: 1)
    )
    static let awakeAccent = Color(nsColor: .systemOrange)

    /// The one raised surface in the panel: the open provider.
    static let raisedBackground = adaptiveColor(
        light: NSColor(white: 1.0, alpha: 0.72),
        dark: NSColor(white: 1.0, alpha: 0.075)
    )
    static let raisedBorder = adaptiveColor(
        light: NSColor(white: 0.0, alpha: 0.07),
        dark: NSColor(white: 1.0, alpha: 0.10)
    )

    // Used by the settings window.
    static let cardBackground = adaptiveColor(
        light: NSColor(white: 0.0, alpha: 0.035),
        dark: NSColor(white: 1.0, alpha: 0.055)
    )
    static let cardSpecularBorder = LinearGradient(
        stops: [
            .init(
                color: adaptiveColor(
                    light: NSColor(white: 1.0, alpha: 0.65),
                    dark: NSColor(white: 1.0, alpha: 0.16)
                ),
                location: 0.00
            ),
            .init(
                color: adaptiveColor(
                    light: NSColor(white: 0.0, alpha: 0.06),
                    dark: NSColor(white: 1.0, alpha: 0.04)
                ),
                location: 1.00
            )
        ],
        startPoint: .top,
        endPoint: .bottom
    )
    static let pickerTrack = adaptiveColor(
        light: NSColor(white: 0.0, alpha: 0.06),
        dark: NSColor(white: 1.0, alpha: 0.08)
    )
    static let pickerSelectedBackground = adaptiveColor(
        light: NSColor(white: 1.0, alpha: 0.95),
        dark: NSColor(white: 1.0, alpha: 0.18)
    )
    static let pickerSelectedShadow = adaptiveColor(
        light: NSColor(white: 0.0, alpha: 0.10),
        dark: NSColor(white: 0.0, alpha: 0.30)
    )

    static let quotaHealthy = QuotaPalette(
        accent: adaptiveColor(
            light: NSColor(srgbRed: 0.07, green: 0.60, blue: 0.40, alpha: 1),
            dark: NSColor(srgbRed: 0.24, green: 0.80, blue: 0.54, alpha: 1)
        )
    )
    static let quotaAttention = QuotaPalette(
        accent: adaptiveColor(
            light: NSColor(srgbRed: 0.84, green: 0.45, blue: 0.02, alpha: 1),
            dark: NSColor(srgbRed: 1.00, green: 0.66, blue: 0.24, alpha: 1)
        ),
        // Orange needs a darker shade to be read as small text on a light panel.
        text: adaptiveColor(
            light: NSColor(srgbRed: 0.69, green: 0.32, blue: 0.00, alpha: 1),
            dark: NSColor(srgbRed: 1.00, green: 0.66, blue: 0.24, alpha: 1)
        )
    )
    static let quotaCritical = QuotaPalette(
        accent: adaptiveColor(
            light: NSColor(srgbRed: 0.82, green: 0.13, blue: 0.18, alpha: 1),
            dark: NSColor(srgbRed: 1.00, green: 0.42, blue: 0.42, alpha: 1)
        )
    )
    static func quotaPalette(for remainingPercent: Int) -> QuotaPalette {
        if remainingPercent >= quotaAttentionUpperBound {
            return quotaHealthy
        }
        if remainingPercent >= quotaCriticalUpperBound {
            return quotaAttention
        }
        return quotaCritical
    }

    private static func adaptiveColor(light: NSColor, dark: NSColor) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? dark
                    : light
            }
        )
    }
}

struct QuotaPalette {
    let accent: Color
    let text: Color

    init(accent: Color, text: Color? = nil) {
        self.accent = accent
        self.text = text ?? accent
    }
}

private struct NativeGlassRenderingKey: EnvironmentKey {
    static let defaultValue = true
}

private struct SystemPopoverSurfaceKey: EnvironmentKey {
    static let defaultValue = false
}

private struct DesignPreviewRenderingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var nativeGlassRenderingEnabled: Bool {
        get { self[NativeGlassRenderingKey.self] }
        set { self[NativeGlassRenderingKey.self] = newValue }
    }

    var usesSystemPopoverSurface: Bool {
        get { self[SystemPopoverSurfaceKey.self] }
        set { self[SystemPopoverSurfaceKey.self] = newValue }
    }

    var designPreviewRendering: Bool {
        get { self[DesignPreviewRenderingKey.self] }
        set { self[DesignPreviewRenderingKey.self] = newValue }
    }
}

private struct AppPanelSurfaceModifier: ViewModifier {
    @Environment(\.nativeGlassRenderingEnabled) private var nativeGlassRenderingEnabled
    @Environment(\.usesSystemPopoverSurface) private var usesSystemPopoverSurface

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        if usesSystemPopoverSurface {
            // NSPopover provides native Liquid Glass on macOS 26. Applying a
            // second full-panel effect here flattens the system refraction.
            content
        } else if #available(macOS 26.0, *), nativeGlassRenderingEnabled {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

/// Shared content surface inside the system glass panel. Feature-specific
/// palettes belong to marks and controls, not an extra opaque card background.
struct AppCardSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 10
    var tintColor: Color? = nil
    var isActive: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                if let tintColor, isActive {
                    shape
                        .fill(tintColor.opacity(colorScheme == .dark ? 0.12 : 0.08))
                } else {
                    shape
                        .fill(AppTheme.cardBackground)
                }
            }
            .overlay {
                if let tintColor, isActive {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    tintColor.opacity(colorScheme == .dark ? 0.45 : 0.35),
                                    tintColor.opacity(colorScheme == .dark ? 0.20 : 0.15)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                } else {
                    shape
                        .strokeBorder(AppTheme.cardSpecularBorder, lineWidth: 0.75)
                }
            }
    }
}

extension View {
    func appPanelSurface() -> some View {
        modifier(AppPanelSurfaceModifier())
    }

    func appCardSurface(
        cornerRadius: CGFloat = 10,
        tintColor: Color? = nil,
        isActive: Bool = false
    ) -> some View {
        modifier(
            AppCardSurfaceModifier(
                cornerRadius: cornerRadius,
                tintColor: tintColor,
                isActive: isActive
            )
        )
    }

    func appRaisedSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return background(AppTheme.raisedBackground, in: shape)
            .overlay { shape.strokeBorder(AppTheme.raisedBorder, lineWidth: 0.75) }
    }
}
