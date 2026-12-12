import Foundation
import Observation

@MainActor @Observable
final class ClaudeCodeUsageStore: QuotaProviderStore {
    static let shared = ClaudeCodeUsageStore()
    typealias Phase = ProviderPhase
    private(set) var snapshot: ClaudeCodeQuotaSnapshot?
    private(set) var phase: Phase = .idle
    private(set) var isInstalled = false
    private(set) var isEnabled = false
    private(set) var executable: URL?
    private(set) var migrationWarning = ""
    private(set) var isCached = false
    private(set) var cacheWriteFailed = false
    private(set) var awaitingCLISignIn = false
    private(set) var subscriptionPlan: ClaudeCodeSubscriptionPlan?
    private(set) var isSubscriptionCached = false
    /// Advances when a shown window reaches its reset or staleness deadline,
    /// so observers re-render although no other state changed.
    private(set) var displayRevision = 0
    @ObservationIgnored private let previewMode: Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let cacheURL: URL
    @ObservationIgnored private let subscriptionCacheURL: URL
    @ObservationIgnored private let query: @Sendable () async throws -> ClaudeCodeQuotaSnapshot
    @ObservationIgnored private let subscriptionQuery: @Sendable () async throws -> ClaudeCodeSubscriptionPlan?
    @ObservationIgnored private let locateExecutable: @Sendable () -> URL?
    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var queryTask: Task<ClaudeCodeQuotaSnapshot, Error>?
    @ObservationIgnored private var automaticQuery = false
    @ObservationIgnored private var requestID = UUID()
    @ObservationIgnored private var displayDeadlineTask: Task<Void, Never>?
    @ObservationIgnored private var subscriptionTask: Task<ClaudeCodeSubscriptionPlan?, Error>?
    @ObservationIgnored private var subscriptionRequestID = UUID()

    init(
        previewMode: Bool = false, previewScenario: String? = nil, defaults: UserDefaults = .standard,
        cacheURL: URL = ClaudeUsageQueryCache.url, migrateBridge: Bool = true,
        subscriptionCacheURL: URL = ClaudeCodeSubscriptionCache.url,
        locateExecutable: @escaping @Sendable () -> URL? = { ClaudeUsageBinaryLocator.locate() },
        subscriptionQuery: @escaping @Sendable () async throws -> ClaudeCodeSubscriptionPlan? = {
            try await ClaudeUsageQueryClient.fetchSubscription()
        },
        query: @escaping @Sendable () async throws -> ClaudeCodeQuotaSnapshot = {
            try await ClaudeUsageQueryClient.fetch()
        }
    ) {
        self.previewMode = previewMode
        self.defaults = defaults
        self.cacheURL = cacheURL
        self.query = query
        self.subscriptionCacheURL = subscriptionCacheURL
        self.subscriptionQuery = subscriptionQuery
        self.locateExecutable = locateExecutable
        if previewMode {
            configurePreview(previewScenario ?? "recent")
            return
        }
        if defaults.object(forKey: DefaultsKey.claudeCodeUsageQuery) == nil {
            defaults.set(
                defaults.bool(forKey: DefaultsKey.legacyClaudeStatusLineBridge),
                forKey: DefaultsKey.claudeCodeUsageQuery)
        }
        // Only the bridge we own is retired. A conflicting user command is
        // preserved; recording stops before restoration is attempted.
        if migrateBridge, let state = try? ClaudeCodeStatusLineConfiguration.readState(), state.enabled {
            do { try ClaudeCodeStatusLineConfiguration.disable() } catch {
                migrationWarning = error.localizedDescription
            }
        }
        defaults.set(false, forKey: DefaultsKey.legacyClaudeStatusLineBridge)
        reloadInstallation()
    }

    var isConnected: Bool { isEnabled && isInstalled }
    var automaticRefreshAllowed: Bool { isConnected && !awaitingCLISignIn }
    var isLoading: Bool { phase == .loading }
    var hasQueryCache: Bool {
        previewMode
            ? snapshot != nil
            : FileManager.default.fileExists(atPath: cacheURL.path)
                || FileManager.default.fileExists(atPath: subscriptionCacheURL.path)
    }
    var subscriptionStatusMessage: String {
        isSubscriptionCached
            ? L10n.text("claude.subscription.cached", fallback: "Cached Claude subscription · refresh to update")
            : L10n.text("claude.subscription.reported", fallback: "Subscription reported by Claude CLI")
    }
    var expiryReferenceDate: Date? { Date() }
    var configurationStatusMessage: String {
        if !isInstalled { return ClaudeUsageQueryError.cliMissing.localizedDescription }
        if awaitingCLISignIn { return ClaudeUsageQueryError.loginRequired.localizedDescription }
        return L10n.text("claude.query.cli_ready", fallback: "Claude CLI detected; login is checked when you refresh.")
    }
    func isHistorical(at now: Date) -> Bool {
        if case .failed = phase { return true }
        return awaitingCLISignIn || isCached || snapshot?.isHistorical(at: now) == true
    }
    func statusMessage(at now: Date) -> String {
        switch phase {
        case .loading: return L10n.text("claude.query.loading", fallback: "Querying Claude usage…")
        case .failed(let message): return message
        case .idle, .ready: break
        }
        if awaitingCLISignIn { return ClaudeUsageQueryError.loginRequired.localizedDescription }
        if cacheWriteFailed { return L10n.cacheWriteWarning }
        guard let snapshot else {
            return L10n.text("claude.query.waiting", fallback: "Click Refresh to query Claude usage")
        }
        if snapshot.orderedReports.isEmpty {
            return L10n.text(
                "claude.query.no_active_quota", fallback: "Claude returned no active quota with a reset time")
        }
        if snapshot.displayableQuotas(at: now).isEmpty {
            return L10n.text("claude.query.reset_passed", fallback: "Reset time passed · refresh usage")
        }
        return isHistorical(at: now)
            ? L10n.text("claude.query.historical", fallback: "Previous query · refresh to update")
            : L10n.text("claude.query.completed", fallback: "Claude usage updated")
    }
    func reloadInstallation() {
        guard !previewMode else { return }
        // Assign only changes: each assignment invalidates observers.
        let located = locateExecutable()
        if executable != located { executable = located }
        if isInstalled != (located != nil) { isInstalled = located != nil }
        let enabled = defaults.bool(forKey: DefaultsKey.claudeCodeUsageQuery)
        if isEnabled != enabled { isEnabled = enabled }
    }
    func start() {
        guard !previewMode, !didStart else { return }
        didStart = true
        reloadInstallation()
        do {
            snapshot = try ClaudeUsageQueryCache.read(from: cacheURL)
            isCached = snapshot != nil
            phase = snapshot == nil ? .idle : .ready
        } catch {
            phase = .failed(
                L10n.text(
                    "claude.query.cache_unreadable",
                    fallback: "Local query cache could not be read. Refresh to query again."))
        }
        if isEnabled {
            subscriptionPlan = try? ClaudeCodeSubscriptionCache.read(from: subscriptionCacheURL)
            isSubscriptionCached = subscriptionPlan != nil
            scheduleSubscriptionRefresh()
        }
        scheduleDisplayDeadline()
    }
    func stop() {
        cancelRefresh()
        didStart = false
        displayDeadlineTask?.cancel()
        displayDeadlineTask = nil
        snapshot = nil
        phase = .idle
        isCached = false
        cacheWriteFailed = false
        subscriptionPlan = nil
        isSubscriptionCached = false
    }
    func userRefresh() async {
        await refresh(manual: true)
    }
    func automaticRefresh() async {
        guard automaticRefreshAllowed else { return }
        await refresh(manual: false)
    }
    private func refresh(manual: Bool) async {
        guard !previewMode, !isLoading, !Task.isCancelled else { return }
        reloadInstallation()
        guard isEnabled else { return }
        guard executable != nil else {
            phase = .failed(ClaudeUsageQueryError.cliMissing.localizedDescription)
            return
        }
        let id = UUID()
        requestID = id
        automaticQuery = !manual
        phase = .loading
        do {
            // Join a startup check before yielding to another main-actor task.
            try await refreshSubscription()
            guard requestID == id, isEnabled else { return }
            try Task.checkCancellation()
            let task = Task { [query] in
                try Task.checkCancellation()
                return try await query()
            }
            queryTask = task
            let result = try await task.value
            guard requestID == id, isEnabled else { return }
            snapshot = result
            isCached = false
            if manual { awaitingCLISignIn = false }
            phase = .ready
            saveToCache(result)
        } catch {
            guard requestID == id, isEnabled else { return }
            if case ClaudeUsageQueryError.loginRequired = error {
                pauseForSignIn()
            } else if error is CancellationError {
                phase = snapshot == nil ? .idle : .ready
            } else {
                phase = .failed(error.localizedDescription)
            }
        }
        guard requestID == id else { return }
        queryTask = nil
        automaticQuery = false
        scheduleDisplayDeadline()
    }
    private func pauseForSignIn() {
        awaitingCLISignIn = true
        phase = .failed(ClaudeUsageQueryError.loginRequired.localizedDescription)
        subscriptionPlan = nil
        isSubscriptionCached = false
        try? ClaudeCodeSubscriptionCache.clear(at: subscriptionCacheURL)
    }
    private func saveToCache(_ result: ClaudeCodeQuotaSnapshot) {
        do {
            try ClaudeUsageQueryCache.write(result, to: cacheURL)
            cacheWriteFailed = false
        } catch {
            cacheWriteFailed = true
        }
    }
    func retryCacheWrite() async {
        guard !previewMode, cacheWriteFailed, !isLoading, let snapshot else { return }
        saveToCache(snapshot)
    }
    func cancelAutomaticRefresh() {
        if automaticQuery { cancelRefresh() }
    }
    func cancelRefresh() {
        cancelSubscriptionRefresh()
        guard isLoading else { return }
        requestID = UUID()
        queryTask?.cancel()
        queryTask = nil
        automaticQuery = false
        phase = snapshot == nil ? .idle : .ready
    }
    func enable() throws {
        guard !previewMode else { return }
        defaults.set(true, forKey: DefaultsKey.claudeCodeUsageQuery)
        reloadInstallation()
        if didStart { scheduleSubscriptionRefresh() } else { start() }
    }
    func disable() throws {
        guard !previewMode else { return }
        defaults.set(false, forKey: DefaultsKey.claudeCodeUsageQuery)
        stop()
        reloadInstallation()
    }
    func clearReports() throws {
        guard !previewMode else { return }
        cancelRefresh()
        try ClaudeUsageQueryCache.clear(at: cacheURL)
        try ClaudeCodeSubscriptionCache.clear(at: subscriptionCacheURL)
        snapshot = nil
        isCached = false
        cacheWriteFailed = false
        phase = .idle
        subscriptionPlan = nil
        isSubscriptionCached = false
        scheduleDisplayDeadline()
    }
    private func scheduleSubscriptionRefresh() {
        let generation = subscriptionRequestID
        Task { [weak self] in
            guard let self, self.subscriptionRequestID == generation else { return }
            try? await self.refreshSubscription()
        }
    }
    private func refreshSubscription() async throws {
        guard isConnected else { return }
        let id: UUID
        let task: Task<ClaudeCodeSubscriptionPlan?, Error>
        if let existing = subscriptionTask {
            id = subscriptionRequestID
            task = existing
        } else {
            id = UUID()
            subscriptionRequestID = id
            task = Task { [subscriptionQuery] in
                try Task.checkCancellation()
                return try await subscriptionQuery()
            }
            subscriptionTask = task
        }
        defer {
            if subscriptionRequestID == id {
                subscriptionTask = nil
                subscriptionRequestID = UUID()
            }
        }
        do {
            let plan = try await task.value
            guard subscriptionRequestID == id, isConnected else { return }
            subscriptionPlan = plan
            isSubscriptionCached = false
            // A missing, unknown or non-subscription login replaces the old
            // plan. Auth-command failures retain the explicitly cached name.
            try? ClaudeCodeSubscriptionCache.write(plan, to: subscriptionCacheURL)
        } catch ClaudeUsageQueryError.loginRequired {
            // Startup and a refresh can share this task. Every waiter must see
            // the denial, even if the first waiter already cleared the task.
            if subscriptionRequestID == id, isConnected, !isLoading { pauseForSignIn() }
            throw ClaudeUsageQueryError.loginRequired
        } catch {
            guard subscriptionRequestID == id, isConnected else { return }
            isSubscriptionCached = subscriptionPlan != nil
        }
    }
    private func cancelSubscriptionRefresh() {
        subscriptionRequestID = UUID()
        subscriptionTask?.cancel()
        subscriptionTask = nil
    }
    private func scheduleDisplayDeadline() {
        displayDeadlineTask?.cancel()
        displayDeadlineTask = nil
        guard let deadline = snapshot?.nextDisplayDeadline(after: Date()) else { return }
        let delay = deadline.timeIntervalSinceNow
        guard delay > 0 else { return }
        displayDeadlineTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.displayRevision &+= 1
            self.scheduleDisplayDeadline()
        }
    }
    private func configurePreview(_ scenario: String) {
        isInstalled = true
        isEnabled = true
        if scenario == "signin" {
            awaitingCLISignIn = true
            phase = .failed(ClaudeUsageQueryError.loginRequired.localizedDescription)
            return
        }
        cacheWriteFailed = scenario == "cache-failure"
        phase = .ready
        subscriptionPlan = .pro
        guard scenario != "waiting" else {
            phase = .idle
            return
        }
        let now = Date()
        let received = scenario == "stale" ? Date().addingTimeInterval(-1_801) : Date().addingTimeInterval(-60)
        if scenario == "inactive" {
            snapshot = ClaudeCodeQuotaSnapshot(
                fiveHour: nil, sevenDay: nil, sessionFingerprint: "usage-query", lastCallbackAt: received,
                source: .usageQuery)
            return
        }
        let five = ClaudeCodeQuotaReport(
            kind: .fiveHour, usedPercentage: 15,
            resetsAt: scenario == "expired" ? now.addingTimeInterval(-60) : now.addingTimeInterval(3_600),
            firstObservedAt: received)
        let seven = ClaudeCodeQuotaReport(
            kind: .sevenDay, usedPercentage: 9,
            resetsAt: scenario == "expired" ? now.addingTimeInterval(-60) : now.addingTimeInterval(3 * 86_400),
            firstObservedAt: received)
        snapshot = ClaudeCodeQuotaSnapshot(
            fiveHour: scenario == "weekly" ? nil : five, sevenDay: scenario == "single" ? nil : seven,
            sessionFingerprint: "usage-query", lastCallbackAt: received, source: .usageQuery)
        if scenario == "conflict" || scenario == "timeout" {
            phase = .failed(ClaudeUsageQueryError.timeout.localizedDescription)
        }
        if scenario == "unavailable" { phase = .failed(ClaudeUsageQueryError.noQuota.localizedDescription) }
    }
}
