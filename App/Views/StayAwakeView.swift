import SwiftUI

/// One line: what keeps the Mac awake, until when, and a switch. The duration
/// and display behavior are in the menu, also while it is off.
struct StayAwakeView: View {
    @Environment(\.designPreviewRendering) private var designPreviewRendering
    let store: StayAwakeStore

    var body: some View {
        HStack(spacing: AppTheme.Spacing.compact) {
            Image(systemName: store.isActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                .font(.system(size: AppTheme.TypeSize.cardTitle))
                .foregroundStyle(store.isActive ? AppTheme.awakeAccent : AppTheme.secondaryText)
                .frame(width: 16)
                .accessibilityHidden(true)

            Text(L10n.text("awake.title", fallback: "Stay Awake"))
                .font(.system(size: AppTheme.TypeSize.cardTitle, weight: .medium))
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)
                .fixedSize()

            optionsMenu

            Spacer(minLength: 0)

            Toggle("", isOn: Binding(get: { store.isActive }, set: { store.setEnabled($0) }))
                .labelsHidden()
                .toggleStyle(AwakeSwitchToggleStyle())
                .accessibilityLabel(L10n.text("awake.title", fallback: "Stay Awake"))
        }
    }

    @ViewBuilder
    private var optionsMenu: some View {
        if designPreviewRendering {
            menuLabel
        } else {
            Menu {
                Picker(
                    L10n.text("awake.duration", fallback: "Duration"),
                    selection: Binding(get: { store.selectedDuration }, set: { store.selectDuration($0) })
                ) {
                    ForEach(StayAwakeDuration.allCases) { Text($0.localizedTitle).tag($0) }
                }
                .pickerStyle(.inline)
                Picker(
                    L10n.text("awake.mode", fallback: "Display behavior"),
                    selection: Binding(get: { store.selectedMode }, set: { store.selectMode($0) })
                ) {
                    ForEach(StayAwakeMode.allCases) { Text($0.localizedTitle).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                menuLabel
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .help(statusText)
            .accessibilityLabel(L10n.text("awake.options", fallback: "Stay Awake options"))
            .accessibilityValue(statusText)
        }
    }

    private var menuLabel: some View {
        HStack(spacing: 3) {
            Text(shortStatus)
                .font(.system(size: AppTheme.TypeSize.caption))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
        }
        .foregroundStyle(AppTheme.secondaryText)
        .contentShape(Rectangle())
    }

    private var shortStatus: String {
        guard store.isActive else { return L10n.text("awake.short_off", fallback: "Off") }
        let keepsDisplayOn = store.selectedMode.preventsDisplaySleep
        guard let expiresAt = store.expiresAt else {
            return keepsDisplayOn
                ? L10n.text("awake.short_indefinite_display", fallback: "No limit, screen on")
                : L10n.text("awake.short_indefinite", fallback: "No time limit")
        }
        let time = DisplayDateFormatter.localTime(expiresAt)
        return keepsDisplayOn
            ? L10n.format("awake.short_until_display_format", fallback: "Until %@, screen on", time)
            : L10n.format("awake.short_until_format", fallback: "Until %@", time)
    }

    private var statusText: String {
        guard store.isActive else {
            return L10n.text("awake.status_off", fallback: "Off · Mac sleeps normally")
        }
        guard let expiresAt = store.expiresAt else {
            return L10n.text("awake.status_indefinite", fallback: "On until turned off")
        }
        return L10n.format(
            "awake.status_until_format",
            fallback: "On until %@",
            DisplayDateFormatter.localTime(expiresAt)
        )
    }
}

private struct AwakeSwitchToggleStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Capsule()
                .fill(
                    configuration.isOn
                        ? AppTheme.awakeAccent
                        : Color.primary.opacity(0.14)
                )
                .frame(width: 34, height: 20)
                .overlay {
                    Capsule()
                        .strokeBorder(
                            Color.primary.opacity(configuration.isOn ? 0.06 : 0.14),
                            lineWidth: 0.5
                        )
                }
                .overlay {
                    Circle()
                        .fill(.white)
                        .frame(width: 16, height: 16)
                        .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
                        .offset(x: configuration.isOn ? 7 : -7)
                }
        }
        .buttonStyle(.plain)
        .contentShape(Capsule())
        .animation(
            reduceMotion ? nil : .easeInOut(duration: AppTheme.Motion.quick), value: configuration.isOn
        )
        // VoiceOver reads a switch with its state instead of a plain button.
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

private extension StayAwakeMode {
    var localizedTitle: String {
        L10n.text(titleLocalizationKey, fallback: titleFallback)
    }

    var titleLocalizationKey: String {
        switch self {
        case .allowDisplaySleep: "awake.mode_allow_display_sleep"
        case .keepDisplayAwake: "awake.mode_keep_display_awake"
        }
    }

    var titleFallback: String {
        switch self {
        case .allowDisplaySleep: "Allow display sleep"
        case .keepDisplayAwake: "Keep display awake"
        }
    }
}

private extension StayAwakeDuration {
    var localizedTitle: String {
        switch self {
        case .fiveMinutes:
            L10n.text("awake.duration_5m", fallback: "5 minutes")
        case .tenMinutes:
            L10n.text("awake.duration_10m", fallback: "10 minutes")
        case .fifteenMinutes:
            L10n.text("awake.duration_15m", fallback: "15 minutes")
        case .thirtyMinutes:
            L10n.text("awake.duration_30m", fallback: "30 minutes")
        case .oneHour:
            L10n.text("awake.duration_1h", fallback: "1 hour")
        case .twoHours:
            L10n.text("awake.duration_2h", fallback: "2 hours")
        case .fiveHours:
            L10n.text("awake.duration_5h", fallback: "5 hours")
        case .indefinitely:
            L10n.text("awake.duration_indefinite", fallback: "Indefinitely")
        }
    }
}
