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

    init(url: URL, maximumSamples: Int = 12_000, retention: TimeInterval = 30 * 86_400) {
        self.url = url
        journalURL = url.deletingPathExtension().appendingPathExtension("journal")
        self.maximumSamples = max(1, maximumSamples)
        self.retention = max(60, retention)
    }

    func load(at now: Date = Date()) throws -> [QuotaHistoryPoint] {
        let stored = try storedPoints()
        let points = pruned(stored, at: now)
        if points.count < Set(stored.map(\.id)).count { try save(points) }
        return points
    }

    func record(_ snapshots: [ProviderQuotaSnapshot], at now: Date = Date()) throws {
        if latest == nil {
            let journal = try PrivateJSONFile.readLines(QuotaHistoryPoint.self, from: journalURL)
            journalCount = journal.count
            latest = Dictionary(journal.map { ($0.seriesID, $0) }) { _, last in last }
        }
        var added: [String: QuotaHistoryPoint] = [:]
        for snapshot in snapshots where !snapshot.isHistorical {
            guard snapshot.fetchedAt <= now.addingTimeInterval(60),
                now.timeIntervalSince(snapshot.fetchedAt) <= 600
            else { continue }
            for group in snapshot.groups {
                for quota in group.quotas where !quota.isExpired(at: now) {
                    let point = QuotaHistoryPoint(
                        provider: snapshot.provider, providerName: snapshot.providerName,
                        groupID: group.id, groupName: group.name, window: quota.kind,
                        timestamp: snapshot.fetchedAt, remainingPercent: quota.remainingPercent,
                        resetsAt: quota.resetsAt)
                    if latest?[point.seriesID] != point { added[point.seriesID] = point }
                }
            }
        }
        guard !added.isEmpty else { return }
        let points = added.values.sorted { $0.id < $1.id }
        if journalCount + points.count > Self.journalLimit {
            try save(pruned(storedPoints() + points, at: now))
        } else {
            try PrivateJSONFile.appendLines(points, to: journalURL)
            journalCount += points.count
        }
        latest?.merge(added) { _, new in new }
    }

    func clear() throws {
        for file in [journalURL, url] where FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
        latest = [:]
        journalCount = 0
    }

    private func storedPoints() throws -> [QuotaHistoryPoint] {
        let saved = try PrivateJSONFile.read([QuotaHistoryPoint].self, from: url, maximumBytes: Self.maximumBytes)
        return try (saved ?? []) + PrivateJSONFile.readLines(QuotaHistoryPoint.self, from: journalURL)
    }

    private func save(_ points: [QuotaHistoryPoint]) throws {
        try PrivateJSONFile.write(points, to: url, maximumBytes: Self.maximumBytes)
        // If this fails, the samples are in both files and still count once.
        try? FileManager.default.removeItem(at: journalURL)
        journalCount = 0
    }

    private func pruned(_ points: [QuotaHistoryPoint], at now: Date) -> [QuotaHistoryPoint] {
        let valid = points.filter {
            $0.timestamp >= now.addingTimeInterval(-retention) && $0.timestamp <= now.addingTimeInterval(60)
                && (0...100).contains($0.remainingPercent)
        }
        var byID: [String: QuotaHistoryPoint] = [:]
        for point in valid { byID[point.id] = point }
        let sorted = byID.sorted { first, second in
            if first.value.timestamp != second.value.timestamp {
                return first.value.timestamp < second.value.timestamp
            }
            return first.key < second.key
        }
        return sorted.suffix(maximumSamples).map(\.value)
    }
}
