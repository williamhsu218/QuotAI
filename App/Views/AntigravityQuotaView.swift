import SwiftUI

struct AntigravityQuotaView: View {
    @AppStorage(DefaultsKey.panelAntigravityGroup)
    private var selectedGroupID = "gemini"
    let store: AntigravityUsageStore

    var body: some View {
        if let snapshot = store.snapshot, let group = snapshot.panelGroup(id: selectedGroupID) {
            quotaGroup(group, in: snapshot)
        } else {
            emptyState
        }
    }

    private func quotaGroup(_ group: AntigravityQuotaGroup, in snapshot: AntigravityQuotaSnapshot) -> some View {
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.small) {
            if snapshot.panelGroups.count > 1 {
                SlidingSegmentedPicker(
                    options: snapshot.panelGroups.map(\.id),
                    selection: Binding(
                        get: { group.id },
                        set: { selectedGroupID = $0 }
                    )
                ) { id, _ in
                    Text(
                        AntigravityQuotaTab(rawValue: id)?.title
                            ?? snapshot.panelGroups.first(where: { $0.id == id })?.localizedDisplayName
                            ?? id
                    )
                    .font(.system(size: AppTheme.TypeSize.caption, weight: .medium))
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L10n.text("antigravity.quota_group", fallback: "Quota group"))
                .accessibilityIdentifier("antigravity.quotaGroupPicker")
            } else {
                Text(
                    L10n.format(
                        "antigravity.group.quota_title", fallback: "%@ quota",
                        AntigravityQuotaTab(rawValue: group.id)?.title ?? group.localizedDisplayName)
                )
                .font(.system(size: AppTheme.TypeSize.caption, weight: .semibold))
                .foregroundStyle(AppTheme.secondaryText)
                .accessibilityIdentifier("antigravity.singleGroupTitle")
            }

            if group.orderedQuotas.isEmpty {
                QuotaEmptyState(
                    isLoading: store.isLoading,
                    title: snapshot.modelAccessIsUnknown(for: group.id)
                        ? L10n.text("antigravity.models.read_failed", fallback: "Model access unconfirmed")
                        : L10n.text("empty.antigravity_failed", fallback: "Antigravity quota unavailable"),
                    detail: snapshot.modelStatusMessage(for: group.id)
                        ?? L10n.text(
                            "antigravity.quota.missing",
                            fallback: "No quota was returned for this group. Try refreshing.")
                ) { Task { await store.userRefresh() } }
                .accessibilityIdentifier("antigravity.groupReadFailure")
            } else {
                if group.id == AntigravityQuotaTab.argon.rawValue {
                    Text(L10n.text("antigravity.argon.separate_weekly", fallback: "Independent weekly quota"))
                        .font(.system(size: AppTheme.TypeSize.small))
                        .foregroundStyle(AppTheme.secondaryText)
                }
                if group.isExhausted {
                    Label(
                        L10n.text("antigravity.quota.exhausted", fallback: "Quota exhausted · waiting for reset"),
                        systemImage: "hourglass"
                    )
                    .font(.system(size: AppTheme.TypeSize.small))
                    .foregroundStyle(AppTheme.secondaryText)
                    .accessibilityIdentifier("antigravity.quotaExhausted")
                }
                VStack(spacing: AppTheme.Spacing.small) {
                    ForEach(Array(group.orderedQuotas.enumerated()), id: \.element.id) { index, quota in
                        if index > 0 {
                            Divider()
                                .overlay(AppTheme.separator.opacity(0.5))
                        }
                        QuotaRowView(
                            quota: quota,
                            compact: true,
                            isExpired: store.expiryReferenceDate.map(quota.isExpired(at:)) ?? false,
                            resetTextWhenMissing: quota.remainingPercent == 100
                                ? L10n.text("antigravity.quota.no_reset_time", fallback: "No reset time reported") : nil
                        )
                    }
                }
                .id(group.id)  // Replace quota rows immediately; don't animate from another pool.
            }
        }
        .padding(AppTheme.Spacing.compact)
        .appCardSurface(cornerRadius: 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("antigravity.quotaGroup.\(group.id)")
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
            isWarning: !waitingForManualRefresh
        ) {
            Task { await store.userRefresh() }
        }
    }
}
