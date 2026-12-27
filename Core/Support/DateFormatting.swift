import Foundation

@MainActor
enum DisplayDateFormatter {
    private static let activityFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = L10n.locale
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = L10n.isSimplifiedChinese ? "M月d日 EEE" : "EEE, MMM d"
        return formatter
    }()
    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = L10n.locale
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = L10n.isSimplifiedChinese ? "M月" : "MMM"
        return formatter
    }()
    private static let tokenFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = L10n.locale
        formatter.numberStyle = .decimal
        return formatter
    }()
    static func activityDate(_ date: Date) -> String { activityFormatter.string(from: date) }
    static func activityMonth(_ date: Date) -> String { monthFormatter.string(from: date) }
    static func exactTokens(_ count: Int64) -> String {
        tokenFormatter.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    /// Reset and expiry times follow the Mac's current time zone, including
    /// later system changes, so "Today" matches the user's own calendar day.
    private static let displayCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let monthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.timeZone = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate("MMMdHHmm")
        return formatter
    }()

    private static let localTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.timeZone = .autoupdatingCurrent
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    static func resetText(for date: Date?, now: Date = Date()) -> String {
        guard let date else {
            return L10n.text("date.reset_unknown", fallback: "Reset time unknown")
        }
        if displayCalendar.isDate(date, inSameDayAs: now) {
            return L10n.format(
                "date.reset_today_format",
                fallback: "Resets: Today %@",
                timeFormatter.string(from: date)
            )
        }
        return L10n.format(
            "date.reset_format",
            fallback: "Resets: %@",
            monthDayFormatter.string(from: date)
        )
    }

    private static let weekdayTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "EEE HH:mm"
        return formatter
    }()

    private static let axisDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.timeZone = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    /// The time axis of a chart that covers this many days.
    static func axisLabel(for date: Date, days: Int) -> String {
        switch days {
        case ...1: timeFormatter.string(from: date)
        case ...7: String(weekdayTimeFormatter.string(from: date).prefix { $0 != " " })
        default: axisDayFormatter.string(from: date)
        }
    }

    /// When a window resets, as short as it can be said: the time left within a
    /// day, then the weekday, then the date.
    static func shortReset(for date: Date, now: Date = Date()) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds > 0, seconds < 86_400 {
            // Round up, so a window never appears to reset before it does.
            let minutes = Int((seconds / 60).rounded(.up))
            if minutes < 60 { return L10n.format("date.in_minutes_format", fallback: "in %dm", minutes) }
            if minutes % 60 == 0 { return L10n.format("date.in_hours_format", fallback: "in %dh", minutes / 60) }
            return L10n.format(
                "date.in_hours_minutes_format", fallback: "in %dh %dm", minutes / 60, minutes % 60)
        }
        return dayAndTime(date, now: now)
    }

    /// A time of day, with the weekday or date when it is not today.
    static func clockTime(_ date: Date, now: Date = Date()) -> String {
        displayCalendar.isDate(date, inSameDayAs: now) ? timeFormatter.string(from: date) : dayAndTime(date, now: now)
    }

    static func resetSummary(for date: Date?, now: Date = Date()) -> String {
        guard let date else { return L10n.text("date.reset_unknown", fallback: "Reset time unknown") }
        let short = shortReset(for: date, now: now)
        let seconds = date.timeIntervalSince(now)
        return seconds > 0 && seconds < 86_400
            ? L10n.format("date.resets_in_format", fallback: "Resets %@", short)
            : L10n.format("date.resets_at_format", fallback: "Resets %@", short)
    }

    private static func dayAndTime(_ date: Date, now: Date) -> String {
        let days =
            displayCalendar.dateComponents(
                [.day], from: displayCalendar.startOfDay(for: now), to: displayCalendar.startOfDay(for: date)
            ).day ?? 0
        // The same weekday next week needs its date to be clear.
        return (1...6).contains(days) ? weekdayTimeFormatter.string(from: date) : monthDayFormatter.string(from: date)
    }

    static func expiryText(for date: Date?) -> String {
        guard let date else {
            return L10n.text("reset.expiry_unknown", fallback: "No fixed expiry time")
        }
        return L10n.format(
            "reset.expiry_format",
            fallback: "Expires %@",
            monthDayFormatter.string(from: date)
        )
    }

    static func compactDateTime(_ date: Date?) -> String {
        guard let date else { return "--" }
        return monthDayFormatter.string(from: date)
    }

    static func localTime(_ date: Date) -> String {
        localTimeFormatter.string(from: date)
    }

    static func updatedText(for date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 {
            return L10n.text("date.updated_just_now", fallback: "Updated just now")
        }
        if seconds < 3_600 {
            return L10n.format(
                "date.updated_minutes_format",
                fallback: "Updated %d min ago",
                Int(seconds / 60)
            )
        }
        return L10n.format(
            "date.updated_hours_format",
            fallback: "Updated %d hr ago",
            Int(seconds / 3_600)
        )
    }
}
