import Foundation
import Testing

@testable import QuotAICore

private struct ProbeFailure: Error {}

/// Serves queued results to the store's injected fetch.
private actor Responses {
    private var queue: [Result<AntigravityQuotaSnapshot, any Error>]
    init(_ queue: [Result<AntigravityQuotaSnapshot, any Error>]) { self.queue = queue }
    func next() throws -> AntigravityQuotaSnapshot { try queue.removeFirst().get() }
}

@MainActor
@Suite("Antigravity usage store")
struct AntigravityUsageStoreTests {
    @Test("Starting refreshes once and publishes the snapshot")
    func startPublishesSnapshot() async throws {
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let store = AntigravityUsageStore(
            defaults: defaults.defaults,
            fetchSnapshot: { .preview },
            fetchArgonAvailability: { throw AntigravityQuotaClientError.cliUnavailable },
            fetchCLISubscriptionPlan: { nil },
            cliExecutableIdentity: { nil },
            installationDetector: { true }
        )
        store.start()
        defer { store.stop() }

        try await waitUntil("the first refresh finishes") { store.phase == .ready }
        #expect(store.isEnabled && store.isInstalled)
        #expect(store.snapshot == .preview)
    }

    @Test("Manual-only mode skips startup and timer refreshes while keeping explicit refresh available")
    func manualOnlyRefresh() async throws {
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        defaults.defaults.set(true, forKey: DefaultsKey.antigravityManualRefreshOnly)
        defaults.defaults.set(1_800.0, forKey: DefaultsKey.antigravityRefreshInterval)
        let calls = CallLog<Bool>()
        let store = AntigravityUsageStore(
            defaults: defaults.defaults,
            fetchSnapshot: {
                await calls.append(true)
                return .preview
            },
            fetchArgonAvailability: { throw AntigravityQuotaClientError.cliUnavailable },
            fetchCLISubscriptionPlan: { nil },
            cliExecutableIdentity: { nil },
            installationDetector: { true }
        )
        store.start()
        defer { store.stop() }

        await store.refresh()
        #expect(store.isEnabled && store.isManualRefreshOnly)
        #expect(store.phase == .idle && store.snapshot == nil)
        #expect(await calls.values.isEmpty)

        await store.userRefresh()
        await store.refresh()
        #expect(store.phase == .ready && store.snapshot == .preview)
        #expect(await calls.values.count == 1)

        defaults.defaults.set(false, forKey: DefaultsKey.antigravityManualRefreshOnly)
        store.rescheduleRefresh()
        #expect(!store.isManualRefreshOnly)
        #expect(RefreshInterval.antigravitySeconds(in: defaults.defaults) == 1_800)
        await store.refresh()
        #expect(await calls.values.count == 2)
    }

    @Test("Changing to manual-only cancels an automatic quota request and ignores its late response")
    func manualModeCancelsAutomaticQuotaRefresh() async throws {
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        defaults.defaults.set(true, forKey: DefaultsKey.antigravityManualRefreshOnly)
        let gate = Gate()
        let started = CallLog<Bool>()
        let cancelled = LockedValue(false)
        let late = AntigravityQuotaSnapshot(fetchedAt: .distantPast, groups: AntigravityQuotaSnapshot.preview.groups)
        let responses = Responses([.success(late), .success(.preview)])
        let store = AntigravityUsageStore(
            defaults: defaults.defaults,
            fetchSnapshot: {
                let result = try await responses.next()
                if result.fetchedAt == .distantPast {
                    await withTaskCancellationHandler {
                        await started.append(true)
                        await gate.wait()
                    } onCancel: {
                        cancelled.value = true
                    }
                }
                return result
            },
            fetchArgonAvailability: { throw AntigravityQuotaClientError.cliUnavailable },
            fetchCLISubscriptionPlan: { nil },
            cliExecutableIdentity: { nil },
            installationDetector: { true }
        )
        store.start()
        defer { store.stop() }
        defaults.defaults.set(false, forKey: DefaultsKey.antigravityManualRefreshOnly)
        store.rescheduleRefresh()
        let automatic = Task { await store.refresh() }
        try await waitUntil("the automatic query starts") { await started.values == [true] }

        defaults.defaults.set(true, forKey: DefaultsKey.antigravityManualRefreshOnly)
        store.rescheduleRefresh()
        #expect(cancelled.value)
        #expect(store.phase == .idle)
        await store.userRefresh()
        await gate.open()
        await automatic.value
        #expect(store.snapshot == .preview && store.phase == .ready)
    }

    @Test("CLI sign-in failure pauses automatic retries until a manual refresh succeeds")
    func loginFailurePausesAutomaticRefresh() async throws {
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let calls = CallLog<Bool>()
        let responses = Responses([
            .failure(AntigravityQuotaClientError.cliAuthenticationRequired),
            .failure(AntigravityQuotaClientError.cliTimedOut),
            .success(.preview),
            .success(.preview)
        ])
        let store = AntigravityUsageStore(
            defaults: defaults.defaults,
            fetchSnapshot: {
                await calls.append(true)
                return try await responses.next()
            },
            fetchArgonAvailability: { throw AntigravityQuotaClientError.cliUnavailable },
            fetchCLISubscriptionPlan: { nil },
            cliExecutableIdentity: { nil },
            installationDetector: { true }
        )
        store.start()
        defer { store.stop() }

        let signInMessage = AntigravityQuotaClientError.cliAuthenticationRequired.localizedDescription
        try await waitUntil("the sign-in requirement appears") { store.phase == .failed(signInMessage) }
        store.rescheduleRefresh()
        await store.refresh()
        #expect(store.snapshot == nil)
        #expect(await calls.values.count == 1)

        await store.userRefresh()
        await store.refresh()
        #expect(await calls.values.count == 2)

        await store.userRefresh()
        await store.refresh()
        #expect(store.phase == .ready && store.snapshot == .preview)
        #expect(await calls.values.count == 4)
    }

    @Test("A failed refresh clears the snapshot so unavailable never looks like zero")
    func failureClearsSnapshot() async throws {
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let responses = Responses([.success(.preview), .failure(AntigravityQuotaClientError.cliQueryFailed)])
        let store = AntigravityUsageStore(
            defaults: defaults.defaults,
            fetchSnapshot: { try await responses.next() },
            fetchArgonAvailability: { throw AntigravityQuotaClientError.cliUnavailable },
            fetchCLISubscriptionPlan: { nil },
            cliExecutableIdentity: { nil },
            installationDetector: { true }
        )
        store.start()
        defer { store.stop() }
        try await waitUntil("the first refresh finishes") { store.phase == .ready }

        await store.refresh()

        let message = try #require(AntigravityQuotaClientError.cliQueryFailed.errorDescription)
        #expect(store.snapshot == nil)
        #expect(store.phase == .failed(message))
    }

    @Test("Stopping during a refresh rejects its late result")
    func stopRejectsLateResult() async throws {
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let gate = Gate()
        let started = LockedValue(false)
        let finished = CallLog<Bool>()
        let store = AntigravityUsageStore(
            defaults: defaults.defaults,
            fetchSnapshot: {
                started.value = true
                await gate.wait()
                await finished.append(true)
                return .preview
            },
            fetchArgonAvailability: { throw AntigravityQuotaClientError.cliUnavailable },
            fetchCLISubscriptionPlan: { nil },
            cliExecutableIdentity: { nil },
            installationDetector: { true }
        )
        store.start()
        try await waitUntil("the refresh is in flight") { started.value }

        store.stop()
        #expect(!store.isEnabled && store.phase == .idle && store.snapshot == nil)

        await gate.open()
        try await waitUntil("the late fetch returns") { await finished.values.count == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.snapshot == nil)
        #expect(store.phase == .idle)
    }

    @Test("Uninstalling Antigravity clears its snapshot")
    func uninstallClearsSnapshot() async throws {
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let installed = LockedValue(true)
        let store = AntigravityUsageStore(
            defaults: defaults.defaults,
            fetchSnapshot: { .preview },
            fetchArgonAvailability: { throw AntigravityQuotaClientError.cliUnavailable },
            fetchCLISubscriptionPlan: { nil },
            cliExecutableIdentity: { nil },
            installationDetector: { installed.value }
        )
        store.start()
        defer { store.stop() }
        try await waitUntil("the first refresh finishes") { store.phase == .ready }

        installed.value = false
        store.reloadInstallation()

        #expect(!store.isInstalled)
        #expect(store.snapshot == nil && store.phase == .idle)
        await store.userRefresh()
        #expect(store.snapshot == nil)
    }

    @Test("An unexpected fetch error is reported without a snapshot")
    func unexpectedError() async throws {
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let store = AntigravityUsageStore(
            defaults: defaults.defaults,
            fetchSnapshot: { throw ProbeFailure() },
            fetchArgonAvailability: { throw AntigravityQuotaClientError.cliUnavailable },
            fetchCLISubscriptionPlan: { nil },
            cliExecutableIdentity: { nil },
            installationDetector: { true }
        )
        store.start()
        defer { store.stop() }
        try await waitUntil("the refresh fails") {
            if case .failed = store.phase { return true } else { return false }
        }
        #expect(store.snapshot == nil)
    }

    @Test("CLI snapshots publish immediately and merge the asynchronous subscription plan")
    func cliSnapshotMergesAsyncSubscriptionPlan() async throws {
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let cliSnapshot = AntigravityQuotaSnapshot(
            fetchedAt: AntigravityQuotaSnapshot.preview.fetchedAt,
            groups: AntigravityQuotaSnapshot.preview.groups,
            subscriptionPlan: nil
        )
        let planGate = Gate()
        let planCalls = CallLog<Int>()
        let shouldFail = LockedValue(false)
        let nextPlan = LockedValue<SubscriptionPlan?>(SubscriptionPlan(identifier: "Google AI Pro"))
        let store = AntigravityUsageStore(
            defaults: defaults.defaults,
            fetchSnapshot: { cliSnapshot },
            fetchArgonAvailability: { .unknown },
            fetchCLISubscriptionPlan: {
                let count = await planCalls.values.count + 1
                await planCalls.append(count)
                await planGate.wait()
                if shouldFail.value { throw ProbeFailure() }
                return nextPlan.value
            },
            cliPlanRefreshInterval: 3_600,
            cliExecutableIdentity: { nil },
            installationDetector: { true }
        )
        store.start()
        defer { store.stop() }

        try await waitUntil("CLI quota is ready before plan finishes") { store.phase == .ready }
        #expect(store.snapshot?.subscriptionPlan == nil)

        await planGate.open()
        try await waitUntil("CLI plan merges onto snapshot") {
            store.snapshot?.subscriptionPlan?.displayName == "Pro"
        }
        #expect(await planCalls.values.count == 1)

        // Periodic refresh within the refresh interval keeps the cached plan without re-probing.
        await store.refresh()
        #expect(store.snapshot?.subscriptionPlan?.displayName == "Pro")
        #expect(await planCalls.values.count == 1)

        // Ordinary manual refresh uses the same fresh plan as the timer.
        await store.userRefresh()
        #expect(store.snapshot?.subscriptionPlan?.displayName == "Pro")
        #expect(await planCalls.values.count == 1)

        // Only an explicit full refresh bypasses the metadata interval.
        shouldFail.value = true
        await store.fullRefresh()
        try await waitUntil("full refresh triggers plan re-probe") { await planCalls.values.count == 2 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.snapshot?.subscriptionPlan?.displayName == "Pro")

        // Confirmed plan change updates the badge.
        shouldFail.value = false
        nextPlan.value = SubscriptionPlan(identifier: "Google AI Ultra")
        await store.fullRefresh()
        try await waitUntil("updated CLI plan replaces previous badge") {
            store.snapshot?.subscriptionPlan?.displayName == "Ultra"
        }
    }

    @Test("Stopping or entering manual mode cancels an automatic CLI plan probe", arguments: [false, true])
    func cancelAutomaticCLISubscriptionPlan(enterManualMode: Bool) async throws {
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let cliSnapshot = AntigravityQuotaSnapshot(
            fetchedAt: AntigravityQuotaSnapshot.preview.fetchedAt,
            groups: AntigravityQuotaSnapshot.preview.groups,
            subscriptionPlan: nil,
            argonAvailability: .unavailable
        )
        let planGate = Gate()
        let planStarted = LockedValue(false)
        let planCancelled = LockedValue(false)
        let planReturned = CallLog<Bool>()
        let store = AntigravityUsageStore(
            defaults: defaults.defaults,
            fetchSnapshot: { cliSnapshot },
            fetchArgonAvailability: { .unknown },
            fetchCLISubscriptionPlan: {
                await withTaskCancellationHandler {
                    planStarted.value = true
                    await planGate.wait()
                    await planReturned.append(true)
                    return SubscriptionPlan(identifier: "Google AI Pro")
                } onCancel: {
                    planCancelled.value = true
                }
            },
            cliExecutableIdentity: { nil },
            installationDetector: { true }
        )
        store.start()
        defer { if store.isEnabled { store.stop() } }
        try await waitUntil("CLI plan lookup is in flight") { planStarted.value }

        if enterManualMode {
            defaults.defaults.set(true, forKey: DefaultsKey.antigravityManualRefreshOnly)
            store.rescheduleRefresh()
        } else {
            store.stop()
        }
        #expect(planCancelled.value)
        await planGate.open()
        try await waitUntil("late plan probe finishes") { await planReturned.values.count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.snapshot == (enterManualMode ? cliSnapshot : nil))
        #expect(store.phase == (enterManualMode ? .ready : .idle))
    }

    @Test("CLI model access is off the quota critical path and refreshes only when due")
    func cliModelAccessRefreshesIndependently() async throws {
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let selectionKeys = [DefaultsKey.menuBarAntigravityGroup, DefaultsKey.panelAntigravityGroup]
        for key in selectionKeys { defaults.defaults.set("3p", forKey: key) }
        let clock = LockedValue(Date(timeIntervalSince1970: 1_800_000_000))
        let calls = CallLog<Bool>()
        let gate = Gate()
        let available = LockedValue(false)
        let quota = AntigravityQuotaSnapshot(
            fetchedAt: clock.value, groups: antigravitySnapshotWithArgon().groups,
            subscriptionPlan: SubscriptionPlan(identifier: "Google AI Pro"))
        let store = AntigravityUsageStore(
            defaults: defaults.defaults,
            fetchSnapshot: { quota },
            fetchArgonAvailability: {
                await calls.append(true)
                await gate.wait()
                return available.value ? .available : .unavailable
            },
            fetchCLISubscriptionPlan: {
                Issue.record("A reported plan should not start a plan probe")
                return nil
            },
            cliExecutableIdentity: { nil },
            metadataNow: { clock.value },
            installationDetector: { true })
        store.start()
        defer { store.stop() }
        try await waitUntil("model lookup has started") { await calls.values.count == 1 }
        #expect(store.phase == .ready && store.snapshot?.group(id: "gemini")?.fiveHour != nil)
        #expect(store.snapshot?.argonAvailability == .unknown)

        await gate.open()
        try await waitUntil("model access is visible") { store.snapshot?.argonAvailability == .unavailable }
        #expect(selectionKeys.allSatisfy { defaults.defaults.string(forKey: $0) == "3p" })

        clock.value += 900
        await store.refresh()
        await store.userRefresh()
        #expect(store.snapshot?.argonAvailability == .unavailable)
        #expect(await calls.values.count == 1)

        available.value = true
        clock.value += 2_700
        await store.refresh()
        try await waitUntil("expiring model access is refreshed") {
            store.snapshot?.argonAvailability == .available
        }
        #expect(await calls.values.count == 2)

        available.value = false
        await store.fullRefresh()
        try await waitUntil("full refresh bypasses the model cache") {
            store.snapshot?.argonAvailability == .unavailable
        }
        #expect(await calls.values.count == 3)
    }

    @Test("A new weekly reset scope rejects in-flight model metadata from the previous scope")
    func cliQuotaScopeChangeRejectsLateModelMetadata() async throws {
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let plan = SubscriptionPlan(identifier: "Google AI Pro")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func quota(resetIn seconds: TimeInterval) -> AntigravityQuotaSnapshot {
            AntigravityQuotaSnapshot(
                fetchedAt: now,
                groups: [
                    .init(
                        id: AntigravityQuotaTab.argon.rawValue, displayName: "Gemini 4 Argon", fiveHour: nil,
                        sevenDay: .init(kind: .sevenDay, remainingPercent: 50, resetsAt: now + seconds))
                ],
                subscriptionPlan: plan)
        }
        let responses = Responses([.success(quota(resetIn: 7_000)), .success(quota(resetIn: 20_000))])
        let oldGate = Gate()
        let calls = CallLog<Int>()
        let finished = CallLog<Bool>()
        let store = AntigravityUsageStore(
            defaults: defaults.defaults,
            fetchSnapshot: { try await responses.next() },
            fetchArgonAvailability: {
                let index = await calls.values.count
                await calls.append(index)
                if index == 0 {
                    await oldGate.wait()
                    await finished.append(true)
                    return .available
                }
                return .unavailable
            },
            fetchCLISubscriptionPlan: { nil },
            cliExecutableIdentity: { nil },
            installationDetector: { true })
        store.start()
        defer { store.stop() }
        try await waitUntil("old scope model lookup starts") { await calls.values == [0] }

        await store.refresh()
        try await waitUntil("new scope model result applies") { store.snapshot?.argonAvailability == .unavailable }
        #expect(await calls.values == [0, 1])

        await oldGate.open()
        try await waitUntil("old scope lookup returns") { await finished.values == [true] }
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.snapshot?.argonAvailability == .unavailable)
        #expect(store.snapshot?.groups.first?.sevenDay?.resetsAt == now + 20_000)
    }

    @Test("Without an Argon pool the model list is never requested")
    func skipsModelLookupWithoutArgon() async throws {
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let planCalls = CallLog<Bool>()
        let store = AntigravityUsageStore(
            defaults: defaults.defaults,
            fetchSnapshot: {
                .init(fetchedAt: Date(), groups: AntigravityQuotaSnapshot.preview.groups)
            },
            fetchArgonAvailability: {
                Issue.record("Gemini quota alone should not start a model lookup")
                return .unknown
            },
            fetchCLISubscriptionPlan: {
                await planCalls.append(true)
                return SubscriptionPlan(identifier: "Google AI Pro")
            },
            cliExecutableIdentity: { nil },
            installationDetector: { true })
        store.start()
        defer { store.stop() }
        try await waitUntil("the plan is read on its own") { store.snapshot?.subscriptionPlan?.displayName == "Pro" }
        await store.fullRefresh()
        try await waitUntil("a full refresh reads the plan again") { await planCalls.values.count == 2 }
        #expect(store.snapshot?.panelGroups.map(\.id) == ["gemini"])
    }
}
