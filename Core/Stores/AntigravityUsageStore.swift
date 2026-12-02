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
    @ObservationIgnored private var cliScope: CLIQuotaScope?
    @ObservationIgnored private var cliQuota: AntigravityQuotaSnapshot?
    @ObservationIgnored private var cliModelAccess = MetadataCache<ModelAccess>()
    @ObservationIgnored private var cliSubscription = MetadataCache<SubscriptionPlan>()
    @ObservationIgnored private var cliMetadataTask: Task<Void, Never>?
    @ObservationIgnored private let previewMode: Bool
    @ObservationIgnored private let detectInstallation: @Sendable () -> Bool
    @ObservationIgnored private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.willhsu.QuotAI",
        category: "AntigravitySync"
    )

    init(
        previewMode: Bool = false,
        previewSnapshot: AntigravityQuotaSnapshot? = nil,
        previewFailure: String? = nil,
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
        if previewMode {
            snapshot = previewFailure == nil ? previewSnapshot ?? .preview : nil
            phase = previewFailure.map(Phase.failed) ?? .ready
            snapshot?.reconcileUnavailableSelections(in: defaults)
            isEnabled = true
        }
    }

    var isLoading: Bool { phase == .loading }
    var isAvailable: Bool { snapshot != nil }
    var expiryReferenceDate: Date? { previewMode ? nil : Date() }

    /// Manual and periodic refreshes use the same live quota source.
    func userRefresh() async {
        reloadInstallation()
        guard isInstalled else { return }
        await refresh(forceMetadataRefresh: true)
    }

    func reloadInstallation() {
        guard !previewMode else { return }
        let detected = detectInstallation()
        guard detected != isInstalled else { return }
        generation &+= 1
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
            return L10n.text("status.waiting", fallback: "Waiting to refresh")
        case .loading:
            return L10n.text("status.refreshing", fallback: "Refreshing")
        case .ready:
            guard let snapshot else { return L10n.text("status.waiting", fallback: "Waiting to refresh") }
            let updated = DisplayDateFormatter.updatedText(for: snapshot.fetchedAt, now: now)
            return snapshot.source == .cli
                ? L10n.format("status.antigravity.cli", fallback: "CLI · %@", updated) : updated
        case .failed(let message):
            return message
        }
    }

    func start() {
        guard !previewMode else { return }
        reloadInstallation()
        isEnabled = true
        guard !refreshScheduler.isRunning else { return }
        logger.info("Starting Antigravity quota refresh loop")
        Task { [weak self] in await self?.refresh() }
        refreshScheduler.start()
    }

    func rescheduleRefresh() {
        guard !previewMode, isEnabled else { return }
        refreshScheduler.reschedule()
    }

    func stop() {
        guard !previewMode else { return }
        generation &+= 1
        isEnabled = false
        refreshScheduler.stop()
        resetCLIMetadata()
        snapshot = nil
        phase = .idle
        logger.info("Stopped Antigravity quota refresh loop")
    }

    func refresh() async {
        await refresh(forceMetadataRefresh: false)
    }

    private func refresh(forceMetadataRefresh: Bool) async {
        guard !previewMode else { return }
        reloadInstallation()
        guard isEnabled, isInstalled, !isLoading else { return }
        logger.info("Refreshing Antigravity quota snapshot")
        phase = .loading
        let expectedGeneration = generation
        let startingExecutable = cliExecutableIdentity()
        do {
            let refreshedSnapshot = try await fetchSnapshot()
            reloadInstallation()
            guard isEnabled, isInstalled, generation == expectedGeneration else { return }
            if refreshedSnapshot.source == .cli {
                let executable = cliExecutableIdentity()
                if executable == startingExecutable {
                    let scope = CLIQuotaScope(executable: executable, quota: refreshedSnapshot)
                    if scope != cliScope { resetCLIMetadata() }
                    cliScope = scope
                    cliQuota = refreshedSnapshot
                    publishCLIQuota(at: metadataNow())
                    scheduleCLIMetadata(force: forceMetadataRefresh, scope: scope)
                } else {
                    resetCLIMetadata()
                    snapshot = refreshedSnapshot
                }
            } else {
                resetCLIMetadata()
                snapshot = refreshedSnapshot
                refreshedSnapshot.reconcileUnavailableSelections(in: defaults)
            }
            phase = .ready
        } catch {
            reloadInstallation()
            guard isEnabled, isInstalled, generation == expectedGeneration else { return }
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

    private func scheduleCLIMetadata(force: Bool, scope: CLIQuotaScope) {
        guard cliMetadataTask == nil, let quota = cliQuota else { return }
        let now = metadataNow()
        let needsModels =
            (quota.thirdPartyAvailability == .unknown || quota.argonAvailability == .unknown)
            && (force || now >= cliModelAccess.nextQuery)
        let needsPlan = quota.subscriptionPlan == nil && (force || now >= cliSubscription.nextQuery)
        guard needsModels || needsPlan else { return }
        let fetchModels = fetchCLIModelAccess
        let fetchPlan = fetchCLISubscriptionPlan
        cliMetadataTask = Task { [weak self] in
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
                    guard !Task.isCancelled, let self, self.cliScope == scope else { continue }
                    if self.cliExecutableIdentity() != scope.executable {
                        self.snapshot = self.cliQuota
                        self.resetCLIMetadata()
                        continue
                    }
                    self.applyCLIMetadata(result, at: self.metadataNow())
                }
            }
            guard !Task.isCancelled else { return }
            self?.cliMetadataTask = nil
        }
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
        cliMetadataTask?.cancel()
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
