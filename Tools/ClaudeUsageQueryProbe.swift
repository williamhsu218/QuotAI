import Darwin
import Foundation

actor QueryCounter {
    var count = 0
    func fetch(_ snapshot: ClaudeCodeQuotaSnapshot) async -> ClaudeCodeQuotaSnapshot {
        count += 1
        // Deliberately ignores cancellation to test the store's generation gate.
        try? await Task.sleep(for: .milliseconds(300))
        return snapshot
    }
}

actor SubscriptionCounter {
    var count = 0
    var plan: ClaudeCodeSubscriptionPlan? = .pro
    var shouldFail = false
    func setPlan(_ value: ClaudeCodeSubscriptionPlan?) { plan = value }
    func setFailure(_ value: Bool) { shouldFail = value }
    func fetch() async throws -> ClaudeCodeSubscriptionPlan? {
        count += 1
        let value = plan
        let failure = shouldFail
        try? await Task.sleep(for: .milliseconds(300))  // Also test rejection of late auth results.
        if failure { throw ClaudeUsageQueryError.timeout }
        return value
    }
}

@main struct ClaudeUsageQueryProbe {
    /// Polls for the awaited state instead of assuming a fixed delay, so a
    /// loaded machine cannot run a check before that state is reached. macOS can
    /// take several seconds to start a script for the first time.
    @MainActor static func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        fatalError("The awaited state was not reached within 15 seconds")
    }

    @MainActor static func main() async throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            "build/qa/query-probe-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        if CommandLine.arguments.contains("--live") {
            let value = try await ClaudeUsageQueryClient.fetch()
            print("LIVE /usage parsed: " + value.menuBarLines(for: .both).joined(separator: " · "))
            print(
                "LIVE subscription: "
                    + (try await ClaudeUsageQueryClient.fetchSubscription()?.displayName ?? "unavailable"))
            print("No raw result, account data or session ID persisted.")
            return
        }
        if CommandLine.arguments.contains("--live-subscription") {
            print(
                "LIVE subscription: "
                    + (try await ClaudeUsageQueryClient.fetchSubscription()?.displayName ?? "unavailable"))
            return
        }
        let now = Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "MMM d 'at' h:mma"
        formatter.amSymbol = "am"
        formatter.pmSymbol = "pm"
        let text =
            "Current session: 15% used · resets \(formatter.string(from: now.addingTimeInterval(3_600))) (Asia/Shanghai)\nCurrent week (all models): 9% used · resets \(formatter.string(from: now.addingTimeInterval(86_400))) (Asia/Shanghai)"
        let data = try JSONSerialization.data(withJSONObject: [
            "type": "result", "subtype": "success", "is_error": false, "num_turns": 0, "total_cost_usd": 0,
            "modelUsage": [String: Any](), "result": text
        ])
        let snapshot = try ClaudeUsageQueryParser.parse(data, at: now)
        func fixture(_ name: String, body: String) throws -> URL {
            let file = directory.appendingPathComponent(name)
            try ("#!/usr/bin/python3\nimport sys, time, base64\n" + body).write(
                to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            return file
        }
        let valid = try fixture(
            "valid",
            body:
                "assert sys.argv[1:3] == ['-p', '/usage']\nassert '--no-session-persistence' in sys.argv and '--strict-mcp-config' in sys.argv\nsys.stdout.buffer.write(base64.b64decode('\(data.base64EncodedString())'))\n"
        )
        let actual = try await ClaudeUsageQueryClient.fetch(executable: valid)
        precondition(actual.fiveHour?.quota.remainingPercent == 85 && actual.sevenDay?.quota.remainingPercent == 91)
        let auth = try fixture(
            "auth",
            body:
                "assert sys.argv[1:] == ['auth', 'status', '--json']\nprint('{\"loggedIn\":true,\"authMethod\":\"claude.ai\",\"apiProvider\":\"firstParty\",\"subscriptionType\":\"pro\"}')\n"
        )
        let actualPlan = try await ClaudeUsageQueryClient.fetchSubscription(executable: auth, timeout: 20)
        precondition(actualPlan == .pro)
        let loggedOut = try fixture("logged-out", body: "print('{\"loggedIn\":false}')\nsys.exit(1)\n")
        do {
            _ = try await ClaudeUsageQueryClient.fetchSubscription(executable: loggedOut, timeout: 20)
            fatalError("Expected explicit logout")
        } catch ClaudeUsageQueryError.loginRequired {}
        let signIn = try fixture(
            "login-required",
            body: #"print('{"type":"result","is_error":true,"result":"Please run /login"}')"# + "\nsys.exit(1)\n")
        do {
            _ = try await ClaudeUsageQueryClient.fetch(executable: signIn)
            fatalError("Expected a structured login error on nonzero exit")
        } catch ClaudeUsageQueryError.loginRequired {}
        let rejected = try fixture(
            "nonzero-with-result",
            body: "sys.stdout.buffer.write(base64.b64decode('\(data.base64EncodedString())'))\nsys.exit(1)\n")
        do {
            _ = try await ClaudeUsageQueryClient.fetch(executable: rejected)
            fatalError("Unexpected success from nonzero exit")
        } catch ClaudeUsageQueryError.commandFailed {}
        var inactiveEnvelope = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        inactiveEnvelope["result"] = "Current session: 0% used\nCurrent week (all models): 0% used"
        let inactiveData = try JSONSerialization.data(withJSONObject: inactiveEnvelope)
        let inactiveCLI = try fixture(
            "inactive", body: "sys.stdout.buffer.write(base64.b64decode('\(inactiveData.base64EncodedString())'))\n")
        let inactive = try await ClaudeUsageQueryClient.fetch(executable: inactiveCLI)
        precondition(inactive.orderedReports.isEmpty && inactive.menuBarLines(for: .both) == ["--"])
        let slow = try fixture("slow", body: "time.sleep(10)\n")
        do {
            _ = try await ClaudeUsageQueryClient.fetch(executable: slow, timeout: 0.5)
            fatalError("Expected timeout")
        } catch ClaudeUsageQueryError.timeout {}
        let oversized = try fixture("oversized", body: "sys.stdout.buffer.write(b'A' * 2000000)\n")
        do {
            _ = try await ClaudeUsageQueryClient.fetch(executable: oversized)
            fatalError("Expected output bound")
        } catch ClaudeUsageQueryError.oversizedOutput {}
        // The script renames the finished file, so it is never read half-written.
        let pidFile = directory.appendingPathComponent("child-pid")
        let ignoresTermination = try fixture(
            "ignores-termination",
            body:
                "import os, signal\nsignal.signal(signal.SIGTERM, signal.SIG_IGN)\nwith open('\(pidFile.path).new', 'w') as f: f.write(str(os.getpid()))\nos.rename('\(pidFile.path).new', '\(pidFile.path)')\ntime.sleep(10)\n"
        )
        let cancelled = Task { try await ClaudeUsageQueryClient.fetch(executable: ignoresTermination) }
        try await waitUntil { FileManager.default.fileExists(atPath: pidFile.path) }
        let childPID = Int32(try String(contentsOf: pidFile, encoding: .utf8))!
        let cancelStart = ProcessInfo.processInfo.systemUptime
        cancelled.cancel()
        precondition(ProcessInfo.processInfo.systemUptime - cancelStart < 0.1, "Cancellation blocked its caller")
        do {
            _ = try await cancelled.value
            fatalError("Expected cancellation")
        } catch is CancellationError {}
        precondition(kill(childPID, 0) == -1 && errno == ESRCH, "Completion must reap the cancelled child")
        let suite = "QuotAIUsageProbe-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: DefaultsKey.claudeCodeUsageQuery)
        let inactiveCache = directory.appendingPathComponent("inactive-cache.json")
        try ClaudeUsageQueryCache.write(snapshot, to: inactiveCache)
        let inactiveStore = ClaudeCodeUsageStore(
            defaults: defaults, cacheURL: inactiveCache, migrateBridge: false,
            subscriptionCacheURL: directory.appendingPathComponent("inactive-plan.json"),
            locateExecutable: { inactiveCLI }, subscriptionQuery: { nil },
            query: { try await ClaudeUsageQueryClient.fetch(executable: inactiveCLI) })
        inactiveStore.start()
        precondition(inactiveStore.snapshot?.fiveHour != nil && inactiveStore.isCached)
        await inactiveStore.userRefresh()
        precondition(
            inactiveStore.phase == .ready && inactiveStore.snapshot?.orderedReports.isEmpty == true
                && !inactiveStore.isCached)
        let persistedInactive = try ClaudeUsageQueryCache.read(from: inactiveCache)
        precondition(persistedInactive?.orderedReports.isEmpty == true)
        inactiveStore.stop()
        inactiveStore.start()
        precondition(inactiveStore.snapshot?.orderedReports.isEmpty == true && inactiveStore.isCached)
        inactiveStore.stop()
        let counter = QueryCounter()
        let cache = directory.appendingPathComponent("cache.json")
        let plans = SubscriptionCounter()
        let planCache = directory.appendingPathComponent("plan.json")
        let store = ClaudeCodeUsageStore(
            defaults: defaults, cacheURL: cache, migrateBridge: false,
            subscriptionCacheURL: planCache, locateExecutable: { inactiveCLI },
            subscriptionQuery: { try await plans.fetch() }, query: { await counter.fetch(snapshot) })
        store.start()
        try await waitUntil { store.subscriptionPlan != nil }
        let startupCount = await counter.count
        precondition(startupCount == 0 && store.snapshot == nil)
        let startupPlans = await plans.count
        precondition(startupPlans == 1 && store.subscriptionPlan == .pro && !store.isSubscriptionCached)
        let cachedPro = try ClaudeCodeSubscriptionCache.read(from: planCache)
        precondition(cachedPro == .pro)
        await plans.setPlan(.max)
        store.stop()
        store.start()
        precondition(store.subscriptionPlan == .pro && store.isSubscriptionCached)
        let first = Task { await store.userRefresh() }
        try await waitUntil { store.isLoading }
        await store.userRefresh()
        await first.value
        let refreshCount = await counter.count
        precondition(refreshCount == 1 && store.snapshot?.fiveHour?.quota.remainingPercent == 85)
        precondition(store.subscriptionPlan == .max)
        let cachedMax = try ClaudeCodeSubscriptionCache.read(from: planCache)
        precondition(cachedMax == .max)
        await plans.setFailure(true)
        store.stop()
        store.start()
        await store.userRefresh()
        precondition(store.subscriptionPlan == .max && store.isSubscriptionCached && store.phase == .ready)
        await plans.setFailure(false)
        await plans.setPlan(nil)
        await store.userRefresh()
        precondition(store.subscriptionPlan == nil && !FileManager.default.fileExists(atPath: planCache.path))
        await plans.setPlan(.pro)
        let late = Task { await store.userRefresh() }
        try await waitUntil { store.isLoading }
        try store.clearReports()
        await late.value
        precondition(
            store.snapshot == nil && store.subscriptionPlan == nil
                && !FileManager.default.fileExists(atPath: cache.path)
                && !FileManager.default.fileExists(atPath: planCache.path))
        let disabling = Task { await store.userRefresh() }
        try await waitUntil { store.isLoading }
        try store.disable()
        await disabling.value
        precondition(
            store.snapshot == nil && store.subscriptionPlan == nil && !store.isEnabled
                && !FileManager.default.fileExists(atPath: cache.path))
        try ClaudeUsageQueryCache.write(snapshot, to: cache)
        precondition(store.hasQueryCache)
        try store.clearReports()
        precondition(!store.hasQueryCache)
        let firstConnectPlanCache = directory.appendingPathComponent("first-connect-plan.json")
        let firstConnect = ClaudeCodeUsageStore(
            defaults: defaults,
            cacheURL: directory.appendingPathComponent("first-connect-usage.json"), migrateBridge: false,
            subscriptionCacheURL: firstConnectPlanCache, locateExecutable: { inactiveCLI }, subscriptionQuery: { .pro },
            query: { throw ClaudeUsageQueryError.noQuota })
        firstConnect.start()
        precondition(!firstConnect.isEnabled && firstConnect.subscriptionPlan == nil)
        try firstConnect.enable()
        await firstConnect.userRefresh()
        precondition(
            firstConnect.subscriptionPlan == .pro && !firstConnect.isSubscriptionCached && firstConnect.snapshot == nil)
        guard case .failed = firstConnect.phase else { fatalError("Expected independent usage failure") }
        let persistedFirstPlan = try ClaudeCodeSubscriptionCache.read(from: firstConnectPlanCache)
        precondition(persistedFirstPlan == .pro && firstConnect.hasQueryCache)
        try firstConnect.clearReports()
        precondition(!firstConnect.hasQueryCache && firstConnect.subscriptionPlan == nil)
        firstConnect.stop()
        print(
            "PASS: actual child stdout, auth status and logged-out exit 1, first connect without usage query, cached restart/failure, plan changes/logout, plan survives usage failure, inactive windows, timeout, size limit, child cancellation, coalesced refresh, late usage/auth rejection after clear/disable"
        )
    }
}
