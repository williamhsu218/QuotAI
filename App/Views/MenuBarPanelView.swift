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
            // Keep relative labels current and remove expired numbers at their
            // actual deadline, even when the provider is set to manual refresh.
            TimelineView(.explicit(displayDeadlines)) { _ in
                TimelineView(.animation(minimumInterval: 60, paused: !panelVisible)) { _ in
                    providerList(now: Date())
                }
            }

            if let tokenActivity {
                sectionDivider
                tokenActivity.padding(.horizontal, AppTheme.Spacing.medium)
            }

            sectionDivider
            StayAwakeView(store: stayAwakeStore)
                .padding(.horizontal, AppTheme.Spacing.medium)

            Divider()
                .overlay(AppTheme.separator)
                .padding(.top, AppTheme.Spacing.medium)
                .padding(.horizontal, AppTheme.Spacing.medium)
            footer
                .padding(.leading, AppTheme.Spacing.medium)
                .padding(.trailing, AppTheme.Spacing.xSmall)
                .padding(.top, 7)
        }
        .padding(AppTheme.Spacing.small)
        .frame(width: 340)
        .modifier(ContentHeightModifier())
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

    private var sectionDivider: some View {
        Divider()
            .overlay(AppTheme.separator)
            .padding(.vertical, AppTheme.Spacing.medium)
            .padding(.horizontal, AppTheme.Spacing.medium)
    }

    // MARK: Providers

    private var displayDeadlines: [Date] {
        guard panelVisible else { return [] }
        let now = Date()
        let resets = registry.displaySnapshots(at: now)
            .flatMap(\.groups).flatMap(\.quotas).compactMap(\.resetsAt)
        let credits = store.snapshot?.resetCredits.compactMap(\.expiresAt) ?? []
        return [now] + Set(resets + credits).filter { $0 > now }.sorted()
    }

    /// Every provider is on screen. The selected one is open, the others take one line.
    private func providerList(now: Date) -> some View {
        let providers = visibleProviders
        let selected = effectiveQuotaProvider
        return VStack(spacing: 0) {
            ForEach(Array(providers.enumerated()), id: \.element) { index, provider in
                if provider == selected {
                    providerCard(provider, now: now)
                        .padding(.top, index == 0 ? 0 : AppTheme.Spacing.xSmall)
                        .padding(.bottom, index == providers.count - 1 ? 0 : AppTheme.Spacing.xSmall)
                } else if let descriptor = registry.plugin(for: provider)?.descriptor {
                    ProviderRowView(
                        provider: provider, title: descriptor.title, symbol: descriptor.symbol,
                        state: rowState(provider, now: now)
                    ) { quotaProvider = provider }
                    if index + 1 < providers.count, providers[index + 1] != selected {
                        Divider()
                            .overlay(AppTheme.separator)
                            .padding(.leading, 38)
                            .padding(.trailing, AppTheme.Spacing.medium)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("quota.provider", fallback: "Quota provider"))
        .accessibilityIdentifier("quota.providerPicker")
    }

    private func providerCard(_ provider: QuotaProvider, now: Date) -> some View {
        let snapshot = registry.plugin(for: provider)?.displaySnapshot(at: now)
        let historical = snapshot?.isHistorical == true
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.medium) {
            HStack(spacing: AppTheme.Spacing.small) {
                ProviderMark(
                    provider: provider, symbol: registry.plugin(for: provider)?.descriptor.symbol ?? "sparkles",
                    size: 18)
                Text(registry.plugin(for: provider)?.descriptor.title ?? provider.displayName)
                    .font(.system(size: AppTheme.TypeSize.body, weight: .semibold))
                    .foregroundStyle(AppTheme.primaryText)
                Spacer(minLength: AppTheme.Spacing.small)
                if historical && provider != .claudeCode {
                    Label(L10n.text("widget.historical", fallback: "Previous query"), systemImage: "clock")
                        .font(.system(size: AppTheme.TypeSize.small, weight: .medium))
                        .foregroundStyle(AppTheme.secondaryText)
                        .layoutPriority(1)
                }
                if let plan = provider == .claudeCode ? claudePlan : snapshot?.planName {
                    Text(plan)
                        .font(.system(size: AppTheme.TypeSize.caption))
                        .foregroundStyle(AppTheme.secondaryText)
                        .help(provider == .claudeCode ? claudeCodeStore.subscriptionStatusMessage : "")
                        .accessibilityLabel(
                            L10n.format("subscription.plan_accessibility_format", fallback: "%@ plan", plan))
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits([.isHeader, .isSelected])

            cardContent(provider, now: now, historical: historical)
        }
        .padding(AppTheme.Spacing.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appRaisedSurface()
    }

    @ViewBuilder
    private func cardContent(_ provider: QuotaProvider, now: Date, historical: Bool) -> some View {
        switch registry.plugin(for: provider)?.descriptor.viewKind {
        case .codex:
            if let snapshot = store.snapshot {
                if !snapshot.orderedQuotas.isEmpty {
                    QuotaMeterColumns(
                        meters: snapshot.orderedQuotas.map {
                            QuotaMeter($0, expiryReference: now)
                        }, isMuted: historical, now: now)
                }
                ResetCreditsView(snapshot: snapshot, now: now)
            } else {
                emptyState
            }
        case .antigravity:
            AntigravityQuotaView(store: antigravityStore, now: now, isMuted: historical)
        case .claudeCode:
            ClaudeCodeQuotaView(store: claudeCodeStore)
        case .standard:
            if let plugin = registry.plugin(for: provider) { ProviderQuotaView(plugin: plugin, now: now) }
        case nil:
            emptyState
        }
    }

    private var claudePlan: String? {
        claudeCodeStore.isConnected ? claudeCodeStore.subscriptionPlan?.displayName : nil
    }

    private func rowState(_ provider: QuotaProvider, now: Date) -> ProviderRowState {
        guard let plugin = registry.plugin(for: provider) else { return ProviderRowState(status: .notQueried) }
        let snapshot = plugin.displaySnapshot(at: now).map { value in
            // The open card only shows the pools it knows, so the row does the same.
            provider == .antigravity
                ? ProviderQuotaSnapshot(
                    provider: value.provider, providerName: value.providerName, fetchedAt: value.fetchedAt,
                    groups: value.groups.filter { AntigravityQuotaTab(rawValue: $0.id) != nil },
                    planName: value.planName, isHistorical: value.isHistorical)
                : value
        }
        let group = snapshot?.lowestGroup(at: now)
        let quotas = group?.quotas ?? []
        let expired =
            !quotas.isEmpty && quotas.allSatisfy { $0.isExpired(at: now) }
            || (provider == .claudeCode
                && claudeCodeStore.snapshot?.orderedReports.contains { $0.isExpired(at: now) } == true
                && quotas.isEmpty)
        let status: ProviderRowState.Status
        if plugin.store.isLoading {
            status = quotas.isEmpty || expired ? .loading : .ready
        } else if isAwaitingSignIn(provider) {
            status = .needsSignIn
        } else if case .failed = plugin.store.phase {
            status = .failed
        } else if expired {
            status = .reset
        } else if snapshot != nil, quotas.isEmpty {
            status = .inactive
        } else {
            status = quotas.isEmpty ? .notQueried : .ready
        }
        let isOneOfMany = (snapshot?.groups.filter { !$0.quotas.isEmpty }.count ?? 0) > 1
        return ProviderRowState(
            status: status, quotas: expired ? [] : quotas,
            groupTitle: isOneOfMany
                ? group.map { AntigravityQuotaTab(rawValue: $0.id)?.title ?? $0.name } : nil,
            isHistorical: snapshot?.isHistorical == true || status == .failed || status == .needsSignIn,
            expiryReference: now)
    }

    private func isAwaitingSignIn(_ provider: QuotaProvider) -> Bool {
        (provider == .antigravity && antigravityStore.awaitingCLISignIn)
            || (provider == .claudeCode && claudeCodeStore.awaitingCLISignIn)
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

    // MARK: Token activity

    private var tokenActivity: AnyView? {
        switch effectiveQuotaProvider {
        case .codex:
            guard let activity = store.snapshot?.tokenActivity,
                !activity.dailyUsageBuckets.isEmpty || activity.summary != nil
            else { return nil }
            return AnyView(
                TokenActivityView(
                    activity: activity,
                    isHistorical:
                        store.isCached || store.snapshot?.hasCurrentTokenUsageData == false))
        case .antigravity, .claudeCode:
            let result = model.localTokenUsage[effectiveQuotaProvider]
            guard let result, let activity = result.activity else {
                return AnyView(
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.text("usage.today_tokens", fallback: "Tokens today"))
                            .font(.system(size: AppTheme.TypeSize.cardTitle, weight: .medium))
                            .foregroundStyle(AppTheme.primaryText)
                        Text(localUsageStatus(result))
                            .font(.system(size: AppTheme.TypeSize.small))
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine))
            }
            return AnyView(
                TokenActivityView(
                    activity: activity, source: localUsageSource(result),
                    localUsage: result
                ).id(effectiveQuotaProvider))
        default:
            return nil
        }
    }

    private func localUsageSource(_ result: LocalTokenUsageResult) -> String {
        if result.isPartial { return localUsageStatus(result) }
        if result.includesEstimates {
            return L10n.text("usage.local_estimate", fallback: "Includes estimates from older archived logs")
        }
        return result.hasArchivedHistory
            ? L10n.text("usage.local_source_with_history", fallback: "From local logs & history")
            : L10n.text("usage.local_source", fallback: "From local session logs")
    }

    private func localUsageStatus(_ result: LocalTokenUsageResult?) -> String {
        guard let result else { return L10n.text("usage.local_loading", fallback: "Reading local session logs…") }
        if result.isPartial {
            return L10n.text("usage.local_unavailable", fallback: "Local session logs could not be read completely")
        }
        return L10n.text("usage.local_empty", fallback: "No token counts found in local session logs")
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: AppTheme.Spacing.small) {
            TimelineView(.animation(minimumInterval: 60, paused: !panelVisible)) { _ in
                HStack(spacing: AppTheme.Spacing.xSmall) {
                    if let warningIcon {
                        Image(systemName: warningIcon.name).foregroundStyle(warningIcon.color)
                    }
                    // A refresh can update the snapshot between timeline ticks.
                    // Compare it with the render time, not an older tick date.
                    Text(statusMessage(at: Date())).foregroundStyle(AppTheme.secondaryText)
                }
                .font(.system(size: AppTheme.TypeSize.caption))
                .lineLimit(1)
                .help(statusHelp)
            }

            Spacer(minLength: AppTheme.Spacing.small)

            footerActions
        }
        .font(.system(size: AppTheme.TypeSize.cardTitle))
    }

    private var footerActions: some View {
        actionButtons
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(AppTheme.primaryText.opacity(0.8))
            .fixedSize()
    }

    private var actionButtons: some View {
        HStack(spacing: 2) {
            Button {
                refreshSelectedProvider()
            } label: {
                if isSelectedProviderLoading && effectiveQuotaProvider != .claudeCode {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(L10n.text("status.refreshing", fallback: "Refreshing"))
                        .frame(width: 30, height: 26)
                        .contentShape(Rectangle())
                } else {
                    Label(
                        effectiveQuotaProvider == .claudeCode && claudeCodeStore.isLoading
                            ? L10n.text("action.cancel", fallback: "Cancel")
                            : effectiveQuotaProvider.refreshTitle,
                        systemImage: effectiveQuotaProvider == .claudeCode && claudeCodeStore.isLoading
                            ? "xmark" : "arrow.clockwise"
                    )
                    .frame(width: 30, height: 26)
                    .contentShape(Rectangle())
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
                model.historyWindow.show()
            } label: {
                Label(L10n.text("history.title", fallback: "Quota History"), systemImage: "chart.xyaxis.line")
                    .frame(width: 30, height: 26)
                    .contentShape(Rectangle())
            }
            .help(L10n.text("history.title", fallback: "Quota History"))

            Button {
                openSettings()
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label(
                    L10n.text("action.settings", fallback: "Settings"),
                    systemImage: "gearshape"
                )
                .frame(width: 30, height: 26)
                .contentShape(Rectangle())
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
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L10n.text("action.more", fallback: "More"))
        }
    }

    private var moreMenuLabel: some View {
        Label(
            L10n.text("action.more", fallback: "More"),
            systemImage: "ellipsis"
        )
        .labelStyle(.iconOnly)
        .frame(width: 30, height: 26)
        .contentShape(Rectangle())
    }

    private var warningIcon: (name: String, color: Color)? {
        if case .failed = selectedStore.phase {
            // A missing sign-in is the user's next step, not an error.
            return isAwaitingSignIn(effectiveQuotaProvider)
                ? ("exclamationmark.circle.fill", AppTheme.quotaAttention.accent)
                : ("exclamationmark.circle.fill", AppTheme.quotaCritical.accent)
        }
        return selectedStore.cacheWriteFailed && selectedStore.phase == .ready
            ? ("exclamationmark.triangle", AppTheme.quotaAttention.accent) : nil
    }

    /// Says where a Claude number comes from; the card itself only shows the result.
    private var statusHelp: String {
        let status = selectedStore.statusMessage(at: Date())
        guard effectiveQuotaProvider == .claudeCode, let snapshot = claudeCodeStore.snapshot else { return status }
        return [
            status,
            L10n.format(
                "claude.query.queried_format", fallback: "Queried %@ · local Claude /usage",
                DisplayDateFormatter.compactDateTime(snapshot.lastCallbackAt)),
            L10n.text(
                "claude.query.source_detail",
                fallback: "Query snapshot; source sampling time and account ID not provided")
        ].joined(separator: "\n")
    }

    private var isSelectedProviderLoading: Bool {
        selectedStore.isLoading
    }

    /// Short enough for the footer. The card and the tooltip give the reason.
    private func statusMessage(at date: Date) -> String {
        if !isSelectedProviderLoading {
            if isAwaitingSignIn(effectiveQuotaProvider) {
                return L10n.text("status.waiting_for_login", fallback: "Waiting for sign-in")
            }
            if case .failed = selectedStore.phase {
                return L10n.text("status.refresh_failed", fallback: "Refresh failed")
            }
            if effectiveQuotaProvider == .claudeCode, !claudeCodeStore.cacheWriteFailed {
                return claudeCodeStore.snapshot.map {
                    DisplayDateFormatter.updatedText(for: $0.lastCallbackAt, now: date)
                } ?? L10n.text("panel.not_queried", fallback: "Not queried yet")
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

/// Takes the content's own height, rounded up to a whole point.
///
/// The popover follows this height. If it depended on the space offered, for
/// example through text that shrinks to fit, or was not a whole number, AppKit
/// and SwiftUI would keep resizing each other until the stack overflows.
private struct ContentHeightModifier: ViewModifier {
    func body(content: Content) -> some View {
        ContentHeightLayout { content }
    }
}

private struct ContentHeightLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: size.width, height: size.height.rounded(.up))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

struct QuotaEmptyState: View {
    let isLoading: Bool
    let title: String
    let detail: String
    var actionTitle = L10n.text("action.retry", fallback: "Retry")
    var actionSystemImage = "arrow.clockwise"
    var isWarning = true
    var warningColor = AppTheme.quotaCritical.accent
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
                        .foregroundStyle(isWarning ? warningColor : AppTheme.secondaryText)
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
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
