import AppKit
import OSLog
import ServiceManagement
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case menuBar
    case providers
    case features
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general:
            return L10n.text("settings.tab.general", fallback: "General")
        case .menuBar:
            return L10n.text("settings.tab.menu_bar", fallback: "Menu Bar")
        case .providers:
            return L10n.text("settings.tab.providers", fallback: "Providers")
        case .features:
            return L10n.text("settings.tab.features", fallback: "Features")
        case .about:
            return L10n.text("settings.tab.about", fallback: "About")
        }
    }

    var icon: String {
        switch self {
        case .general:
            return "gearshape"
        case .menuBar:
            return "menubar.rectangle"
        case .providers:
            return "server.rack"
        case .features:
            return "slider.horizontal.3"
        case .about:
            return "info.circle"
        }
    }
}

struct SettingsView: View {
    private static let latestReleaseURL = URL(
        string: "https://github.com/williamhsu218/QuotAI/releases/latest"
    )!
    private static let repoURL = URL(
        string: "https://github.com/williamhsu218/QuotAI"
    )!

    let store: UsageStore
    let antigravityStore: AntigravityUsageStore
    let claudeCodeStore: ClaudeCodeUsageStore
    let stayAwakeStore: StayAwakeStore
    let model: QuotAIAppModel
    var initialTab: SettingsTab = .general

    @State private var selectedTab: SettingsTab

    init(
        store: UsageStore,
        antigravityStore: AntigravityUsageStore,
        stayAwakeStore: StayAwakeStore? = nil,
        initialTab: SettingsTab = .general,
        claudeCodeStore: ClaudeCodeUsageStore? = nil,
        model: QuotAIAppModel? = nil
    ) {
        self.store = store
        self.antigravityStore = antigravityStore
        self.claudeCodeStore = claudeCodeStore ?? .shared
        self.stayAwakeStore = stayAwakeStore ?? .shared
        self.model = model ?? .preview(codex: store, antigravity: antigravityStore, claudeCode: self.claudeCodeStore)
        self.initialTab = initialTab
        _selectedTab = State(initialValue: initialTab)
    }

    @AppStorage(DefaultsKey.refreshInterval) private var codexRefreshInterval = RefreshInterval.defaultSeconds
    @AppStorage(DefaultsKey.antigravityRefreshInterval)
    private var antigravityRefreshInterval = RefreshInterval.antigravityDefaultSeconds
    @AppStorage(DefaultsKey.antigravityManualRefreshOnly) private var antigravityManualRefreshOnly = false
    @AppStorage(DefaultsKey.claudeAutoRefresh) private var claudeRefreshInterval = 0
    @AppStorage(DefaultsKey.codexBinaryPath) private var codexBinaryPath = ""
    @AppStorage(DefaultsKey.menuBarProvider)
    private var menuBarQuotaProvider = QuotaProvider.codex
    @AppStorage(DefaultsKey.menuBarAntigravityGroup)
    private var menuBarAntigravityGroupID = ""
    @AppStorage(DefaultsKey.menuBarDisplayMode)
    private var menuBarQuotaDisplayMode = MenuBarQuotaDisplayMode.both
    @AppStorage(DefaultsKey.antigravityIntegration)
    private var antigravityIntegrationEnabled = true

    @State private var launchAtLogin = false
    @State private var claudeCodeActionError: String?
    @State private var resolvedCodexBinary: URL?
    @State private var codexPathIsChecking = true
    @State private var pathValidationRevision = 0
    @AppStorage(DefaultsKey.automaticUpdateChecks) private var automaticUpdates = false
    @AppStorage(DefaultsKey.automaticUpdateInstallation) private var automaticInstallation = false

    private var isAntigravitySupported: Bool {
        antigravityStore.isInstalled
    }

    private var registry: QuotaProviderRegistry { model.registry }

    private var menuBarProviders: [QuotaProvider] {
        registry.visibleProviders
    }

    private var effectiveMenuBarProvider: QuotaProvider {
        registry.resolve(menuBarQuotaProvider)
    }

    private var menuBarProviderSelection: Binding<QuotaProvider> {
        Binding(
            get: { effectiveMenuBarProvider },
            set: { menuBarQuotaProvider = $0 }
        )
    }

    private func isAwaitingSignIn(_ provider: QuotaProvider) -> Bool {
        switch provider {
        case .antigravity: antigravityStore.awaitingCLISignIn
        case .claudeCode: claudeCodeStore.awaitingCLISignIn
        default: false
        }
    }

    private func requiresManualRefresh(_ provider: QuotaProvider) -> Bool {
        isAwaitingSignIn(provider)
            || (provider == .antigravity && antigravityManualRefreshOnly)
            || (provider == .claudeCode && claudeRefreshInterval == 0)
    }

    private var effectiveAntigravityRefreshInterval: TimeInterval {
        RefreshInterval.normalizedAntigravity(antigravityRefreshInterval)
    }

    private var selectedAntigravityRefreshInterval: TimeInterval {
        antigravityManualRefreshOnly ? 0 : effectiveAntigravityRefreshInterval
    }

    private var antigravityRefreshSelection: Binding<TimeInterval> {
        Binding(
            get: { selectedAntigravityRefreshInterval },
            set: { interval in
                if interval > 0 { antigravityRefreshInterval = interval }
                antigravityManualRefreshOnly = interval == 0
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            tabSelector
                .padding(.horizontal, AppTheme.Spacing.large)
                .padding(.top, AppTheme.Spacing.large)
                .padding(.bottom, AppTheme.Spacing.compact)

            Divider()
                .overlay(AppTheme.separator)

            Group {
                switch selectedTab {
                case .general:
                    generalPane
                case .menuBar:
                    menuBarPane
                case .providers:
                    providersPane
                case .features:
                    FeatureSettingsView(model: model)
                case .about:
                    aboutPane
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 480, height: 420)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            antigravityStore.reloadInstallation()
            claudeCodeStore.reloadInstallation()
            normalizeAntigravityGroupSelection()
            refreshLaunchAtLogin()
        }
        .onChange(of: codexRefreshInterval) {
            store.rescheduleRefresh()
        }
        .onChange(of: selectedAntigravityRefreshInterval) {
            antigravityStore.rescheduleRefresh()
        }
        .onChange(of: claudeRefreshInterval) {
            model.preferencesDidChange()
        }
        .onChange(of: antigravityGroupIDs) {
            normalizeAntigravityGroupSelection()
        }
        .task(id: "\(pathValidationRevision):\(codexBinaryPath)") {
            codexPathIsChecking = true
            let customPath = codexBinaryPath.isEmpty ? nil : codexBinaryPath
            do {
                try await Task.sleep(for: .milliseconds(180))
                let resolved = await Task.detached(priority: .utility) {
                    try? CodexBinaryLocator.locate(customPath: customPath)
                }.value
                try Task.checkCancellation()
                resolvedCodexBinary = resolved
                codexPathIsChecking = false
            } catch is CancellationError {
                // A newer path or a closed settings window superseded this lookup.
            } catch {
                resolvedCodexBinary = nil
                codexPathIsChecking = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            pathValidationRevision &+= 1
        }
    }

    private var tabSelector: some View {
        SlidingSegmentedPicker(
            options: SettingsTab.allCases,
            selection: $selectedTab,
            keyboardShortcuts: true
        ) { tab, isSelected in
            VStack(spacing: AppTheme.Spacing.xSmall) {
                Image(systemName: tab.icon)
                    .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                Text(tab.title)
                    .font(.system(size: AppTheme.TypeSize.small, weight: isSelected ? .medium : .regular))
            }
        }
    }

    // MARK: - Panes

    private var generalPane: some View {
        ScrollView {
            VStack(spacing: AppTheme.Spacing.medium) {
                SettingsSection(title: L10n.text("settings.section.startup", fallback: "Startup")) {
                    Toggle(
                        L10n.text("settings.launch_at_login", fallback: "Launch at login"),
                        isOn: Binding(
                            get: { launchAtLogin },
                            set: { setLaunchAtLogin($0) }
                        )
                    )
                    .help(
                        L10n.text(
                            "settings.launch_at_login_help", fallback: "Automatically start QuotAI when you log in."))
                }

                SettingsSection(title: L10n.text("settings.section.refresh", fallback: "Refresh & Sync")) {
                    refreshIntervalPicker(for: .codex, selection: $codexRefreshInterval) {
                        Text(L10n.text("settings.every_1_minute", fallback: "Every 1 minute")).tag(60.0)
                        Text(L10n.text("settings.every_5_minutes", fallback: "Every 5 minutes")).tag(300.0)
                        Text(L10n.text("settings.every_10_minutes", fallback: "Every 10 minutes")).tag(600.0)
                        Text(L10n.text("settings.every_15_minutes", fallback: "Every 15 minutes")).tag(900.0)
                    }

                    refreshIntervalPicker(for: .antigravity, selection: antigravityRefreshSelection) {
                        Text(L10n.text("settings.antigravity_manual_refresh", fallback: "Manual only")).tag(0.0)
                        Text(L10n.text("settings.every_15_minutes", fallback: "Every 15 minutes")).tag(900.0)
                        Text(L10n.text("settings.every_30_minutes", fallback: "Every 30 minutes")).tag(1_800.0)
                        Text(L10n.text("settings.every_hour", fallback: "Every hour")).tag(3_600.0)
                        if ![900, 1_800, 3_600].contains(effectiveAntigravityRefreshInterval) {
                            Text(L10n.text("settings.custom_interval", fallback: "Custom interval"))
                                .tag(effectiveAntigravityRefreshInterval)
                        }
                    }

                    refreshIntervalPicker(for: .claudeCode, selection: $claudeRefreshInterval) {
                        Text(L10n.text("claude.auto.off", fallback: "Manual only")).tag(0)
                        Text(L10n.text("settings.every_15_minutes", fallback: "Every 15 minutes")).tag(900)
                        Text(L10n.text("settings.every_30_minutes", fallback: "Every 30 minutes")).tag(1_800)
                        Text(L10n.text("settings.every_hour", fallback: "Every hour")).tag(3_600)
                    }
                    .disabled(!claudeCodeStore.isConnected)

                    refreshAllRow
                }

                SettingsSection(title: L10n.text("settings.section.token_activity", fallback: "Token Activity Colors"))
                {
                    TokenActivityThemePicker()
                }
            }
            .padding(AppTheme.Spacing.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func refreshIntervalPicker<Selection: Hashable, Options: View>(
        for provider: QuotaProvider, selection: Binding<Selection>, @ViewBuilder options: () -> Options
    ) -> some View {
        let title = L10n.format("settings.auto_refresh_format", fallback: "%@ auto-refresh", provider.displayName)
        let available = registry.visibleProviders.contains(provider)
        let loading = available && registry.plugin(for: provider)?.store.isLoading == true
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).accessibilityHidden(true)
                if available && isAwaitingSignIn(provider) {
                    Text(L10n.text("status.sign_in_to_resume", fallback: "Paused · Sign in, then refresh"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Picker(title, selection: selection, content: options)
                .labelsHidden()
                .accessibilityLabel(title)
                .accessibilityIdentifier("settings.refresh.\(provider.rawValue)")
                .frame(width: 150)
            Button {
                Task { await registry.refreshIfVisible(provider) }
            } label: {
                Group {
                    if loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .frame(width: 22, height: 20)
            }
            .buttonStyle(.borderless)
            .disabled(!available || loading)
            .accessibilityLabel(provider.refreshTitle)
            .accessibilityIdentifier("settings.refreshNow.\(provider.rawValue)")
            .help(provider.refreshTitle)
        }
    }

    @ViewBuilder private var refreshAllRow: some View {
        let targets = registry.visibleProviders
        if targets.count > 1 {
            let manual = targets.filter(requiresManualRefresh)
            let summary =
                manual.isEmpty
                ? targets.map(\.displayName).joined(separator: " · ")
                : L10n.format(
                    "settings.refresh_includes_manual", fallback: "Includes manual refresh for %@",
                    manual.map(\.displayName).joined(separator: L10n.isSimplifiedChinese ? "、" : ", "))
            Divider().overlay(AppTheme.separator.opacity(0.5))
            HStack {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(L10n.text("action.refresh_all", fallback: "Refresh All")) {
                    for provider in targets {
                        Task { await registry.refreshIfVisible(provider) }
                    }
                }
                .disabled(targets.contains { registry.store(for: $0).isLoading })
                .accessibilityIdentifier("settings.refreshAll")
            }
        }
    }

    private var menuBarPane: some View {
        VStack(spacing: AppTheme.Spacing.medium) {
            SettingsSection(title: L10n.text("settings.section.menu_bar_preview", fallback: "Preview")) {
                HStack {
                    Text(L10n.text("settings.menu_bar_preview_label", fallback: "Live menu bar appearance:"))
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.secondaryText)
                    Spacer()
                    menuBarPreviewBadge
                }
            }

            SettingsSection(title: L10n.text("settings.section.menu_bar_source", fallback: "Source & Display")) {
                if menuBarProviders.count > 1 {
                    HStack {
                        Text(L10n.text("settings.menu_bar_source", fallback: "Menu bar source"))
                        Spacer()
                        Picker("", selection: menuBarProviderSelection) {
                            ForEach(menuBarProviders, id: \.self) { provider in
                                Text(registry.plugin(for: provider)?.descriptor.title ?? provider.displayName).tag(
                                    provider)
                            }
                        }
                        .labelsHidden()
                        .accessibilityLabel(L10n.text("settings.menu_bar_source", fallback: "Menu bar source"))
                        .frame(width: 160)
                        .onChange(of: menuBarQuotaProvider) {
                            postMenuBarPreferenceChange()
                        }
                    }

                    if effectiveMenuBarProvider == .antigravity {
                        Divider().overlay(AppTheme.separator.opacity(0.5))

                        HStack {
                            Text(L10n.text("settings.antigravity_group", fallback: "Antigravity group"))
                            Spacer()
                            Picker(
                                "",
                                selection: Binding(
                                    get: {
                                        antigravityStore.snapshot?.group(id: menuBarAntigravityGroupID)?.id
                                            ?? menuBarAntigravityGroupID
                                    },
                                    set: { menuBarAntigravityGroupID = $0 }
                                )
                            ) {
                                if antigravityGroups.isEmpty {
                                    Text(L10n.text("settings.antigravity_unavailable", fallback: "Unavailable"))
                                        .tag(menuBarAntigravityGroupID)
                                } else if antigravityGroups.count == 1, let group = antigravityGroups.first {
                                    Text(AntigravityQuotaTab(rawValue: group.id)?.title ?? group.localizedDisplayName)
                                        .tag(group.id)
                                } else {
                                    ForEach(antigravityGroups) { group in
                                        Text(
                                            AntigravityQuotaTab(rawValue: group.id)?.title ?? group.localizedDisplayName
                                        )
                                        .tag(group.id)
                                    }
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel(L10n.text("settings.antigravity_group", fallback: "Antigravity group"))
                            .frame(width: 160)
                            .disabled(antigravityGroups.count < 2)
                            .onChange(of: menuBarAntigravityGroupID) {
                                postMenuBarPreferenceChange()
                            }
                        }
                    }

                    Divider().overlay(AppTheme.separator.opacity(0.5))
                }

                HStack {
                    Text(L10n.text("settings.menu_bar_windows", fallback: "Menu bar windows"))
                    Spacer()
                    Picker("", selection: $menuBarQuotaDisplayMode) {
                        Text(L10n.text("settings.menu_bar_quota_5h", fallback: "5h only")).tag(
                            MenuBarQuotaDisplayMode.fiveHour)
                        Text(L10n.text("settings.menu_bar_quota_7d", fallback: "7d only")).tag(
                            MenuBarQuotaDisplayMode.sevenDay)
                        Text(L10n.text("settings.menu_bar_quota_both", fallback: "All available quotas")).tag(
                            MenuBarQuotaDisplayMode.both)
                    }
                    .labelsHidden()
                    .accessibilityLabel(L10n.text("settings.menu_bar_windows", fallback: "Menu bar windows"))
                    .frame(width: 160)
                    .onChange(of: menuBarQuotaDisplayMode) {
                        postMenuBarPreferenceChange()
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(AppTheme.Spacing.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var providersPane: some View {
        ScrollView {
            VStack(spacing: AppTheme.Spacing.medium) {
                SettingsSection(title: L10n.text("settings.section.codex_client", fallback: "Codex CLI / Client")) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            TextField(
                                L10n.text("settings.codex_path", fallback: "Codex path"),
                                text: $codexBinaryPath,
                                prompt: Text("/Applications/ChatGPT.app/Contents/Resources/codex")
                            )
                            .textFieldStyle(.roundedBorder)

                            Button(L10n.text("settings.browse", fallback: "Browse…")) {
                                selectCodexBinary()
                            }

                            if !codexBinaryPath.isEmpty {
                                Button(L10n.text("settings.reset_default", fallback: "Reset")) {
                                    codexBinaryPath = ""
                                }
                            }
                        }

                        HStack(spacing: 6) {
                            Circle()
                                .fill(
                                    codexPathIsChecking
                                        ? AppTheme.secondaryText
                                        : codexPathIsValid
                                            ? AppTheme.quotaHealthy.accent
                                            : AppTheme.quotaCritical.accent
                                )
                                .frame(width: 7, height: 7)

                            Text(codexStatusMessage)
                                .font(.system(size: 11))
                                .foregroundStyle(AppTheme.secondaryText)
                                .lineLimit(1)
                        }
                    }
                }

                SettingsSection(
                    title: L10n.text("settings.section.antigravity_service", fallback: "Antigravity Service")
                ) {
                    if isAntigravitySupported {
                        Toggle(
                            L10n.text("settings.enable_antigravity", fallback: "Enable Antigravity integration"),
                            isOn: $antigravityIntegrationEnabled
                        )
                        .help(
                            L10n.text(
                                "settings.enable_antigravity_help",
                                fallback: "Read model quota from a signed-in Antigravity CLI."
                            )
                        )
                        .onChange(of: antigravityIntegrationEnabled) {
                            model.preferencesDidChange()
                            NotificationCenter.default.post(
                                name: .antigravityIntegrationPreferenceDidChange,
                                object: nil
                            )
                        }

                        if antigravityIntegrationEnabled {
                            Divider().overlay(AppTheme.separator.opacity(0.5))

                            HStack(spacing: 6) {
                                Circle()
                                    .fill(
                                        antigravityIsConnected
                                            ? AppTheme.quotaHealthy.accent
                                            : AppTheme.secondaryText.opacity(0.7)
                                    )
                                    .frame(width: 7, height: 7)

                                Text(
                                    antigravityIsConnected
                                        ? L10n.text(
                                            "settings.antigravity_status_connected", fallback: "Quota available")
                                        : L10n.text("settings.antigravity_status_idle", fallback: "Waiting for quota")
                                )
                                .font(.system(size: 12, weight: .medium))

                                Spacer()

                                if antigravityIsConnected {
                                    Text(
                                        L10n.format(
                                            "settings.antigravity_group_count_format",
                                            fallback: "%d groups",
                                            antigravityGroups.count
                                        )
                                    )
                                    .font(.system(size: 11, weight: .regular))
                                    .foregroundStyle(AppTheme.secondaryText)
                                }
                            }
                        }
                        if let message = antigravityStore.snapshot?.thirdPartyStatusMessage {
                            Text(message)
                                .font(.system(size: AppTheme.TypeSize.small))
                                .foregroundStyle(AppTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("antigravity.modelAccessStatus")
                        }
                    } else {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(AppTheme.secondaryText.opacity(0.6))
                                .frame(width: 7, height: 7)

                            Text(
                                L10n.text(
                                    "settings.antigravity_not_installed",
                                    fallback: "Install Antigravity CLI 1.5.13 or later to read quota.")
                            )
                            .font(.system(size: AppTheme.TypeSize.caption))
                            .foregroundStyle(AppTheme.secondaryText)
                        }
                    }
                }

                claudeCodeProviderSection

                Text(
                    L10n.text(
                        "settings.privacy_note",
                        fallback:
                            "Codex cache and Claude reports stay on this Mac. Claude credentials and conversations are not read; Antigravity quota and authentication are not saved."
                    )
                )
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.secondaryText)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(AppTheme.Spacing.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var aboutPane: some View {
        ScrollView {
            VStack(spacing: 14) {

                Image(nsImage: appMarkImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 64, height: 64)
                    .shadow(color: Color.black.opacity(0.15), radius: 6, y: 3)

                VStack(spacing: 4) {
                    Text("QuotAI")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(AppTheme.primaryText)

                    Text(L10n.text("settings.app_subtitle", fallback: "Codex, Claude Code & Antigravity Quotas"))
                        .font(.system(size: AppTheme.TypeSize.cardTitle, weight: .medium))
                        .foregroundStyle(AppTheme.secondaryText)

                    Text(versionText)
                        .font(.system(size: AppTheme.TypeSize.caption, design: .monospaced))
                        .foregroundStyle(AppTheme.secondaryText.opacity(0.8))
                        .padding(.top, 2)
                }

                HStack(spacing: 12) {
                    Button {
                        AppUpdateController.shared.checkForUpdates()
                    } label: {
                        Label(
                            L10n.text("settings.check_updates", fallback: "Check for Updates"),
                            systemImage: "arrow.up.right.square"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(!AppUpdateController.shared.configured || !AppUpdateController.shared.canCheck)

                    Link(destination: Self.repoURL) {
                        Label(
                            L10n.text("settings.github_repo", fallback: "GitHub Repository"),
                            systemImage: "link"
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
                .padding(.top, 4)

                VStack(alignment: .leading, spacing: 6) {
                    Toggle(
                        L10n.text("updates.automatic_checks", fallback: "Check for updates automatically"),
                        isOn: $automaticUpdates
                    )
                    .onChange(of: automaticUpdates) {
                        AppUpdateController.shared.configureAutomaticChecks(automaticUpdates)
                    }
                    Toggle(
                        L10n.text(
                            "updates.automatic_installation", fallback: "Download and install updates automatically"),
                        isOn: $automaticInstallation
                    )
                    .disabled(!automaticUpdates)
                    .onChange(of: automaticInstallation) {
                        AppUpdateController.shared.configureAutomaticInstallation(automaticInstallation)
                    }
                    Text(
                        L10n.text(
                            "updates.privacy",
                            fallback: "Update checks contact GitHub. Quota data and account details are never included."
                        )
                    )
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: AppTheme.TypeSize.caption))
                .toggleStyle(.checkbox)
                .padding(.horizontal, 26)
                .disabled(!AppUpdateController.shared.configured)

                Text(L10n.text("settings.acknowledgements", fallback: "Created with pair programming on macOS."))
                    .font(.system(size: AppTheme.TypeSize.small))
                    .foregroundStyle(AppTheme.secondaryText.opacity(0.7))

                Divider()
                    .padding(.horizontal, 20)

                HStack {
                    Spacer()
                    Button(role: .destructive) {
                        NSApp.terminate(nil)
                    } label: {
                        Text(L10n.text("action.quit", fallback: "Quit QuotAI"))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
            }
            .padding(.top, 16)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Helpers

    private var claudeCodeProviderSection: some View {
        SettingsSection(title: L10n.text("claude.query.title", fallback: "Claude usage")) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.small) {
                Text(
                    claudeCodeStore.isInstalled
                        ? L10n.text("claude.settings.cli_available", fallback: "Claude CLI available")
                        : L10n.text("claude.settings.cli_unavailable", fallback: "Claude CLI not found")
                )
                .font(.system(size: AppTheme.TypeSize.caption, weight: .medium))

                Label(
                    claudeCodeStore.configurationStatusMessage,
                    systemImage: claudeCodeStore.awaitingCLISignIn
                        ? "person.crop.circle.badge.exclamationmark"
                        : claudeCodeStore.isConnected ? "checkmark.circle" : "circle.dashed"
                )
                .font(.system(size: AppTheme.TypeSize.caption))
                .foregroundStyle(AppTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

                if claudeCodeStore.isEnabled && !claudeCodeStore.awaitingCLISignIn {
                    Text(claudeCodeStore.statusMessage(at: Date()))
                        .font(.system(size: AppTheme.TypeSize.small))
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text(
                    L10n.text(
                        "claude.query.settings_detail",
                        fallback:
                            "Refresh runs the local Claude /usage command once, without generating a model response. Startup only loads the last query. Old results are gray; a window's numbers disappear at reset. CLI handles its own login; QuotAI does not read credentials or conversations."
                    )
                )
                .font(.system(size: AppTheme.TypeSize.small))
                .foregroundStyle(AppTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: AppTheme.Spacing.small) {
                    if claudeCodeStore.isEnabled {
                        Button(
                            claudeCodeStore.isLoading
                                ? L10n.text("action.cancel", fallback: "Cancel")
                                : L10n.text("action.refresh", fallback: "Refresh")
                        ) {
                            if claudeCodeStore.isLoading {
                                claudeCodeStore.cancelRefresh()
                            } else {
                                Task { await claudeCodeStore.userRefresh() }
                            }
                        }
                        .disabled(!claudeCodeStore.isInstalled && !claudeCodeStore.isLoading)

                        Button(L10n.text("claude.query.disable", fallback: "Disable")) {
                            performClaudeCodeAction { try claudeCodeStore.disable() }
                        }
                    } else {
                        Button(L10n.text("claude.query.enable", fallback: "Enable")) {
                            performClaudeCodeAction { try claudeCodeStore.enable() }
                        }
                        .disabled(!claudeCodeStore.isInstalled)
                    }

                    Button(L10n.text("claude.query.clear", fallback: "Clear Query Cache")) {
                        performClaudeCodeAction { try claudeCodeStore.clearReports() }
                    }
                    .disabled(!claudeCodeStore.hasQueryCache)
                }
                .controlSize(.small)

                if !claudeCodeStore.migrationWarning.isEmpty {
                    Text(claudeCodeStore.migrationWarning)
                        .font(.system(size: AppTheme.TypeSize.small)).foregroundStyle(AppTheme.quotaCritical.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let claudeCodeActionError {
                    Text(claudeCodeActionError)
                        .font(.system(size: AppTheme.TypeSize.small))
                        .foregroundStyle(AppTheme.quotaCritical.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func performClaudeCodeAction(_ action: () throws -> Void) {
        do {
            try action()
            claudeCodeActionError = nil
            postMenuBarPreferenceChange()
        } catch {
            claudeCodeActionError = error.localizedDescription
        }
    }

    private var appMarkImage: NSImage {
        if let bundledImage = NSImage(named: "AppMark") {
            return bundledImage
        }
        if let previewURL = Bundle.main.url(forResource: "AppMark-master", withExtension: "png"),
            let previewImage = NSImage(contentsOf: previewURL)
        {
            return previewImage
        }
        return NSApplication.shared.applicationIconImage
    }

    private var menuBarPreviewBadge: some View {
        MenuBarStatusLabel(presentation: menuBarPreviewPresentation)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(
                Color.primary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
    }

    private var menuBarPreviewPresentation: MenuBarPresentation {
        let plugin = registry.plugin(for: effectiveMenuBarProvider)!
        return MenuBarPresentation(
            provider: effectiveMenuBarProvider, title: plugin.descriptor.title,
            symbol: plugin.descriptor.symbol, snapshot: plugin.snapshot(at: Date()),
            selectedGroupID: menuBarAntigravityGroupID,
            mode: menuBarQuotaDisplayMode, isStayAwakeActive: stayAwakeStore.isActive,
            now: plugin.store.expiryReferenceDate)
    }

    private var codexPathIsValid: Bool {
        resolvedCodexBinary != nil
    }

    private var codexStatusMessage: String {
        if codexPathIsChecking {
            return L10n.text("settings.codex_status_checking", fallback: "Checking executable…")
        }
        if let resolved = resolvedCodexBinary {
            return codexBinaryPath.isEmpty
                ? "\(L10n.text("settings.codex_status_auto", fallback: "Auto-detected")): \(resolved.path)"
                : "\(L10n.text("settings.codex_status_verified", fallback: "Executable verified")): \(resolved.path)"
        }
        return L10n.text("settings.codex_status_not_found", fallback: "Executable not found")
    }

    private var antigravityIsConnected: Bool {
        antigravityStore.snapshot != nil
    }

    private var antigravityGroups: [AntigravityQuotaGroup] {
        antigravityStore.snapshot?.displayGroups ?? []
    }

    private var antigravityGroupIDs: [String] {
        antigravityGroups.map(\.id)
    }

    private func normalizeAntigravityGroupSelection() {
        guard let firstID = antigravityGroupIDs.first,
            menuBarAntigravityGroupID.isEmpty
        else {
            return
        }
        menuBarAntigravityGroupID = firstID
        postMenuBarPreferenceChange()
    }

    private func postMenuBarPreferenceChange() {
        model.preferencesDidChange()
        NotificationCenter.default.post(
            name: .menuBarQuotaPreferencesDidChange,
            object: nil
        )
    }

    private func refreshLaunchAtLogin() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = enabled
        } catch {
            refreshLaunchAtLogin()
        }
    }

    private func selectCodexBinary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text("settings.browse", fallback: "Select")
        if panel.runModal() == .OK, let url = panel.url {
            codexBinaryPath = url.path
        }
    }

    private var versionText: String {
        let version =
            Bundle.main.object(
                forInfoDictionaryKey: "CFBundleShortVersionString"
            ) as? String ?? "—"
        let build =
            Bundle.main.object(
                forInfoDictionaryKey: "CFBundleVersion"
            ) as? String ?? "—"

        return L10n.format(
            "settings.version_format",
            fallback: "Version %@ (%@)",
            version,
            build
        )
    }
}
struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.small) {
            Text(title)
                .font(.system(size: AppTheme.TypeSize.caption, weight: .semibold))
                .foregroundStyle(AppTheme.secondaryText)
                .padding(.leading, 2)

            VStack(alignment: .leading, spacing: AppTheme.Spacing.compact) {
                content()
            }
            .padding(AppTheme.Spacing.medium)
            .frame(maxWidth: .infinity, alignment: .leading)
            .appCardSurface(cornerRadius: 10)
        }
    }
}
