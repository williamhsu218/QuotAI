import AppKit
import Observation
import SwiftUI

private struct QuotaPanelVisibleKey: EnvironmentKey {
    static let defaultValue = true  // Standalone preview windows are visible.
}

extension EnvironmentValues {
    var quotaPanelVisible: Bool {
        get { self[QuotaPanelVisibleKey.self] }
        set { self[QuotaPanelVisibleKey.self] = newValue }
    }
}

@MainActor @Observable
final class QuotaPanelVisibility {
    var isVisible = false
}

struct QuotaPopoverContent: View {
    let visibility: QuotaPanelVisibility
    let panel: MenuBarPanelView
    var body: some View {
        panel.environment(\.quotaPanelVisible, visibility.isVisible)
    }
}

struct MenuBarPanelView: View {
    private struct LocalUsageRefresh: Equatable {
        let provider: QuotaProvider?
        let revision: Int
    }

    @Environment(\.quotaPanelVisible) private var panelVisible
    @Environment(\.openSettings) private var openSettings
    @Environment(\.designPreviewRendering) private var designPreviewRendering
    @AppStorage(DefaultsKey.panelProvider)
    private var quotaProvider = QuotaProvider.codex
    @AppStorage(DefaultsKey.antigravityIntegration)
    private var antigravityIntegrationEnabled = true
    @State private var localUsageRevision = 0

    let store: UsageStore
    let antigravityStore: AntigravityUsageStore
    let claudeCodeStore: ClaudeCodeUsageStore
    let stayAwakeStore: StayAwakeStore
    let model: QuotAIAppModel

    init(
        store: UsageStore,
        antigravityStore: AntigravityUsageStore,
        stayAwakeStore: StayAwakeStore,
        claudeCodeStore: ClaudeCodeUsageStore? = nil,
        model: QuotAIAppModel? = nil
    ) {
        self.store = store
        self.antigravityStore = antigravityStore
        self.claudeCodeStore = claudeCodeStore ?? .shared
        self.stayAwakeStore = stayAwakeStore
        self.model = model ?? .preview(codex: store, antigravity: antigravityStore, claudeCode: self.claudeCodeStore)
    }

    private var registry: QuotaProviderRegistry { model.registry }

    private var visibleProviders: [QuotaProvider] {
        registry.visibleProviders
    }

    private var effectiveQuotaProvider: QuotaProvider {
        registry.resolve(quotaProvider)
    }

    private var selectedStore: any QuotaProviderStore {
        registry.store(for: effectiveQuotaProvider)
    }

    private var localUsageProvider: QuotaProvider? {
        let provider = effectiveQuotaProvider
        return provider == .claudeCode || provider == .antigravity ? provider : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(
                    .bottom,
                    visibleProviders.count > 1 ? AppTheme.Spacing.compact : AppTheme.Spacing.medium
                )

            if visibleProviders.count > 1 {
                quotaProviderPicker
                    .padding(.bottom, AppTheme.Spacing.medium)
            }

            quotaContent

            StayAwakeView(store: stayAwakeStore)
                .padding(.top, AppTheme.Spacing.compact)

            Divider()
                .overlay(AppTheme.separator)
                .padding(.top, AppTheme.Spacing.medium)

            footer
                .padding(.top, AppTheme.Spacing.compact)
        }
        .padding(AppTheme.Spacing.large)
        .frame(width: 340)
        .appPanelSurface()
        .task {
            registry.startEnabledProviders()
        }
        .task(id: LocalUsageRefresh(provider: panelVisible ? localUsageProvider : nil, revision: localUsageRevision)) {
            guard let provider = localUsageProvider, panelVisible, !model.previewMode else { return }
            while !Task.isCancelled {
                await model.refreshLocalTokenUsage(for: provider)
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.small) {
            Image(nsImage: appMarkImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)

            Text(L10n.text("quota.title", fallback: "QuotAI"))
                .font(.system(size: AppTheme.TypeSize.panelTitle, weight: .bold))
                .foregroundStyle(AppTheme.primaryText)

            Spacer(minLength: AppTheme.Spacing.small)

            if effectiveQuotaProvider == .codex, let plan = store.snapshot?.subscriptionPlan {
                SubscriptionPlanBadge(displayName: plan.displayName)
            } else if effectiveQuotaProvider == .antigravity, let plan = antigravityStore.snapshot?.subscriptionPlan {
                SubscriptionPlanBadge(displayName: plan.displayName)
            } else if effectiveQuotaProvider == .claudeCode, claudeCodeStore.isConnected,
                let plan = claudeCodeStore.subscriptionPlan
            {
                SubscriptionPlanBadge(displayName: plan.displayName)
                    .help(claudeCodeStore.subscriptionStatusMessage)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var quotaProviderPicker: some View {
        SlidingSegmentedPicker(
            options: visibleProviders,
            selection: Binding(
                get: { effectiveQuotaProvider },
                set: { quotaProvider = $0 }
            )
        ) { provider, _ in
            Text(registry.plugin(for: provider)?.descriptor.title ?? provider.displayName)
                .font(.system(size: AppTheme.TypeSize.caption, weight: .medium))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("quota.provider", fallback: "Quota provider"))
        .accessibilityIdentifier("quota.providerPicker")
    }

    private var quotaContent: some View {
        Group {
            switch registry.plugin(for: effectiveQuotaProvider)?.descriptor.viewKind {
            case .codex:
                codexQuotaContent
            case .antigravity:
                VStack(spacing: AppTheme.Spacing.compact) {
                    AntigravityQuotaView(store: antigravityStore)
                    localTokenActivity(.antigravity)
                }
            case .claudeCode:
                VStack(spacing: AppTheme.Spacing.compact) {
                    ClaudeCodeQuotaView(store: claudeCodeStore)
                    localTokenActivity(.claudeCode)
                }
            case .standard:
                if let plugin = registry.plugin(for: effectiveQuotaProvider) { ProviderQuotaView(plugin: plugin) }
            case nil:
                emptyState
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var codexQuotaContent: some View {
        if let snapshot = store.snapshot {
            VStack(spacing: AppTheme.Spacing.compact) {
                quotaSection(snapshot)

                ResetCreditsView(snapshot: snapshot)

                TokenActivityView(activity: snapshot.tokenActivity)
            }
        } else {
            emptyState
        }
    }

    @ViewBuilder
    private func localTokenActivity(_ provider: QuotaProvider) -> some View {
        let result = model.localTokenUsage[provider]
        if let activity = result?.activity {
            TokenActivityView(
                activity: activity,
                source: result?.isPartial == true
                    ? L10n.text("usage.local_partial", fallback: "Local logs · some records could not be read")
                    : result?.hasArchivedHistory == true
                        ? L10n.text("usage.local_source_with_history", fallback: "From local logs & history")
                        : L10n.text("usage.local_source", fallback: "From local session logs")
            )
        } else {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xSmall) {
                Text(L10n.text("usage.title", fallback: "Token Activity"))
                    .font(.system(size: AppTheme.TypeSize.cardTitle, weight: .semibold))
                    .foregroundStyle(AppTheme.primaryText)
                Text(localUsageStatus(result))
                    .font(.system(size: AppTheme.TypeSize.caption))
                    .foregroundStyle(AppTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(AppTheme.Spacing.compact)
            .frame(maxWidth: .infinity, alignment: .leading)
            .appCardSurface(cornerRadius: 10)
        }
    }

    private func localUsageStatus(_ result: LocalTokenUsageResult?) -> String {
        guard let result else { return L10n.text("usage.local_loading", fallback: "Reading local session logs…") }
        if result.isPartial {
            return L10n.text("usage.local_unavailable", fallback: "Local session logs could not be read completely")
        }
        return L10n.text("usage.local_empty", fallback: "No token counts found in local session logs")
    }

    private var appMarkImage: NSImage {
        if let bundledImage = NSImage(named: "AppMark") {
            return bundledImage
        }
        if let previewURL = Bundle.main.url(
            forResource: "AppMark-master",
            withExtension: "png"
        ),
            let previewImage = NSImage(contentsOf: previewURL)
        {
            return previewImage
        }
        return NSApplication.shared.applicationIconImage
    }

    @ViewBuilder
    private func quotaSection(_ snapshot: UsageSnapshot) -> some View {
        VStack(spacing: AppTheme.Spacing.small) {
            ForEach(Array(snapshot.orderedQuotas.enumerated()), id: \.element.id) { index, quota in
                if index > 0 {
                    Divider()
                        .overlay(AppTheme.separator.opacity(0.5))
                }
                QuotaRowView(
                    quota: quota,
                    compact: true,
                    isExpired: store.expiryReferenceDate.map(quota.isExpired(at:)) ?? false
                )
            }
        }
        .padding(AppTheme.Spacing.compact)
        .appCardSurface(cornerRadius: 10)
    }

    private var emptyState: some View {
        QuotaEmptyState(
            isLoading: store.isLoading,
            title: store.isLoading
                ? L10n.text("empty.loading", fallback: "Reading Codex quota…")
                : L10n.text("empty.failed", fallback: "Quota unavailable"),
            detail: store.statusMessage
        ) {
            Task { await store.refresh() }
        }
    }

    private var footer: some View {
        HStack(spacing: AppTheme.Spacing.medium) {
            TimelineView(.animation(minimumInterval: 60, paused: !panelVisible)) { _ in
                Label {
                    // A refresh can update the snapshot between timeline ticks.
                    // Compare it with the render time, not an older tick date.
                    Text(statusMessage(at: Date()))
                        .foregroundStyle(AppTheme.secondaryText)
                } icon: {
                    Image(systemName: statusIcon)
                        .foregroundStyle(statusColor)
                }
                .font(.system(size: AppTheme.TypeSize.caption))
                .lineLimit(1)
                .help(selectedStore.statusMessage(at: Date()))
            }

            Spacer(minLength: AppTheme.Spacing.small)

            footerActions
        }
        .font(.system(size: AppTheme.TypeSize.caption, weight: .medium))
    }

    private var footerActions: some View {
        actionButtons
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .controlSize(.small)
            .foregroundStyle(AppTheme.primaryText)
            .fixedSize()
    }

    private var actionButtons: some View {
        HStack(spacing: AppTheme.Spacing.small) {
            Button {
                refreshSelectedProvider()
            } label: {
                if isSelectedProviderLoading && effectiveQuotaProvider != .claudeCode {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(L10n.text("status.refreshing", fallback: "Refreshing"))
                        .frame(width: 28, height: 22)
                } else {
                    Label(
                        effectiveQuotaProvider == .claudeCode && claudeCodeStore.isLoading
                            ? L10n.text("action.cancel", fallback: "Cancel")
                            : effectiveQuotaProvider.refreshTitle,
                        systemImage: effectiveQuotaProvider == .claudeCode && claudeCodeStore.isLoading
                            ? "xmark" : "arrow.clockwise"
                    )
                    .frame(width: 28, height: 22)
                }
            }
            .disabled(isSelectedProviderLoading && effectiveQuotaProvider != .claudeCode)
            .help(
                effectiveQuotaProvider == .claudeCode
                    ? claudeCodeStore.isLoading
                        ? L10n.text("action.cancel", fallback: "Cancel")
                        : L10n.text("claude.query.refresh_help", fallback: "Query Claude usage once; no model response")
                    : effectiveQuotaProvider.refreshTitle)

            Button {
                openSettings()
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label(
                    L10n.text("action.settings", fallback: "Settings"),
                    systemImage: "gearshape"
                )
                .frame(width: 28, height: 22)
            }
            .help(L10n.text("action.settings", fallback: "Settings"))

            moreMenu
        }
    }

    @ViewBuilder
    private var moreMenu: some View {
        if designPreviewRendering {
            moreMenuLabel
        } else {
            Menu {
                if selectedStore.cacheWriteFailed {
                    let target = selectedStore
                    Button {
                        Task { await target.retryCacheWrite() }
                    } label: {
                        Label(
                            L10n.text("action.retry_cache", fallback: "Retry Saving Cache"),
                            systemImage: "externaldrive")
                    }
                    .disabled(target.isLoading)
                    Divider()
                }

                if effectiveQuotaProvider == .antigravity {
                    Button {
                        Task {
                            guard registry.visibleProviders.contains(.antigravity) else { return }
                            await antigravityStore.fullRefresh()
                        }
                    } label: {
                        Label(
                            L10n.text("action.antigravity_full_refresh", fallback: "Full Antigravity Refresh"),
                            systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(antigravityStore.isLoading)
                    Divider()
                }

                Button {
                    if AppUpdateController.shared.configured {
                        AppUpdateController.shared.checkForUpdates()
                    } else {
                        openLatestRelease()
                    }
                } label: {
                    Label(
                        L10n.text("settings.check_updates", fallback: "Check for Updates"),
                        systemImage: "arrow.up.right.square"
                    )
                }

                Button {
                    model.historyWindow.show()
                } label: {
                    Label(L10n.text("history.open", fallback: "View History…"), systemImage: "chart.xyaxis.line")
                }

                Divider()

                Button(role: .destructive) {
                    NSApp.terminate(nil)
                } label: {
                    Label(
                        L10n.text("action.quit", fallback: "Quit QuotAI"),
                        systemImage: "power"
                    )
                }
            } label: {
                moreMenuLabel
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L10n.text("action.more", fallback: "More"))
        }
    }

    private var moreMenuLabel: some View {
        Label(
            L10n.text("action.more", fallback: "More"),
            systemImage: "ellipsis.circle"
        )
        .labelStyle(.iconOnly)
        .frame(width: 28, height: 22)
    }

    private var statusIcon: String {
        if selectedStore.cacheWriteFailed && selectedStore.phase == .ready { return "exclamationmark.triangle" }
        if effectiveQuotaProvider == .claudeCode, selectedStore.phase == .ready,
            !hasDisplayableClaudeReport || claudeCodeStore.isHistorical(at: Date())
        {
            return "clock"
        }
        return selectedStore.phase.statusSymbolName
    }

    private var statusColor: Color {
        if selectedStore.cacheWriteFailed && selectedStore.phase == .ready { return .orange }
        if effectiveQuotaProvider == .claudeCode, selectedStore.phase == .ready,
            !hasDisplayableClaudeReport || claudeCodeStore.isHistorical(at: Date())
        {
            return AppTheme.secondaryText
        }
        return switch selectedStore.phase {
        case .ready: AppTheme.quotaHealthy.accent
        case .failed: AppTheme.quotaCritical.accent
        case .idle, .loading: AppTheme.secondaryText
        }
    }

    private var hasDisplayableClaudeReport: Bool {
        claudeCodeStore.snapshot?.displayableQuotas(at: Date()).isEmpty == false
    }

    private var isSelectedProviderLoading: Bool {
        selectedStore.isLoading
    }

    private func statusMessage(at date: Date) -> String {
        if !isSelectedProviderLoading {
            if (effectiveQuotaProvider == .antigravity && antigravityStore.awaitingCLISignIn)
                || (effectiveQuotaProvider == .claudeCode && claudeCodeStore.awaitingCLISignIn)
            {
                return L10n.text("status.waiting_for_login", fallback: "Waiting for sign-in")
            }
            if case .failed = selectedStore.phase,
                effectiveQuotaProvider == .claudeCode || effectiveQuotaProvider == .antigravity
            {
                return L10n.text("status.refresh_failed", fallback: "Refresh failed")
            }
        }
        return selectedStore.statusMessage(at: date)
    }

    private func refreshSelectedProvider() {
        if effectiveQuotaProvider == .claudeCode, claudeCodeStore.isLoading {
            claudeCodeStore.cancelRefresh()
            return
        }
        localUsageRevision &+= 1
        let provider = effectiveQuotaProvider
        Task { await registry.refreshIfVisible(provider) }
    }

    private func openLatestRelease() {
        guard
            let url = URL(
                string: "https://github.com/williamhsu218/QuotAI/releases/latest"
            )
        else { return }
        NSWorkspace.shared.open(url)
    }

}

struct QuotaEmptyState: View {
    let isLoading: Bool
    let title: String
    let detail: String
    var actionTitle = L10n.text("action.retry", fallback: "Retry")
    var actionSystemImage = "arrow.clockwise"
    var isWarning = true
    let retry: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.medium) {
            ZStack {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "clock")
                        .font(.system(size: AppTheme.TypeSize.body, weight: .semibold))
                        .foregroundStyle(isWarning ? AppTheme.quotaCritical.accent : AppTheme.secondaryText)
                }
            }
            .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xSmall) {
                Text(title)
                    .font(.system(size: AppTheme.TypeSize.body, weight: .semibold))
                    .foregroundStyle(AppTheme.primaryText)

                Text(detail)
                    .font(.system(size: AppTheme.TypeSize.caption))
                    .foregroundStyle(AppTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                if !isLoading {
                    Button(action: retry) {
                        Label(actionTitle, systemImage: actionSystemImage)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .padding(.top, AppTheme.Spacing.xSmall)
                }
            }
        }
        .padding(AppTheme.Spacing.medium)
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .appCardSurface(cornerRadius: 10)
    }
}

private struct SubscriptionPlanBadge: View {
    let displayName: String

    var body: some View {
        Text(displayName)
            .font(.system(size: AppTheme.TypeSize.small, weight: .semibold, design: .rounded))
            .foregroundStyle(AppTheme.planBadgeText)
            .lineLimit(1)
            .padding(.horizontal, AppTheme.Spacing.small)
            .padding(.vertical, AppTheme.Spacing.xSmall)
            .background(AppTheme.planBadgeBackground, in: Capsule())
            .overlay {
                Capsule()
                    .stroke(AppTheme.planBadgeBorder, lineWidth: 0.5)
            }
            .shadow(color: AppTheme.planBadgeShadow, radius: 3, y: 1)
            .accessibilityLabel(
                L10n.format(
                    "subscription.plan_accessibility_format",
                    fallback: "%@ plan",
                    displayName
                )
            )
    }
}
