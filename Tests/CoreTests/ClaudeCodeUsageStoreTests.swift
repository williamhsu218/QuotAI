import Foundation
import Testing

@testable import QuotAICore

private func usageSnapshot(at now: Date, usedFive: Double = 15) -> ClaudeCodeQuotaSnapshot {
    ClaudeCodeQuotaSnapshot(
        fiveHour: ClaudeCodeQuotaReport(
            kind: .fiveHour, usedPercentage: usedFive,
            resetsAt: now.addingTimeInterval(3_600), firstObservedAt: now),
        sevenDay: ClaudeCodeQuotaReport(
            kind: .sevenDay, usedPercentage: 9,
            resetsAt: now.addingTimeInterval(3 * 86_400), firstObservedAt: now),
        sessionFingerprint: "usage-query",
        lastCallbackAt: now,
        source: .usageQuery
    )
}

/// Builds an enabled store whose CLI, queries and caches are all injected.
@MainActor
private func makeStore(
    defaults: IsolatedDefaults,
    directory: TemporaryDirectory,
    executable: URL? = URL(fileURLWithPath: "/usr/bin/true"),
    subscription: @escaping @Sendable () async throws -> ClaudeCodeSubscriptionPlan? = { .pro },
    query: @escaping @Sendable () async throws -> ClaudeCodeQuotaSnapshot
) -> ClaudeCodeUsageStore {
    defaults.defaults.set(true, forKey: DefaultsKey.claudeCodeUsageQuery)
    return ClaudeCodeUsageStore(
        defaults: defaults.defaults,
        cacheURL: directory.file("usage.json"),
        migrateBridge: false,
        subscriptionCacheURL: directory.file("plan.json"),
        locateExecutable: { executable },
        subscriptionQuery: subscription,
        query: query
    )
}

@MainActor
@Suite("Claude Code usage store")
struct ClaudeCodeUsageStoreTests {
    @Test("A startup logout alone prevents the next timer from running either command")
    func pauseBeforeFirstRefresh() async throws {
        let directory = try TemporaryDirectory()
        let defaults = try IsolatedDefaults()
        defer {
            directory.remove()
            defaults.remove()
        }
        let calls = CallLog<String>()
        let store = makeStore(
            defaults: defaults, directory: directory,
            subscription: {
                await calls.append("auth")
                throw ClaudeUsageQueryError.loginRequired
            },
            query: {
                await calls.append("usage")
                return usageSnapshot(at: Date())
            })
        store.start()
        defer { store.stop() }
        try await waitUntil("the startup check has paused polling") { store.awaitingCLISignIn }
        await store.automaticRefresh()
        #expect(await calls.values == ["auth"])
    }

    @Test(
        "Rescheduling cancels a pending automatic auth check but leaves a manual refresh alone",
        arguments: [true, false])
    func cancellationDuringAuth(manual: Bool) async throws {
        let directory = try TemporaryDirectory()
        let defaults = try IsolatedDefaults()
        defer {
            directory.remove()
            defaults.remove()
        }
        let gate = Gate()
        let calls = CallLog<String>()
        let store = makeStore(
            defaults: defaults, directory: directory,
            subscription: {
                await calls.append("auth")
                await gate.wait()
                return .pro
            },
            query: {
                await calls.append("usage")
                return usageSnapshot(at: Date())
            })
        defer { store.stop() }
        let refresh = Task {
            if manual { await store.userRefresh() } else { await store.automaticRefresh() }
        }
        try await waitUntil("the auth check is in flight") { await calls.values == ["auth"] }
        store.cancelAutomaticRefresh()
        #expect(store.isLoading == manual)
        await gate.open()
        await refresh.value
        #expect(await calls.values == (manual ? ["auth", "usage"] : ["auth"]))
        #expect((store.snapshot != nil) == manual)
    }

    @Test("An explicit logout blocks usage and all scheduled work until a manual query succeeds")
    func authenticationGate() async throws {
        let directory = try TemporaryDirectory()
        let defaults = try IsolatedDefaults()
        defer {
            directory.remove()
            defaults.remove()
        }
        let signedIn = LockedValue(false)
        let failUsage = LockedValue(true)
        let calls = CallLog<String>()
        let store = makeStore(
            defaults: defaults, directory: directory,
            subscription: {
                await calls.append("auth")
                let response = signedIn.value ? #"{"loggedIn":true}"# : #"{"loggedIn":false}"#
                return try ClaudeCodeSubscriptionParser.parse(Data(response.utf8))
            },
            query: {
                await calls.append("usage")
                if failUsage.value { throw ClaudeUsageQueryError.timeout }
                return usageSnapshot(at: Date())
            })
        defer { store.stop() }
        await store.automaticRefresh()
        #expect(store.awaitingCLISignIn && !store.automaticRefreshAllowed)
        #expect(store.phase == .failed(ClaudeUsageQueryError.loginRequired.localizedDescription))
        await store.automaticRefresh()
        #expect(await calls.values == ["auth"])
        signedIn.value = true
        await store.userRefresh()
        await store.automaticRefresh()
        #expect(await calls.values == ["auth", "auth", "usage"])
        #expect(store.awaitingCLISignIn)
        failUsage.value = false
        await store.userRefresh()
        #expect(store.automaticRefreshAllowed && store.phase == .ready)
        await store.automaticRefresh()
        #expect(await calls.values == ["auth", "auth", "usage", "auth", "usage", "auth", "usage"])
    }

    @Test("A shared startup sign-in check cannot leak a usage request")
    func signedOutAtLaunch() async throws {
        let directory = try TemporaryDirectory()
        let defaults = try IsolatedDefaults()
        defer {
            directory.remove()
            defaults.remove()
        }
        try ClaudeCodeSubscriptionCache.write(.pro, to: directory.file("plan.json"))
        let calls = CallLog<String>()
        let gate = Gate()
        let store = makeStore(
            defaults: defaults, directory: directory,
            subscription: {
                await calls.append("auth")
                await gate.wait()
                throw ClaudeUsageQueryError.loginRequired
            },
            query: {
                await calls.append("usage")
                return usageSnapshot(at: Date())
            })
        store.start()
        defer { store.stop() }
        try await waitUntil("auth check has started") { await calls.values == ["auth"] }
        let refresh = Task { await store.userRefresh() }
        try await waitUntil("manual refresh has joined") { store.isLoading }
        await gate.open()
        await refresh.value
        #expect(store.awaitingCLISignIn && !store.isLoading)
        #expect(store.subscriptionPlan == nil && !store.hasQueryCache)
        #expect(await calls.values == ["auth"])
    }

    @Test("Authentication timeouts do not suspend usage, but an explicit /usage login error does")
    func usageRequiresLogin() async throws {
        let directory = try TemporaryDirectory()
        let defaults = try IsolatedDefaults()
        defer {
            directory.remove()
            defaults.remove()
        }
        let calls = CallLog<Bool>()
        let signedOut = LockedValue(false)
        let store = makeStore(
            defaults: defaults, directory: directory, subscription: { throw ClaudeUsageQueryError.timeout },
            query: {
                await calls.append(true)
                if signedOut.value { throw ClaudeUsageQueryError.loginRequired }
                return usageSnapshot(at: Date())
            })
        defer { store.stop() }
        await store.automaticRefresh()
        #expect(store.phase == .ready && !store.awaitingCLISignIn)
        signedOut.value = true
        await store.automaticRefresh()
        await store.automaticRefresh()
        #expect(store.isHistorical(at: Date()) && store.awaitingCLISignIn)
        #expect(await calls.values.count == 2)
        signedOut.value = false
        await store.userRefresh()
        #expect(store.automaticRefreshAllowed && !store.isHistorical(at: Date()))
    }

    @Test("An unwritable cache leaves Claude results fresh and retry only writes locally")
    func cacheFailureKeepsFreshResult() async throws {
        let directory = try TemporaryDirectory()
        let defaults = try IsolatedDefaults()
        defer {
            directory.remove()
            defaults.remove()
        }
        let cache = directory.file("usage.json")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: false)
        let calls = CallLog<Bool>()
        let store = makeStore(defaults: defaults, directory: directory) {
            await calls.append(true)
            return usageSnapshot(at: Date())
        }
        defer { store.stop() }
        await store.userRefresh()
        let source: any QuotaProviderStore = store
        #expect(source.cacheWriteFailed && source.phase == .ready)
        #expect(!store.isHistorical(at: Date()) && !store.isCached)
        #expect(store.statusMessage(at: Date()) == L10n.cacheWriteWarning)
        try FileManager.default.removeItem(at: cache)
        await source.retryCacheWrite()
        #expect(!source.cacheWriteFailed)
        #expect(try ClaudeUsageQueryCache.read(from: cache) == store.snapshot)
        #expect(await calls.values.count == 1)
    }

    @Test("Starting shows the cached query without running a new one")
    func startLoadsCache() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let cached = usageSnapshot(at: Date())
        try ClaudeUsageQueryCache.write(cached, to: directory.file("usage.json"))
        let queries = CallLog<Bool>()
        let store = makeStore(defaults: defaults, directory: directory) {
            await queries.append(true)
            return cached
        }

        store.start()
        defer { store.stop() }

        #expect(store.isConnected)
        #expect(store.snapshot == cached && store.isCached && store.phase == .ready)
        #expect(await queries.values.isEmpty)
    }

    @Test("A refresh runs one query, caches it and updates the subscription plan")
    func refreshCachesResult() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let result = usageSnapshot(at: Date(), usedFive: 40)
        let queries = CallLog<Bool>()
        let store = makeStore(
            defaults: defaults, directory: directory, subscription: { .max },
            query: {
                await queries.append(true)
                return result
            })
        store.start()
        defer { store.stop() }

        await store.userRefresh()

        #expect(await queries.values.count == 1)
        #expect(store.phase == .ready && !store.isCached)
        #expect(store.snapshot == result)
        #expect(try ClaudeUsageQueryCache.read(from: directory.file("usage.json")) == result)
        #expect(store.subscriptionPlan == .max && !store.isSubscriptionCached)
    }

    @Test("Without an installed CLI a refresh fails and never queries")
    func missingCLI() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let queries = CallLog<Bool>()
        let store = makeStore(defaults: defaults, directory: directory, executable: nil) {
            await queries.append(true)
            return usageSnapshot(at: Date())
        }

        await store.userRefresh()

        #expect(!store.isInstalled)
        #expect(store.phase == .failed(ClaudeUsageQueryError.cliMissing.localizedDescription))
        #expect(await queries.values.isEmpty)
    }

    @Test("Cancelling a refresh discards its late result")
    func cancelDiscardsLateResult() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        let gate = Gate()
        let store = makeStore(defaults: defaults, directory: directory) {
            await gate.wait()  // Ignores cancellation, like a slow CLI.
            return usageSnapshot(at: Date())
        }
        store.start()
        defer { store.stop() }

        let refresh = Task { await store.userRefresh() }
        try await waitUntil("the query is in flight") { store.isLoading }
        store.cancelRefresh()
        #expect(!store.isLoading && store.phase == .idle)

        await gate.open()
        await refresh.value
        #expect(store.snapshot == nil && store.phase == .idle)
        #expect(!FileManager.default.fileExists(atPath: directory.file("usage.json").path))
    }

    @Test("Clearing removes the usage and plan caches")
    func clearRemovesCaches() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let defaults = try IsolatedDefaults()
        defer { defaults.remove() }
        try ClaudeUsageQueryCache.write(usageSnapshot(at: Date()), to: directory.file("usage.json"))
        try ClaudeCodeSubscriptionCache.write(.pro, to: directory.file("plan.json"))
        let store = makeStore(defaults: defaults, directory: directory) { usageSnapshot(at: Date()) }
        store.start()
        defer { store.stop() }
        #expect(store.hasQueryCache && store.snapshot != nil)

        try store.clearReports()

        #expect(!store.hasQueryCache)
        #expect(store.snapshot == nil && store.subscriptionPlan == nil && store.phase == .idle)
    }
}
