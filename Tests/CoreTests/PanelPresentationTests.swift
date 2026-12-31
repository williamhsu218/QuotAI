import Foundation
import Testing

@testable import QuotAICore

private func pool(_ id: String, _ fiveHour: Int?, _ sevenDay: Int?, resets: Date? = nil) -> ProviderQuotaGroup {
    ProviderQuotaGroup(
        id: id, name: id,
        quotas: [
            fiveHour.map { QuotaWindow(kind: .fiveHour, remainingPercent: $0, resetsAt: resets) },
            sevenDay.map { QuotaWindow(kind: .sevenDay, remainingPercent: $0, resetsAt: nil) }
        ].compactMap { $0 })
}

@Test("A collapsed provider shows the group closest to running out")
func lowestGroup() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func lowest(_ groups: [ProviderQuotaGroup], at date: Date?) -> String? {
        ProviderQuotaSnapshot(provider: .antigravity, providerName: "Antigravity", fetchedAt: now, groups: groups)
            .lowestGroup(at: date)?.id
    }
    #expect(lowest([pool("gemini", 76, 61), pool("argon", 41, 88)], at: now) == "argon")
    #expect(lowest([pool("gemini", 76, 30), pool("argon", 41, 88)], at: now) == "gemini")
    #expect(lowest([pool("gemini", 40, 80), pool("argon", 40, 90)], at: now) == "gemini")
    #expect(lowest([pool("gemini", nil, nil), pool("argon", nil, 37)], at: now) == "argon")

    // A window that has already reset no longer counts, except in fixtures without a clock.
    let passed = [pool("gemini", 5, 80, resets: now.addingTimeInterval(-1)), pool("argon", 41, 88)]
    #expect(lowest(passed, at: now) == "argon")
    #expect(lowest(passed, at: nil) == "gemini")
    #expect(lowest([pool("gemini", 5, nil, resets: now)], at: now) == "gemini")
    #expect(lowest([pool("gemini", nil, nil)], at: now) == nil)
    #expect(lowest([], at: now) == nil)
}

@MainActor
@Test("Reset times are shown as time left, then weekday, then date")
func shortResetTimes() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .autoupdatingCurrent
    // Sunday noon.
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 12)))
    func date(day: Int, hour: Int, minute: Int) throws -> Date {
        try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
    }
    #expect(DisplayDateFormatter.shortReset(for: now.addingTimeInterval(20), now: now) == "in 1m")
    #expect(DisplayDateFormatter.shortReset(for: now.addingTimeInterval(48 * 60), now: now) == "in 48m")
    #expect(DisplayDateFormatter.shortReset(for: now.addingTimeInterval(3_600), now: now) == "in 1h")
    #expect(DisplayDateFormatter.shortReset(for: now.addingTimeInterval(7_980), now: now) == "in 2h 13m")
    #expect(DisplayDateFormatter.shortReset(for: try date(day: 28, hour: 12, minute: 0), now: now) == "Mon 12:00")
    #expect(DisplayDateFormatter.shortReset(for: try date(day: 30, hour: 9, minute: 2), now: now) == "Wed 09:02")
    // Seven days ahead is the same weekday, so it needs a date.
    let nextWeek = try #require(calendar.date(byAdding: .day, value: 7, to: now))
    #expect(DisplayDateFormatter.shortReset(for: nextWeek, now: now).contains("Jan 3"))
    #expect(DisplayDateFormatter.shortReset(for: now.addingTimeInterval(-60), now: now).contains("Dec 27"))
    #expect(DisplayDateFormatter.resetSummary(for: now.addingTimeInterval(7_980), now: now) == "Resets in 2h 13m")
    #expect(DisplayDateFormatter.clockTime(now.addingTimeInterval(7_980), now: now) == "14:13")
    #expect(DisplayDateFormatter.clockTime(try date(day: 28, hour: 2, minute: 5), now: now) == "Mon 02:05")
    // Every time in the panel uses the same clock, so an afternoon hour is not "2:05 PM".
    #expect(DisplayDateFormatter.localTime(try date(day: 27, hour: 14, minute: 5)) == "14:05")
    #expect(DisplayDateFormatter.pastDay(now.addingTimeInterval(-3_600), now: now) == nil)
    #expect(DisplayDateFormatter.pastDay(try date(day: 26, hour: 23, minute: 59), now: now) == "Dec 26")
    #expect(DisplayDateFormatter.resetSummary(for: nil, now: now) == "Reset time unknown")
}
