import Foundation
import Testing

@testable import QuotAICore

@Suite("Local token activity")
struct LocalTokenUsageReaderTests {
    private let now = Date(timeIntervalSince1970: 1_710_072_000)  // March 10, 2024, 12:00 UTC
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3_600)!
        return calendar
    }

    @Test("Claude counts cached tokens and keeps one final usage value per message")
    func claudeUsage() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let custom = home.appendingPathComponent("custom-claude")
        let transcript = custom.appendingPathComponent("projects/project/chat.jsonl")
        let latest =
            #"{"timestamp":"2024-03-09T17:12:00.000Z","message":{"id":"msg_1","usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":50,"cache_creation_input_tokens":8}}}"#
        try write(
            """
            {"timestamp":"2024-03-09T17:12:00.000Z","message":{"id":"msg_1","usage":{"input_tokens":10,"output_tokens":1,"cache_read_input_tokens":50,"cache_creation_input_tokens":8}}}
            \(latest)
            {"timestamp":"2024-03-09T10:00:00Z","message":{"id":"msg_2","usage":{"input_tokens":7,"output_tokens":3}}}
            """, to: transcript)
        try write(latest, to: custom.appendingPathComponent("projects/project/subagents/copy.jsonl"))
        try write(latest, to: home.appendingPathComponent(".claude/projects/ignored.jsonl"))

        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: custom.path)
        let first = try await reader.read(.claudeCode, now: now, calendar: calendar)
        let activity = try #require(first.activity)
        #expect(!first.isPartial)
        #expect(
            activity.dailyUsageBuckets == [
                .init(startDate: "2024-03-09", tokens: 10),
                .init(startDate: "2024-03-10", tokens: 88)
            ])
        #expect(activity.summary?.lifetimeTokens == 98)
        #expect(activity.summary?.currentStreakDays == 2)

        let handle = try FileHandle(forWritingTo: transcript)
        try handle.seekToEnd()
        try handle.write(
            contentsOf: Data(
                ("\n" + #"{"timestamp":"2024-03-10T01:00:00Z","message":{"id":"msg_3","usage":{"output_tokens":12}}}"#)
                    .utf8))
        try handle.close()
        let updated = try await reader.read(.claudeCode, now: now, calendar: calendar)
        #expect(updated.activity?.summary?.lifetimeTokens == 110)
        #expect(updated.activity?.dailyUsageBuckets.last?.tokens == 100)
    }

    @Test("Antigravity combines app and CLI usage without counting Gemini CLI or adding included cache twice")
    func antigravityUsage() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let event =
            #"{"created_at":"2024-03-09T17:00:00Z","input_tokens":10,"output_tokens":8,"cache_read_tokens":40,"thinking":"text"}"#
        try write(
            event + "\n" + #"{"created_at":"2024-03-09T17:02:00Z","input_tokens":"#,  // interrupted final write
            to: home.appendingPathComponent(".gemini/antigravity/brain/chat/.internal/logs/steps.jsonl"))
        try write(
            #"{"messages":[{"timestamp":"2024-03-09T18:00:00Z","usageMetadata":{"promptTokenCount":100,"cachedContentTokenCount":70,"candidatesTokenCount":20,"thoughtsTokenCount":7}},{"timestamp":"2024-03-09T18:02:00Z","usageMetadata":{"promptTokenCount":10,"candidatesTokenCount":1,"totalTokenCount":15}}]}"#,
            to: home.appendingPathComponent(".gemini/antigravity-cli/sessions/session.json"))
        try write(event, to: home.appendingPathComponent(".gemini/tmp/project/chats/session.jsonl"))
        try write(event, to: home.appendingPathComponent(".gemini/antigravity/config.jsonl"))
        let aliased = home.appendingPathComponent(".antigravity-ide/logs/linked.jsonl")
        try FileManager.default.createDirectory(
            at: aliased.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: aliased, withDestinationURL: home.appendingPathComponent(".gemini/tmp/project/chats/session.jsonl"))

        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil)
        let result = try await reader.read(.antigravity, now: now, calendar: calendar)
        #expect(result.activity?.dailyUsageBuckets == [.init(startDate: "2024-03-10", tokens: 200)])
    }

    @Test("Deleting an Antigravity conversation archives its tokens and adds new conversations accurately")
    func antigravityPreservesDeletedConversationHistory() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let ledgerURL = home.appendingPathComponent("Support/token-activity-v1.json")

        let brain = home.appendingPathComponent(".gemini/antigravity/brain")
        let transcript = ".system_generated/logs/transcript.jsonl"
        let convA = brain.appendingPathComponent("conv-a")
        let convB = brain.appendingPathComponent("conv-b")
        let convC = brain.appendingPathComponent("conv-c")
        let firstConversation = #"{"created_at":"2024-03-09T17:00:00Z","total_tokens":100}"#
        try write(firstConversation, to: convA.appendingPathComponent(transcript))
        try write(
            #"{"created_at":"2024-03-09T18:00:00Z","input_tokens":30,"output_tokens":20}"#,
            to: convB.appendingPathComponent(transcript))

        let firstReader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledgerURL)
        let first = try await firstReader.read(.antigravity, now: now, calendar: calendar)
        #expect(first.activity?.dailyUsageBuckets == [.init(startDate: "2024-03-10", tokens: 150)])
        #expect(!first.hasArchivedHistory)

        // Delete conversation A and create a new conversation C on the same day.
        try FileManager.default.removeItem(at: convA)
        try write(
            #"{"created_at":"2024-03-09T19:00:00Z","input_tokens":50,"output_tokens":30}"#,
            to: convC.appendingPathComponent(transcript))

        // Simulate app restart with a fresh reader loading from the persisted ledger.
        let restartedReader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledgerURL)
        let afterDelete = try await restartedReader.read(.antigravity, now: now, calendar: calendar)
        #expect(afterDelete.activity?.dailyUsageBuckets == [.init(startDate: "2024-03-10", tokens: 230)])
        #expect(afterDelete.activity?.summary?.lifetimeTokens == 230)
        #expect(afterDelete.hasArchivedHistory)

        // Verify privacy: 0600 permissions and no raw file paths in the ledger JSON.
        let attributes = try FileManager.default.attributesOfItem(atPath: ledgerURL.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        #expect(permissions == 0o600)
        let rawLedger = try String(contentsOf: ledgerURL, encoding: .utf8)
        #expect(!rawLedger.contains("conv-a"))
        #expect(!rawLedger.contains("conv-b"))
        #expect(!rawLedger.contains("transcript.jsonl"))

        try write(firstConversation, to: convA.appendingPathComponent(transcript))
        let restored = try await restartedReader.read(.antigravity, now: now, calendar: calendar)
        #expect(restored.activity?.summary?.lifetimeTokens == 230)
        #expect(!restored.hasArchivedHistory)

        // Deleting all remaining conversations still preserves total recorded tokens.
        try FileManager.default.removeItem(at: convA)
        try FileManager.default.removeItem(at: convB)
        try FileManager.default.removeItem(at: convC)
        let allDeleted = try await restartedReader.read(.antigravity, now: now, calendar: calendar)
        #expect(allDeleted.activity?.dailyUsageBuckets == [.init(startDate: "2024-03-10", tokens: 230)])
        #expect(allDeleted.hasArchivedHistory)

        // Clearing history resets to current live disk state (empty).
        try await restartedReader.clearHistory()
        #expect(await !restartedReader.hasSavedHistory())
        let afterClear = try await restartedReader.read(.antigravity, now: now, calendar: calendar)
        #expect(afterClear.activity == nil && !afterClear.hasArchivedHistory)
    }

    @Test("Claude deletion archival avoids double-counting duplicate subagent messages")
    func claudeDeletionArchivalDeduplicatesMessages() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let ledgerURL = home.appendingPathComponent("Support/token-activity-v1.json")
        let custom = home.appendingPathComponent("custom-claude")
        let chat = custom.appendingPathComponent("projects/project/chat.jsonl")
        let subagentCopy = custom.appendingPathComponent("projects/project/subagents/copy.jsonl")
        let message =
            #"{"timestamp":"2024-03-09T17:12:00.000Z","message":{"id":"msg_1","usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":50,"cache_creation_input_tokens":8}}}"#
        try write(message, to: chat)
        try write(message, to: subagentCopy)

        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: custom.path, ledgerURL: ledgerURL)
        let initial = try await reader.read(.claudeCode, now: now, calendar: calendar)
        #expect(initial.activity?.summary?.lifetimeTokens == 88)

        try FileManager.default.removeItem(at: chat)
        let restarted = LocalTokenUsageReader(home: home, claudeConfigDirectory: custom.path, ledgerURL: ledgerURL)
        let afterChatRemoved = try await restarted.read(.claudeCode, now: now, calendar: calendar)
        #expect(afterChatRemoved.activity?.summary?.lifetimeTokens == 88)
        #expect(!afterChatRemoved.hasArchivedHistory)

        try FileManager.default.removeItem(at: subagentCopy)
        let bothRemoved = try await restarted.read(.claudeCode, now: now, calendar: calendar)
        #expect(bothRemoved.activity?.summary?.lifetimeTokens == 88)
        #expect(bothRemoved.hasArchivedHistory)
        let rawLedger = try String(contentsOf: ledgerURL, encoding: .utf8)
        #expect(!rawLedger.contains("msg_1"))
    }

    @Test("A symlink-redirected root does not falsely archive tracked files")
    func unhealthyRootDoesNotFalselyArchive() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let ledgerURL = home.appendingPathComponent("Support/token-activity-v1.json")
        let root = home.appendingPathComponent(".gemini/antigravity")
        let movedRoot = home.appendingPathComponent("moved-antigravity")
        let conv = root.appendingPathComponent("brain/chat/.system_generated/logs/transcript.jsonl")
        try write(#"{"created_at":"2024-03-09T17:00:00Z","input_tokens":80,"output_tokens":40}"#, to: conv)

        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledgerURL)
        let initial = try await reader.read(.antigravity, now: now, calendar: calendar)
        #expect(initial.activity?.summary?.lifetimeTokens == 120)

        // Replace root with a symlink temporarily; reader must mark partial and NOT archive.
        try FileManager.default.moveItem(at: root, to: movedRoot)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: movedRoot)
        let redirected = try await reader.read(.antigravity, now: now, calendar: calendar)
        #expect(redirected.isPartial)
        #expect(!redirected.hasArchivedHistory)
        #expect(redirected.activity?.summary?.lifetimeTokens == 120)

        // Restore real directory; total must remain 120 (not 240).
        try FileManager.default.removeItem(at: root)
        try FileManager.default.moveItem(at: movedRoot, to: root)
        let restored = try await reader.read(.antigravity, now: now, calendar: calendar)
        #expect(!restored.isPartial && !restored.hasArchivedHistory)
        #expect(restored.activity?.summary?.lifetimeTokens == 120)
    }

    @Test("A failed token ledger write is retried even if the logs are unchanged")
    func tokenLedgerRetriesWrite() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let support = home.appendingPathComponent("Support")
        let ledgerURL = support.appendingPathComponent("token-activity-v1.json")
        let transcript = home.appendingPathComponent(".gemini/antigravity/sessions/chat.jsonl")
        try write("blocks the directory", to: support)
        try write(#"{"created_at":"2024-03-09T17:00:00Z","input_tokens":60,"output_tokens":40}"#, to: transcript)

        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledgerURL)
        let first = try await reader.read(.antigravity, now: now, calendar: calendar)
        #expect(first.isPartial && first.activity?.summary?.lifetimeTokens == 100)
        try FileManager.default.removeItem(at: support)

        let retried = try await reader.read(.antigravity, now: now, calendar: calendar)
        #expect(!retried.isPartial && retried.activity == first.activity)
        #expect(FileManager.default.fileExists(atPath: ledgerURL.path))

        try FileManager.default.removeItem(at: transcript)
        let restarted = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledgerURL)
        let archived = try await restarted.read(.antigravity, now: now, calendar: calendar)
        #expect(archived.hasArchivedHistory && archived.activity == retried.activity)
    }

    @Test("An unreadable token ledger is preserved while live totals remain available")
    func tokenLedgerPreservesUnreadableFile() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let ledgerURL = home.appendingPathComponent("Support/token-activity-v1.json")
        let transcript = home.appendingPathComponent(".gemini/antigravity/sessions/chat.jsonl")
        try write("unrecognized ledger", to: ledgerURL)
        try write(#"{"created_at":"2024-03-09T17:00:00Z","input_tokens":100}"#, to: transcript)

        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledgerURL)
        let result = try await reader.read(.antigravity, now: now, calendar: calendar)
        #expect(result.isPartial && result.activity?.summary?.lifetimeTokens == 100)
        #expect(try String(contentsOf: ledgerURL, encoding: .utf8) == "unrecognized ledger")
    }

    @Test("A long Claude log continues from the previous read, also after a restart")
    func continuesLongLog() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let ledgerURL = home.appendingPathComponent("Support/token-activity-v1.json")
        let transcript = home.appendingPathComponent(".claude/projects/project/chat.jsonl")
        let first = claudeRecord("msg_first", tokens: 100)
        let middle = claudeRecord("msg_middle", tokens: 20)
        let filler = #"{"type":"user","text":""# + String(repeating: "x", count: 200_000) + #""}"#
        try write([first, filler, middle, filler, ""].joined(separator: "\n"), to: transcript)

        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledgerURL)
        #expect(
            try await reader.read(.claudeCode, now: now, calendar: calendar).activity?.summary?.lifetimeTokens == 120)

        // The changed record proves that the part already counted is not read again.
        try write(
            [first, filler, claudeRecord("msg_middle", tokens: 90), filler, claudeRecord("msg_new", tokens: 7)]
                .joined(separator: "\n"), to: transcript)
        #expect(
            try await reader.read(.claudeCode, now: now, calendar: calendar).activity?.summary?.lifetimeTokens == 127)
        let restarted = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledgerURL)
        #expect(
            try await restarted.read(.claudeCode, now: now, calendar: calendar).activity?.summary?.lifetimeTokens == 127
        )

        // A log with another beginning is a different log and is read in full.
        try write(
            [claudeRecord("msg_other", tokens: 300), filler, middle, filler, first, first].joined(separator: "\n"),
            to: transcript)
        #expect(
            try await restarted.read(.claudeCode, now: now, calendar: calendar).activity?.summary?.lifetimeTokens == 420
        )

        // A shorter log is read in full as well.
        try write(first, to: transcript)
        #expect(
            try await restarted.read(.claudeCode, now: now, calendar: calendar).activity?.summary?.lifetimeTokens == 100
        )
    }

    @Test("A last line that is still being written is counted once it is complete")
    func countsUnfinishedLineOnce() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let transcript = home.appendingPathComponent(".claude/projects/project/chat.jsonl")
        let filler = #"{"type":"user","text":""# + String(repeating: "x", count: 300_000) + #""}"#
        // Records without a message ID are added up, so a second read of one would show.
        let record = #"{"timestamp":"2024-03-09T17:12:00Z","message":{"usage":{"output_tokens":5}}}"#
        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil)
        func lifetime() async throws -> Int64? {
            try await reader.read(.claudeCode, now: now, calendar: calendar).activity?.summary?.lifetimeTokens
        }

        try write([filler, record, String(record.dropLast(9))].joined(separator: "\n"), to: transcript)
        #expect(try await lifetime() == 5)
        #expect(try await reader.read(.claudeCode, now: now, calendar: calendar).isPartial)
        try write([filler, record, record].joined(separator: "\n"), to: transcript)
        #expect(try await lifetime() == 10)
        #expect(try await !reader.read(.claudeCode, now: now, calendar: calendar).isPartial)
        try write([filler, record, record, record, ""].joined(separator: "\n"), to: transcript)
        #expect(try await lifetime() == 15)
        #expect(try await lifetime() == 15)
    }

    @Test("An Antigravity document being rewritten keeps the last complete totals until it is readable")
    func incompleteSessionDocument() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let ledger = home.appendingPathComponent("Support/token-activity-v1.json")
        let session = home.appendingPathComponent(".gemini/antigravity-cli/sessions/session.json")
        let prefix = #"{"messages":[{"timestamp":"2024-03-09T17:00:00Z","input_tokens":"#
        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledger)
        try write(prefix + "42}]}", to: session)
        let first = try await reader.read(.antigravity, now: now, calendar: calendar)
        #expect(!first.isPartial && first.activity?.summary?.lifetimeTokens == 42)
        let original = try Data(contentsOf: ledger)
        for partial in [prefix, #"{"messages":["#, ""] {
            try write(partial, to: session)
            let interim = try await reader.read(.antigravity, now: now, calendar: calendar)
            #expect(interim.isPartial && interim.activity == first.activity)
            #expect(try Data(contentsOf: ledger) == original)
        }
        let restarted = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledger)
        let cached = try await restarted.read(.antigravity, now: now, calendar: calendar)
        #expect(cached.isPartial && cached.activity == first.activity)
        try write(prefix + "123}]}", to: session)
        let recovered = try await restarted.read(.antigravity, now: now, calendar: calendar)
        #expect(!recovered.isPartial && recovered.activity?.summary?.lifetimeTokens == 123)
    }

    @Test("A corrupt completed usage line marks valid totals as partial and survives a restart")
    func malformedUsageLine() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let ledger = home.appendingPathComponent("Support/token-activity-v1.json")
        let file = home.appendingPathComponent(".claude/projects/project/chat.jsonl")
        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledger)
        let broken = #"{"message":{"usage":{"output_tokens":"#
        try write([broken, claudeRecord("m1", tokens: 15)].joined(separator: "\n"), to: file)
        let result = try await reader.read(.claudeCode, now: now, calendar: calendar)
        #expect(result.isPartial && result.activity?.summary?.lifetimeTokens == 15)
        let restarted = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledger)
        #expect(try await restarted.read(.claudeCode, now: now, calendar: calendar) == result)
        for replacement in [broken, ""] {
            try write(replacement, to: file)
            #expect(try await restarted.read(.claudeCode, now: now, calendar: calendar) == result)
        }
        try write(claudeRecord("m1", tokens: 17), to: file)
        let corrected = try await restarted.read(.claudeCode, now: now, calendar: calendar)
        #expect(!corrected.isPartial && corrected.activity?.summary?.lifetimeTokens == 17)
    }

    @Test("A record that cannot be counted does not stop later totals")
    func updatesLogWithSkippedRecord() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let ledgerURL = home.appendingPathComponent("Support/token-activity-v1.json")
        let transcript = home.appendingPathComponent(".claude/projects/project/chat.jsonl")
        let undated = #"{"message":{"id":"msg_undated","usage":{"output_tokens":5}}}"#
        try write([undated, claudeRecord("msg_1", tokens: 10)].joined(separator: "\n"), to: transcript)
        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledgerURL)
        let first = try await reader.read(.claudeCode, now: now, calendar: calendar)
        #expect(first.isPartial && first.activity?.summary?.lifetimeTokens == 10)

        try write(
            [undated, claudeRecord("msg_1", tokens: 10), claudeRecord("msg_2", tokens: 30)].joined(separator: "\n"),
            to: transcript)
        let second = try await reader.read(.claudeCode, now: now, calendar: calendar)
        #expect(second.isPartial && second.activity?.summary?.lifetimeTokens == 40)
        let restarted = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledgerURL)
        #expect(try await restarted.read(.claudeCode, now: now, calendar: calendar) == second)
    }

    @Test("Antigravity copies of one record count once, and links do not hide the logs beside them")
    func antigravityCountsCopiesOnce() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let brain = home.appendingPathComponent(".gemini/antigravity-cli/brain")
        func record(_ step: Int, tokens: Int) -> String {
            #"{"step_index":\#(step),"created_at":"2024-03-09T17:0\#(step):00Z","input_tokens":\#(tokens)}"#
        }
        for (name, scale) in [("conv-a", 1), ("conv-b", 1), ("conv-c", 10)] {
            let logs = brain.appendingPathComponent("\(name)/.system_generated/logs")
            let records = [record(1, tokens: 100 * scale), record(2, tokens: 20 * scale)]
            try write(records.joined(separator: "\n"), to: logs.appendingPathComponent("transcript.jsonl"))
            try write(records.joined(separator: "\n"), to: logs.appendingPathComponent("transcript_full.jsonl"))
            for (index, text) in records.enumerated() {
                for copy in ["transcript", "transcript_full"] {
                    try write(text, to: logs.appendingPathComponent("chunks/\(copy)/\(index).jsonl"))
                }
            }
        }
        for folder in ["", "conv-a", "conv-b"] {
            try FileManager.default.createSymbolicLink(
                at: brain.appendingPathComponent(folder).appendingPathComponent("0-link"), withDestinationURL: home)
        }

        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil)
        let result = try await reader.read(.antigravity, now: now, calendar: calendar)
        // Equal conversations are still separate conversations.
        #expect(!result.isPartial && result.activity?.summary?.lifetimeTokens == 1_440)
    }

    @Test("Records cut between two parts are complete in the full transcript, and other damage is still reported")
    func recordsCutBetweenParts() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = home.appendingPathComponent(".gemini/antigravity-cli/brain/conv/.system_generated/logs")
        let ledger = home.appendingPathComponent("Support/token-activity-v1.json")
        let transcript = logs.appendingPathComponent("transcript.jsonl")
        let records = (1...3).map {
            #"{"step_index":\#($0),"created_at":"2024-03-09T17:0\#($0):00Z","input_tokens":\#($0 * 10),"output_tokens":5}"#
        }
        let text = records.joined(separator: "\n")
        // Usage fields are on both sides of a cut, and one part has no line break at all.
        let cuts = [0, 159, 200, 249, text.count]
        let parts = zip(cuts, cuts.dropFirst()).map { String(text.dropFirst($0).prefix($1 - $0)) }
        #expect(parts.joined() == text && !parts[2].contains("\n"))
        #expect(parts[0].hasSuffix(#""input_tokens":20,"#) && parts[1].hasPrefix(#""output_tokens""#))
        func writeParts(_ parts: [String]) throws {
            for (index, part) in parts.enumerated() {
                try write(part, to: logs.appendingPathComponent("chunks/transcript/\(index).jsonl"))
            }
        }
        func read() async throws -> LocalTokenUsageResult {
            try await LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledger)
                .read(.antigravity, now: now, calendar: calendar)
        }

        try write(text, to: transcript)
        try writeParts(parts)
        let complete = try await read()
        #expect(!complete.isPartial && complete.activity?.summary?.lifetimeTokens == 75)

        // 3.0.19 saved these parts as damaged. They are read again once.
        var saved = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: ledger)) as? [String: Any])
        var providers = try #require(saved["providers"] as? [String: [String: [String: Any]]])
        providers["antigravity"] = providers["antigravity"]?.mapValues {
            $0.merging(["parserVersion": 1, "skippedRecords": true]) { _, new in new }
        }
        saved["providers"] = providers
        try JSONSerialization.data(withJSONObject: saved).write(to: ledger)
        #expect(try await read() == complete)

        // Damage inside a part is not a cut.
        try writeParts([records[0] + "\n" + #"{"input_tokens":"# + "\n" + records[1], records[2]])
        #expect(try await read().isPartial)
        try writeParts(parts)
        #expect(try await !read().isPartial)

        // Without the full transcript the cut record can be lost.
        try FileManager.default.removeItem(at: transcript)
        try FileManager.default.removeItem(at: ledger)
        #expect(try await read().isPartial)
    }

    @Test("Sessions with identical step indices and dates have independent usage")
    func separateSessions() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent(".gemini/antigravity-cli")
        let record = #"{"step_index":1,"created_at":"2024-03-09T17:01:00Z","input_tokens":10}"#
        for name in ["sessions/a/logs/transcript", "sessions/b/logs/transcript", "chats/a", "chats/b"] {
            try write(record, to: root.appendingPathComponent("\(name).jsonl"))
        }
        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil)
        let result = try await reader.read(.antigravity, now: now, calendar: calendar)
        #expect(result.activity?.summary?.lifetimeTokens == 40)
    }

    @Test("ISO offsets and fractional seconds preserve the local day across midnight")
    func timestampFormats() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let records = [
            #"{"timestamp":"2024-03-09T15:59:59.999999Z","usage":{"input_tokens":7}}"#,
            #"{"timestamp":"2024-03-09T23:59:59.999999999+08:00","usage":{"input_tokens":5}}"#,
            #"{"timestamp":"2024-03-10T00:00:00+08:00","usage":{"input_tokens":11}}"#,
            #"{"timestamp":"2024-03-10T00:00:00.432+0800","usage":{"input_tokens":13}}"#,
            #"{"timestamp":"2024-03-09T16:01:00Z","usage":{"input_tokens":17}}"#,
            #"{"timestamp":"2024-03-10","usage":{"input_tokens":19}}"#
        ]
        try write(records.joined(separator: "\n"), to: home.appendingPathComponent(".claude/projects/p/chat.jsonl"))
        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil)
        let result = try await reader.read(.claudeCode, now: now, calendar: calendar)
        #expect(!result.isPartial)
        #expect(
            result.activity?.dailyUsageBuckets == [
                .init(startDate: "2024-03-09", tokens: 12), .init(startDate: "2024-03-10", tokens: 60)
            ])
    }

    @Test("Repeated earlier message updates do not undo the completed Claude token count")
    func reorderedUsage() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let records = [10, 30, 10].map { claudeRecord("msg_one", tokens: $0) }
        try write(records.joined(separator: "\n"), to: home.appendingPathComponent(".claude/projects/p/chat.jsonl"))
        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil)
        let result = try await reader.read(.claudeCode, now: now, calendar: calendar)
        #expect(result.activity?.summary?.lifetimeTokens == 30)
    }

    @Test("A duplicate written on a later day cannot shrink the completed usage")
    func laterCopy() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent(".claude/projects/p")
        try write(
            #"{"timestamp":"2024-03-09T15:50:00Z","message":{"id":"m","usage":{"input_tokens":30}}}"#,
            to: root.appendingPathComponent("full.jsonl"))
        try write(
            #"{"timestamp":"2024-03-09T16:10:00Z","message":{"id":"m","usage":{"input_tokens":10}}}"#,
            to: root.appendingPathComponent("copy.jsonl"))
        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil)
        let result = try await reader.read(.claudeCode, now: now, calendar: calendar)
        #expect(result.activity?.dailyUsageBuckets == [.init(startDate: "2024-03-09", tokens: 30)])
    }

    @Test("A failed rollback copy must not overwrite the only version 1 ledger")
    func rollbackCopyRequired() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let url = home.appendingPathComponent("Support/token-activity-v1.json")
        let previous = url.appendingPathExtension("previous")
        let old = #"{"version":1,"providers":{}}"#
        try write(old, to: url)
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        try write(claudeRecord("new", tokens: 5), to: home.appendingPathComponent(".claude/projects/p/new.jsonl"))
        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: url)
        let result = try await reader.read(.claudeCode, now: now, calendar: calendar)
        #expect(result.isPartial && result.activity?.summary?.lifetimeTokens == 5)
        #expect(try String(contentsOf: url, encoding: .utf8) == old)
        try FileManager.default.removeItem(at: previous)
        let retried = try await reader.read(.claudeCode, now: now, calendar: calendar)
        #expect(!retried.isPartial && retried.activity?.summary?.lifetimeTokens == 5)
        #expect(try String(contentsOf: previous, encoding: .utf8) == old)
        #expect(try FileManager.default.attributesOfItem(atPath: previous.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test("Upgrading again after a rollback keeps the usage and every earlier ledger")
    func upgradesAfterRollback() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let url = home.appendingPathComponent("Support/token-activity-v1.json")
        let first = url.appendingPathExtension("previous")
        let second = first.appendingPathExtension("2")
        try write(claudeRecord("live", tokens: 5), to: home.appendingPathComponent(".claude/projects/p/a.jsonl"))
        func old(_ tokens: Int) -> String {
            #"{"version":1,"providers":{"claudeCode":{"key":{"rootID":"r","timeZoneIdentifier":"GMT+0800","days":{"2024-03-08":\#(tokens)},"isArchived":true}}}}"#
        }
        // The same ledger is restored twice, then the earlier release adds usage to it.
        for tokens in [100, 100, 250, 250, 100] {
            try write(old(tokens), to: url)
            for _ in 1...2 {
                let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: url)
                let result = try await reader.read(.claudeCode, now: now, calendar: calendar)
                #expect(!result.isPartial && result.activity?.summary?.lifetimeTokens == Int64(tokens + 5))
            }
            #expect(try String(contentsOf: url, encoding: .utf8).contains(#""version":2"#))
        }
        #expect(try String(contentsOf: first, encoding: .utf8) == old(100))
        #expect(try String(contentsOf: second, encoding: .utf8) == old(250))
        #expect(!FileManager.default.fileExists(atPath: first.appendingPathExtension("3").path))

        // Clearing the history removes every copy, even without a current ledger.
        try FileManager.default.removeItem(at: url)
        try FileManager.default.removeItem(at: first)
        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: url)
        #expect(await reader.hasSavedHistory())
        try await reader.clearHistory()
        #expect(await !reader.hasSavedHistory())
        #expect(!FileManager.default.fileExists(atPath: second.path))
    }

    @Test("A version 1 ledger keeps archived usage and stops adding up its copies")
    func upgradesVersionOneLedger() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let ledgerURL = home.appendingPathComponent("Support/token-activity-v1.json")
        func entry(_ tokens: Int, archived: Bool = true) -> String {
            #"{"rootID":"antigravity","timeZoneIdentifier":"GMT+0800","days":{"2024-03-09":\#(tokens)},"isArchived":\#(archived)}"#
        }
        // Two transcripts and the parts of both, a one-part conversation, and
        // an unrelated log that has no copies.
        let entries = [120, 120, 100, 20, 120 - 7, 7, 60, 60, 60, 60, 1_000]
            .enumerated().map { #""key-\#($0.offset)":\#(entry($0.element))"# }
        try write(
            #"{"version":1,"providers":{"antigravity":{\#(entries.joined(separator: ","))}}}"#, to: ledgerURL)
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".gemini/antigravity"), withIntermediateDirectories: true)

        let reader = LocalTokenUsageReader(home: home, claudeConfigDirectory: nil, ledgerURL: ledgerURL)
        let result = try await reader.read(.antigravity, now: now, calendar: calendar)
        #expect(result.hasArchivedHistory && result.includesEstimates && !result.isPartial)
        #expect(result.activity?.summary?.lifetimeTokens == 1_180)

        // The earlier file stays available for the previous release until the history is cleared.
        try write(claudeRecord("msg_new", tokens: 5), to: home.appendingPathComponent(".claude/projects/p/new.jsonl"))
        #expect(
            try await reader.read(.claudeCode, now: now, calendar: calendar).activity?.summary?.lifetimeTokens == 5)
        let previous = ledgerURL.appendingPathExtension("previous")
        #expect(try String(contentsOf: previous, encoding: .utf8).contains(#""version":1"#))
        #expect(try String(contentsOf: ledgerURL, encoding: .utf8).contains(#""version":2"#))
        try await reader.clearHistory()
        #expect(!FileManager.default.fileExists(atPath: previous.path))
        #expect(!FileManager.default.fileExists(atPath: ledgerURL.path))
    }

    @Test("The log finder skips hidden items and packages, and reports unreadable folders")
    func findsLogs() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for path in [
            "a.jsonl", "A.JSONL", "b.json", "notes.txt", ".hidden.jsonl", "deep/er/c.jsonl", ".private/d.jsonl",
            "Tool.app/e.jsonl", "v1.2/f.jsonl"
        ] { try write("{}", to: home.appendingPathComponent("logs/\(path)")) }
        let root = home.appendingPathComponent("logs").path
        let visible = try SessionLogFinder(extensions: ["jsonl"], folders: [], skipsHiddenItems: true).find(in: root)
        #expect(visible.isComplete)
        #expect(
            Set(visible.files.map { $0.relativePath.lowercased() })
                == ["a.jsonl", "deep/er/c.jsonl", "v1.2/f.jsonl"])
        #expect(visible.files.allSatisfy { $0.size == 2 && $0.path == "\(root)/\($0.relativePath)" })
        let selected = try SessionLogFinder(extensions: ["jsonl", "json"], folders: ["er"], skipsHiddenItems: false)
            .find(in: root)
        #expect(selected.files.map(\.relativePath) == ["deep/er/c.jsonl"])

        let locked = home.appendingPathComponent("logs/deep").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked) }
        #expect(
            try !SessionLogFinder(extensions: ["jsonl"], folders: [], skipsHiddenItems: true).find(in: root).isComplete)
    }

    private func claudeRecord(_ id: String, tokens: Int) -> String {
        // Records of the same width keep the log the same length.
        let text =
            #"{"timestamp":"2024-03-09T17:12:00.000Z","message":{"id":"\#(id)","usage":{"output_tokens":\#(tokens)}}}"#
        return text + String(repeating: " ", count: max(0, 140 - text.count))
    }

    private func temporaryHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
}
