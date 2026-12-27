import AppKit
import SwiftUI
import WidgetKit

/// Small: one provider, number first. Medium: up to three providers to compare.
struct WidgetQuotaContent: View {
    let snapshot: SharedWidgetSnapshot
    let date: Date
    let compact: Bool
    var selectionID: String? = nil

    private var providers: [WidgetProviderQuota] {
        Array(snapshot.quotas(selectionID: selectionID).prefix(compact ? 1 : 3))
    }

    var body: some View {
        if let first = providers.first {
            if compact || (selectionID != nil && providers.count == 1) {
                WidgetSingleProvider(provider: first, date: date, showsBothLarge: !compact)
            } else {
                WidgetProviderTable(providers: providers, date: date)
            }
        } else {
            Text(
                selectionID == nil
                    ? L10n.text("widget.empty", fallback: "Open QuotAI and turn on the desktop widget in Settings.")
                    : L10n.text(
                        "widget.selection_unavailable",
                        fallback: "Selected quota unavailable. Refresh QuotAI or edit this widget.")
            )
            .font(.system(size: AppTheme.TypeSize.caption))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

private struct WidgetSingleProvider: View {
    let provider: WidgetProviderQuota
    let date: Date
    /// The medium size has room for two large numbers.
    let showsBothLarge: Bool

    var body: some View {
        let windows = [
            provider.fiveHour.map { WidgetWindow(row: $0, date: date) },
            provider.sevenDay.map { WidgetWindow(row: $0, date: date) }
        ].compactMap { $0 }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                WidgetProviderMark(providerID: provider.providerID, size: 15)
                Text(provider.name).font(.system(size: 13, weight: .semibold))
                if let detail = provider.detail, showsBothLarge {
                    Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            if showsBothLarge {
                HStack(alignment: .top, spacing: 20) {
                    ForEach(windows) { large($0, detail: nil) }
                }
            } else if let first = windows.first {
                large(first, detail: provider.detail)
                if windows.count > 1 {
                    Spacer(minLength: 4)
                    HStack {
                        Text(windows[1].title).foregroundStyle(.secondary)
                        Spacer()
                        Text(windows[1].percentText).fontWeight(.semibold).foregroundStyle(windows[1].textColor)
                    }
                    .font(.system(size: 12))
                    .monospacedDigit()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            ([provider.name, provider.detail].compactMap { $0 } + windows.map(\.spokenText)).joined(separator: ", "))
    }

    private func large(_ window: WidgetWindow, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text([window.title, detail].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(window.isKnown ? "\(window.row.remainingPercent)" : "--")
                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                if window.isKnown {
                    Text(verbatim: "%").font(.system(size: 16, weight: .semibold, design: .rounded)).opacity(0.75)
                }
            }
            .monospacedDigit()
            .foregroundStyle(window.textColor)
            WidgetQuotaBar(window: window, height: 6).padding(.top, 1)
            Text(window.note)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .minimumScaleFactor(0.8)
                .padding(.top, 5)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WidgetProviderTable: View {
    let providers: [WidgetProviderQuota]
    let date: Date

    private static let columnWidth: CGFloat = 72

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Spacer()
                ForEach(
                    [
                        L10n.text("quota.five_hour", fallback: "5 hours"),
                        L10n.text("quota.seven_day", fallback: "7 days")
                    ], id: \.self
                ) {
                    Text($0).frame(width: Self.columnWidth, alignment: .leading)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
            ForEach(providers) { provider in
                if provider.id != providers.first?.id { Divider() }
                row(provider).frame(maxHeight: 40)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ provider: WidgetProviderQuota) -> some View {
        let windows = [provider.fiveHour, provider.sevenDay].map { row in row.map { WidgetWindow(row: $0, date: date) }
        }
        let stale = windows.lazy.compactMap { $0 }.first { $0.staleText != nil }
        // Next to a model group there is no room for both the date and the time.
        let staleText = provider.detail == nil ? stale?.staleText : stale?.shortStaleText
        let subtitle = [provider.detail, staleText].compactMap { $0 }
        return HStack(spacing: 14) {
            HStack(spacing: 8) {
                WidgetProviderMark(providerID: provider.providerID, size: 16)
                VStack(alignment: .leading, spacing: 0) {
                    Text(provider.name).font(.system(size: 13, weight: .medium))
                    if !subtitle.isEmpty {
                        Text(subtitle.joined(separator: " · ")).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            ForEach(Array(windows.enumerated()), id: \.offset) { _, window in
                Group {
                    if let window {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(window.percentText)
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(window.textColor)
                            WidgetQuotaBar(window: window, height: 4)
                        }
                    } else {
                        Color.clear
                    }
                }
                .frame(width: Self.columnWidth, alignment: .leading)
            }
        }
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            ([provider.name, provider.detail].compactMap { $0 } + windows.compactMap { $0?.spokenText })
                .joined(separator: ", "))
    }
}

/// A quota as it reads at one point of the widget's timeline.
@MainActor
private struct WidgetWindow: @MainActor Identifiable {
    let row: WidgetQuotaRow
    let date: Date

    var id: String { row.id }
    var isKnown: Bool { row.displayable(at: date) }

    var title: String {
        row.window == "5h"
            ? L10n.text("quota.five_hour", fallback: "5 hours") : L10n.text("quota.seven_day", fallback: "7 days")
    }

    var percentText: String { isKnown ? "\(row.remainingPercent)%" : "--" }

    /// When an old number was read. A fresh one needs no remark.
    var staleText: String? {
        guard isKnown, row.isStale(at: date) else { return nil }
        return L10n.format(
            "widget.as_of_format", fallback: "As of %@", DisplayDateFormatter.clockTime(row.fetchedAt, now: date))
    }

    /// The time for today, otherwise only the date.
    var shortStaleText: String? {
        guard let staleText else { return nil }
        guard let day = DisplayDateFormatter.pastDay(row.fetchedAt, now: date) else { return staleText }
        return L10n.format("widget.as_of_day_format", fallback: "As of %@", day)
    }

    var note: String {
        if !isKnown { return L10n.text("quota.window.reset_passed", fallback: "Reset, waiting for data") }
        if let staleText { return staleText }
        // The widget is not redrawn every minute, so it shows a time of day.
        guard let resetsAt = row.resetsAt else { return "" }
        return L10n.format(
            "date.resets_at_format", fallback: "Resets %@", DisplayDateFormatter.clockTime(resetsAt, now: date))
    }

    var textColor: Color {
        guard isKnown, staleText == nil else { return .secondary }
        return row.remainingPercent < AppTheme.quotaAttentionUpperBound
            ? AppTheme.quotaPalette(for: row.remainingPercent).text : .primary
    }

    var barColor: Color {
        staleText == nil ? AppTheme.quotaPalette(for: row.remainingPercent).accent : .secondary
    }

    var spokenText: String { [title, percentText, note].filter { !$0.isEmpty }.joined(separator: " ") }
}

private struct WidgetQuotaBar: View {
    let window: WidgetWindow
    let height: CGFloat

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.12))
                if window.isKnown, window.row.remainingPercent > 0 {
                    Capsule().fill(window.barColor)
                        .frame(width: max(height, proxy.size.width * CGFloat(window.row.remainingPercent) / 100))
                }
            }
        }
        .frame(height: height)
    }
}

private struct WidgetProviderMark: View {
    let providerID: String
    let size: CGFloat

    /// Drawn as templates, so they follow the widget's text color.
    private static let monochrome: Set<String> = ["codex", "antigravity"]
    private static let images: [String: NSImage] = {
        var result: [String: NSImage] = [:]
        for (id, name) in [
            ("codex", "CodexProviderMark"), ("antigravity", "AntigravityProviderMark"),
            ("claudeCode", "ClaudeProviderMark")
        ] {
            if let url = Bundle.main.url(forResource: name, withExtension: "png"), let image = NSImage(contentsOf: url)
            {
                result[id] = image
            }
        }
        return result
    }()

    var body: some View {
        mark
            .scaledToFit()
            .foregroundStyle(.primary)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var mark: some View {
        if let image = Self.images[providerID] {
            let isMonochrome = Self.monochrome.contains(providerID)
            let resized = Image(nsImage: image).renderingMode(isMonochrome ? .template : .original)
                .resizable().interpolation(.high)
            if #available(macOS 15.0, *) {
                resized.widgetAccentedRenderingMode(isMonochrome ? nil : .fullColor)
            } else {
                resized
            }
        } else {
            Image(systemName: "sparkles").resizable()
        }
    }
}
