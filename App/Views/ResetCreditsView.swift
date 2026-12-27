import SwiftUI

/// Codex resets on one line: how many are left and when the next one expires.
struct ResetCreditsView: View {
    let snapshot: UsageSnapshot
    @State private var isExpanded = false
    private let credits: [ResetCredit]
    private let availableCount: Int

    init(snapshot: UsageSnapshot, now: Date = Date()) {
        self.snapshot = snapshot
        (availableCount, credits) = snapshot.displayableResetCredits(at: now)
    }

    private var isUnavailable: Bool {
        !snapshot.hasCurrentResetCreditData && availableCount == 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.small) {
            Divider().overlay(AppTheme.separator)
            if credits.count > 1 {
                Button {
                    isExpanded.toggle()
                } label: {
                    summary.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("quota.resetCredits.toggle")
                .accessibilityValue(
                    isExpanded
                        ? L10n.text("panel.expanded", fallback: "Expanded")
                        : L10n.text("panel.collapsed", fallback: "Collapsed"))
            } else {
                summary
            }
            if isExpanded, credits.count > 1 {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                    ForEach(Array(stride(from: 0, to: credits.count, by: 2)), id: \.self) { index in
                        GridRow {
                            expiry(credits[index])
                            if index + 1 < credits.count { expiry(credits[index + 1]) }
                        }
                    }
                }
                .padding(.bottom, 2)
                if availableCount > credits.count {
                    Text("+\(availableCount - credits.count)")
                        .font(.system(size: AppTheme.TypeSize.small)).foregroundStyle(AppTheme.secondaryText)
                }
            }
        }
    }

    private var summary: some View {
        HStack(spacing: 6) {
            Text(countText)
                .font(.system(size: AppTheme.TypeSize.caption, weight: .medium))
                .foregroundStyle(isUnavailable ? AppTheme.secondaryText : AppTheme.primaryText)
            Spacer(minLength: 0)
            if let detail {
                Text(detail).font(.system(size: AppTheme.TypeSize.caption)).foregroundStyle(AppTheme.secondaryText)
            }
            if credits.count > 1 {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(AppTheme.hintText)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
    }

    private var countText: String {
        if isUnavailable {
            return L10n.text("reset.accessibility_unavailable", fallback: "Usage Resets temporarily unavailable")
        }
        return availableCount == 1
            ? L10n.format("reset.available_single_format", fallback: "%d reset available", 1)
            : L10n.format("reset.available_format", fallback: "%d resets available", availableCount)
    }

    private var detail: String? {
        guard availableCount > 0 else { return nil }
        if !snapshot.hasCurrentResetCreditData {
            return L10n.text("widget.historical", fallback: "Previous query")
        }
        guard let first = credits.first else {
            return L10n.text("reset.expiry_unavailable", fallback: "Expiry details unavailable")
        }
        guard let date = first.expiresAt else { return DisplayDateFormatter.expiryText(for: nil) }
        return credits.count > 1
            ? L10n.format(
                "reset.next_expiry_format", fallback: "Next expires %@", DisplayDateFormatter.compactDateTime(date))
            : DisplayDateFormatter.expiryText(for: date)
    }

    private func expiry(_ credit: ResetCredit) -> some View {
        Text(DisplayDateFormatter.expiryText(for: credit.expiresAt))
            .font(.system(size: AppTheme.TypeSize.caption))
            .monospacedDigit()
            .foregroundStyle(AppTheme.secondaryText)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
