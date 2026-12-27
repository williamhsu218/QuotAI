import SwiftUI

/// Notifications, the desktop widget, and what QuotAI records on this Mac.
struct FeatureSettingsView: View {
    let model: QuotAIAppModel
    @AppStorage(DefaultsKey.quotaNotifications) private var notifications = false
    @AppStorage(DefaultsKey.lowQuotaThreshold) private var threshold = 20
    @AppStorage(DefaultsKey.resetNotifications) private var notifyReset = true
    @AppStorage(DefaultsKey.notificationSound) private var sound = false
    @AppStorage(DefaultsKey.quotaHistory) private var history = false
    @AppStorage(DefaultsKey.quotaWidgets) private var widgets = false
    @State private var confirmsTokenHistoryClear = false

    var body: some View {
        Form {
            notificationSection
            widgetSection
            historySection
            tokenHistorySection
        }
        .onChange(of: threshold) { model.resetNotificationBaseline() }
        .onChange(of: notifyReset) { model.preferencesDidChange() }
        .onChange(of: sound) { model.preferencesDidChange() }
        .onChange(of: history) { model.preferencesDidChange() }
        .onChange(of: widgets) { model.preferencesDidChange() }
        .task {
            await model.notifications.refreshAuthorization()
            await model.refreshLocalTokenHistoryAvailability()
        }
        .confirmationDialog(
            L10n.text("usage.history_clear_confirm", fallback: "Clear all locally archived token history?"),
            isPresented: $confirmsTokenHistoryClear
        ) {
            Button(L10n.text("usage.history_clear", fallback: "Clear Token History"), role: .destructive) {
                Task { await model.clearLocalTokenHistory() }
            }
        }
    }

    private var notificationSection: some View {
        Section(L10n.text("notifications.title", fallback: "Alerts")) {
            Toggle(
                isOn: Binding(
                    get: { notifications },
                    set: { enabled in Task { await model.setNotificationsEnabled(enabled) } })
            ) {
                Text(L10n.text("notifications.enable", fallback: "Notify when quota is low or resets"))
                SettingsNote(
                    L10n.text(
                        "notifications.detail",
                        fallback: "Compares each new reading with the one before. The first reading never alerts."))
            }
            .disabled(model.notifications.requesting)
            if notifications {
                Picker(L10n.text("notifications.threshold", fallback: "Notify below"), selection: $threshold) {
                    ForEach([5, 10, 20, 30, 50], id: \.self) { Text(verbatim: "\($0)%").tag($0) }
                }
                Toggle(
                    L10n.text("notifications.reset", fallback: "Notify after a confirmed reset"), isOn: $notifyReset)
                Toggle(L10n.text("notifications.sound", fallback: "Play a sound"), isOn: $sound)
                HStack {
                    if model.notifications.testRequestAccepted {
                        SettingsNote(
                            L10n.text(
                                "notifications.test_accepted",
                                fallback:
                                    "Test submitted to macOS. It appears shortly; check Notification Center if banners are disabled."
                            ))
                    }
                    Spacer(minLength: AppTheme.Spacing.small)
                    Button(L10n.text("notifications.send_test", fallback: "Send Test Notification")) {
                        Task { await model.notifications.sendTest(sound: sound) }
                    }
                    .fixedSize()
                    .disabled(model.previewMode || !model.notifications.authorized || model.notifications.testing)
                }
                if model.notifications.deliveryFailed {
                    warning(
                        "notifications.failed",
                        "A notification could not be delivered. Check system notification settings.")
                }
            }
            if model.notifications.denied {
                warning("notifications.permission", "Allow QuotAI in System Settings → Notifications.")
            }
        }
    }

    private var widgetSection: some View {
        Section(L10n.text("widget.title", fallback: "Desktop Widget")) {
            let isAvailable = model.widget.isAvailable || model.previewMode
            Toggle(isOn: $widgets) {
                Text(L10n.text("widget.enable", fallback: "Show quota in the desktop widget"))
                SettingsNote(
                    isAvailable
                        ? L10n.text(
                            "widget.detail",
                            fallback:
                                "Add QuotAI from Edit Widgets on your desktop. It shows the last reading QuotAI made.")
                        : L10n.text(
                            "widget.requires_signing",
                            fallback:
                                "Widgets require a signed installation. The current build cannot share widget data."))
            }
            .disabled(!isAvailable)
            HStack {
                if model.widget.reloadRequested {
                    SettingsNote(
                        L10n.text("widget.reload_requested", fallback: "macOS was asked to reload the widget."))
                }
                Spacer(minLength: AppTheme.Spacing.small)
                if model.widget.isRecovering { ProgressView().controlSize(.small) }
                Button(L10n.text("widget.repair", fallback: "Repair Widget")) { model.widget.repair() }
                    .fixedSize()
                    .disabled(model.previewMode || model.widget.isRecovering)
            }
            if model.widget.writeFailed {
                warning("widget.write_failed", "Widget data could not be updated.")
            }
            if model.widget.recoveryFailed {
                warning("widget.repair_failed", "Widget recovery could not be confirmed. Try Repair Widget again.")
            }
        }
    }

    private var historySection: some View {
        Section(L10n.text("history.title", fallback: "Quota History")) {
            Toggle(isOn: $history) {
                Text(L10n.text("history.record", fallback: "Record quota over time"))
                SettingsNote(
                    L10n.text(
                        "history.detail",
                        fallback:
                            "Kept only on this Mac, for up to 30 days or 12,000 samples. Contains no account IDs or raw responses."
                    ))
            }
            HStack {
                Spacer()
                Button(L10n.text("history.open", fallback: "View History…")) { model.historyWindow.show() }
            }
        }
    }

    private var tokenHistorySection: some View {
        Section(L10n.text("usage.history_title", fallback: "Token History")) {
            HStack {
                SettingsNote(
                    L10n.text(
                        "usage.history_detail",
                        fallback:
                            "Daily token totals for Claude Code and Antigravity stay on this Mac, even after a conversation is deleted. No conversation text, paths or account IDs are saved."
                    ))
                Spacer(minLength: AppTheme.Spacing.medium)
                Button(L10n.text("usage.history_clear_short", fallback: "Clear…")) { confirmsTokenHistoryClear = true }
                    .fixedSize()
                    .disabled(model.previewMode || !model.hasLocalTokenHistory)
            }
            if let error = model.localTokenHistoryError {
                SettingsNote(error, color: AppTheme.quotaCritical.text)
            }
        }
    }

    private func warning(_ key: String, _ fallback: String) -> some View {
        SettingsNote(L10n.text(key, fallback: fallback), color: AppTheme.quotaAttention.text)
    }
}
