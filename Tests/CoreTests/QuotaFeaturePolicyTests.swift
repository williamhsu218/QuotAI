import Foundation
import Testing

@testable import QuotAICore

private func featureSample(
    _ percent: Int, at now: Date, reset: Date? = nil, historical: Bool = false
) -> ProviderQuotaSnapshot {
    .init(
        provider: .codex, providerName: "Codex", fetchedAt: now,
        groups: [
            .init(id: "default", name: "", quotas: [.init(kind: .fiveHour, remainingPercent: percent, resetsAt: reset)])
        ],
        isHistorical: historical)
}

@Suite("Quota feature policies")
struct QuotaFeaturePolicyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Resets leave the panel at expiry without erasing credits that lack details")
    func expiredCredits() {
        let credits = [now, now.addingTimeInterval(120)].map {
            ResetCredit(grantedAt: now.addingTimeInterval(-1000), expiresAt: $0, status: "available")
        }
        let snapshot = UsageSnapshot(
            fetchedAt: now, fiveHour: nil, sevenDay: nil,
            availableResetCount: 3, resetCredits: credits)
        #expect(snapshot.displayableResetCredits(at: now.addingTimeInterval(-1)).count == 3)
        #expect(snapshot.displayableResetCredits(at: now).count == 2)
        #expect(snapshot.displayableResetCredits(at: now).dates == [credits[1]])
        #expect(snapshot.displayableResetCredits(at: now.addingTimeInterval(120)).count == 1)
    }

    @Test("An expired zero no longer marks the Antigravity group as exhausted")
    func expiredGroup() {
        let group = AntigravityQuotaGroup(
            id: "gemini", displayName: "Gemini",
            fiveHour: .init(kind: .fiveHour, remainingPercent: 0, resetsAt: now),
            sevenDay: .init(kind: .sevenDay, remainingPercent: 28, resetsAt: now.addingTimeInterval(3600)),
            isExhausted: true)
        #expect(group.isExhausted(at: now.addingTimeInterval(-1)))
        #expect(!group.isExhausted(at: now))
    }

    @Test("Startup is a baseline; low-quota crossings notify once until meaningful recovery")
    func lowNotifications() {
        var policy = QuotaNotificationPolicy()
        #expect(policy.evaluate([featureSample(50, at: now)], at: now).isEmpty)
        #expect(
            policy.evaluate([featureSample(19, at: now.addingTimeInterval(60))], at: now.addingTimeInterval(60)).map(
                \.kind) == [.low])
        #expect(
            policy.evaluate([featureSample(18, at: now.addingTimeInterval(120))], at: now.addingTimeInterval(120))
                .isEmpty)
        #expect(
            policy.evaluate([featureSample(21, at: now.addingTimeInterval(180))], at: now.addingTimeInterval(180))
                .isEmpty)
        #expect(
            policy.evaluate([featureSample(19, at: now.addingTimeInterval(240))], at: now.addingTimeInterval(240))
                .isEmpty)
        _ = policy.evaluate([featureSample(30, at: now.addingTimeInterval(300))], at: now.addingTimeInterval(300))
        #expect(
            policy.evaluate([featureSample(10, at: now.addingTimeInterval(360))], at: now.addingTimeInterval(360)).count
                == 1)
    }

    @Test("A reset requires a fresh response confirming the next window")
    func resetConfirmation() {
        var policy = QuotaNotificationPolicy()
        let reset = now.addingTimeInterval(60)
        _ = policy.evaluate([featureSample(10, at: now, reset: reset)], at: now)
        #expect(policy.evaluate([featureSample(10, at: now, reset: reset)], at: now.addingTimeInterval(120)).isEmpty)
        let fresh = now.addingTimeInterval(180)
        #expect(
            policy.evaluate([featureSample(100, at: fresh, reset: fresh.addingTimeInterval(18_000))], at: fresh).map(
                \.kind) == [.reset])
    }

    @Test("Historical, stale and future samples cannot send quota notifications")
    func invalidNotificationSources() {
        var policy = QuotaNotificationPolicy()
        _ = policy.evaluate([featureSample(50, at: now)], at: now)
        #expect(
            policy.evaluate(
                [featureSample(1, at: now.addingTimeInterval(60), historical: true)], at: now.addingTimeInterval(60)
            ).isEmpty)
        #expect(
            policy.evaluate([featureSample(1, at: now.addingTimeInterval(120))], at: now.addingTimeInterval(900))
                .isEmpty)
        #expect(policy.evaluate([featureSample(1, at: now.addingTimeInterval(900))], at: now).isEmpty)
    }

    @Test("History coalesces each minute, survives reload and uses private file permissions")
    func historyPersistence() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let url = directory.file("insights/history.json")
        let ledger = QuotaHistoryLedger(url: url)
        try await ledger.record([featureSample(50, at: now)], at: now)
        try await ledger.record([featureSample(40, at: now.addingTimeInterval(5))], at: now.addingTimeInterval(5))
        let values = try await ledger.load(at: now.addingTimeInterval(5))
        #expect(values.count == 1 && values.first?.remainingPercent == 40)
        let reloaded = try await QuotaHistoryLedger(url: url).load(at: now.addingTimeInterval(5))
        #expect(reloaded == values)
        let folder = url.deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!files.isEmpty)
        for file in files {
            let path = folder.appendingPathComponent(file).path
            #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
        }
        try await ledger.clear()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(try await ledger.load(at: now).isEmpty)
    }

    @Test("History caps size, prunes retention and skips cached or expired quota")
    func historyBounds() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let ledger = QuotaHistoryLedger(url: directory.file("history.json"), maximumSamples: 2, retention: 180)
        for offset in [0, 60, 120] {
            let date = now.addingTimeInterval(Double(offset))
            try await ledger.record([featureSample(50, at: date)], at: date)
        }
        #expect(try await ledger.load(at: now.addingTimeInterval(120)).count == 2)
        let date = now.addingTimeInterval(180)
        try await ledger.record(
            [
                featureSample(50, at: date, reset: date.addingTimeInterval(-1)),
                featureSample(50, at: date, historical: true)
            ], at: date)
        #expect(try await ledger.load(at: now.addingTimeInterval(120)).count == 2)
        #expect(try await ledger.load(at: now.addingTimeInterval(400)).isEmpty)
    }

    @Test("New history is appended to a journal, which is merged into the earlier file and survives a cut-off line")
    func historyJournal() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let url = directory.file("history.json")
        let journal = directory.file("history.journal")
        let date = { (minute: Int) in now.addingTimeInterval(Double(minute) * 60) }
        // The main file is the format that earlier versions wrote.
        let earlier = QuotaHistoryPoint(
            provider: .codex, providerName: "Codex", groupID: "default", groupName: "", window: .fiveHour,
            timestamp: date(0), remainingPercent: 90, resetsAt: nil)
        try PrivateJSONFile.write([earlier], to: url)
        let original = try Data(contentsOf: url)

        let ledger = QuotaHistoryLedger(url: url)
        try await ledger.record([featureSample(80, at: date(1))], at: date(1))
        try await ledger.record([featureSample(80, at: date(1))], at: date(1))
        #expect(try Data(contentsOf: url) == original)
        #expect(try Data(contentsOf: journal).split(separator: 0x0A).count == 1)

        let handle = try FileHandle(forWritingTo: journal)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"provider":"co"#.utf8))
        try handle.close()
        let restarted = QuotaHistoryLedger(url: url)
        try await restarted.record([featureSample(70, at: date(2))], at: date(2))
        #expect(try await restarted.load(at: date(2)).map(\.remainingPercent) == [90, 80, 70])

        for minute in 3...600 { try await restarted.record([featureSample(60, at: date(minute))], at: date(minute)) }
        #expect(try Data(contentsOf: journal).split(separator: 0x0A).count < 200)
        #expect(try await restarted.load(at: date(600)).count == 601)
    }

    @Test("Samples of the retired third-party pool are hidden without being deleted")
    func retiredHistory() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let url = directory.file("history.json")
        func sample(_ provider: QuotaProvider, _ groupID: String) -> QuotaHistoryPoint {
            QuotaHistoryPoint(
                provider: provider, providerName: provider.displayName, groupID: groupID, groupName: "",
                window: .fiveHour, timestamp: now, remainingPercent: 50, resetsAt: nil)
        }
        let saved = [sample(.antigravity, "3p"), sample(.antigravity, "gemini"), sample(.codex, "3p")]
        try PrivateJSONFile.write(saved, to: url)
        let original = try Data(contentsOf: url)

        let ledger = QuotaHistoryLedger(url: url)
        for _ in 0..<2 {
            let shown = try await ledger.load(at: now)
            #expect(shown.map(\.seriesID) == ["antigravity/gemini/fiveHour", "codex/3p/fiveHour"])
        }
        #expect(try Data(contentsOf: url) == original)
    }

    @Test("A complete final entry without a line break is preserved on the next append")
    func finalLineWithoutNewline() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let url = directory.file("history.journal")
        try Data("41".utf8).write(to: url)
        try PrivateJSONFile.appendLines([42], to: url)
        #expect(try PrivateJSONFile.readLines(Int.self, from: url) == [41, 42])
    }

    @Test("The visible history follows updates, ignores duplicates and reloads after closing")
    func visibleHistory() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let url = directory.file("history.json")
        let ledger = QuotaHistoryLedger(url: url, maximumSamples: 3)
        let date = { (s: Double) in now.addingTimeInterval(s) }
        #expect(try await ledger.load(at: now).isEmpty)
        for seconds in [0.0, 12, 60, 120, 180] {
            let sample = featureSample(Int(seconds / 2), at: date(seconds))
            #expect(try await ledger.record([sample], at: date(seconds)))
            #expect(try await !ledger.record([sample], at: date(seconds)))
            let live = try await ledger.load(at: date(seconds))
            #expect(try await QuotaHistoryLedger(url: url, maximumSamples: 3).load(at: date(seconds)) == live)
        }
        #expect(try await !ledger.record([featureSample(10, at: date(179))], at: date(180)))
        #expect(try await ledger.load(at: date(180)).map(\.remainingPercent) == [30, 60, 90])
        await ledger.release()
        try await QuotaHistoryLedger(url: url).clear()
        #expect(try await ledger.load(at: date(180)).isEmpty)
    }

    @Test("The journal refuses oversized writes and symbolic links")
    func journalSafety() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let url = directory.file("history.journal")
        let link = directory.file("other.journal")
        try PrivateJSONFile.appendLines([123], to: url, maximumBytes: 4)
        #expect(throws: CocoaError.self) { try PrivateJSONFile.appendLines([4], to: url, maximumBytes: 4) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        #expect(throws: CocoaError.self) { try PrivateJSONFile.appendLines([4], to: link) }
        #expect(throws: CocoaError.self) { try PrivateJSONFile.readLines(Int.self, from: link) }
        let alias = directory.file("alias")
        try FileManager.default.linkItem(at: url, to: alias)
        #expect(throws: CocoaError.self) { try PrivateJSONFile.appendLines([5], to: alias) }
        #expect(try PrivateJSONFile.readLines(Int.self, from: url) == [123])
    }

    @Test("Previously compacted samples are not written again when opening the history")
    func recentCompactedHistory() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let url = directory.file("history.json")
        let earlier = QuotaHistoryPoint(
            provider: .codex, providerName: "Codex", groupID: "default", groupName: "", window: .fiveHour,
            timestamp: now, remainingPercent: 45, resetsAt: nil)
        try PrivateJSONFile.write([earlier], to: url)
        let ledger = QuotaHistoryLedger(url: url)
        #expect(try await ledger.load(at: now) == [earlier])
        #expect(try await !ledger.record([featureSample(45, at: now)], at: now))
        #expect(!FileManager.default.fileExists(atPath: directory.file("history.journal").path))
    }

    @Test("Widget values disappear at reset and old samples are explicitly stale")
    func widgetExpiry() {
        let value = WidgetQuotaRow(
            id: "codex/5h", providerID: "codex", title: "Codex", window: "5h", remainingPercent: 0,
            resetsAt: now.addingTimeInterval(60), fetchedAt: now, historical: false)
        #expect(value.displayable(at: now))
        #expect(!value.displayable(at: now.addingTimeInterval(60)))
        #expect(value.isStale(at: now.addingTimeInterval(1_801)))
    }

    @Test("Widget storage rejects unknown schemas and unbounded payloads")
    func widgetValidation() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let url = directory.file("widget.json")
        try PrivateJSONFile.write(SharedWidgetSnapshot(version: 99, generatedAt: now, rows: []), to: url)
        #expect(throws: (any Error).self) { try WidgetSharedStore.read(from: url) }
        try PrivateJSONFile.write(SharedWidgetSnapshot(version: 1, generatedAt: now, rows: []), to: url)
        #expect(try WidgetSharedStore.read(from: url).rows.isEmpty)
    }
    @Test("Widget rings preserve preferred provider order and never borrow a missing window")
    func ringProviderIsolation() {
        func row(_ id: String, _ name: String, _ window: String, _ percent: Int) -> WidgetQuotaRow {
            .init(
                id: id + window, providerID: id, title: name, window: window, remainingPercent: percent,
                resetsAt: now.addingTimeInterval(600), fetchedAt: now, historical: id == "claudeCode")
        }
        let snapshot = SharedWidgetSnapshot(
            version: 1, generatedAt: now,
            rows: [
                row("claudeCode", "Claude Code", "7d", 63), row("codex", "Codex", "5h", 0),
                row("codex", "Codex", "7d", 40), row("antigravity", "Antigravity · Gemini 4 Argon", "7d", 2)
            ])
        let providers = snapshot.providerQuotas
        #expect(providers.map(\.id) == ["claudeCode", "codex", "antigravity"])
        #expect(providers[0].fiveHour == nil && providers[0].sevenDay?.historical == true)
        #expect(providers[1].fiveHour?.remainingPercent == 0 && providers[1].sevenDay?.remainingPercent == 40)
        #expect(providers[2].fiveHour == nil && providers[2].detail == "Gemini 4 Argon")
    }

    @Test("Unsupported widget windows cannot turn into a five-hour or seven-day ring")
    func unknownWidgetWindow() {
        let row = WidgetQuotaRow(
            id: "future/month", providerID: "future", title: "Future", window: "month",
            remainingPercent: 50, resetsAt: nil, fetchedAt: now, historical: false)
        #expect(SharedWidgetSnapshot(version: 1, generatedAt: now, rows: [row]).providerQuotas.isEmpty)
    }

    @Test("Widget recovery rejects unrelated, unsigned, other-user and other-host processes")
    func widgetRecoveryScope() {
        let path = "/Applications/QuotAI.app/Contents/PlugIns/QuotAIWidget.appex/Contents/MacOS/QuotAIWidget"
        let policy = WidgetRecoveryPolicy(
            executablePath: path, containerIdentifier: "com.willhsu.QuotAI",
            identifier: "com.willhsu.QuotAI.QuotaWidget", team: "ABCDEFGHIJ", userID: 501)
        #expect(
            policy.allows(
                executablePath: path, containerIdentifier: policy.containerIdentifier, identifier: policy.identifier,
                team: policy.team, userID: 501))
        #expect(
            !policy.allows(
                executablePath: path, containerIdentifier: policy.containerIdentifier, identifier: policy.identifier,
                team: policy.team, userID: 502))
        #expect(
            !policy.allows(
                executablePath: path, containerIdentifier: policy.containerIdentifier, identifier: policy.identifier,
                team: nil, userID: 501))
        #expect(
            !policy.allows(
                executablePath: path, containerIdentifier: policy.containerIdentifier, identifier: policy.identifier,
                team: "OTHERTEAM1", userID: 501))
        #expect(
            !policy.allows(
                executablePath: path, containerIdentifier: policy.containerIdentifier, identifier: "com.other.Widget",
                team: policy.team, userID: 501))
        #expect(
            !policy.allows(
                executablePath: "/tmp/QuotAIWidget", containerIdentifier: policy.containerIdentifier,
                identifier: policy.identifier, team: policy.team, userID: 501))
        #expect(
            !policy.allows(
                executablePath: path, containerIdentifier: policy.containerIdentifier, identifier: nil, team: nil,
                userID: 501))
        #expect(
            policy.allows(
                executablePath:
                    "/Users/test/.Trash/old.app/Contents/PlugIns/QuotAIWidget.appex/Contents/MacOS/QuotAIWidget",
                containerIdentifier: policy.containerIdentifier, identifier: policy.identifier, team: policy.team,
                userID: 501))
        #expect(
            !policy.allows(
                executablePath: path, containerIdentifier: "com.other.App", identifier: policy.identifier,
                team: policy.team, userID: 501))
    }

}
