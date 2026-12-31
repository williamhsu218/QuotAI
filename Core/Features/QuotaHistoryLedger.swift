import Foundation

struct QuotaHistoryPoint: Codable, Equatable, Sendable, Identifiable {
    let provider: QuotaProvider
    let providerName: String
    let groupID: String
    let groupName: String
    let window: QuotaKind
    let timestamp: Date
    let remainingPercent: Int
    let resetsAt: Date?

    var id: String {
        [provider.rawValue, groupID, window.rawValue, String(Int(timestamp.timeIntervalSince1970 / 60))]
            .joined(separator: "/")
    }
    var seriesID: String { "\(provider.rawValue)/\(groupID)/\(window.rawValue)" }
    /// Antigravity's third-party pool is no longer shown. Samples recorded before 3.0.22 expire on their own.
    var isRetired: Bool { provider == .antigravity && groupID == "3p" }
    var series: String { [providerName, groupName, window.shortLabel].filter { !$0.isEmpty }.joined(separator: " · ") }
}

/// Keeps up to 30 days of samples. New samples are appended to a small journal,
/// so recording does not load or rewrite the whole history. The journal is
/// merged into the main file when it is long enough.
actor QuotaHistoryLedger {
    private static let maximumBytes = 8 * 1024 * 1024
    private static let journalLimit = 500

    private let url: URL
    private let journalURL: URL
    private let maximumSamples: Int
    private let retention: TimeInterval
    /// The last recorded sample of each series. Nil until the journal is read.
    private var latest: [String: QuotaHistoryPoint]?
    private var journalCount = 0
    /// Shared with the history window via copy-on-write. No full history is
    /// kept while the app is running only in the menu bar.
    private var visiblePoints: [QuotaHistoryPoint]?

    init(url: URL, maximumSamples: Int = 12_000, retention: TimeInterval = 30 * 86_400) {
        self.url = url
        journalURL = url.deletingPathExtension().appendingPathExtension("journal")
        self.maximumSamples = max(1, maximumSamples)
        self.retention = max(60, retention)
    }

    func load(at now: Date = Date()) throws -> [QuotaHistoryPoint] {
        let points = try loadAll(at: now)
        return points.contains(where: \.isRetired) ? points.filter { !$0.isRetired } : points
    }

    private func loadAll(at now: Date) throws -> [QuotaHistoryPoint] {
        if let points = visiblePoints,
            points.first.map({ now.timeIntervalSince($0.timestamp) <= retention }) ?? true,
            points.last.map({ $0.timestamp.timeIntervalSince(now) <= 60 }) ?? true
        {
            return points
        }
        let stored = try storedPoints()
        let points = pruned(stored, at: now)
        if points.count < stored.count { try save(points) }
        // A merge may have emptied the journal. Remember recent observations
        // already present in the main file so a view refresh is still a no-op.
        latest = [:]
        for point in points.reversed().prefix(while: { now.timeIntervalSince($0.timestamp) <= 600 }) {
            let key = point.seriesID
            if latest?[key] == nil { latest?[key] = point }
        }
        visiblePoints = points
        return points
    }

    func release() { visiblePoints = nil }

    @discardableResult
    func record(_ snapshots: [ProviderQuotaSnapshot], at now: Date = Date()) throws -> Bool {
        if latest == nil {
            let journal = try PrivateJSONFile.readLines(QuotaHistoryPoint.self, from: journalURL)
            journalCount = journal.count
            latest = Dictionary(journal.map { ($0.seriesID, $0) }) { _, last in last }
        }
        var added: [String: QuotaHistoryPoint] = [:]
        for snapshot in snapshots where !snapshot.isHistorical {
            guard snapshot.fetchedAt <= now.addingTimeInterval(60),
                now.timeIntervalSince(snapshot.fetchedAt) <= min(600, retention)
            else { continue }
            for group in snapshot.groups {
                for quota in group.quotas where !quota.isExpired(at: now) {
                    let point = QuotaHistoryPoint(
                        provider: snapshot.provider, providerName: snapshot.providerName,
                        groupID: group.id, groupName: group.name, window: quota.kind,
                        timestamp: snapshot.fetchedAt, remainingPercent: quota.remainingPercent,
                        resetsAt: quota.resetsAt)
                    let key = point.seriesID
                    if let last = added[key] ?? latest?[key], last.timestamp.timeIntervalSince(now) <= 60,
                        last == point || last.timestamp > point.timestamp
                    {
                        continue
                    }
                    added[key] = point
                }
            }
        }
        guard !added.isEmpty else { return false }
        let points = added.values.sorted { $0.id < $1.id }
        if journalCount + points.count > Self.journalLimit {
            let merged = pruned(try (visiblePoints ?? storedPoints()) + points, at: now)
            try save(merged)
            if visiblePoints != nil { visiblePoints = merged }
        } else {
            try PrivateJSONFile.appendLines(points, to: journalURL)
            journalCount += points.count
            if let current = visiblePoints, let first = points.map(\.timestamp).min() {
                // Only the last few minutes can change. Replace samples in the
                // same minute using the same rule as a fresh load from disk.
                let boundary = Date(timeIntervalSince1970: floor(first.timeIntervalSince1970 / 60) * 60)
                let split = current.lastIndex { $0.timestamp < boundary }.map { $0 + 1 } ?? 0
                let tail = pruned(Array(current[split...]) + points, at: now)
                let merged = current[..<split] + tail
                visiblePoints = Array(merged.suffix(maximumSamples))
            }
        }
        latest?.merge(added) { _, new in new }
        return true
    }

    func clear() throws {
        for file in [journalURL, url] {
            if unlink(file.path) != 0, errno != ENOENT { throw CocoaError(.fileWriteNoPermission) }
        }
        visiblePoints = nil
        latest = [:]
        journalCount = 0
    }

    private func storedPoints() throws -> [QuotaHistoryPoint] {
        let saved = try PrivateJSONFile.read([QuotaHistoryPoint].self, from: url, maximumBytes: Self.maximumBytes)
        let journal = try PrivateJSONFile.readLines(QuotaHistoryPoint.self, from: journalURL)
        journalCount = journal.count
        return (saved ?? []) + journal
    }

    private func save(_ points: [QuotaHistoryPoint]) throws {
        try PrivateJSONFile.write(points, to: url, maximumBytes: Self.maximumBytes)
        // If this fails, the samples are in both files and still count once.
        if unlink(journalURL.path) != 0, errno != ENOENT { throw CocoaError(.fileWriteNoPermission) }
        journalCount = 0
    }

    private func pruned(_ points: [QuotaHistoryPoint], at now: Date) -> [QuotaHistoryPoint] {
        let range = now.addingTimeInterval(-retention)...now.addingTimeInterval(60)
        var byID: [String: QuotaHistoryPoint] = [:]
        byID.reserveCapacity(points.count)
        for point in points where range.contains(point.timestamp) && (0...100).contains(point.remainingPercent) {
            let key = point.id
            if let newer = byID[key], newer.timestamp > point.timestamp { continue }
            byID[key] = point
        }
        let sorted = byID.sorted { first, second in
            if first.value.timestamp != second.value.timestamp {
                return first.value.timestamp < second.value.timestamp
            }
            return first.key < second.key
        }
        return sorted.suffix(maximumSamples).map(\.value)
    }
}
