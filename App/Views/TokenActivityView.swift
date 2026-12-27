import SwiftUI

/// Today's tokens on one line. It opens to the 18-week activity grid.
struct TokenActivityView: View {
    let activity: TokenActivity
    var source: String?
    var localUsage: LocalTokenUsageResult?
    var isHistorical = false
    @AppStorage(DefaultsKey.tokenActivityExpanded) private var isExpanded = false
    @Environment(\.quotaPanelVisible) private var panelVisible
    @State private var today = Calendar.current.startOfDay(for: Date())

    var body: some View {
        TokenActivityContent(
            activity: activity, source: source, localUsage: localUsage,
            isHistorical: isHistorical, isExpanded: isExpanded, today: today
        ) { isExpanded.toggle() }
        .id(today)
        // A quiet session may have the same totals on both sides of midnight.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in updateDay() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in updateDay() }
        .onChange(of: panelVisible) { if panelVisible { updateDay() } }
    }

    private func updateDay() {
        let start = Calendar.current.startOfDay(for: Date())
        if today != start { today = start }
    }
}

private struct TokenActivityContent: View {
    let activity: TokenActivity
    let source: String?
    let localUsage: LocalTokenUsageResult?
    let isHistorical: Bool
    let isExpanded: Bool
    let toggle: () -> Void
    private var isPartial: Bool { localUsage?.isPartial == true }

    @AppStorage(DefaultsKey.tokenActivityTheme) private var storedTheme = TokenActivityTheme.defaultTheme.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredDay: ActivityDay?

    private static let weeksCount = 18
    private static let gridWidth: CGFloat = 300
    private static let cellGap: CGFloat = 3
    private static let cellSize = (gridWidth - CGFloat(weeksCount - 1) * cellGap) / CGFloat(weeksCount)

    private let weeks: [ActivityWeek]
    private let recentDays: [ActivityDay]
    private let maxTokens: Int64

    init(
        activity: TokenActivity, source: String?, localUsage: LocalTokenUsageResult?,
        isHistorical: Bool, isExpanded: Bool, today: Date, toggle: @escaping () -> Void
    ) {
        self.activity = activity
        self.source = source
        self.localUsage = localUsage
        self.isHistorical = isHistorical
        self.isExpanded = isExpanded
        self.toggle = toggle
        // Fourteen days span at most three calendar weeks. Build the full
        // 18-week heatmap only when the user opens it.
        weeks = activity.activityWeeks(count: isExpanded ? Self.weeksCount : 3, endingOn: today)
        recentDays = Array(weeks.suffix(3).flatMap(\.days).filter { !$0.isFuture }.suffix(14))
        maxTokens =
            isExpanded
            ? max(
                1, activity.dailyUsageBuckets.lazy.map(\.tokens).max() ?? 0,
                activity.summary?.peakDailyTokens ?? 0) : 1
    }

    private var palette: TokenActivityPalette {
        TokenActivityPalette(
            theme: TokenActivityTheme(storedValue: storedTheme),
            colorScheme: colorScheme, increasedContrast: contrast == .increased)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.compact) {
            Button {
                hoveredDay = nil
                toggle()
            } label: {
                summaryRow.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(source ?? "")
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(
                [L10n.text("usage.today_tokens", fallback: "Tokens today"), todayText, note, source]
                    .compactMap { $0 }.joined(separator: ", ")
            )
            .accessibilityValue(
                isExpanded
                    ? L10n.text("panel.expanded", fallback: "Expanded")
                    : L10n.text("panel.collapsed", fallback: "Collapsed")
            )
            .accessibilityAction { toggle() }
            .accessibilityIdentifier("usage.toggle")

            if isExpanded {
                VStack(alignment: .leading, spacing: 5) {
                    monthLabels
                    grid
                    if let source {
                        Text(source)
                            .font(.system(size: AppTheme.TypeSize.small))
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 3)
                    }
                }
            }
        }
    }

    private var summaryRow: some View {
        HStack(spacing: AppTheme.Spacing.medium) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L10n.text("usage.today_tokens", fallback: "Tokens today"))
                        .font(.system(size: AppTheme.TypeSize.cardTitle, weight: .medium))
                    Text(todayText)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(AppTheme.primaryText)
                if let note {
                    // A long streak must not push the total out of the row.
                    ViewThatFits(in: .horizontal) {
                        Text(note)
                        if let shortNote { Text(shortNote) }
                    }
                    .font(.system(size: AppTheme.TypeSize.small))
                    .monospacedDigit()
                    .foregroundStyle(isPartial ? AppTheme.quotaAttention.text : AppTheme.secondaryText)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            if isExpanded {
                hoveredDayText
            } else {
                recentBars
            }

            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AppTheme.hintText)
        }
    }

    private var todayText: String {
        guard let today = recentDays.last, today.isToday else { return "--" }
        return amount(for: today)
    }

    private func missing(_ day: ActivityDay) -> Bool {
        guard day.tokens == 0, isPartial || (day.isToday && localUsage == nil) else { return false }
        return !activity.dailyUsageBuckets.contains { $0.startDate == day.dateString }
    }

    private func amount(for day: ActivityDay) -> String {
        missing(day) ? "--" : Self.compact(day.formattedTokens)
    }

    private var note: String? {
        if isPartial { return L10n.text("usage.partial", fallback: "Incomplete data") }
        if isHistorical { return L10n.text("widget.historical", fallback: "Previous query") }
        return totals(
            streak: streakDays.map {
                L10n.format(
                    $0 == 1 ? "usage.streak_single_format" : "usage.streak_format",
                    fallback: "%d-day streak", $0)
            })
    }

    private var shortNote: String? {
        guard !isPartial, !isHistorical, let streakDays else { return nil }
        return totals(streak: L10n.format("usage.streak_short_format", fallback: "%dd streak", streakDays))
    }

    private var streakDays: Int? {
        activity.summary?.currentStreakDays.flatMap { $0 > 0 ? $0 : nil }
    }

    private func totals(streak: String?) -> String? {
        let lifetime = activity.summary?.formattedLifetimeTokens.map {
            L10n.format(
                "usage.lifetime_format", fallback: "Total %@",
                (localUsage?.includesEstimates == true ? "≈" : "") + Self.compact($0))
        }
        let parts = [streak, lifetime].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func compact(_ tokens: String) -> String {
        tokens.replacingOccurrences(of: ".0 ", with: "").replacingOccurrences(of: " ", with: "")
    }

    /// The last two weeks, scaled to their own highest day.
    private var recentBars: some View {
        let peak = max(1, recentDays.map(\.tokens).max() ?? 1)
        return HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(recentDays) { day in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(palette.accent.opacity(day.isToday ? 1 : 0.42))
                    .frame(width: 5, height: max(2, 26 * CGFloat(day.tokens) / CGFloat(peak)))
            }
        }
        .frame(height: 26, alignment: .bottom)
    }

    @ViewBuilder
    private var hoveredDayText: some View {
        if let day = hoveredDay {
            VStack(alignment: .trailing, spacing: 2) {
                Text(amount(for: day))
                    .font(.system(size: AppTheme.TypeSize.caption, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.primaryText)
                Text(DisplayDateFormatter.activityDate(day.date))
                    .font(.system(size: AppTheme.TypeSize.small))
                    .foregroundStyle(AppTheme.secondaryText)
            }
            .monospacedDigit()
            .lineLimit(1)
        }
    }

    private var monthLabels: some View {
        ZStack(alignment: .leading) {
            ForEach(Array(weeks.enumerated()), id: \.element.id) { index, week in
                if index <= Self.weeksCount - 3,
                    let day = week.days.first(where: {
                        Calendar(identifier: .gregorian).component(.day, from: $0.date) == 1
                    })
                {
                    Text(DisplayDateFormatter.activityMonth(day.date))
                        .font(.system(size: 10))
                        .foregroundStyle(AppTheme.secondaryText)
                        .offset(x: CGFloat(index) * (Self.cellSize + Self.cellGap))
                }
            }
        }
        .frame(width: Self.gridWidth, height: 12, alignment: .leading)
        .accessibilityHidden(true)
    }

    private var grid: some View {
        HStack(spacing: Self.cellGap) {
            ForEach(weeks) { week in
                VStack(spacing: Self.cellGap) {
                    ForEach(week.days) { dayCell($0) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("usage.accessibility_grid", fallback: "Token activity grid"))
    }

    @ViewBuilder
    private func dayCell(_ day: ActivityDay) -> some View {
        if day.isFuture {
            Color.clear.frame(width: Self.cellSize, height: Self.cellSize)
        } else {
            let isHovered = hoveredDay?.id == day.id
            let help = helpText(for: day)
            TokenActivitySwatch(
                level: level(for: day.tokens), palette: palette, cornerRadius: 2.5,
                emphasized: isHovered || day.isToday
            )
            .frame(width: Self.cellSize, height: Self.cellSize)
            .scaleEffect(isHovered ? 1.2 : 1)
            .zIndex(isHovered ? 10 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.10), value: isHovered)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    hoveredDay = day
                } else if hoveredDay?.id == day.id {
                    hoveredDay = nil
                }
            }
            .help(help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(help)
        }
    }

    private func level(for tokens: Int64) -> Int {
        guard tokens > 0 else { return 0 }
        let ratio = Double(tokens) / Double(maxTokens)
        if ratio > 0.70 { return 4 }
        if ratio > 0.40 { return 3 }
        if ratio > 0.15 { return 2 }
        return 1
    }

    private func helpText(for day: ActivityDay) -> String {
        let today = day.isToday ? " (\(L10n.text("usage.today_tag", fallback: "Today")))" : ""
        if missing(day) {
            return DisplayDateFormatter.activityDate(day.date) + today + " · "
                + L10n.text("history.no_sample", fallback: "No data")
        }
        let exact = L10n.format(
            "usage.exact_tokens_format", fallback: "%@ tokens", DisplayDateFormatter.exactTokens(day.tokens))
        return DisplayDateFormatter.activityDate(day.date) + today + ": " + exact
            + (day.tokens < 1_000 ? "" : " (\(amount(for: day)))")
    }
}
