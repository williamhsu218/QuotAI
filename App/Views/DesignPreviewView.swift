import AppKit
import SwiftUI

struct DesignPreviewView: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(DefaultsKey.menuBarProvider)
    private var menuBarQuotaProvider = QuotaProvider.codex
    @AppStorage(DefaultsKey.menuBarAntigravityGroup)
    private var menuBarAntigravityGroupID = ""
    @AppStorage(DefaultsKey.menuBarDisplayMode)
    private var menuBarQuotaDisplayMode = MenuBarQuotaDisplayMode.both
    @AppStorage(DefaultsKey.antigravityIntegration)
    private var antigravityIntegrationEnabled = true
    let store: UsageStore
    let antigravityStore: AntigravityUsageStore
    let stayAwakeStore: StayAwakeStore
    let claudeCodeStore: ClaudeCodeUsageStore

    init(
        store: UsageStore,
        antigravityStore: AntigravityUsageStore,
        stayAwakeStore: StayAwakeStore,
        claudeCodeStore: ClaudeCodeUsageStore? = nil
    ) {
        self.store = store
        self.antigravityStore = antigravityStore
        self.stayAwakeStore = stayAwakeStore
        self.claudeCodeStore = claudeCodeStore ?? .shared
    }

    var body: some View {
        VStack(alignment: .center, spacing: 12) {
            MenuBarStatusLabel(presentation: menuBarPresentation)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 7))

            MenuBarPanelView(
                store: store,
                antigravityStore: antigravityStore,
                stayAwakeStore: stayAwakeStore,
                claudeCodeStore: claudeCodeStore
            )
            .shadow(color: .black.opacity(0.18), radius: 22, y: 12)
        }
        .padding(44)
        .foregroundStyle(AppTheme.primaryText)
        .background { previewBackdrop }
    }

    private var menuBarPresentation: MenuBarPresentation {
        MenuBarPresentation(
            provider: menuBarQuotaProvider,
            antigravityEnabled: antigravityIntegrationEnabled,
            antigravityAvailable: antigravityStore.isInstalled,
            selectedGroupID: menuBarAntigravityGroupID,
            mode: menuBarQuotaDisplayMode,
            codexSnapshot: store.snapshot,
            antigravitySnapshot: antigravityStore.snapshot,
            isStayAwakeActive: stayAwakeStore.isActive,
            now: Date(),
            claudeCodeSnapshot: claudeCodeStore.snapshot,
            claudeCodeEnabled: claudeCodeStore.isEnabled,
            claudeCodeAvailable: claudeCodeStore.isInstalled,
            claudeCodeHistorical: claudeCodeStore.isHistorical(at: Date())
        )
    }

    /// A plain desktop, so the panel is judged without help from a backdrop.
    private var previewBackdrop: some View {
        colorScheme == .dark
            ? Color(red: 0.10, green: 0.19, blue: 0.25) : Color(red: 0.62, green: 0.78, blue: 0.86)
    }
}
