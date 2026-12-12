import Foundation
import OSLog
import Observation

@MainActor
@Observable
final class AntigravityUsageStore: QuotaProviderStore {
    static let shared = AntigravityUsageStore()

    typealias Phase = ProviderPhase
    typealias ModelAccess = (thirdParty: AntigravityModelAvailability, argon: AntigravityModelAvailability)

    private(set) var snapshot: AntigravityQuotaSnapshot?
    private(set) var phase: Phase = .idle
    private(set) var isEnabled = false
    private(set) var isInstalled: Bool
    private(set) var isManualRefreshOnly: Bool

    @ObservationIgnored private let fetchSnapshot: @Sendable () async throws -> AntigravityQuotaSnapshot
    @ObservationIgnored private let fetchCLIModelAccess: @Sendable () async throws -> ModelAccess
    @ObservationIgnored private let fetchCLISubscriptionPlan: @Sendable () async throws -> SubscriptionPlan?
    @ObservationIgnored private let cliModelRefreshInterval: TimeInterval
    @ObservationIgnored private let cliPlanRefreshInterval: TimeInterval
    @ObservationIgnored private let cliExecutableIdentity: @Sendable () -> AntigravityCLI.ExecutableIdentity?
    @ObservationIgnored private let metadataNow: @Sendable () -> Date
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private lazy var refreshScheduler = QuotaRefreshScheduler(
        interval: { [defaults] in RefreshInterval.antigravitySeconds(in: defaults) },
        tick: { [weak self] in Task { await self?.refresh() } }
    )
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var quotaRefresh: (task: Task<Void, Never>, isManual: Bool)?
    private(set) var awaitingCLISignIn = false
    @ObservationIgnored private var cliScope: CLIQuotaScope?
    @ObservationIgnored private var cliQuota: AntigravityQuotaSnapshot?
    @ObservationIgnored private var cliModelAccess = MetadataCache<ModelAccess>()
    @ObservationIgnored private var cliSubscription = MetadataCache<SubscriptionPlan>()
    @ObservationIgnored private var cliMetadataTask: (task: Task<Void, Never>, isManual: Bool)?
    @ObservationIgnored private let previewMode: Bool
    @ObservationIgnored private let detectInstallation: @Sendable () -> Bool
    @ObservationIgnored private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.willhsu.QuotAI",
        category: "AntigravitySync"
    )

    init(
        previewMode: Bool = false,
        previewSnapshot: AntigravityQuotaSnapshot? = nil,
        previewFailure: AntigravityQuotaClientError? = nil,
        defaults: UserDefaults = .standard,
        fetchSnapshot: @escaping @Sendable () async throws -> AntigravityQuotaSnapshot = {
            try await AntigravityQuotaClient.shared.fetch()
        },
        fetchCLIModelAccess: @escaping @Sendable () async throws -> ModelAccess = {
            try await AntigravityCLI.fetchModelAccess()
        },
        fetchCLISubscriptionPlan: @escaping @Sendable () async throws -> SubscriptionPlan? = {
            try await AntigravityCLI.fetchSubscriptionPlan()
        },
        cliModelRefreshInterval: TimeInterval = 3_600,
        cliPlanRefreshInterval: TimeInterval = 3_600,
        cliExecutableIdentity: @escaping @Sendable () -> AntigravityCLI.ExecutableIdentity? = {
            AntigravityCLI.executableIdentity()
        },
        metadataNow: @escaping @Sendable () -> Date = { Date() },
        installationDetector: @escaping @Sendable () -> Bool = {
            ProviderInstallationDetector.antigravity(cache: .shared)
        }
    ) {
        self.previewMode = previewMode
        self.defaults = defaults
        self.fetchSnapshot = fetchSnapshot
        self.fetchCLIModelAccess = fetchCLIModelAccess
        self.fetchCLISubscriptionPlan = fetchCLISubscriptionPlan
        self.cliModelRefreshInterval = cliModelRefreshInterval
        self.cliPlanRefreshInterval = cliPlanRefreshInterval
        self.cliExecutableIdentity = cliExecutableIdentity
        self.metadataNow = metadataNow
        self.detectInstallation = installationDetector
        self.isInstalled = previewMode || installationDetector()
        self.isManualRefreshOnly = defaults.bool(forKey: DefaultsKey.antigravityManualRefreshOnly)
        if previewMode {
            snapshot = previewFailure == nil ? previewSnapshot ?? .preview : nil
            phase = previewFailure.map { .failed($0.localizedDescription) } ?? .ready
            if case .cliAuthenticationRequired? = previewFailure { awaitingCLISignIn = true }
            isEnabled = true
        }
    }

    var isLoading: Bool { phase == .loading }
    var isAvailable: Bool { snapshot != nil }
    var expiryReferenceDate: Date? { previewMode ? nil : Date() }

    /// Manual and periodic refreshes use the same live quota source.
    func userRefresh() async {
        await refresh(manual: true)
    }

    func fullRefresh() async {
        await refresh(manual: true, forceMetadata: true)
    }

    func reloadInstallation() {
        guard !previewMode else { return }
        let detected = detectInstallation()
        guard detected != isInstalled else { return }
        cancelQuotaRefresh()
        resetCLIMetadata()
        isInstalled = detected
        snapshot = nil
        phase = .idle
    }

    var statusMessage: String {
        statusMessage(at: Date())
    }

    func statusMessage(at now: Date) -> String {
        if previewMode {
            if case .failed(let message) = phase { return message }
            return L10n.text("date.updated_just_now", fallback: "Updated just now")
        }
        switch phase {
        case .idle:
            if awaitingCLISignIn { return AntigravityQuotaClientError.cliAuthenticationRequired.localizedDescription }
            if isManualRefreshOnly {
                return L10n.text("status.antigravity.manual_waiting", fallback: "Waiting for manual refresh")
            }
            return L10n.text("status.waiting", fallback: "Waiting to refresh")
        case .loading:
            return L10n.text("status.refreshing", fallback: "Refreshing")
        case .ready:
            guard let snapshot else { return L10n.text("status.waiting", fallback: "Waiting to refresh") }
            let updated = DisplayDateFormatter.updatedText(for: snapshot.fetchedAt, now: now)
            return L10n.format("status.antigravity.cli", fallback: "CLI · %@", updated)
        case .failed(let message):
            return message
        }
    }

    func start() {
        guard !previewMode else { return }
        reloadInstallation()
        isManualRefreshOnly = defaults.bool(forKey: DefaultsKey.antigravityManualRefreshOnly)
        isEnabled = true
        guard automaticRefreshAllowed, !refreshScheduler.isRunning else { return }
        logger.info("Starting Antigravity quota refresh loop")
        Task { [weak self] in await self?.refresh() }
        refreshScheduler.start()
    }

    func rescheduleRefresh() {
        guard !previewMode else { return }
        isManualRefreshOnly = defaults.bool(forKey: DefaultsKey.antigravityManualRefreshOnly)
        guard isEnabled else { return }
        if isManualRefreshOnly {
            refreshScheduler.stop()
            if let quotaRefresh, !quotaRefresh.isManual {
                cancelQuotaRefresh()
                phase = snapshot == nil ? .idle : .ready
            }
            if let cliMetadataTask, !cliMetadataTask.isManual {
                cliMetadataTask.task.cancel()
                self.cliMetadataTask = nil
            }
        } else if automaticRefreshAllowed {
            refreshScheduler.reschedule()
            refreshScheduler.start()
        }
    }

    func stop() {
        guard !previewMode else { return }
        cancelQuotaRefresh()
        isEnabled = false
        refreshScheduler.stop()
        resetCLIMetadata()
        snapshot = nil
        phase = .idle
        logger.info("Stopped Antigravity quota refresh loop")
    }

    func refresh() async {
        await refresh(manual: false)
    }

    private var automaticRefreshAllowed: Bool {
        !awaitingCLISignIn && !defaults.bool(forKey: DefaultsKey.antigravityManualRefreshOnly)
    }

    private func refresh(manual: Bool, forceMetadata: Bool = false) async {
        guard !previewMode, !Task.isCancelled, manual || automaticRefreshAllowed else { return }
        reloadInstallation()
        guard isEnabled, isInstalled, quotaRefresh == nil else { return }
        let previousPhase = phase
        phase = .loading
        let expectedGeneration = generation
        let task = Task {
            await loadQuota(manual: manual, forceMetadata: forceMetadata, expectedGeneration: expectedGeneration)
            guard generation == expectedGeneration else { return }
            quotaRefresh = nil
            if phase == .loading { phase = previousPhase }
        }
        quotaRefresh = (task, manual)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func loadQuota(manual: Bool, forceMetadata: Bool, expectedGeneration: UInt64) async {
        guard !Task.isCancelled, manual || automaticRefreshAllowed else { return }
        logger.info("Refreshing Antigravity quota snapshot")
        let startingExecutable = cliExecutableIdentity()
        let result: Result<AntigravityQuotaSnapshot, any Error>
        do {
            result = .success(try await fetchSnapshot())
        } catch is CancellationError {
            return
        } catch {
            result = .failure(error)
        }
        guard !Task.isCancelled, manual || automaticRefreshAllowed else { return }
        reloadInstallation()
        guard isEnabled, isInstalled, generation == expectedGeneration else { return }
        switch result {
        case .success(let refreshedSnapshot):
            if awaitingCLISignIn {
                awaitingCLISignIn = false
                if automaticRefreshAllowed { refreshScheduler.start() }
            }
            let executable = cliExecutableIdentity()
            if executable == startingExecutable {
                let scope = CLIQuotaScope(executable: executable, quota: refreshedSnapshot)
                if scope != cliScope { resetCLIMetadata() }
                cliScope = scope
                cliQuota = refreshedSnapshot
                publishCLIQuota(at: metadataNow())
                scheduleCLIMetadata(manual: manual, force: forceMetadata, scope: scope)
            } else {
                // The CLI changed mid-query; metadata from either binary cannot be trusted for this reply.
                resetCLIMetadata()
                snapshot = refreshedSnapshot
            }
            phase = .ready
        case .failure(let error):
            if case .cliAuthenticationRequired? = error as? AntigravityQuotaClientError {
                awaitingCLISignIn = true
                refreshScheduler.stop()
            }
            resetCLIMetadata()
            // Antigravity quota is deliberately not cached or retained on a
            // failed refresh. Unavailable must never look like a zero balance.
            snapshot = nil
            phase = .failed(error.localizedDescription)
            logger.error(
                "Antigravity quota refresh failed: \(String(describing: type(of: error)), privacy: .public)"
            )
        }
    }

    private func cancelQuotaRefresh() {
        generation &+= 1
        quotaRefresh?.task.cancel()
        quotaRefresh = nil
    }

    private func publishCLIQuota(at now: Date) {
        guard let quota = cliQuota else { return }
        let access = cliModelAccess.freshValue(at: now)
        snapshot = quota.withMetadata(
            plan: quota.subscriptionPlan ?? cliSubscription.freshValue(at: now),
            thirdParty: quota.thirdPartyAvailability == .unknown
                ? access?.thirdParty ?? .unknown : quota.thirdPartyAvailability,
            argon: quota.argonAvailability == .unknown ? access?.argon ?? .unknown : quota.argonAvailability)
        // The CLI quota reply has no account identifier. Model metadata comes
        // from a separate command and must not rewrite a saved pool choice.
    }

    private func scheduleCLIMetadata(manual: Bool, force: Bool, scope: CLIQuotaScope) {
        if force {
            cliMetadataTask?.task.cancel()
            cliMetadataTask = nil
        }
        guard cliMetadataTask == nil, let quota = cliQuota else { return }
        let now = metadataNow()
        let needsModels =
            (quota.thirdPartyAvailability == .unknown || quota.argonAvailability == .unknown)
            && (force || now >= cliModelAccess.nextQuery)
        let needsPlan = quota.subscriptionPlan == nil && (force || now >= cliSubscription.nextQuery)
        guard needsModels || needsPlan else { return }
        let fetchModels = fetchCLIModelAccess
        let fetchPlan = fetchCLISubscriptionPlan
        let task = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.cliMetadataTask = nil } }
            guard !Task.isCancelled, manual || self.automaticRefreshAllowed else { return }
            await withTaskGroup(of: MetadataResult.self) { group in
                if needsModels {
                    group.addTask {
                        do { return .models(try await fetchModels()) } catch { return .modelsFailed }
                    }
                }
                if needsPlan {
                    group.addTask {
                        do { return .plan(try await fetchPlan()) } catch { return .planFailed }
                    }
                }
                for await result in group {
                    guard !Task.isCancelled, self.cliScope == scope, manual || self.automaticRefreshAllowed else {
                        continue
                    }
                    if self.cliExecutableIdentity() != scope.executable {
                        self.snapshot = self.cliQuota
                        self.resetCLIMetadata()
                        continue
                    }
                    self.applyCLIMetadata(result, at: self.metadataNow())
                }
            }
        }
        cliMetadataTask = (task, manual)
    }

    private func applyCLIMetadata(_ result: MetadataResult, at now: Date) {
        switch result {
        case .models(let access): cliModelAccess.update(access, until: now.addingTimeInterval(cliModelRefreshInterval))
        case .plan(let plan): cliSubscription.update(plan, until: now.addingTimeInterval(cliPlanRefreshInterval))
        case .modelsFailed: cliModelAccess.nextQuery = now.addingTimeInterval(min(900, cliModelRefreshInterval))
        case .planFailed: cliSubscription.nextQuery = now.addingTimeInterval(min(900, cliPlanRefreshInterval))
        }
        publishCLIQuota(at: now)
    }

    private func resetCLIMetadata() {
        cliMetadataTask?.task.cancel()
        cliMetadataTask = nil
        cliScope = nil
        cliQuota = nil
        cliModelAccess = .init()
        cliSubscription = .init()
    }

    private struct CLIQuotaScope: Equatable {
        let executable: AntigravityCLI.ExecutableIdentity?
        let weeklyResets: [String: Date?]
        let reportedPlan: SubscriptionPlan?

        init(executable: AntigravityCLI.ExecutableIdentity?, quota: AntigravityQuotaSnapshot) {
            self.executable = executable
            weeklyResets = Dictionary(
                quota.groups.map { ($0.id, $0.sevenDay?.resetsAt) }, uniquingKeysWith: { _, latest in latest })
            reportedPlan = quota.subscriptionPlan
        }
    }

    private struct MetadataCache<Value> {
        var nextQuery = Date.distantPast
        private var value: Value?
        private var validUntil = Date.distantPast

        func freshValue(at now: Date) -> Value? { now < validUntil ? value : nil }

        mutating func update(_ value: Value?, until deadline: Date) {
            self.value = value
            validUntil = deadline
            nextQuery = deadline
        }
    }

    private enum MetadataResult: Sendable {
        case models(ModelAccess)
        case plan(SubscriptionPlan?)
        case modelsFailed
        case planFailed
    }
}
