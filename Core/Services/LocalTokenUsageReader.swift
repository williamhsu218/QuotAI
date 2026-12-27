import CoreFoundation
import CryptoKit
import Darwin
import Foundation

struct LocalTokenUsageResult: Equatable, Sendable {
    let activity: TokenActivity?
    let isPartial: Bool
    let hasArchivedHistory: Bool
    let includesEstimates: Bool

    init(activity: TokenActivity?, isPartial: Bool, hasArchivedHistory: Bool = false, includesEstimates: Bool = false) {
        self.activity = activity
        self.isPartial = isPartial
        self.hasArchivedHistory = hasArchivedHistory
        self.includesEstimates = includesEstimates
    }
}

/// Reads local session records for the selected provider and, when configured with
/// a private ledger URL, archives daily token totals for deleted session files so
/// removing a conversation never erases recorded token activity.
///
/// Session logs only grow at the end and can reach gigabytes, so a log is parsed
/// once: later reads continue where the previous one stopped, also after a restart.
actor LocalTokenUsageReader {
    private struct FileStamp: Codable, Equatable {
        let size: Int
        let modifiedMillis: Int64
    }

    private struct DailyMessageUsage: Codable, Equatable {
        let day: String
        let tokens: Int64

        /// Usage for one message is cumulative, so the larger value is the later one.
        func isNewer(than other: DailyMessageUsage) -> Bool { (tokens, day) > (other.tokens, other.day) }
    }

    /// Where parsing stopped, and a check that the text before it is the same.
    private struct ResumePoint: Codable, Equatable {
        let offset: Int
        let fingerprint: UInt64
        /// Parse errors before the resume point survive appends. An unfinished
        /// final line is retried, so its transient error must not be carried over.
        var skippedBeforeOffset: Bool?
    }

    private struct TrackedFile: Codable {
        let rootID: String
        /// Nil when the log could not be read to the end.
        let stamp: FileStamp?
        let timeZoneIdentifier: String
        let days: [String: Int64]
        let messages: [String: DailyMessageUsage]?
        var isArchived = false
        // Not present in version 1 ledgers.
        var resume: ResumePoint?
        var skippedRecords: Bool?
        var identifiesRecords: Bool?
        /// Reparse live files once when message identity or aggregation changes.
        var parserVersion: Int?
    }

    private struct ParsedLog {
        var days: [String: Int64] = [:]
        var messages: [String: DailyMessageUsage] = [:]
        /// Some records can never be counted, such as one without a time.
        var skippedRecords = false
        /// The log ended early, for example because it was replaced meanwhile.
        var isIncomplete = false
        var resume: ResumePoint?
    }

    private struct LogWithoutUsage {
        let stamp: FileStamp
        let skippedRecords: Bool
    }

    private struct DiscoveredFile {
        let log: SessionLogFinder.File
        let rootID: String
        let key: String
    }

    /// What a line needs to be counted, besides its own text.
    private struct LogContext {
        let provider: QuotaProvider
        /// The folder shared by all copies of one Antigravity conversation.
        let conversation: String
        let dates: UsageDates
        /// Whether the log is a part of a full transcript that is also read.
        let isPart: Bool
    }

    private struct LedgerArchive: Codable {
        /// Version 1 added up every copy of an Antigravity record.
        static let currentVersion = 2
        var version: Int = currentVersion
        var providers: [String: [String: TrackedFile]] = [:]
    }

    private struct Totals {
        let days: [String: Int64]
        let hasArchivedHistory: Bool
        let includesEstimates: Bool
    }

    private static let parserVersion = 2
    private static let recordLimit = 16 * 1024 * 1024
    private static let ledgerLimit = 32 * 1024 * 1024
    private static let chunkSize = 1024 * 1024
    /// Smaller logs are read again in full; that costs less than keeping a resume point.
    private static let resumeThreshold = 256 * 1024
    private static let fingerprintLength = 4 * 1024
    private static let ledgerSaveInterval: TimeInterval = 600
    private static let antigravityLogFolders: Set<String> = ["logs", "sessions", "chats"]

    private let home: URL
    private let claudeDirectory: URL?
    private let ledgerURL: URL?
    private var ledger: LedgerArchive?
    /// Used only while there is no readable ledger.
    private var unsavedFiles: [String: [String: TrackedFile]] = [:]
    private var logsWithoutUsage: [String: [String: LogWithoutUsage]] = [:]
    private var totals: [String: Totals] = [:]
    private var ledgerNeedsSave = false
    private var ledgerSavedAt: Date?
    private var usageDates: UsageDates?

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        claudeConfigDirectory: String? = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"],
        ledgerURL: URL? = nil
    ) {
        self.home = home
        claudeDirectory = claudeConfigDirectory.flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath, isDirectory: true)
        }
        self.ledgerURL = ledgerURL
    }

    func hasSavedHistory() -> Bool {
        if let ledger, !ledger.providers.isEmpty { return true }
        guard let ledgerURL else { return false }
        return ([ledgerURL] + Self.previousLedgerURLs(for: ledgerURL)).contains {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    func clearHistory() throws {
        if let ledgerURL {
            for url in Self.previousLedgerURLs(for: ledgerURL) + [ledgerURL] {
                do {
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true else {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    try FileManager.default.removeItem(at: url)
                } catch let error as CocoaError
                    where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
                {
                    // A ledger that was never written is already clear.
                }
            }
        }
        unsavedFiles.removeAll()
        logsWithoutUsage.removeAll()
        totals.removeAll()
        ledger = LedgerArchive()
        ledgerNeedsSave = false
        ledgerSavedAt = nil
    }

    func read(
        _ provider: QuotaProvider, now: Date = Date(), calendar: Calendar = .current
    ) throws -> LocalTokenUsageResult {
        guard provider == .antigravity || provider == .claudeCode else {
            return LocalTokenUsageResult(activity: nil, isPartial: false)
        }
        let dates: UsageDates
        if let usageDates, usageDates.calendar.timeZone == calendar.timeZone {
            dates = usageDates
        } else {
            dates = UsageDates(timeZone: calendar.timeZone)
            usageDates = dates
        }
        var partial = !loadLedger()

        let id = provider.rawValue
        let timeZoneIdentifier = calendar.timeZone.identifier
        let discovery = try discoverFiles(provider, partial: &partial)
        let found = Set(discovery.files.map(\.key))
        var tracked = ledger?.providers[id] ?? unsavedFiles[id] ?? [:]
        var changed = false
        var savesNow = false
        // A canceled read keeps the logs that were already finished.
        defer { if changed { store(tracked, for: id) } }

        for file in discovery.files {
            try Task.checkCancellation()
            let stamp = FileStamp(size: file.log.size, modifiedMillis: Self.millis(file.log.modified))
            let saved = tracked[file.key]
            let isCurrent =
                saved?.timeZoneIdentifier == timeZoneIdentifier
                && saved?.parserVersion == Self.parserVersion
            if isCurrent, let saved, saved.stamp == stamp {
                partial = partial || saved.skippedRecords == true
                if saved.isArchived {
                    tracked[file.key]?.isArchived = false
                    changed = true
                    savesNow = true
                }
                continue
            }
            if saved == nil, let empty = logsWithoutUsage[id]?[file.key], empty.stamp == stamp {
                partial = partial || empty.skippedRecords
                continue
            }
            do {
                let full = Self.fullTranscript(ofPart: file.log.relativePath)
                let context = LogContext(
                    provider: provider,
                    conversation: "\(file.rootID)|\(Self.conversation(of: file.log.relativePath))", dates: dates,
                    isPart: full.map { found.contains(Self.key(provider, file.rootID, $0)) } ?? false)
                let parsed = try Self.parse(
                    file.log, stamp: stamp, context: context, previous: saved, canResume: isCurrent)
                partial = partial || parsed.skippedRecords || parsed.isIncomplete
                // Keep the earlier totals when a log could not be read to the end.
                if parsed.isIncomplete, saved != nil { continue }
                guard !parsed.days.isEmpty || !parsed.messages.isEmpty else {
                    // A damaged replacement with no readable records is not a
                    // valid empty session. Keep the last known usage for retry.
                    if parsed.skippedRecords, saved != nil { continue }
                    if tracked.removeValue(forKey: file.key) != nil { changed = true }
                    if !parsed.isIncomplete {
                        logsWithoutUsage[id, default: [:]][file.key] = LogWithoutUsage(
                            stamp: stamp, skippedRecords: parsed.skippedRecords)
                    }
                    continue
                }
                logsWithoutUsage[id]?[file.key] = nil
                tracked[file.key] = TrackedFile(
                    rootID: file.rootID, stamp: parsed.isIncomplete ? nil : stamp,
                    timeZoneIdentifier: timeZoneIdentifier, days: parsed.days,
                    messages: parsed.messages.isEmpty ? nil : parsed.messages,
                    resume: parsed.resume, skippedRecords: parsed.skippedRecords ? true : nil,
                    identifiesRecords: provider == .antigravity ? true : nil, parserVersion: Self.parserVersion)
                changed = true
                savesNow = savesNow || saved == nil || (parsed.resume != nil && saved?.resume == nil)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                partial = true
            }
        }
        try Task.checkCancellation()

        if let known = logsWithoutUsage[id], known.keys.contains(where: { !found.contains($0) }) {
            logsWithoutUsage[id] = known.filter { found.contains($0.key) }
        }
        for (key, file) in tracked where !file.isArchived && !found.contains(key) {
            if ledger == nil {
                tracked[key] = nil
                changed = true
            } else if discovery.healthyRoots.contains(file.rootID) {
                tracked[key]?.isArchived = true
                changed = true
                savesNow = true
            } else {
                partial = true
            }
        }
        if changed {
            store(tracked, for: id)
            changed = false
        }
        if !saveLedger(now: now, immediately: savesNow) { partial = true }

        let totals = self.totals[id] ?? Self.aggregate(tracked, provider: provider)
        self.totals[id] = totals
        return result(from: totals, isPartial: partial, now: now, dates: dates)
    }

    private func store(_ files: [String: TrackedFile], for id: String) {
        totals[id] = nil
        if ledger == nil {
            unsavedFiles[id] = files
        } else {
            ledger?.providers[id] = files.isEmpty ? nil : files
            ledgerNeedsSave = true
        }
    }

    /// The first copy has no number. Later ones exist only after a rollback.
    private static func previousLedgerURLs(for ledgerURL: URL) -> [URL] {
        let first = ledgerURL.appendingPathExtension("previous")
        return [first] + (2...9).map { first.appendingPathExtension("\($0)") }
    }

    /// Earlier releases cannot read the new version, so keep their file. After a
    /// rollback it can differ from the copy of the first upgrade. Keep both then,
    /// because either one can have usage that the other does not.
    private static func preserveLedger(_ ledgerURL: URL) throws {
        for copy in previousLedgerURLs(for: ledgerURL) {
            do {
                return try PrivateJSONFile.preserve(ledgerURL, at: copy, maximumBytes: ledgerLimit)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Returns false when a ledger exists but cannot be read. It is then left
    /// unchanged on disk and tried again on the next read.
    private func loadLedger() -> Bool {
        guard let ledgerURL, ledger == nil else { return true }
        do {
            var loaded =
                try PrivateJSONFile.read(LedgerArchive.self, from: ledgerURL, maximumBytes: Self.ledgerLimit)
                ?? LedgerArchive()
            guard (1...LedgerArchive.currentVersion).contains(loaded.version) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if loaded.version < LedgerArchive.currentVersion { try Self.preserveLedger(ledgerURL) }
            loaded.version = LedgerArchive.currentVersion
            for (id, files) in unsavedFiles {
                loaded.providers[id, default: [:]].merge(files) { _, current in current }
                totals[id] = nil
                ledgerNeedsSave = true
            }
            unsavedFiles.removeAll()
            ledger = loaded
            return true
        } catch {
            return false
        }
    }

    /// An active log changes on every read. Its totals can be rebuilt from the
    /// log, so they are written less often than an archived conversation.
    private func saveLedger(now: Date, immediately: Bool) -> Bool {
        guard ledgerNeedsSave, let ledger, let ledgerURL else { return true }
        if !immediately, let ledgerSavedAt, now >= ledgerSavedAt,
            now.timeIntervalSince(ledgerSavedAt) < Self.ledgerSaveInterval
        {
            return true
        }
        do {
            try PrivateJSONFile.write(ledger, to: ledgerURL, maximumBytes: Self.ledgerLimit)
            ledgerNeedsSave = false
            ledgerSavedAt = now
            return true
        } catch {
            ledgerSavedAt = nil
            return false
        }
    }

    private func result(
        from totals: Totals, isPartial: Bool, now: Date, dates: UsageDates
    ) -> LocalTokenUsageResult {
        let today = dates.dayKey(now)
        let buckets = totals.days.keys.filter { $0 <= today }.sorted().map {
            DailyUsageBucket(startDate: $0, tokens: totals.days[$0, default: 0])
        }
        guard !buckets.isEmpty else {
            return LocalTokenUsageResult(
                activity: nil, isPartial: isPartial, hasArchivedHistory: totals.hasArchivedHistory)
        }
        let summary = AccountTokenUsageSummary(
            lifetimeTokens: buckets.reduce(0) { Self.sum($0, $1.tokens) },
            currentStreakDays: currentStreak(totals.days, now: now, dates: dates),
            peakDailyTokens: buckets.map(\.tokens).max())
        return LocalTokenUsageResult(
            activity: TokenActivity(dailyUsageBuckets: buckets, summary: summary),
            isPartial: isPartial,
            hasArchivedHistory: totals.hasArchivedHistory, includesEstimates: totals.includesEstimates)
    }

    private static func aggregate(_ files: [String: TrackedFile], provider: QuotaProvider) -> Totals {
        var days: [String: Int64] = [:]
        var hasArchivedHistory = false
        var includesEstimates = false
        if provider == .antigravity {
            let oldFiles = files.values.filter { $0.identifiesRecords != true }
            days = totalsWithoutCopies(oldFiles)
            includesEstimates = !days.isEmpty
            hasArchivedHistory = includesEstimates && oldFiles.contains(where: \.isArchived)
        }
        // Copies of a transcript share record IDs, so each ID counts once.
        var messages: [String: (usage: DailyMessageUsage, archived: Bool)] = [:]
        for file in files.values where provider != .antigravity || file.identifiesRecords == true {
            for (day, tokens) in file.days where tokens > 0 {
                days[day] = sum(days[day, default: 0], tokens)
                hasArchivedHistory = hasArchivedHistory || file.isArchived
            }
            for (id, usage) in file.messages ?? [:] where usage.tokens > 0 {
                if let old = messages[id], !usage.isNewer(than: old.usage) {
                    if usage == old.usage, old.archived, !file.isArchived { messages[id] = (usage, false) }
                    continue
                }
                messages[id] = (usage, file.isArchived)
            }
        }
        for (usage, archived) in messages.values {
            days[usage.day] = sum(days[usage.day, default: 0], usage.tokens)
            hasArchivedHistory = hasArchivedHistory || archived
        }
        return Totals(days: days, hasArchivedHistory: hasArchivedHistory, includesEstimates: includesEstimates)
    }

    /// Antigravity writes each record to two transcripts and to the parts of
    /// both. Version 1 ledgers kept a daily total for each of these files but
    /// not which conversation it belonged to. Both transcripts have the same
    /// totals, so equal totals are one conversation, and the parts are left out.
    private static func totalsWithoutCopies(_ files: [TrackedFile]) -> [String: Int64] {
        struct Usage: Hashable {
            let rootID: String
            let days: [String: Int64]
        }
        let copiesPerConversation = 4
        let groups = Dictionary(grouping: files) { Usage(rootID: $0.rootID, days: $0.days) }
        var totals: [String: Int64] = [:]
        var unmatched: [String: Int64] = [:]
        var expectedParts: [String: Int64] = [:]
        for (usage, copies) in groups {
            for (day, tokens) in usage.days where tokens > 0 {
                guard copies.count > 1 else {
                    unmatched[day] = sum(unmatched[day, default: 0], tokens)
                    continue
                }
                let conversations = (copies.count + copiesPerConversation - 1) / copiesPerConversation
                for _ in 0..<conversations { totals[day] = sum(totals[day, default: 0], tokens) }
                for _ in 0..<max(0, copiesPerConversation - copies.count) {
                    expectedParts[day] = sum(expectedParts[day, default: 0], tokens)
                }
            }
        }
        // Anything beyond the expected parts is usage of its own.
        for (day, tokens) in unmatched where tokens > expectedParts[day, default: 0] {
            totals[day] = sum(totals[day, default: 0], tokens - expectedParts[day, default: 0])
        }
        return totals
    }

    private static func conversation(of relativePath: String) -> String {
        let components = relativePath.split(separator: "/")
        let folders = components.dropLast()
        // The conversation can be *inside* sessions/ or chats/. Only strip the
        // shared transcript and chunk suffix, preserving the conversation ID.
        if let end = folders.firstIndex(where: { $0 == "logs" || $0 == "chunks" }) {
            return folders[..<end].joined(separator: "/")
        }
        if folders.last == "sessions" || folders.last == "chats" {
            return relativePath
        }
        return folders.joined(separator: "/")
    }

    /// Antigravity also saves a transcript in parts: "logs/chunks/transcript/3.jsonl"
    /// is a part of "logs/transcript.jsonl".
    private static func fullTranscript(ofPart relativePath: String) -> String? {
        let components = relativePath.split(separator: "/")
        guard components.count > 3, components[components.count - 3] == "chunks" else { return nil }
        return (components.dropLast(3) + [components[components.count - 2] + ".jsonl"]).joined(separator: "/")
    }

    private static func key(_ provider: QuotaProvider, _ rootID: String, _ relativePath: String) -> String {
        digest("\(provider.rawValue)|\(rootID)|\(relativePath)")
    }

    private func discoverFiles(
        _ provider: QuotaProvider, partial: inout Bool
    ) throws -> (files: [DiscoveredFile], healthyRoots: Set<String>) {
        let roots: [(id: String, url: URL)]
        let finder: SessionLogFinder
        if provider == .claudeCode {
            let root = (claudeDirectory ?? home.appendingPathComponent(".claude")).appendingPathComponent("projects")
            roots = [("claude:" + Self.digest(root.standardizedFileURL.path), root)]
            finder = SessionLogFinder(extensions: ["jsonl"], folders: [], skipsHiddenItems: true)
        } else {
            roots = [
                ("antigravity", home.appendingPathComponent(".gemini/antigravity")),
                ("antigravity-cli", home.appendingPathComponent(".gemini/antigravity-cli")),
                ("antigravity-ide", home.appendingPathComponent(".antigravity-ide"))
            ]
            // Antigravity stores its request logs below hidden directories.
            finder = SessionLogFinder(
                extensions: ["jsonl", "json"], folders: Self.antigravityLogFolders, skipsHiddenItems: false)
        }

        var files: [DiscoveredFile] = []
        var healthyRoots: Set<String> = []
        for (rootID, root) in roots {
            guard FileManager.default.fileExists(atPath: root.path) else { continue }
            // Do not follow redirected session trees into unrelated directories.
            guard root.standardizedFileURL.path == root.resolvingSymlinksInPath().path else {
                partial = true
                continue
            }
            do {
                let found = try finder.find(in: root.path)
                for log in found.files {
                    let key = Self.key(provider, rootID, log.relativePath)
                    files.append(DiscoveredFile(log: log, rootID: rootID, key: key))
                }
                if found.isComplete { healthyRoots.insert(rootID) } else { partial = true }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                partial = true
            }
        }
        return (files, healthyRoots)
    }

    private static func millis(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }

    private static func digest(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
    }

    private static func parse(
        _ log: SessionLogFinder.File, stamp: FileStamp, context: LogContext, previous saved: TrackedFile?,
        canResume: Bool
    ) throws -> ParsedLog {
        let descriptor = open(log.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
            stamp.size >= 0, status.st_size >= stamp.size
        else { throw CocoaError(.fileReadUnknown) }

        var parsed = ParsedLog()
        guard stamp.size > 0 else {
            parsed.isIncomplete = saved != nil
            return parsed
        }
        if log.path.lowercased().hasSuffix(".json") {
            // A session document may be truncated and rewritten in place.
            // Never replace good totals with a half-written or oversized file.
            guard stamp.size <= recordLimit else {
                parsed.isIncomplete = true
                return parsed
            }
            let data = bytes(descriptor, from: 0, count: stamp.size)
            let decoded = data.withUnsafeBytes {
                consume($0, context: context, into: &parsed, validateDocument: saved != nil)
            }
            parsed.isIncomplete = data.count < stamp.size || (!decoded && (saved != nil || parsed.skippedRecords))
            return parsed
        }

        var position = 0
        // A log that did not grow but has a new date was edited in place.
        if canResume, let saved, let savedSize = saved.stamp?.size, stamp.size > savedSize, let resume = saved.resume,
            resume.offset >= resumeThreshold, resume.offset <= savedSize,
            fingerprint(descriptor, before: resume.offset) == resume.fingerprint
        {
            position = resume.offset
            parsed.days = saved.days
            parsed.messages = saved.messages ?? [:]
            parsed.skippedRecords = resume.skippedBeforeOffset ?? (saved.skippedRecords == true)
        }

        // Read up to the size seen at discovery even if the agent is still
        // appending, and bound each line.
        let buffer = UnsafeMutableRawBufferPointer.allocate(
            byteCount: min(chunkSize, stamp.size - position), alignment: 16)
        defer { buffer.deallocate() }
        guard let base = buffer.baseAddress else { return parsed }
        var lineStart = position
        var pending = Data()
        var droppingLine = false
        while position < stamp.size {
            try Task.checkCancellation()
            let count = pread(descriptor, base, min(chunkSize, stamp.size - position), off_t(position))
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            var start = 0
            while start < count, let newline = memchr(base + start, 0x0A, count - start) {
                let length = UnsafeRawPointer(newline) - UnsafeRawPointer(base + start)
                let fragment = UnsafeRawBufferPointer(start: base + start, count: length)
                let isCut = context.isPart && lineStart == 0
                if droppingLine {
                    droppingLine = false
                } else if pending.count + length > recordLimit {
                    parsed.skippedRecords = true
                } else if pending.isEmpty {
                    _ = consume(fragment, context: context, into: &parsed, isCut: isCut)
                } else {
                    pending.append(contentsOf: fragment)
                    pending.withUnsafeBytes { _ = consume($0, context: context, into: &parsed, isCut: isCut) }
                }
                pending.removeAll(keepingCapacity: true)
                start += length + 1
                lineStart = position + start
            }
            if start < count, !droppingLine {
                if pending.count + count - start > recordLimit {
                    pending.removeAll(keepingCapacity: false)
                    droppingLine = true
                    parsed.skippedRecords = true
                } else {
                    pending.append(contentsOf: UnsafeRawBufferPointer(start: base + start, count: count - start))
                }
            }
            position += count
        }
        parsed.isIncomplete = position < stamp.size
        // The last line may still be written. Count it if it is complete, and
        // otherwise start with it next time.
        let skippedBeforeTail = parsed.skippedRecords
        if !pending.isEmpty,
            pending.withUnsafeBytes({ consume($0, context: context, into: &parsed, isCut: context.isPart) })
        {
            lineStart = position
        }
        if !parsed.isIncomplete, lineStart >= resumeThreshold {
            parsed.resume = fingerprint(descriptor, before: lineStart).map {
                ResumePoint(
                    offset: lineStart, fingerprint: $0,
                    skippedBeforeOffset: lineStart < position ? skippedBeforeTail : nil)
            }
        }
        return parsed
    }

    private static func bytes(_ descriptor: Int32, from offset: Int, count: Int) -> Data {
        var data = Data(count: count)
        var filled = 0
        data.withUnsafeMutableBytes { buffer in
            while filled < count, let base = buffer.baseAddress {
                let read = pread(descriptor, base + filled, count - filled, off_t(offset + filled))
                if read < 0, errno == EINTR { continue }
                guard read > 0 else { break }
                filled += read
            }
        }
        return filled == count ? data : data.prefix(filled)
    }

    /// Covers the start of the log and the text right before the offset.
    private static func fingerprint(_ descriptor: Int32, before offset: Int) -> UInt64? {
        let length = min(fingerprintLength, offset)
        let head = bytes(descriptor, from: 0, count: length)
        let tail = bytes(descriptor, from: offset - length, count: length)
        guard head.count == length, tail.count == length else { return nil }
        return SHA256.hash(data: head + tail).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    private static let claudeMarkers = [marker("usage")]
    private static let antigravityMarkers = [
        "usage", "tokens", "usageMetadata",
        "total_tokens", "totalTokens", "totalTokenCount", "prompt_tokens", "promptTokenCount",
        "input_tokens", "output_tokens", "inputTokens", "outputTokens"
    ].map(marker)

    private static func marker(_ name: String) -> [UInt8] { Array("\"\(name)\"".utf8) }

    /// Returns whether the line was a complete record that may have usage.
    /// Parts are split by size, so their first and last line can be one half of
    /// a record. The full transcript has all of it, and nothing is missing.
    private static func consume(
        _ line: UnsafeRawBufferPointer, context: LogContext, into parsed: inout ParsedLog,
        validateDocument: Bool = false, isCut: Bool = false
    ) -> Bool {
        guard let start = line.baseAddress, !line.isEmpty else { return false }
        // Most transcript rows contain only prompts or tool output.
        let markers = context.provider == .claudeCode ? claudeMarkers : antigravityMarkers
        guard validateDocument || markers.contains(where: { memmem(start, line.count, $0, $0.count) != nil })
        else { return false }
        // Foundation's temporary objects would otherwise stay until the whole
        // log is read, which is gigabytes for a long session.
        return autoreleasepool {
            let data = Data(
                bytesNoCopy: UnsafeMutableRawPointer(mutating: start), count: line.count, deallocator: .none)
            guard let json = try? JSONSerialization.jsonObject(with: data) else {
                if !isCut { parsed.skippedRecords = true }
                return false
            }
            collect(json, context: context, into: &parsed)
            return true
        }
    }

    private static func collect(
        _ value: Any, context: LogContext, into parsed: inout ParsedLog
    ) {
        if let records = value as? [Any] {
            for record in records { collect(record, context: context, into: &parsed) }
            return
        }
        guard let record = value as? [String: Any] else { return }
        if let records = record["messages"] as? [Any] {
            collect(records, context: context, into: &parsed)
            return
        }
        let message = record["message"] as? [String: Any]
        let payload =
            context.provider == .claudeCode
            ? (message ?? record)
            : (message ?? record["data"] as? [String: Any] ?? record["payload"] as? [String: Any] ?? record)
        let counters: [String: Any]
        if let nested = payload["usage"] as? [String: Any] {
            counters = nested
        } else if context.provider == .antigravity {
            counters = payload["tokens"] as? [String: Any] ?? payload["usageMetadata"] as? [String: Any] ?? payload
        } else {
            return
        }
        let tokens = total(counters)
        guard tokens > 0 else { return }
        guard let date = context.dates.timestamp(record) ?? context.dates.timestamp(payload) else {
            parsed.skippedRecords = true
            return
        }
        let day = context.dates.dayKey(date)
        if let id = recordID(record: record, payload: payload, date: date, context: context) {
            // Claude writes cumulative usage for successive updates to one message.
            let usage = DailyMessageUsage(day: day, tokens: tokens)
            if let previous = parsed.messages[id], !usage.isNewer(than: previous) { return }
            parsed.messages[id] = usage
        } else {
            parsed.days[day] = sum(parsed.days[day, default: 0], tokens)
        }
    }

    private static func recordID(
        record: [String: Any], payload: [String: Any], date: Date, context: LogContext
    ) -> String? {
        if context.provider == .claudeCode {
            guard let id = payload["id"] as? String, !id.isEmpty else { return nil }
            return digest(id)
        }
        guard let number = (record["step_index"] ?? payload["step_index"]) as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID(), let step = UInt64(number.stringValue)
        else { return nil }
        // Copies are in the same conversation, so a short digest is enough.
        return String(digest("\(context.conversation)|\(step)|\(millis(date))").prefix(16))
    }

    private static func total(_ counters: [String: Any]) -> Int64 {
        func count(_ keys: String...) -> Int64? {
            keys.lazy.compactMap { key -> Int64? in
                guard let number = counters[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                    let value = Int64(number.stringValue), value >= 0
                else { return nil }
                return value
            }.first
        }
        if let total = count("total_tokens", "totalTokens", "totalTokenCount", "total") { return total }
        if let prompt = count("promptTokenCount") {
            let output = count("candidatesTokenCount") ?? 0
            return sum(sum(prompt, output), count("thoughtsTokenCount", "thoughts") ?? 0)
        }
        if let prompt = count("prompt_tokens") {
            return sum(prompt, count("completion_tokens") ?? 0)
        }
        let input = count("input_tokens", "inputTokens", "input") ?? 0
        let output = count("output_tokens", "outputTokens", "output") ?? 0
        let cacheRead = count("cache_read_input_tokens", "cache_read_tokens", "cacheReadTokens") ?? 0
        let cacheWrite = count("cache_creation_input_tokens", "cache_creation_tokens", "cacheCreationTokens") ?? 0
        let cache = count("cached") == nil ? cacheRead : 0
        return sum(sum(input, output), sum(cache, cacheWrite))
    }

    private static func sum(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : value
    }

    private func currentStreak(_ days: [String: Int64], now: Date, dates: UsageDates) -> Int {
        var date = now
        if days[dates.dayKey(date)] == nil,
            let yesterday = dates.calendar.date(byAdding: .day, value: -1, to: date)
        {
            date = yesterday
        }
        var streak = 0
        while days[dates.dayKey(date), default: 0] > 0 {
            streak += 1
            guard let previous = dates.calendar.date(byAdding: .day, value: -1, to: date) else { break }
            date = previous
        }
        return streak
    }
}

private struct UsageDates {
    let calendar: Calendar
    private let day: DateFormatter
    private let iso = Date.ISO8601FormatStyle()
    private let isoFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    init(timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
        day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.calendar = calendar
        day.timeZone = timeZone
        day.dateFormat = "yyyy-MM-dd"
    }

    func dayKey(_ date: Date) -> String {
        // DateFormatter can round the last fraction of a second to midnight.
        day.string(from: Date(timeIntervalSinceReferenceDate: floor(date.timeIntervalSinceReferenceDate)))
    }

    func timestamp(_ record: [String: Any]) -> Date? {
        for key in ["timestamp", "created_at", "createdAt", "time", "date"] {
            if let text = record[key] as? String {
                // Older macOS releases require selecting the fractional form
                // explicitly. Avoid trying two expensive formatters per record.
                if let dot = text.firstIndex(of: ".") {
                    // Ledger identities use milliseconds. Trim finer precision
                    // before converting to Double so .999999999 never rolls over.
                    let fraction = text[text.index(after: dot)...].prefix(while: \.isNumber)
                    let stamp =
                        fraction.count > 3
                        ? String(text[..<fraction.prefix(3).endIndex] + text[fraction.endIndex...]) : text
                    if let date = try? isoFractional.parse(stamp) { return date }
                } else if let date = try? iso.parse(text) {
                    return date
                }
                if text.count == 10, let date = day.date(from: text) { return date }
            } else if let number = record[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
                let value = number.doubleValue
                if value.isFinite, value >= 0, value < 100_000_000_000_000 {
                    return Date(timeIntervalSince1970: value >= 100_000_000_000 ? value / 1_000 : value)
                }
            }
        }
        return nil
    }
}
