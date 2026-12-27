import AppKit
import SwiftUI

/// Everything about one provider in one place: its state, switch and refresh interval.
struct SourceSettingsView: View {
    let model: QuotAIAppModel
    @AppStorage(DefaultsKey.refreshInterval) private var codexInterval = RefreshInterval.defaultSeconds
    @AppStorage(DefaultsKey.antigravityRefreshInterval)
    private var antigravityInterval = RefreshInterval.antigravityDefaultSeconds
    @AppStorage(DefaultsKey.antigravityManualRefreshOnly) private var antigravityManualOnly = false
    @AppStorage(DefaultsKey.claudeAutoRefresh) private var claudeInterval = 0
    @AppStorage(DefaultsKey.antigravityIntegration) private var antigravityEnabled = true
    @AppStorage(DefaultsKey.codexBinaryPath) private var codexPath = ""
    @State private var resolvedCodex: URL?
    @State private var isCheckingCodex = true
    @State private var pathRevision = 0
    @State private var claudeError: String?

    private var registry: QuotaProviderRegistry { model.registry }
    private var claude: ClaudeCodeUsageStore { model.claudeCode }
    private var antigravity: AntigravityUsageStore { model.antigravity }

    var body: some View {
        Form {
            codexSection
            claudeSection
            antigravitySection
            Section {
                HStack {
                    let targets = registry.visibleProviders
                    VStack(alignment: .leading, spacing: 4) {
                        if targets.count > 1, let warning = manualRefreshNotice(for: targets) {
                            SettingsNote(warning, color: AppTheme.quotaAttention.text)
                                .accessibilityIdentifier("settings.manualRefreshNotice")
                        }
                        SettingsNote(
                            L10n.text(
                                "settings.privacy_note",
                                fallback:
                                    "Quota comes from official CLIs. Local token totals use session logs. QuotAI stores no sign-in details or conversation text."
                            ))
                    }
                    if targets.count > 1 {
                        Spacer(minLength: AppTheme.Spacing.medium)
                        Button(L10n.text("action.refresh_all", fallback: "Refresh All")) {
                            for provider in targets {
                                Task { await registry.refreshIfVisible(provider) }
                            }
                        }
                        .fixedSize()
                        .disabled(targets.contains { registry.store(for: $0).isLoading })
                        .accessibilityIdentifier("settings.refreshAll")
                    }
                }
            }
        }
        .onChange(of: codexInterval) { model.codex.rescheduleRefresh() }
        .onChange(of: selectedAntigravityInterval) { antigravity.rescheduleRefresh() }
        .onChange(of: claudeInterval) { model.preferencesDidChange() }
        .onChange(of: antigravityEnabled) {
            model.preferencesDidChange()
            NotificationCenter.default.post(name: .antigravityIntegrationPreferenceDidChange, object: nil)
        }
        .task(id: "\(pathRevision):\(codexPath)") { await locateCodex() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            pathRevision &+= 1
        }
    }

    private func manualRefreshNotice(for targets: [QuotaProvider]) -> String? {
        let manual = targets.filter {
            ($0 == .antigravity && (antigravityManualOnly || antigravity.awaitingCLISignIn))
                || ($0 == .claudeCode && (claudeInterval == 0 || claude.awaitingCLISignIn))
        }
        guard !manual.isEmpty else { return nil }
        return L10n.format(
            "settings.refresh_includes_manual", fallback: "Refresh All also queries %@ manually.",
            manual.map(\.displayName).joined(separator: L10n.isSimplifiedChinese ? "、" : ", "))
    }

    // MARK: Codex

    private var codexSection: some View {
        Section {
            header(.codex, state: codexState) { EmptyView() }
            intervalPicker(.codex, selection: $codexInterval) {
                Text(L10n.text("settings.every_1_minute", fallback: "Every minute")).tag(60.0)
                Text(L10n.text("settings.every_5_minutes", fallback: "Every 5 minutes")).tag(300.0)
                Text(L10n.text("settings.every_10_minutes", fallback: "Every 10 minutes")).tag(600.0)
                Text(L10n.text("settings.every_15_minutes", fallback: "Every 15 minutes")).tag(900.0)
            }
            LabeledContent(L10n.text("settings.codex_path", fallback: "Program location")) {
                HStack(spacing: AppTheme.Spacing.small) {
                    Text(codexPath.isEmpty ? L10n.text("settings.codex_status_auto", fallback: "Automatic") : codexPath)
                        .foregroundStyle(AppTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(resolvedCodex?.path ?? codexPath)
                    if !codexPath.isEmpty {
                        Button(L10n.text("settings.reset_default", fallback: "Use Automatic")) { codexPath = "" }
                            .fixedSize()
                    }
                    Button(L10n.text("settings.browse", fallback: "Choose…")) { chooseCodex() }
                        .fixedSize()
                }
            }
        }
    }

    private var codexState: SourceState {
        if !isCheckingCodex, resolvedCodex == nil {
            return SourceState(
                .problem,
                L10n.text(
                    "settings.codex_status_not_found", fallback: "Codex not found. Install it or choose its location"))
        }
        return state(.codex)
    }

    private func locateCodex() async {
        guard !model.previewMode else {
            isCheckingCodex = false
            resolvedCodex = URL(fileURLWithPath: "/opt/homebrew/bin/codex")
            return
        }
        isCheckingCodex = true
        let customPath = codexPath.isEmpty ? nil : codexPath
        do {
            try await Task.sleep(for: .milliseconds(180))
        } catch { return }  // A newer path or a closed window superseded this lookup.
        let resolved = await Task.detached(priority: .utility) {
            try? CodexBinaryLocator.locate(customPath: customPath)
        }.value
        guard !Task.isCancelled else { return }
        resolvedCodex = resolved
        isCheckingCodex = false
    }

    private func chooseCodex() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        // The program is often in a hidden folder or inside an app.
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        panel.directoryURL = resolvedCodex?.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url { codexPath = url.path }
    }

    // MARK: Claude Code

    private var claudeSection: some View {
        Section {
            header(.claudeCode, state: claudeState) {
                Toggle(
                    QuotaProvider.claudeCode.displayName,
                    isOn: Binding(
                        get: { claude.isEnabled },
                        set: { enabled in perform { enabled ? try claude.enable() : try claude.disable() } })
                )
                .labelsHidden()
                .disabled(!claude.isInstalled && !claude.isEnabled)
            }
            if claude.isConnected {
                intervalPicker(.claudeCode, selection: $claudeInterval) {
                    Text(L10n.text("claude.auto.off", fallback: "Manual only")).tag(0)
                    Text(L10n.text("settings.every_15_minutes", fallback: "Every 15 minutes")).tag(900)
                    Text(L10n.text("settings.every_30_minutes", fallback: "Every 30 minutes")).tag(1_800)
                    Text(L10n.text("settings.every_hour", fallback: "Every hour")).tag(3_600)
                }
            }
            if claude.hasQueryCache {
                LabeledContent(L10n.text("claude.query.saved_result", fallback: "Last result")) {
                    Button(L10n.text("claude.query.clear", fallback: "Clear")) { perform { try claude.clearReports() } }
                }
            }
            if !claude.isEnabled, claude.isInstalled {
                SettingsNote(
                    L10n.text(
                        "claude.query.settings_detail",
                        fallback:
                            "QuotAI uses Claude's /usage command for quota without generating a model response. Token totals come from local session logs."
                    ))
            }
            ForEach([claude.migrationWarning, claudeError ?? ""].filter { !$0.isEmpty }, id: \.self) {
                SettingsNote($0, color: AppTheme.quotaCritical.text)
            }
        }
    }

    private var claudeState: SourceState {
        guard claude.isInstalled else {
            return SourceState(.off, L10n.text("claude.settings.cli_unavailable", fallback: "Claude Code not found"))
        }
        return claude.isEnabled ? state(.claudeCode) : .off
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            claudeError = nil
            model.menuBarPreferencesDidChange()
        } catch {
            claudeError = error.localizedDescription
        }
    }

    // MARK: Antigravity

    private var antigravitySection: some View {
        Section {
            header(.antigravity, state: antigravityState) {
                Toggle(QuotaProvider.antigravity.displayName, isOn: $antigravityEnabled)
                    .labelsHidden()
                    .disabled(!antigravity.isInstalled)
            }
            if antigravity.isInstalled, antigravityEnabled {
                intervalPicker(.antigravity, selection: antigravitySelection) {
                    Text(L10n.text("settings.antigravity_manual_refresh", fallback: "Manual only")).tag(0.0)
                    Text(L10n.text("settings.every_15_minutes", fallback: "Every 15 minutes")).tag(900.0)
                    Text(L10n.text("settings.every_30_minutes", fallback: "Every 30 minutes")).tag(1_800.0)
                    Text(L10n.text("settings.every_hour", fallback: "Every hour")).tag(3_600.0)
                    if ![900, 1_800, 3_600].contains(effectiveAntigravityInterval) {
                        Text(L10n.text("settings.custom_interval", fallback: "Custom interval"))
                            .tag(effectiveAntigravityInterval)
                    }
                }
                if let message = antigravity.snapshot?.thirdPartyStatusMessage {
                    SettingsNote(message).accessibilityIdentifier("antigravity.modelAccessStatus")
                }
            }
        }
    }

    private var antigravityState: SourceState {
        guard antigravity.isInstalled else {
            return SourceState(
                .off,
                L10n.text(
                    "settings.antigravity_not_installed",
                    fallback: "Install Antigravity CLI 1.5.13 or later to read quota."))
        }
        return antigravityEnabled ? state(.antigravity) : .off
    }

    private var effectiveAntigravityInterval: TimeInterval {
        RefreshInterval.normalizedAntigravity(antigravityInterval)
    }

    private var selectedAntigravityInterval: TimeInterval {
        antigravityManualOnly ? 0 : effectiveAntigravityInterval
    }

    private var antigravitySelection: Binding<TimeInterval> {
        Binding(
            get: { selectedAntigravityInterval },
            set: { interval in
                if interval > 0 { antigravityInterval = interval }
                antigravityManualOnly = interval == 0
            })
    }

    // MARK: Shared rows

    private struct SourceState {
        enum Kind { case connected, waiting, problem, off }
        let kind: Kind
        let text: String

        init(_ kind: Kind, _ text: String) {
            self.kind = kind
            self.text = text
        }

        static var off: Self { Self(.off, L10n.text("settings.source_off", fallback: "Off")) }

        var color: Color {
            switch kind {
            case .connected: AppTheme.quotaHealthy.accent
            case .problem: AppTheme.quotaAttention.accent
            case .waiting, .off: AppTheme.hintText
            }
        }
    }

    private func state(_ provider: QuotaProvider) -> SourceState {
        let store = registry.store(for: provider)
        let message = store.statusMessage(at: Date())
        let needsSignIn =
            (provider == .claudeCode && claude.awaitingCLISignIn)
            || (provider == .antigravity && antigravity.awaitingCLISignIn)
        if store.isLoading { return SourceState(.waiting, message) }
        if needsSignIn || store.cacheWriteFailed { return SourceState(.problem, message) }
        if case .failed = store.phase { return SourceState(.problem, message) }
        let isCurrent = registry.plugin(for: provider)?.snapshot(at: Date()).map { !$0.isHistorical } ?? false
        return isCurrent
            ? SourceState(
                .connected, L10n.format("settings.source_connected_format", fallback: "Connected · %@", message))
            : SourceState(.waiting, message)
    }

    private func header<Control: View>(
        _ provider: QuotaProvider, state: SourceState, @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: AppTheme.Spacing.compact) {
            ProviderMark(provider: provider, size: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.displayName).font(.system(size: AppTheme.TypeSize.cardTitle, weight: .semibold))
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Circle().fill(state.color).frame(width: 7, height: 7).accessibilityHidden(true)
                    SettingsNote(state.text)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: AppTheme.Spacing.small)
            if registry.visibleProviders.contains(provider) { refreshButton(provider) }
            control()
        }
        .padding(.vertical, 2)
    }

    private func refreshButton(_ provider: QuotaProvider) -> some View {
        let isLoading = registry.store(for: provider).isLoading
        let canCancel = isLoading && provider == .claudeCode
        return Button {
            if canCancel {
                claude.cancelRefresh()
            } else {
                Task { await registry.refreshIfVisible(provider) }
            }
        } label: {
            Group {
                if canCancel {
                    Image(systemName: "xmark.circle")
                } else if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .frame(width: 24, height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(isLoading && !canCancel)
        .accessibilityLabel(canCancel ? L10n.text("action.cancel", fallback: "Cancel") : provider.refreshTitle)
        .accessibilityIdentifier("settings.refreshNow.\(provider.rawValue)")
        .help(canCancel ? L10n.text("action.cancel", fallback: "Cancel") : provider.refreshTitle)
    }

    private func intervalPicker<Selection: Hashable, Options: View>(
        _ provider: QuotaProvider, selection: Binding<Selection>, @ViewBuilder options: () -> Options
    ) -> some View {
        Picker(
            L10n.text("settings.auto_refresh", fallback: "Refresh automatically"), selection: selection,
            content: options
        )
        .accessibilityLabel(
            L10n.format("settings.auto_refresh_format", fallback: "%@ auto-refresh", provider.displayName)
        )
        .accessibilityIdentifier("settings.refresh.\(provider.rawValue)")
    }
}
