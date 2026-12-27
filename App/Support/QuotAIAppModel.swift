import Foundation
import Observation

enum QuotAIRuntime {
    static var isPreview: Bool {
        CommandLine.arguments.contains("--qa-preview") || Bundle.main.bundleIdentifier == "com.willhsu.QuotAI.qa"
    }
}

/// App-wide ownership of providers and optional features. Preview instances
/// inject synthetic stores and never request OS permissions or read history.
@MainActor @Observable
final class QuotAIAppModel {
    static let shared: QuotAIAppModel = {
        if QuotAIRuntime.isPreview { return preview() }
        return .init(codex: .shared, antigravity: .shared, claudeCode: .shared)
    }()

    let codex: UsageStore
    let antigravity: AntigravityUsageStore
    let claudeCode: ClaudeCodeUsageStore
    let registry: QuotaProviderRegistry
    let previewMode: Bool
    /// Loaded only while the history window is open.
    private(set) var history: [QuotaHistoryPoint] = []
    private(set) var historyError: String?
    private(set) var localTokenUsage: [QuotaProvider: LocalTokenUsageResult] = [:]
    private(set) var hasLocalTokenHistory = false
    private(set) var localTokenHistoryError: String?
    @ObservationIgnored private let localTokenReader: LocalTokenUsageReader
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored var onOpenPanel: ((QuotaProvider?) -> Void)?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var activeProviders = Set<QuotaProvider>()
    @ObservationIgnored private var policy = QuotaNotificationPolicy()
    @ObservationIgnored private let ledger: QuotaHistoryLedger
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    @ObservationIgnored private var localTokenSyncTask: Task<Void, Never>?
    @ObservationIgnored private var localTokenSyncProviders: [QuotaProvider] = []
    @ObservationIgnored private var localTokenHistoryGeneration: UInt64 = 0
    @ObservationIgnored private var previewHistory: [QuotaHistoryPoint]?
    @ObservationIgnored private var automaticClaudeTask: Task<Void, Never>?
    @ObservationIgnored private var automaticClaudeKey = ""
    @ObservationIgnored lazy var notifications = QuotaNotificationController(preview: previewMode) {
        [weak self] provider in
        self?.onOpenPanel?(provider)
    }
    @ObservationIgnored lazy var widget = QuotaWidgetController()
    @ObservationIgnored lazy var shortcut = GlobalPanelShortcut { [weak self] in self?.onOpenPanel?(nil) }
    @ObservationIgnored lazy var historyWindow = QuotaHistoryWindowController(model: self)

    init(
        codex: UsageStore, antigravity: AntigravityUsageStore, claudeCode: ClaudeCodeUsageStore,
        defaults: UserDefaults = .standard, previewMode: Bool = false
    ) {
        self.codex = codex
        self.antigravity = antigravity
        self.claudeCode = claudeCode
        self.defaults = defaults
        self.previewMode = previewMode
        registry = .builtIn(codex: codex, antigravity: antigravity, claudeCode: claudeCode, defaults: defaults)
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        ledger = QuotaHistoryLedger(url: root.appendingPathComponent("QuotAI/Insights/quota-history-v1.json"))
        localTokenReader = LocalTokenUsageReader(
            ledgerURL: previewMode ? nil : root.appendingPathComponent("QuotAI/Insights/token-activity-v1.json")
        )
    }

    static func preview(
        codex: UsageStore? = nil, antigravity: AntigravityUsageStore? = nil,
        claudeCode: ClaudeCodeUsageStore? = nil, history: [QuotaHistoryPoint]? = nil
    ) -> QuotAIAppModel {
        let now = Date()
        let base = UsageSnapshot.preview
        let sample = UsageSnapshot(
            fetchedAt: now,
            fiveHour: .init(kind: .fiveHour, remainingPercent: 82, resetsAt: now.addingTimeInterval(3_600)),
            sevenDay: .init(kind: .sevenDay, remainingPercent: 93, resetsAt: now.addingTimeInterval(3 * 86_400)),
            subscriptionPlan: base.subscriptionPlan, availableResetCount: base.availableResetCount,
            resetCredits: base.resetCredits, dailyUsageBuckets: base.dailyUsageBuckets,
            tokenUsageSummary: base.tokenUsageSummary)
        let model = QuotAIAppModel(
            codex: codex ?? UsageStore(previewMode: true, previewSnapshot: sample),
            antigravity: antigravity ?? AntigravityUsageStore(previewMode: true),
            claudeCode: claudeCode ?? ClaudeCodeUsageStore(previewMode: true), previewMode: true)
        model.previewHistory = history
        let calendar = Calendar(identifier: .gregorian)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = calendar
        format.dateFormat = "yyyy-MM-dd"
        for (provider, scale) in [(QuotaProvider.claudeCode, Int64(1)), (.antigravity, 2)] {
            let buckets = (0..<70).filter { $0 % 3 != 2 }.reversed().compactMap { offset -> DailyUsageBucket? in
                guard let day = calendar.date(byAdding: .day, value: -offset, to: now) else { return nil }
                return DailyUsageBucket(
                    startDate: format.string(from: day), tokens: Int64(offset % 9 + 1) * 160_000 * scale)
            }
            let summary = AccountTokenUsageSummary(
                lifetimeTokens: buckets.reduce(0) { $0 + $1.tokens },
                currentStreakDays: 2, peakDailyTokens: buckets.map(\.tokens).max())
            model.localTokenUsage[provider] = LocalTokenUsageResult(
                activity: TokenActivity(dailyUsageBuckets: buckets, summary: summary), isPartial: false)
        }
        return model
    }

    func refreshLocalTokenUsage(for provider: QuotaProvider) async {
        guard !previewMode else { return }
        let generation = localTokenHistoryGeneration
        guard let result = try? await localTokenReader.read(provider), !Task.isCancelled else { return }
        let saved = await localTokenReader.hasSavedHistory()
        guard generation == localTokenHistoryGeneration, !Task.isCancelled else { return }
        if localTokenUsage[provider] != result { localTokenUsage[provider] = result }
        if hasLocalTokenHistory != saved { hasLocalTokenHistory = saved }
    }

    func refreshLocalTokenHistoryAvailability() async {
        guard !previewMode else { return }
        let generation = localTokenHistoryGeneration
        let saved = await localTokenReader.hasSavedHistory()
        guard generation == localTokenHistoryGeneration else { return }
        if hasLocalTokenHistory != saved { hasLocalTokenHistory = saved }
    }

    func clearLocalTokenHistory() async {
        guard !previewMode else {
            hasLocalTokenHistory = false
            localTokenHistoryError = nil
            return
        }
        do {
            try await localTokenReader.clearHistory()
            localTokenHistoryGeneration &+= 1
            localTokenUsage.removeAll()
            localTokenHistoryError = nil
            hasLocalTokenHistory = false
            let visible = Set(registry.visibleProviders)
            for provider in [QuotaProvider.antigravity, .claudeCode] where visible.contains(provider) {
                await refreshLocalTokenUsage(for: provider)
            }
        } catch {
            localTokenHistoryError = L10n.text(
                "usage.history_clear_failed", fallback: "Local token history could not be cleared.")
        }
    }

    func start() {
        guard !started else { return }
        started = true
        updateProviderLifecycles()
        if !previewMode || CommandLine.arguments.contains("--qa-shortcut") {
            shortcut.configure(
                enabled: defaults.bool(forKey: DefaultsKey.globalShortcut)
                    || CommandLine.arguments.contains("--qa-shortcut"))
        }
        observeProviders()
        if !previewMode { widget.recoverAfterUpgradeIfNeeded() }
        if !previewMode { Task { await notifications.refreshAuthorization() } }
    }

    func stop() {
        started = false
        localTokenSyncTask?.cancel()
        localTokenSyncTask = nil
        localTokenSyncProviders = []
        automaticClaudeTask?.cancel()
        automaticClaudeTask = nil
        automaticClaudeKey = ""
        shortcut.configure(enabled: false)
        widget.stop()
        registry.stop()
        activeProviders.removeAll()
    }

    func preferencesDidChange() {
        registry.invalidatePreferences()
        if started { updateProviderLifecycles() }
        configureAutomaticClaude()
        if !previewMode || CommandLine.arguments.contains("--qa-shortcut") {
            shortcut.configure(
                enabled: defaults.bool(forKey: DefaultsKey.globalShortcut)
                    || CommandLine.arguments.contains("--qa-shortcut"))
        }
        if !started { process(registry.snapshots(at: Date()), display: registry.displaySnapshots(at: Date())) }
    }

    func setNotificationsEnabled(_ enabled: Bool) async {
        let allowed = enabled ? await notifications.requestPermission() : false
        defaults.set(allowed, forKey: DefaultsKey.quotaNotifications)
        policy.reset()
        preferencesDidChange()
    }

    func resetNotificationBaseline() {
        policy.reset()
        preferencesDidChange()
    }

    func refreshHistory() {
        if previewMode {
            if let previewHistory {
                history = previewHistory
                return
            }
            let now = Date()
            history = (0..<24).map { offset in
                QuotaHistoryPoint(
                    provider: .codex, providerName: "Codex", groupID: "default", groupName: "",
                    window: .fiveHour, timestamp: now.addingTimeInterval(Double(offset - 23) * 900),
                    remainingPercent: max(0, 95 - offset * 3), resetsAt: now.addingTimeInterval(3_600))
            }
            return
        }
        let previous = historyTask
        historyTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                self.history = try await self.ledger.load()
                self.historyError = nil
            } catch {
                self.historyError = L10n.text("history.read_failed", fallback: "Local history could not be read.")
            }
        }
    }

    func releaseHistory() {
        guard !previewMode else { return }
        let previous = historyTask
        historyTask = Task { [weak self] in
            await previous?.value
            guard let self, !self.historyWindow.isOpen else { return }
            self.history = []
        }
    }

    func clearHistory() {
        if previewMode {
            history = []
            return
        }
        let previous = historyTask
        historyTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                try await self.ledger.clear()
                self.history = []
                self.historyError = nil
            } catch {
                self.historyError = L10n.text("history.clear_failed", fallback: "Local history could not be cleared.")
            }
        }
    }

    private func observeProviders() {
        guard started else { return }
        let snapshots = withObservationTracking {
            _ = claudeCode.automaticRefreshAllowed
            return (registry.snapshots(at: Date()), registry.displaySnapshots(at: Date()))
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeProviders() }
        }
        process(snapshots.0, display: snapshots.1)
        updateProviderLifecycles()
        configureAutomaticClaude()
    }

    private func process(_ snapshots: [ProviderQuotaSnapshot], display: [ProviderQuotaSnapshot]) {
        if !previewMode && defaults.bool(forKey: DefaultsKey.quotaNotifications) {
            policy.threshold =
                defaults.object(forKey: DefaultsKey.lowQuotaThreshold) == nil
                ? 20 : defaults.integer(forKey: DefaultsKey.lowQuotaThreshold)
            let resetEnabled =
                defaults.object(forKey: DefaultsKey.resetNotifications) == nil
                || defaults.bool(forKey: DefaultsKey.resetNotifications)
            let events = policy.evaluate(snapshots, at: Date()).filter { resetEnabled || $0.kind != .reset }
            if !events.isEmpty {
                Task {
                    await notifications.deliver(events, sound: defaults.bool(forKey: DefaultsKey.notificationSound))
                }
            }
        }
        if !previewMode && defaults.bool(forKey: DefaultsKey.quotaHistory) {
            let previous = historyTask
            historyTask = Task { [weak self] in
                await previous?.value
                guard let self else { return }
                do {
                    try await self.ledger.record(snapshots)
                    if self.historyWindow.isOpen { self.history = try await self.ledger.load() }
                    if self.historyError != nil { self.historyError = nil }
                } catch {
                    self.historyError = L10n.text("history.write_failed", fallback: "Local history could not be saved.")
                }
            }
        }
        if !previewMode || CommandLine.arguments.contains("--qa-widget") {
            let saved =
                defaults.string(forKey: DefaultsKey.menuBarProvider).flatMap(QuotaProvider.init(rawValue:)) ?? .codex
            widget.update(
                snapshots: display, preferred: registry.resolve(saved),
                groupID: defaults.string(forKey: DefaultsKey.menuBarAntigravityGroup),
                enabled: defaults.bool(forKey: DefaultsKey.quotaWidgets)
                    || CommandLine.arguments.contains("--qa-widget"))
        }
    }

    private func updateProviderLifecycles() {
        let visible = Set(registry.visibleProviders)
        for plugin in registry.plugins {
            let id = plugin.descriptor.id
            if visible.contains(id), !activeProviders.contains(id) {
                plugin.start()
            } else if !visible.contains(id), activeProviders.contains(id) {
                plugin.stop()
            }
        }
        activeProviders = visible
        configureLocalTokenSync()
    }

    private func configureLocalTokenSync() {
        guard !previewMode, started else { return }
        let visible = Set(registry.visibleProviders)
        let targets = [QuotaProvider.antigravity, .claudeCode].filter { visible.contains($0) }
        guard targets != localTokenSyncProviders else { return }
        localTokenSyncProviders = targets
        localTokenSyncTask?.cancel()
        localTokenSyncTask = nil
        guard !targets.isEmpty else { return }
        // Archives usage before a conversation can be deleted. The panel reads
        // the logs itself while it is open, so this can run rarely and yield.
        localTokenSyncTask = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                for provider in targets {
                    guard let self, self.started, !Task.isCancelled else { return }
                    await self.refreshLocalTokenUsage(for: provider)
                }
                let seconds = ProcessInfo.processInfo.isLowPowerModeEnabled ? 3_600 : 900
                do { try await Task.sleep(for: .seconds(seconds), tolerance: .seconds(120)) } catch { return }
            }
        }
    }

    private func configureAutomaticClaude() {
        guard !previewMode, started else { return }
        let configured = defaults.integer(forKey: DefaultsKey.claudeAutoRefresh)
        let seconds = [900, 1_800, 3_600].contains(configured) ? configured : 0
        let key = "\(seconds):\(claudeCode.automaticRefreshAllowed)"
        guard key != automaticClaudeKey else { return }
        automaticClaudeKey = key
        automaticClaudeTask?.cancel()
        automaticClaudeTask = nil
        claudeCode.cancelAutomaticRefresh()
        guard seconds > 0, claudeCode.automaticRefreshAllowed else { return }
        automaticClaudeTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(seconds), tolerance: .seconds(60)) } catch { return }
                guard let self, self.started else { return }
                await self.claudeCode.automaticRefresh()
            }
        }
    }
}
