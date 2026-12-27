import SwiftUI

struct ClaudeCodeQuotaView: View {
    @Environment(\.quotaPanelVisible) private var panelVisible
    let store: ClaudeCodeUsageStore

    var body: some View {
        // Hides an old number at its reset time, without waiting for the next minute.
        TimelineView(
            .explicit(panelVisible ? ClaudeCodeReportDisplayTimeline.entries(for: store.snapshot, from: Date()) : [])
        ) { _ in
            let now = Date()
            VStack(alignment: .leading, spacing: AppTheme.Spacing.small) {
                if let snapshot = store.snapshot {
                    let historical = store.isHistorical(at: now)
                    QuotaMeterColumns(meters: meters(snapshot, now: now), isMuted: historical, now: now)
                    if now < snapshot.lastCallbackAt {
                        note(L10n.text("claude.query.clock_changed", fallback: "System time changed; refresh usage"))
                    } else if historical {
                        note(
                            L10n.text(
                                "claude.query.historical_detail",
                                fallback: "Previous query result · refresh to update"))
                    }
                } else if store.isLoading {
                    note(L10n.text("claude.query.loading", fallback: "Querying Claude usage…"))
                } else if store.phase == .idle && !store.awaitingCLISignIn {
                    Text(L10n.text("claude.query.waiting", fallback: "Click Refresh to query Claude usage"))
                        .font(.system(size: AppTheme.TypeSize.cardTitle, weight: .medium))
                        .foregroundStyle(AppTheme.primaryText)
                    note(
                        L10n.text(
                            "claude.query.waiting_detail",
                            fallback: "Runs the built-in /usage command once. No model response is generated."))
                }
                // Waiting for a sign-in is also a failed phase, but not an error.
                if store.awaitingCLISignIn, !store.isLoading {
                    note(
                        ClaudeUsageQueryError.loginRequired.localizedDescription, color: AppTheme.quotaAttention.text)
                } else if case .failed(let message) = store.phase {
                    note(message, color: AppTheme.quotaCritical.text)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func meters(_ snapshot: ClaudeCodeQuotaSnapshot, now: Date) -> [QuotaMeter] {
        let displayable = snapshot.displayableQuotas(at: now)
        return QuotaKind.allCases.map { kind in
            if let quota = displayable.first(where: { $0.kind == kind }) { return QuotaMeter(kind: kind, quota: quota) }
            let hasPassed = snapshot.orderedReports.contains { $0.kind == kind && $0.isExpired(at: now) }
            return QuotaMeter(
                kind: kind, quota: nil,
                note: hasPassed
                    ? L10n.text("quota.window.reset_passed_refresh", fallback: "Reset, refresh to update") : nil)
        }
    }

    private func note(_ text: String, color: Color = AppTheme.secondaryText) -> some View {
        Text(text)
            .font(.system(size: AppTheme.TypeSize.small))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}
