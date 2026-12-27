import SwiftUI

/// The default presentation for any future registered adapter.
struct ProviderQuotaView: View {
    let plugin: any QuotaProviderPlugin
    var now = Date()

    var body: some View {
        if let snapshot = plugin.displaySnapshot(at: now) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.medium) {
                ForEach(snapshot.groups) { group in
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.small) {
                        if !group.name.isEmpty {
                            Text(group.name).font(.system(size: AppTheme.TypeSize.caption, weight: .medium))
                        }
                        QuotaMeterColumns(
                            meters: group.quotas.map { QuotaMeter($0, expiryReference: now) },
                            isMuted: snapshot.isHistorical, now: now)
                        if let message = group.statusMessage {
                            Text(message).font(.system(size: AppTheme.TypeSize.small))
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                    }
                }
            }
        } else {
            QuotaEmptyState(
                isLoading: plugin.store.isLoading,
                title: L10n.text("empty.failed", fallback: "Quota unavailable"),
                detail: plugin.store.statusMessage(at: now)
            ) {
                Task { await plugin.store.userRefresh() }
            }
        }
    }
}
