import AppKit
import SwiftUI

@main
@MainActor
struct RenderDesignPreview {
    static func main() throws {
        guard CommandLine.arguments.count >= 2 else {
            fputs(
                "usage: RenderDesignPreview <output.png> [--token-theme=ocean|emerald|violet|amber] [--token-themes] [--dark]\n",
                stderr)
            exit(2)
        }

        let tokenThemeArgument = CommandLine.arguments.first { $0.hasPrefix("--token-theme=") }
        let tokenTheme = tokenThemeArgument.map { String($0.dropFirst("--token-theme=".count)) } ?? "ocean"
        guard ["ocean", "emerald", "violet", "amber"].contains(tokenTheme) else {
            fputs("token theme must be ocean, emerald, violet, or amber\n", stderr)
            exit(2)
        }
        // The renderer is packaged with a dedicated bundle ID, separate from the live app.
        UserDefaults.standard.set(tokenTheme, forKey: DefaultsKey.tokenActivityTheme)

        let provider: QuotaProvider =
            CommandLine.arguments.contains("--claude")
            ? .claudeCode
            : CommandLine.arguments.contains("--antigravity") ? .antigravity : .codex
        UserDefaults.standard.set(provider.rawValue, forKey: DefaultsKey.panelProvider)
        UserDefaults.standard.set(provider.rawValue, forKey: DefaultsKey.menuBarProvider)
        if provider == .antigravity {
            let argon = CommandLine.arguments.contains { $0.hasPrefix("--ag-state=argon") }
            let groupID =
                argon
                ? AntigravityQuotaTab.argon.rawValue : CommandLine.arguments.contains("--ag-claude") ? "3p" : "gemini"
            UserDefaults.standard.set(
                groupID,
                forKey: DefaultsKey.panelAntigravityGroup)
            UserDefaults.standard.set(
                groupID,
                forKey: DefaultsKey.menuBarAntigravityGroup
            )
        }
        UserDefaults.standard.set(true, forKey: DefaultsKey.antigravityIntegration)
        UserDefaults.standard.set(
            CommandLine.arguments.contains("--manual"),
            forKey: DefaultsKey.antigravityManualRefreshOnly)
        UserDefaults.standard.set(
            MenuBarQuotaDisplayMode.both.rawValue,
            forKey: DefaultsKey.menuBarDisplayMode)

        let store = UsageStore(
            previewMode: true,
            previewSnapshot: CommandLine.arguments.contains("--sparse")
                ? sparseCodexSnapshot
                : nil
        )
        let agScenario =
            CommandLine.arguments.first { $0.hasPrefix("--ag-state=") }
            .map { String($0.dropFirst("--ag-state=".count)) } ?? "available"
        let antigravityStore = AntigravityUsageStore(
            previewMode: true,
            previewSnapshot: AntigravityQuotaFixtures.snapshot(agScenario),
            previewFailure: AntigravityQuotaFixtures.failure(agScenario))
        let claudeScenario =
            CommandLine.arguments.first { $0.hasPrefix("--claude-state=") }
            .map { String($0.dropFirst("--claude-state=".count)) } ?? "recent"
        let claudeCodeStore = ClaudeCodeUsageStore(previewMode: true, previewScenario: claudeScenario)
        let stayAwakeStore = StayAwakeStore(previewMode: true)
        let colorScheme: ColorScheme = CommandLine.arguments.contains("--dark") ? .dark : .light
        NSApplication.shared.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        if CommandLine.arguments.contains("--widget") {
            let now = Date()
            let medium = CommandLine.arguments.contains("--widget-medium")
            let expired = CommandLine.arguments.contains("--widget-expired")
            let stale = CommandLine.arguments.contains("--widget-stale")
            let rows = [82, 93, 76, 61, 0, 19].enumerated().map { index, percent in
                WidgetQuotaRow(
                    id: "sample/\(index)", providerID: ["codex", "antigravity", "claudeCode"][index / 2],
                    title: ["Codex", "Antigravity · Gemini", "Claude Code"][index / 2],
                    window: index % 2 == 0 ? "5h" : "7d",
                    remainingPercent: percent, resetsAt: now.addingTimeInterval(expired ? -1 : 3_600),
                    fetchedAt: now.addingTimeInterval(stale ? -2_000 : 0), historical: stale)
            }
            let displayRows =
                CommandLine.arguments.contains("--widget-weekly") ? rows.filter { $0.window == "7d" } : rows
            let size = CGSize(width: medium ? 344 : 164, height: 164)
            let selectionID = CommandLine.arguments.first { $0.hasPrefix("--widget-selection=") }
                .map { String($0.dropFirst("--widget-selection=".count)) }
            try write(
                WidgetQuotaContent(
                    snapshot: .init(version: 1, generatedAt: now, rows: displayRows), date: now, compact: !medium,
                    selectionID: selectionID
                )
                .padding(14).frame(width: size.width, height: size.height)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, colorScheme), size: size)
        } else if CommandLine.arguments.contains("--token-themes") {
            let size = CGSize(width: 388, height: 470)
            try write(
                tokenThemePreview(theme: tokenTheme, colorScheme: colorScheme)
                    .frame(width: size.width, height: size.height, alignment: .topLeading),
                size: size
            )
        } else if CommandLine.arguments.contains("--menubar-matrix") {
            try write(menuBarMatrix(colorScheme: colorScheme), size: CGSize(width: 480, height: 400))
        } else if CommandLine.arguments.contains("--settings") {
            let size = CGSize(width: 480, height: 420)
            let initialTab: SettingsTab =
                CommandLine.arguments.contains("--features")
                ? .features
                : CommandLine.arguments.contains("--about")
                    ? .about
                    : CommandLine.arguments.contains("--menu-bar")
                        ? .menuBar
                        : CommandLine.arguments.contains("--providers") ? .providers : .general
            try write(
                SettingsView(
                    store: store,
                    antigravityStore: antigravityStore,
                    stayAwakeStore: stayAwakeStore,
                    initialTab: initialTab,
                    claudeCodeStore: claudeCodeStore
                )
                .environment(\.colorScheme, colorScheme)
                .environment(\.nativeGlassRenderingEnabled, false)
                .frame(width: size.width, height: size.height),
                size: size, nativeControls: true
            )
        } else {
            let size = CGSize(width: 520, height: 880)
            try write(
                DesignPreviewView(
                    store: store,
                    antigravityStore: antigravityStore,
                    stayAwakeStore: stayAwakeStore,
                    claudeCodeStore: claudeCodeStore
                )
                .environment(\.colorScheme, colorScheme)
                .environment(\.nativeGlassRenderingEnabled, false)
                .environment(\.designPreviewRendering, true)
                .frame(width: size.width, height: size.height),
                size: size, nativeControls: true
            )
        }
    }

    /// Uses the production Codex card and a synthetic snapshot; no provider reads.
    private static func tokenThemePreview(theme: String, colorScheme: ColorScheme) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(theme.capitalized) · Token activity")
                    .font(.system(size: 22, weight: .semibold))
                Text(colorScheme == .dark ? "Dark appearance" : "Light appearance")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Codex").font(.system(size: 14, weight: .semibold))
                TokenActivityView(activity: tokenThemeCodexSnapshot.tokenActivity)
            }
            .frame(width: 340, alignment: .topLeading)
        }
        .padding(24)
        .frame(width: 388, height: 470, alignment: .topLeading)
        .foregroundStyle(Color.primary)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, colorScheme)
        .environment(\.nativeGlassRenderingEnabled, false)
    }

    /// Keep the calendar populated relative to today instead of the dated default fixture.
    private static var tokenThemeCodexSnapshot: UsageSnapshot {
        let base = UsageSnapshot.preview
        let total: Int64 = 13_500_000_000
        let buckets = previewTokenBuckets(total: total)
        return UsageSnapshot(
            fetchedAt: Date(), fiveHour: base.fiveHour, sevenDay: base.sevenDay,
            subscriptionPlan: base.subscriptionPlan, availableResetCount: base.availableResetCount,
            resetCredits: base.resetCredits, dailyUsageBuckets: buckets,
            tokenUsageSummary: AccountTokenUsageSummary(
                lifetimeTokens: total, currentStreakDays: 2,
                peakDailyTokens: buckets.map(\.tokens).max()
            )
        )
    }

    /// Synthetic Codex UI fixture, kept in the renderer instead of provider code.
    private static func previewTokenBuckets(total: Int64) -> [DailyUsageBucket] {
        let calendar = Calendar(identifier: .gregorian)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let offsets = (0..<118).filter { $0 % 5 != 2 }
        let weights = offsets.map { Int64($0 * 17 % 13 + 1) }
        let sum = weights.reduce(0, +)
        var remaining = total
        return offsets.enumerated().compactMap { index, offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: Date()) else { return nil }
            let tokens = index == offsets.count - 1 ? remaining : total * weights[index] / sum
            remaining -= tokens
            return DailyUsageBucket(startDate: formatter.string(from: date), tokens: tokens)
        }
    }

    /// Synthetic states only; uses the production renderer, never live provider reads.
    private static func menuBarMatrix(colorScheme: ColorScheme) -> some View {
        let ag = AntigravityQuotaSnapshot.preview
        let onlyGemini = AntigravityQuotaSnapshot(
            fetchedAt: ag.fetchedAt, groups: [ag.groups[0]], thirdPartyAvailability: .unavailable)
        let unknown = AntigravityQuotaSnapshot(
            fetchedAt: ag.fetchedAt,
            groups: [
                .init(
                    id: "future", displayName: "Future pool",
                    fiveHour: .init(kind: .fiveHour, remainingPercent: 100, resetsAt: nil),
                    sevenDay: .init(kind: .sevenDay, remainingPercent: 0, resetsAt: nil))
            ])
        func value(
            _ provider: QuotaProvider, group: String? = "gemini",
            codex: UsageSnapshot? = .preview, snapshot: AntigravityQuotaSnapshot? = .preview,
            awake: Bool = true
        ) -> MenuBarPresentation {
            MenuBarPresentation(
                provider: provider, antigravityEnabled: true, antigravityAvailable: true,
                selectedGroupID: group, mode: .both, codexSnapshot: codex, antigravitySnapshot: snapshot,
                isStayAwakeActive: awake)
        }
        let cases: [(String, MenuBarPresentation)] = [
            ("Codex · two windows", value(.codex)),
            ("Codex · weekly only", value(.codex, codex: sparseCodexSnapshot)),
            ("Gemini · awake off", value(.antigravity, awake: false)),
            (AntigravityQuotaTab.thirdParty.title, value(.antigravity, group: "3p")),
            ("Removed Claude → Gemini", value(.antigravity, group: "3p", snapshot: onlyGemini)),
            ("Unknown pool · 100% / 0%", value(.antigravity, snapshot: unknown)),
            ("Codex · no data", value(.codex, codex: nil)),
            ("Antigravity · no data", value(.antigravity, snapshot: nil))
        ]
        return VStack(spacing: 12) {
            ForEach(Array(cases.enumerated()), id: \.offset) { _, item in
                HStack {
                    Text(item.0).font(.system(size: 12))
                    Spacer()
                    MenuBarStatusLabel(presentation: item.1)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .padding(24)
        .frame(width: 480, height: 400)
        .foregroundStyle(Color.primary)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, colorScheme)
    }

    private static var sparseCodexSnapshot: UsageSnapshot {
        let calendar = Calendar(identifier: .gregorian)
        let timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
            var components = DateComponents()
            components.calendar = calendar
            components.timeZone = timeZone
            components.year = 2026
            components.month = 9
            components.day = day
            components.hour = hour
            components.minute = minute
            return components.date!
        }

        return UsageSnapshot(
            fetchedAt: date(1, 16, 0),
            fiveHour: nil,
            sevenDay: QuotaWindow(
                kind: .sevenDay,
                remainingPercent: 75,
                resetsAt: date(7, 10, 29)
            ),
            subscriptionPlan: SubscriptionPlan(identifier: "prolite"),
            availableResetCount: 1,
            resetCredits: [
                ResetCredit(
                    grantedAt: date(1, 8, 23),
                    expiresAt: date(21, 8, 23),
                    status: "available"
                )
            ]
        )
    }

    private static func write<Content: View>(_ content: Content, size: CGSize, nativeControls: Bool = false) throws {
        // ImageRenderer substitutes placeholders for AppKit pickers and buttons.
        // Render the actual panel and settings controls in an offscreen window.
        if nativeControls {
            let rect = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSApplication.shared.appearance
            let view = NSHostingView(rootView: content)
            view.frame = rect
            window.contentView = view
            window.setContentSize(size)
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw CocoaError(.fileWriteUnknown)
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
            return
        }
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(size)
        renderer.scale = 2

        guard let image = renderer.cgImage else {
            fputs("could not render preview\n", stderr)
            exit(1)
        }
        let representation = NSBitmapImageRep(cgImage: image)
        guard let png = representation.representation(using: .png, properties: [:]) else {
            fputs("could not encode design preview\n", stderr)
            exit(1)
        }

        try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
    }
}
