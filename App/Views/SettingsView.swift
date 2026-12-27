import AppKit
import ServiceManagement
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case sources
    case alerts
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: L10n.text("settings.tab.general", fallback: "General")
        case .sources: L10n.text("settings.tab.sources", fallback: "Sources")
        case .alerts: L10n.text("settings.tab.alerts", fallback: "Alerts & Widget")
        case .about: L10n.text("settings.tab.about", fallback: "About")
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .sources: "tray.2"
        case .alerts: "bell.badge"
        case .about: "info.circle"
        }
    }

    /// The window takes the height of each page. Longer pages scroll.
    var height: CGFloat {
        switch self {
        case .general: 460
        case .sources: 560
        case .alerts: 580
        case .about: 440
        }
    }
}

struct SettingsView: View {
    static let width: CGFloat = 500

    @Environment(\.designPreviewRendering) private var designPreviewRendering
    let store: UsageStore
    let antigravityStore: AntigravityUsageStore
    let claudeCodeStore: ClaudeCodeUsageStore
    let stayAwakeStore: StayAwakeStore
    let model: QuotAIAppModel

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
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        Group {
            if designPreviewRendering {
                // The tabs belong to the window toolbar, which an offscreen image does not have.
                page(selectedTab)
            } else {
                TabView(selection: $selectedTab) {
                    ForEach(SettingsTab.allCases) { tab in
                        page(tab)
                            .tabItem { Label(tab.title, systemImage: tab.icon) }
                            .tag(tab)
                    }
                }
            }
        }
        .onAppear {
            antigravityStore.reloadInstallation()
            claudeCodeStore.reloadInstallation()
        }
    }

    private func page(_ tab: SettingsTab) -> some View {
        Group {
            switch tab {
            case .general: GeneralSettingsView(model: model, stayAwakeStore: stayAwakeStore)
            case .sources: SourceSettingsView(model: model)
            case .alerts: FeatureSettingsView(model: model)
            case .about: AboutSettingsView()
            }
        }
        .formStyle(.grouped)
        .frame(width: Self.width, height: tab.height)
    }
}

/// Explanations and warnings under a setting.
struct SettingsNote: View {
    let text: String
    var color = AppTheme.secondaryText

    init(_ text: String, color: Color = AppTheme.secondaryText) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.system(size: AppTheme.TypeSize.small))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralSettingsView: View {
    let model: QuotAIAppModel
    let stayAwakeStore: StayAwakeStore
    @AppStorage(DefaultsKey.menuBarProvider) private var menuBarProvider = QuotaProvider.codex
    @AppStorage(DefaultsKey.menuBarAntigravityGroup) private var menuBarGroupID = ""
    @AppStorage(DefaultsKey.menuBarDisplayMode) private var displayMode = MenuBarQuotaDisplayMode.both
    @AppStorage(DefaultsKey.globalShortcut) private var shortcut = false
    @State private var launchAtLogin = false

    private var registry: QuotaProviderRegistry { model.registry }
    private var effectiveProvider: QuotaProvider { registry.resolve(menuBarProvider) }
    private var groups: [AntigravityQuotaGroup] { model.antigravity.snapshot?.displayGroups ?? [] }

    var body: some View {
        Form {
            Section {
                Toggle(
                    L10n.text("settings.launch_at_login", fallback: "Launch at login"),
                    isOn: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) }))
                Toggle(isOn: $shortcut) {
                    HStack {
                        Text(L10n.text("shortcut.enable", fallback: "Open the panel with a shortcut"))
                        Spacer()
                        Text(verbatim: "⌃⌥Q").foregroundStyle(AppTheme.secondaryText)
                            .accessibilityLabel(L10n.text("shortcut.keys", fallback: "Control Option Q"))
                    }
                }
                if shortcut && model.shortcut.conflict {
                    SettingsNote(
                        L10n.text("shortcut.conflict", fallback: "This shortcut is already in use by another app."),
                        color: AppTheme.quotaAttention.text)
                }
            }

            Section(L10n.text("settings.section.menu_bar", fallback: "Menu Bar")) {
                MenuBarStatusLabel(presentation: presentation)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .frame(maxWidth: .infinity)
                if registry.visibleProviders.count > 1 {
                    Picker(
                        L10n.text("settings.menu_bar_source", fallback: "Provider"),
                        selection: Binding(get: { effectiveProvider }, set: { menuBarProvider = $0 })
                    ) {
                        ForEach(registry.visibleProviders, id: \.self) { provider in
                            Text(registry.plugin(for: provider)?.descriptor.title ?? provider.displayName).tag(provider)
                        }
                    }
                    if effectiveProvider == .antigravity { groupPicker }
                }
                Picker(L10n.text("settings.menu_bar_windows", fallback: "Shows"), selection: $displayMode) {
                    Text(L10n.text("settings.menu_bar_quota_both", fallback: "5 hours and 7 days"))
                        .tag(MenuBarQuotaDisplayMode.both)
                    Text(L10n.text("settings.menu_bar_quota_5h", fallback: "5 hours")).tag(
                        MenuBarQuotaDisplayMode.fiveHour)
                    Text(L10n.text("settings.menu_bar_quota_7d", fallback: "7 days")).tag(
                        MenuBarQuotaDisplayMode.sevenDay)
                }
            }

            Section(L10n.text("settings.section.token_activity", fallback: "Token Colors")) {
                TokenActivityThemePicker()
            }
        }
        .onAppear {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            normalizeGroupSelection()
        }
        .onChange(of: shortcut) { model.preferencesDidChange() }
        .onChange(of: groups.map(\.id)) { normalizeGroupSelection() }
        .onChange(of: menuBarProvider) { model.menuBarPreferencesDidChange() }
        .onChange(of: menuBarGroupID) { model.menuBarPreferencesDidChange() }
        .onChange(of: displayMode) { model.menuBarPreferencesDidChange() }
    }

    private var groupPicker: some View {
        Picker(
            L10n.text("settings.antigravity_group", fallback: "Antigravity group"),
            selection: Binding(
                get: { model.antigravity.snapshot?.group(id: menuBarGroupID)?.id ?? menuBarGroupID },
                set: { menuBarGroupID = $0 })
        ) {
            if groups.isEmpty {
                Text(L10n.text("settings.antigravity_unavailable", fallback: "Unavailable")).tag(menuBarGroupID)
            }
            ForEach(groups) { group in
                Text(AntigravityQuotaTab(rawValue: group.id)?.title ?? group.localizedDisplayName).tag(group.id)
            }
        }
        .disabled(groups.count < 2)
    }

    private var presentation: MenuBarPresentation {
        let plugin = registry.plugin(for: effectiveProvider)!
        return MenuBarPresentation(
            provider: effectiveProvider, title: plugin.descriptor.title,
            symbol: plugin.descriptor.symbol, snapshot: plugin.snapshot(at: Date()),
            selectedGroupID: menuBarGroupID,
            mode: displayMode, isStayAwakeActive: stayAwakeStore.isActive,
            now: plugin.store.expiryReferenceDate)
    }

    private func normalizeGroupSelection() {
        guard menuBarGroupID.isEmpty, let first = groups.first else { return }
        menuBarGroupID = first.id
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
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

private struct AboutSettingsView: View {
    @AppStorage(DefaultsKey.automaticUpdateChecks) private var automaticUpdates = false
    @AppStorage(DefaultsKey.automaticUpdateInstallation) private var automaticInstallation = false
    private static let repoURL = URL(string: "https://github.com/williamhsu218/QuotAI")!

    var body: some View {
        Form {
            Section {
                VStack(spacing: AppTheme.Spacing.xSmall) {
                    Image(nsImage: appMark)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 64, height: 64)
                        .accessibilityHidden(true)
                    Text(verbatim: "QuotAI").font(.system(size: 18, weight: .semibold))
                    Text(versionText)
                        .font(.system(size: AppTheme.TypeSize.caption))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.secondaryText)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, AppTheme.Spacing.small)
            }

            Section {
                Toggle(
                    L10n.text("updates.automatic_checks", fallback: "Check for updates automatically"),
                    isOn: $automaticUpdates
                )
                .onChange(of: automaticUpdates) {
                    AppUpdateController.shared.configureAutomaticChecks(automaticUpdates)
                }
                Toggle(
                    L10n.text("updates.automatic_installation", fallback: "Download and install updates automatically"),
                    isOn: $automaticInstallation
                )
                .disabled(!automaticUpdates)
                .onChange(of: automaticInstallation) {
                    AppUpdateController.shared.configureAutomaticInstallation(automaticInstallation)
                }
                HStack {
                    SettingsNote(
                        L10n.text(
                            "updates.privacy",
                            fallback:
                                "Update checks contact GitHub. Quota data and account details are never included."))
                    Spacer(minLength: AppTheme.Spacing.medium)
                    Button(L10n.text("settings.check_updates", fallback: "Check for Updates")) {
                        AppUpdateController.shared.checkForUpdates()
                    }
                    .fixedSize()
                    .disabled(!AppUpdateController.shared.canCheck)
                }
            }
            .disabled(!AppUpdateController.shared.configured)

            Section {
                HStack {
                    Link(L10n.text("settings.github_repo", fallback: "GitHub Repository"), destination: Self.repoURL)
                    Spacer()
                    Button(L10n.text("action.quit", fallback: "Quit QuotAI")) { NSApp.terminate(nil) }
                }
            }
        }
    }

    private var appMark: NSImage {
        if let bundled = NSImage(named: "AppMark") { return bundled }
        if let url = Bundle.main.url(forResource: "AppMark-master", withExtension: "png"),
            let preview = NSImage(contentsOf: url)
        {
            return preview
        }
        return NSApplication.shared.applicationIconImage
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        return L10n.format(
            "settings.version_format", fallback: "Version %@ (%@)",
            info?["CFBundleShortVersionString"] as? String ?? "—", info?["CFBundleVersion"] as? String ?? "—")
    }
}
