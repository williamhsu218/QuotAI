import Foundation

/// Thirty days of made-up quota history: used by day, refilled at each reset.
enum QuotaHistoryFixtures {
    static func points(minutesApart: Int = 20) -> [QuotaHistoryPoint] {
        let now = Date()
        let sources: [(QuotaProvider, String, String, String, Double)] = [
            (.codex, "Codex", "codex", "", 0.42), (.claudeCode, "Claude Code", "claude", "", 1.25),
            (.antigravity, "Antigravity", "gemini", "Gemini", 0.5), (.antigravity, "Antigravity", "3p", "Claude", 0.7)
        ]
        let step = Double(minutesApart) * 60
        let count = Int(30 * 86_400 / step)
        var points: [QuotaHistoryPoint] = []
        for (offset, source) in sources.enumerated() {
            for index in 0...count {
                let date = now.addingTimeInterval(-Double(count - index) * step)
                let seconds = date.timeIntervalSince1970 + Double(offset) * 50_000
                let hour = Double(Calendar.current.component(.hour, from: date))
                let isWorking = (9..<19).contains(hour)
                let session = (seconds / 18_000).rounded(.down) * 18_000
                let week = (seconds / 604_800).rounded(.down) * 604_800
                let pace = source.4 * (0.6 + Double(Int(session / 18_000) % 5) * 0.16)
                let used = isWorking ? (seconds - session) / 18_000 * 100 * pace : 0
                let shift = Double(offset) * 50_000
                for (kind, percent, reset) in [
                    (QuotaKind.fiveHour, 100 - used, session + 18_000),
                    (.sevenDay, 100 - (seconds - week) / 604_800 * 70 * source.4, week + 604_800)
                ] {
                    points.append(
                        QuotaHistoryPoint(
                            provider: source.0, providerName: source.1, groupID: source.2, groupName: source.3,
                            window: kind, timestamp: date, remainingPercent: min(100, max(0, Int(percent))),
                            resetsAt: Date(timeIntervalSince1970: reset - shift)))
                }
            }
        }
        return Array(points.sorted { $0.timestamp < $1.timestamp }.suffix(12_000))
    }
}
