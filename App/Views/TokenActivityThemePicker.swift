import SwiftUI

struct TokenActivityThemePicker: View {
    @AppStorage(DefaultsKey.tokenActivityTheme) private var storedTheme = TokenActivityTheme.defaultTheme.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: AppTheme.Spacing.compact) {
            ForEach(TokenActivityTheme.allCases) { themeButton($0) }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
    }

    private func themeButton(_ theme: TokenActivityTheme) -> some View {
        let selected = TokenActivityTheme(storedValue: storedTheme) == theme
        let palette = TokenActivityPalette(
            theme: theme, colorScheme: colorScheme, increasedContrast: contrast == .increased)
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button {
            storedTheme = theme.rawValue
        } label: {
            HStack(spacing: 2) {
                ForEach(0..<5) { level in
                    TokenActivitySwatch(level: level, palette: palette, cornerRadius: 2)
                        .frame(width: 13, height: 13)
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .overlay {
                shape.strokeBorder(selected ? Color.accentColor : AppTheme.separator, lineWidth: selected ? 2 : 1)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(theme.title)
        .accessibilityLabel(theme.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings.tokenTheme.\(theme.rawValue)")
    }
}
