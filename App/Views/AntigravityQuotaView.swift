import SwiftUI

/// Every Antigravity pool at once, so no pool has to be selected to be seen.
struct AntigravityQuotaView: View {
    let store: AntigravityUsageStore
    var now = Date()
    var isMuted = false

    var body: some View {
        if let snapshot = store.snapshot, !snapshot.panelGroups.isEmpty {
            let groups = snapshot.panelGroups
            if groups.count == 1, !groups[0].orderedQuotas.isEmpty {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.small) {
                    Text(
                        L10n.format(
                            "antigravity.group.quota_title", fallback: "%@ quota", title(groups[0]))
                    )
                    .font(.system(size: AppTheme.TypeSize.caption, weight: .medium))
                    .foregroundStyle(AppTheme.primaryText)
                    .accessibilityIdentifier("antigravity.singleGroupTitle")
                    QuotaMeterColumns(meters: groups[0].orderedQuotas.map(meter), isMuted: isMuted, now: now)
                }
            } else {
                table(groups, in: snapshot)
            }
        } else {
            emptyState
        }
    }

    private func table(_ groups: [AntigravityQuotaGroup], in snapshot: AntigravityQuotaSnapshot) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: AppTheme.Spacing.medium) {
            GridRow {
                Color.clear.frame(width: 56, height: 1)
                ForEach(QuotaKind.allCases, id: \.self) { kind in
                    Text(kind.displayName).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.system(size: AppTheme.TypeSize.caption))
            .foregroundStyle(AppTheme.secondaryText)
            .accessibilityHidden(true)

            ForEach(groups) { group in
                GridRow {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title(group))
                            .font(.system(size: AppTheme.TypeSize.cardTitle, weight: .medium))
                            .foregroundStyle(AppTheme.primaryText)
                        if !isMuted, group.isExhausted(at: now) {
                            Text(L10n.text("antigravity.quota.exhausted_short", fallback: "Used up"))
                                .font(.system(size: AppTheme.TypeSize.small))
                                .foregroundStyle(AppTheme.quotaCritical.text)
                                .accessibilityIdentifier("antigravity.quotaExhausted")
                        }
                    }
                    .lineLimit(1)
                    .padding(.top, 3)

                    if group.orderedQuotas.isEmpty {
                        Text(
                            snapshot.modelStatusMessage(for: group.id)
                                ?? L10n.text(
                                    "antigravity.quota.missing",
                                    fallback: "No quota was returned for this group. Try refreshing.")
                        )
                        .font(.system(size: AppTheme.TypeSize.small))
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                        .gridCellColumns(2)
                        .accessibilityIdentifier("antigravity.groupReadFailure")
                    } else {
                        ForEach(QuotaKind.allCases, id: \.self) { kind in
                            if let quota = group.orderedQuotas.first(where: { $0.kind == kind }) {
                                cell(meter(quota), group: group)
                            } else {
                                missingCell(kind, group: group)
                            }
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("antigravity.quotaGroup.\(group.id)")
            }
        }
    }

    private func cell(_ meter: QuotaMeter, group: AntigravityQuotaGroup) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            QuotaPercentText(quota: meter.quota, size: 18, isMuted: isMuted)
            QuotaProgressBar(quota: meter.quota, height: 5, isMuted: isMuted)
            Text(meter.resetText(short: true, now: now))
                .font(.system(size: AppTheme.TypeSize.small))
                .monospacedDigit()
                .foregroundStyle(AppTheme.secondaryText)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(meter.exactResetText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title(group)), \(meter.accessibilityText(now: now))")
    }

    /// Argon has a weekly quota of its own and no five-hour window.
    @ViewBuilder
    private func missingCell(_ kind: QuotaKind, group: AntigravityQuotaGroup) -> some View {
        if group.id == AntigravityQuotaTab.argon.rawValue, kind == .fiveHour {
            Text(L10n.text("antigravity.argon.separate_weekly", fallback: "Independent weekly quota"))
                .font(.system(size: AppTheme.TypeSize.small))
                .foregroundStyle(AppTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)
        } else {
            Color.clear.frame(height: 1).accessibilityHidden(true)
        }
    }

    private func meter(_ quota: QuotaWindow) -> QuotaMeter {
        QuotaMeter(
            quota, expiryReference: now,
            noteWithoutReset: quota.remainingPercent == 100
                ? L10n.text("antigravity.quota.no_reset_time", fallback: "No reset time reported") : nil)
    }

    private func title(_ group: AntigravityQuotaGroup) -> String {
        AntigravityQuotaTab(rawValue: group.id)?.title ?? group.localizedDisplayName
    }

    private var emptyState: some View {
        let waitingForManualRefresh = store.phase == .idle && store.isManualRefreshOnly
        let title =
            switch store.phase {
            case .loading:
                L10n.text("empty.antigravity_loading", fallback: "Reading Antigravity quota…")
            case .idle where waitingForManualRefresh:
                L10n.text("status.antigravity.manual_waiting", fallback: "Waiting for manual refresh")
            default:
                L10n.text("empty.antigravity_failed", fallback: "Antigravity quota unavailable")
            }
        return QuotaEmptyState(
            isLoading: store.isLoading,
            title: title,
            detail: waitingForManualRefresh
                ? L10n.text(
                    "empty.antigravity_manual_detail", fallback: "Sign in to Antigravity, then refresh to read quota.")
                : store.statusMessage,
            actionTitle: store.awaitingCLISignIn
                ? L10n.text("action.refresh_after_login", fallback: "Refresh after signing in")
                : waitingForManualRefresh
                    ? L10n.text("action.refresh", fallback: "Refresh")
                    : L10n.text("action.retry", fallback: "Retry"),
            isWarning: !waitingForManualRefresh,
            warningColor: store.awaitingCLISignIn ? AppTheme.quotaAttention.accent : AppTheme.quotaCritical.accent
        ) {
            Task { await store.userRefresh() }
        }
    }
}
