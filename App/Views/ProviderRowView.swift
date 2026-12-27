import AppKit
import SwiftUI

/// The provider's own mark. Claude keeps its brand color, the others follow the text.
struct ProviderMark: View {
    let provider: QuotaProvider
    var symbol = "sparkles"
    var size: CGFloat = 16

    private static let claude: NSImage = {
        // The menu bar uses the same mark as a template, so change a copy.
        let shared = MenuBarProviderIcon.claudeSymbolImage()
        let mark = shared.copy() as? NSImage ?? shared
        mark.isTemplate = false
        return mark
    }()

    private var image: Image {
        switch provider {
        case .claudeCode: Image(nsImage: Self.claude).renderingMode(.original)
        case .codex: Image(nsImage: MenuBarProviderIcon.image(for: .codex)).renderingMode(.template)
        case .antigravity: Image(nsImage: MenuBarProviderIcon.image(for: .antigravity)).renderingMode(.template)
        default: Image(systemName: symbol)
        }
    }

    var body: some View {
        image
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .foregroundStyle(AppTheme.primaryText)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// What a provider that is not expanded shows on its single line.
struct ProviderRowState {
    enum Status: Equatable {
        case ready, loading, notQueried, inactive, reset, needsSignIn, failed
    }

    var status: Status
    var quotas: [QuotaWindow] = []
    var groupTitle: String?
    /// The numbers come from an earlier read.
    var isHistorical = false
    var expiryReference: Date?

    var problem: String? {
        switch status {
        case .needsSignIn: L10n.text("panel.sign_in_needed", fallback: "Sign-in needed")
        case .failed: L10n.text("status.refresh_failed", fallback: "Refresh failed")
        case .ready, .loading, .notQueried, .inactive, .reset: nil
        }
    }

    var detail: String? {
        if let problem { return problem }
        if quotas.isEmpty {
            switch status {
            case .loading: return L10n.text("panel.reading", fallback: "Reading…")
            case .inactive: return L10n.text("quota.window.none", fallback: "No active window")
            case .reset: return L10n.text("quota.window.reset_passed_refresh", fallback: "Reset, refresh to update")
            default: return L10n.text("panel.not_queried", fallback: "Not queried yet")
            }
        }
        if isHistorical { return L10n.text("widget.historical", fallback: "Previous query") }
        return groupTitle.map { L10n.format("panel.lowest_group_format", fallback: "%@ is lowest", $0) }
    }
}

struct ProviderRowView: View {
    let provider: QuotaProvider
    let title: String
    let symbol: String
    let state: ProviderRowState
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: AppTheme.Spacing.compact) {
                ProviderMark(provider: provider, symbol: symbol)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: AppTheme.TypeSize.cardTitle, weight: .medium))
                        .foregroundStyle(AppTheme.primaryText)
                    if let detail = state.detail {
                        Text(detail)
                            .font(.system(size: AppTheme.TypeSize.small))
                            .foregroundStyle(
                                state.problem == nil ? AppTheme.secondaryText : AppTheme.quotaAttention.text)
                    }
                }
                .lineLimit(1)

                Spacer(minLength: 6)

                if state.quotas.isEmpty {
                    if state.status == .loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(L10n.text("panel.view", fallback: "View"))
                            .font(.system(size: AppTheme.TypeSize.caption, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                } else {
                    // Each window keeps its column, so rows can be compared.
                    ForEach(QuotaKind.allCases, id: \.self) { kind in
                        if let quota = state.quotas.first(where: { $0.kind == kind }) {
                            miniMeter(quota)
                        } else {
                            Color.clear.frame(width: 58, height: 1)
                        }
                    }
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppTheme.hintText)
            }
            .padding(.horizontal, AppTheme.Spacing.medium)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PanelRowButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(L10n.text("panel.expand_hint", fallback: "Shows this provider's details"))
        .accessibilityIdentifier("quota.provider.\(provider.rawValue)")
        .accessibilityAction { select() }
    }

    private func miniMeter(_ quota: QuotaWindow) -> some View {
        let shown = QuotaMeter(quota, expiryReference: state.expiryReference).quota
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(quota.kind.shortLabel)
                    .font(.system(size: AppTheme.TypeSize.small))
                    .foregroundStyle(AppTheme.secondaryText)
                Spacer(minLength: 0)
                QuotaPercentText(quota: shown, size: 13, isMuted: state.isHistorical)
            }
            QuotaProgressBar(quota: shown, height: 3, isMuted: state.isHistorical)
        }
        .frame(width: 58)
    }

    private var accessibilityText: String {
        let meters = state.quotas.map { quota in
            let expired = state.expiryReference.map(quota.isExpired(at:)) ?? false
            return "\(quota.kind.displayName) \(expired ? "--" : "\(quota.remainingPercent)%")"
        }
        let earlier =
            state.isHistorical && !state.quotas.isEmpty && state.problem != nil
            ? L10n.text("widget.historical", fallback: "Previous query") : nil
        return ([title, state.detail, earlier].compactMap { $0 } + meters).joined(separator: ", ")
    }
}

/// Shows that a whole row can be pressed.
struct PanelRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Highlight(label: configuration.label, isPressed: configuration.isPressed)
    }

    private struct Highlight<Label: View>: View {
        let label: Label
        let isPressed: Bool
        @State private var isHovered = false

        var body: some View {
            label
                .background {
                    if isPressed || isHovered {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(isPressed ? 0.09 : 0.045))
                    }
                }
                .onHover { isHovered = $0 }
        }
    }
}
