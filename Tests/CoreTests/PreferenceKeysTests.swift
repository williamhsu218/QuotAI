import Foundation
import Testing

@testable import QuotAICore

@Test("Persisted preference keys keep their stored names and stay unique")
func persistedPreferenceKeys() {
    // Renaming any value would silently drop the user's saved setting.
    let keys: [(String, String)] = [
        (DefaultsKey.refreshInterval, "refreshIntervalSeconds"),
        (DefaultsKey.antigravityRefreshInterval, "antigravityRefreshIntervalSeconds"),
        (DefaultsKey.antigravityManualRefreshOnly, "antigravityManualRefreshOnly"),
        (DefaultsKey.codexBinaryPath, "codexBinaryPath"),
        (DefaultsKey.menuBarProvider, "menuBarQuotaProvider"),
        (DefaultsKey.menuBarDisplayMode, "menuBarQuotaDisplayMode"),
        (DefaultsKey.menuBarAntigravityGroup, "menuBarAntigravityQuotaGroup"),
        (DefaultsKey.panelProvider, "quotaPanelProvider"),
        (DefaultsKey.panelAntigravityGroup, "quotaPanelAntigravityGroup"),
        (DefaultsKey.tokenActivityTheme, "tokenActivityTheme"),
        (DefaultsKey.tokenActivityExpanded, "panelTokenActivityExpanded"),
        (DefaultsKey.antigravityIntegration, "antigravityIntegrationEnabled"),
        (DefaultsKey.claudeCodeUsageQuery, "claudeCodeUsageQueryEnabled"),
        (DefaultsKey.legacyClaudeStatusLineBridge, "claudeCodeRateLimitBridgeEnabled"),
        (DefaultsKey.stayAwakeEnabled, "stayAwakeEnabled"),
        (DefaultsKey.stayAwakeDuration, "stayAwakeDuration"),
        (DefaultsKey.stayAwakeExpiration, "stayAwakeExpiration"),
        (DefaultsKey.stayAwakeMode, "stayAwakeMode"),
        (DefaultsKey.legacyAppLanguage, "appLanguage"),
        (DefaultsKey.legacyPreferencesMigrated, "didMigrateLegacyQuotAIPreferencesV2"),
        (DefaultsKey.quotaNotifications, "quotaNotificationsEnabled"),
        (DefaultsKey.lowQuotaThreshold, "lowQuotaThresholdPercent"),
        (DefaultsKey.resetNotifications, "quotaResetNotificationsEnabled"),
        (DefaultsKey.notificationSound, "quotaNotificationSoundEnabled"),
        (DefaultsKey.quotaHistory, "quotaHistoryRecordingEnabled"),
        (DefaultsKey.quotaWidgets, "quotaWidgetSharingEnabled"),
        (DefaultsKey.globalShortcut, "globalPanelShortcutEnabled"),
        (DefaultsKey.claudeAutoRefresh, "claudeAutomaticRefreshSeconds"),
        (DefaultsKey.automaticUpdateChecks, "SUEnableAutomaticChecks"),
        (DefaultsKey.automaticUpdateInstallation, "SUAutomaticallyUpdate")
    ]
    for (key, stored) in keys {
        #expect(key == stored)
    }
    #expect(Set(keys.map(\.0)).count == keys.count)
}

@Test("Antigravity refresh uses its own preference and a minimum fifteen-minute interval")
func antigravityRefreshIntervalNormalization() throws {
    let defaults = try IsolatedDefaults()
    defer { defaults.remove() }
    let preferences = defaults.defaults
    preferences.set(60.0, forKey: DefaultsKey.refreshInterval)

    #expect(RefreshInterval.antigravityDefaultSeconds == 900)
    #expect(RefreshInterval.antigravitySeconds(in: preferences) == 900)
    for interval in [0, -60, 60, 300, 600, 900, .infinity, -.infinity, .nan] as [TimeInterval] {
        preferences.set(interval, forKey: DefaultsKey.antigravityRefreshInterval)
        #expect(RefreshInterval.antigravitySeconds(in: preferences) == 900)
    }
    preferences.set(1_800.0, forKey: DefaultsKey.antigravityRefreshInterval)
    #expect(RefreshInterval.antigravitySeconds(in: preferences) == 1_800)
    #expect(RefreshInterval.seconds(in: preferences) == 60)
}

@Test("Refresh interval falls back to 15 minutes for unset or invalid values")
func refreshIntervalNormalization() throws {
    #expect(RefreshInterval.defaultSeconds == 900)
    for invalid in [0, -60, .infinity, -.infinity, .nan] as [TimeInterval] {
        #expect(RefreshInterval.normalized(invalid) == 900)
    }
    #expect(RefreshInterval.normalized(60) == 60)
    #expect(RefreshInterval.normalized(300) == 300)  // An explicit 5-minute choice is kept.

    let suite = "QuotAI.tests.refresh-interval.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(RefreshInterval.seconds(in: defaults) == 900)
    defaults.set(300.0, forKey: DefaultsKey.refreshInterval)
    #expect(RefreshInterval.seconds(in: defaults) == 300)
    defaults.set(-1.0, forKey: DefaultsKey.refreshInterval)
    #expect(RefreshInterval.seconds(in: defaults) == 900)
}
