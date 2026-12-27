import Charts
import SwiftUI

/// One chart per provider on the same time axis, so a day can be compared across providers.
struct QuotaHistoryView: View {
    let model: QuotAIAppModel
    @AppStorage(DefaultsKey.quotaHistory) private var recording = false
    @State private var days = 7
    @State private var chosenGroups: [QuotaProvider: String] = [:]
    @State private var showsRecords = false
    @State private var confirmsClear = false
    @State private var selectedDate: Date?
    // Rebuilt only when the data, the range or the minute changes.
    @State private var content = HistoryContent()

    var body: some View {
        VStack(spacing: 0) {
            if let error = model.historyError {
                ContentUnavailableView {
                    Label(error, systemImage: "exclamationmark.triangle")
                } actions: {
                    Button(L10n.text("action.retry", fallback: "Retry")) { model.refreshHistory() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.history.isEmpty && model.isReadingHistory {
                ProgressView(L10n.text("history.reading", fallback: "Reading local history…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.history.isEmpty {
                ContentUnavailableView(
                    L10n.text("history.empty", fallback: "No recorded quota yet"),
                    systemImage: "chart.xyaxis.line",
                    description: Text(
                        recording
                            ? L10n.text(
                                "history.empty_recording",
                                fallback: "The first sample is added the next time a provider refreshes.")
                            : L10n.text(
                                "history.empty_detail",
                                fallback: "Turn on recording below. Samples are added when a provider refreshes."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(content.providers) { provider in
                            HistoryProviderSection(
                                content: provider, range: content.range, days: content.days,
                                selectedDate: $selectedDate
                            ) { chosenGroups[provider.id] = $0 }
                        }
                        records
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
                }
            }
            Divider()
            footer
        }
        // Constant sizing inputs keep the hosting window independent of its contents.
        .frame(
            minWidth: 0, idealWidth: 820, maxWidth: .infinity, minHeight: 0, idealHeight: 720, maxHeight: .infinity,
            alignment: .topLeading
        )
        .onAppear { rebuild() }
        .onChange(of: model.history) { rebuild() }
        .onChange(of: days) {
            selectedDate = nil
            rebuild()
        }
        .onChange(of: chosenGroups) { rebuild() }
        .task {
            model.refreshHistory()
            // The range ends now, so it has to move on when no new data arrives.
            while true {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                rebuild()
            }
        }
        .confirmationDialog(
            L10n.text("history.clear_confirm", fallback: "Clear all locally recorded quota history?"),
            isPresented: $confirmsClear
        ) {
            Button(L10n.text("history.clear", fallback: "Clear History"), role: .destructive) { model.clearHistory() }
        }
    }

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.large) {
            legend(QuotaKind.fiveHour.displayName) {
                RoundedRectangle(cornerRadius: 3).fill(HistoryColors.fiveHour).frame(width: 16, height: 9)
            }
            legend(QuotaKind.sevenDay.displayName) {
                Capsule().fill(HistoryColors.sevenDay).frame(width: 16, height: 2)
            }
            Spacer()
            Picker(L10n.text("history.range", fallback: "Range"), selection: $days) {
                Text(L10n.text("history.day", fallback: "24 hours")).tag(1)
                Text(L10n.text("history.week", fallback: "7 days")).tag(7)
                Text(L10n.text("history.month", fallback: "30 days")).tag(30)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func legend<Mark: View>(_ title: String, @ViewBuilder mark: () -> Mark) -> some View {
        HStack(spacing: 6) {
            mark()
            Text(title).font(.system(size: AppTheme.TypeSize.caption)).foregroundStyle(AppTheme.secondaryText)
        }
        .accessibilityHidden(true)
    }

    private var records: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.small) {
            Button {
                showsRecords.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: showsRecords ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppTheme.secondaryText)
                        .frame(width: 12)
                    Text(L10n.format("history.table_count_format", fallback: "All samples (%d)", content.points.count))
                        .font(.system(size: AppTheme.TypeSize.cardTitle, weight: .medium))
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("history.records.toggle")
            .accessibilityValue(
                showsRecords
                    ? L10n.text("panel.expanded", fallback: "Expanded")
                    : L10n.text("panel.collapsed", fallback: "Collapsed"))
            if showsRecords { HistoryTable(points: content.points) }
        }
    }

    private var footer: some View {
        HStack(spacing: AppTheme.Spacing.medium) {
            Toggle(L10n.text("history.record", fallback: "Record quota over time"), isOn: $recording)
                .toggleStyle(.switch)
                .controlSize(.small)
                .onChange(of: recording) { model.preferencesDidChange() }
            Spacer()
            SettingsNote(L10n.text("history.local_only", fallback: "On this Mac · up to 30 days or 12,000 samples"))
                .help(
                    L10n.text(
                        "history.detail",
                        fallback:
                            "Kept only on this Mac, for up to 30 days or 12,000 samples. Contains no account IDs or raw responses."
                    ))
            Button(L10n.text("history.clear", fallback: "Clear History")) { confirmsClear = true }
                .disabled(model.history.isEmpty && model.historyError == nil)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, AppTheme.Spacing.medium)
    }

    private func rebuild() {
        let next = HistoryContent(
            history: model.history, order: model.registry.plugins.map(\.descriptor.id), days: days,
            chosenGroups: chosenGroups, now: Date())
        if next != content { content = next }
    }
}

private enum HistoryColors {
    static let fiveHour = AppTheme.historyFill
    static let sevenDay = Color.primary
}

private struct HistoryContent: Equatable {
    struct Provider: Equatable, Identifiable {
        let id: QuotaProvider
        let title: String
        let groups: [Group]
        let selectedGroupID: String
        let chart: QuotaHistoryChart
    }

    struct Group: Equatable, Identifiable {
        let id: String
        let title: String
    }

    private(set) var days = 7
    private(set) var range = Date.distantPast...Date.distantPast
    private(set) var providers: [Provider] = []
    /// Every sample in the range, newest first.
    private(set) var points: [QuotaHistoryPoint] = []

    init() {}

    init(
        history: [QuotaHistoryPoint], order: [QuotaProvider], days: Int, chosenGroups: [QuotaProvider: String],
        now: Date
    ) {
        self.days = days
        // Whole minutes, so the slots do not move with every rebuild.
        let end = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 60).rounded(.up) * 60)
        let range = end.addingTimeInterval(-Double(days) * 86_400)...end
        self.range = range
        points = history.reversed().filter { range.contains($0.timestamp) }

        let byProvider = Dictionary(grouping: history, by: \.provider)
        // Samples of a provider that is no longer installed stay visible.
        let known = order.filter { byProvider[$0] != nil }
        let others = byProvider.keys.filter { !order.contains($0) }.sorted { $0.rawValue < $1.rawValue }
        providers = (known + others).compactMap { provider in
            let samples = byProvider[provider] ?? []
            let byGroup = Dictionary(grouping: samples, by: \.groupID)
            // Without a choice, show the group that came closest to running out.
            let lowest = byGroup.mapValues { points in
                points.lazy.filter { range.contains($0.timestamp) }.map(\.remainingPercent).min() ?? 101
            }
            let ids = byGroup.keys.sorted()
            guard let title = samples.last?.providerName,
                let selected = chosenGroups[provider].flatMap({ ids.contains($0) ? $0 : nil })
                    ?? ids.min(by: { lowest[$0, default: 101] < lowest[$1, default: 101] })
            else { return nil }
            return Provider(
                id: provider, title: title,
                groups: ids.map { id in
                    let name = byGroup[id]?.last?.groupName ?? ""
                    return Group(id: id, title: AntigravityQuotaTab(rawValue: id)?.title ?? (name.isEmpty ? id : name))
                },
                selectedGroupID: selected,
                chart: QuotaHistoryChart(points: byGroup[selected] ?? [], range: range))
        }
    }
}

private struct HistoryProviderSection: View {
    let content: HistoryContent.Provider
    let range: ClosedRange<Date>
    let days: Int
    @Binding var selectedDate: Date?
    let selectGroup: @MainActor (String) -> Void

    private var isEmpty: Bool { content.chart.slots.values.allSatisfy(\.isEmpty) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                ProviderMark(provider: content.id, size: 15)
                Text(content.title).font(.system(size: AppTheme.TypeSize.cardTitle, weight: .semibold))
                if content.groups.count > 1 {
                    Picker(
                        L10n.text("history.group", fallback: "Model group"),
                        selection: Binding(get: { content.selectedGroupID }, set: { selectGroup($0) })
                    ) {
                        ForEach(content.groups) { Text($0.title).tag($0.id) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                }
                Spacer()
                let selected = selectionText
                let status = summary
                Text(selected ?? status.text)
                    .font(.system(size: AppTheme.TypeSize.caption))
                    .monospacedDigit()
                    .foregroundStyle(
                        selected == nil && status.isAlert ? AppTheme.quotaCritical.text : AppTheme.secondaryText)
            }
            .lineLimit(1)
            .frame(height: 20)

            if isEmpty {
                SettingsNote(L10n.text("history.range_empty", fallback: "No samples in this range"))
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                chart
            }
        }
    }

    private var chart: some View {
        Chart {
            ForEach(content.chart.outline(.fiveHour)) { corner in
                AreaMark(
                    x: .value("Time", corner.start), y: .value("5h", corner.percent),
                    series: .value("Part", "5h \(corner.segment)"), stacking: .unstacked
                )
                .interpolationMethod(.stepEnd)
                .foregroundStyle(HistoryColors.fiveHour)
            }
            RuleMark(y: .value("Low", AppTheme.quotaCriticalUpperBound))
                .foregroundStyle(AppTheme.quotaCritical.accent.opacity(0.7))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            ForEach(content.chart.outline(.sevenDay)) { corner in
                LineMark(
                    x: .value("Time", corner.start), y: .value("7d", corner.percent),
                    series: .value("Part", "7d \(corner.segment)")
                )
                .interpolationMethod(.stepEnd)
                .foregroundStyle(HistoryColors.sevenDay)
                .lineStyle(StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
            if let selectedDate {
                RuleMark(x: .value("Selected", selectedDate))
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartXScale(domain: range)
        .chartYScale(domain: 0...100)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0, AppTheme.quotaCriticalUpperBound, 100]) { value in
                if value.as(Int.self) != AppTheme.quotaCriticalUpperBound { AxisGridLine() }
                AxisValueLabel { if let percent = value.as(Int.self) { Text(verbatim: "\(percent)%") } }
            }
        }
        .chartXAxis {
            AxisMarks(values: axisDates) { value in
                AxisGridLine()
                AxisValueLabel(anchor: .topLeading) {
                    if let date = value.as(Date.self) { Text(axisLabel(date)) }
                }
            }
        }
        .chartLegend(.hidden)
        .chartXSelection(value: $selectedDate)
        .frame(height: 128)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [content.title, L10n.text("history.chart", fallback: "Remaining quota over time"), summary.text]
                .joined(separator: ", "))
    }

    private var selectionText: String? {
        guard let selectedDate else { return nil }
        let values = QuotaKind.allCases.compactMap { kind in
            content.chart.percent(kind, at: selectedDate).map { "\(kind.displayName) \($0)%" }
        }
        return
            ([DisplayDateFormatter.compactDateTime(selectedDate)]
            + (values.isEmpty ? [L10n.text("history.no_sample", fallback: "No data")] : values))
            .joined(separator: " · ")
    }

    private var summary: (text: String, isAlert: Bool) {
        let ranOut = QuotaKind.allCases.compactMap { kind -> String? in
            guard let count = content.chart.exhaustions[kind], count > 0 else { return nil }
            return count == 1
                ? L10n.format("history.ran_out_once_format", fallback: "%@: ran out once", kind.displayName)
                : L10n.format("history.ran_out_format", fallback: "%@: ran out %d times", kind.displayName, count)
        }
        if !ranOut.isEmpty { return (ranOut.joined(separator: " · "), true) }
        return (isEmpty ? "" : L10n.text("history.never_ran_out", fallback: "Never ran out"), false)
    }

    private var axisDates: [Date] {
        let calendar = Calendar.current
        let unit: Calendar.Component = days == 1 ? .hour : .day
        let step = days == 1 ? 4 : days == 7 ? 1 : 5
        guard let first = calendar.dateInterval(of: .day, for: range.lowerBound)?.start else { return [] }
        return sequence(first: first) { calendar.date(byAdding: unit, value: step, to: $0) }
            .prefix { $0 < range.upperBound }
            // A label at the very end would be cut off.
            .filter {
                $0 >= range.lowerBound
                    && range.upperBound.timeIntervalSince($0) > (days == 1 ? 3_600 : days == 7 ? 36_000 : 2 * 86_400)
            }
    }

    private func axisLabel(_ date: Date) -> String {
        DisplayDateFormatter.axisLabel(for: date, days: days)
    }
}

private struct HistoryTable: View {
    let points: [QuotaHistoryPoint]

    var body: some View {
        Table(points) {
            TableColumn(L10n.text("history.column_recorded", fallback: "Recorded")) { point in
                cell(DisplayDateFormatter.compactDateTime(point.timestamp))
            }
            .width(min: 96, ideal: 116)
            TableColumn(L10n.text("history.column_provider", fallback: "Provider")) { cell($0.providerName) }
                .width(min: 72, ideal: 110)
            TableColumn(L10n.text("history.column_quota", fallback: "Model / Window")) { point in
                cell([point.groupName, point.window.displayName].filter { !$0.isEmpty }.joined(separator: " · "))
            }
            .width(min: 120, ideal: 210)
            TableColumn(L10n.text("history.column_remaining", fallback: "Remaining")) { point in
                Text(verbatim: "\(point.remainingPercent)%")
                    .monospacedDigit()
                    .foregroundStyle(
                        point.remainingPercent < AppTheme.quotaAttentionUpperBound
                            ? AppTheme.quotaPalette(for: point.remainingPercent).text : AppTheme.primaryText)
            }
            .width(min: 70, ideal: 80)
            TableColumn(L10n.text("history.column_reset", fallback: "Resets")) { point in
                cell(DisplayDateFormatter.compactDateTime(point.resetsAt))
            }
            .width(min: 96, ideal: 116)
        }
        .tableStyle(.bordered(alternatesRowBackgrounds: true))
        .frame(height: 320)
        .accessibilityLabel(L10n.text("history.table", fallback: "Recorded quota samples, newest first"))
    }

    private func cell(_ text: String) -> some View {
        Text(text).lineLimit(1).truncationMode(.middle).monospacedDigit().help(text)
    }
}
