import SwiftUI

/// One quota window as the panel shows it. A window without a quota keeps its
/// place and says why there is no number.
struct QuotaMeter: Identifiable {
    let kind: QuotaKind
    let quota: QuotaWindow?
    /// The reset time has passed, so the number belongs to the previous window.
    let isExpired: Bool
    /// Replaces the reset time.
    let note: String?

    var id: QuotaKind { kind }

    init(kind: QuotaKind, quota: QuotaWindow?, isExpired: Bool = false, note: String? = nil) {
        self.kind = kind
        self.quota = isExpired ? nil : quota
        self.isExpired = isExpired
        self.note = note
    }

    init(_ quota: QuotaWindow, expiryReference: Date?, noteWithoutReset: String? = nil) {
        self.init(
            kind: quota.kind, quota: quota, isExpired: expiryReference.map(quota.isExpired(at:)) ?? false,
            note: quota.resetsAt == nil ? noteWithoutReset : nil)
    }

    @MainActor func resetText(short: Bool, now: Date) -> String {
        if isExpired { return L10n.text("quota.window.reset_passed", fallback: "Reset, waiting for data") }
        if let note { return note }
        guard quota != nil else { return L10n.text("quota.window.none", fallback: "No active window") }
        guard short, let date = quota?.resetsAt else {
            return DisplayDateFormatter.resetSummary(for: quota?.resetsAt, now: now)
        }
        return DisplayDateFormatter.shortReset(for: date, now: now)
    }

    /// The exact reset time, for tooltips and VoiceOver.
    @MainActor var exactResetText: String {
        if isExpired { return L10n.text("date.reset_passed", fallback: "Reset passed · waiting for new data") }
        return note ?? DisplayDateFormatter.resetText(for: quota?.resetsAt)
    }

    @MainActor func accessibilityText(now: Date) -> String {
        guard let quota else { return "\(kind.displayName), \(resetText(short: false, now: now))" }
        return L10n.format(
            "quota.accessibility_format", fallback: "%@, %d%% left, %@", kind.displayName, quota.remainingPercent,
            exactResetText)
    }
}

/// The selected provider's windows side by side, with the number first.
struct QuotaMeterColumns: View {
    let meters: [QuotaMeter]
    var isMuted = false
    var now = Date()

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            ForEach(meters) { meter in
                VStack(alignment: .leading, spacing: 0) {
                    Text(meter.kind.displayName)
                        .font(.system(size: AppTheme.TypeSize.caption))
                        .foregroundStyle(AppTheme.secondaryText)
                    QuotaPercentText(quota: meter.quota, size: 32, isMuted: isMuted || meter.isExpired)
                        .padding(.bottom, 2)
                    QuotaProgressBar(quota: meter.quota, height: 6, isMuted: isMuted || meter.isExpired)
                    Text(meter.resetText(short: false, now: now))
                        .font(.system(size: AppTheme.TypeSize.caption))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.secondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(meter.exactResetText)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(meter.accessibilityText(now: now))
            }
        }
    }
}

/// The remaining percentage. It stays in the text color until it needs attention.
struct QuotaPercentText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let quota: QuotaWindow?
    let size: CGFloat
    var isMuted = false

    var body: some View {
        // At large sizes a full-height percent sign competes with the number.
        let signSize = size > 20 ? size / 2 : size
        HStack(alignment: .firstTextBaseline, spacing: size > 20 ? 1 : 0) {
            Text(quota.map { "\($0.remainingPercent)" } ?? "--")
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(quota?.remainingPercent ?? 0)))
                .animation(
                    reduceMotion ? nil : .easeOut(duration: AppTheme.Motion.refresh), value: quota?.remainingPercent)
            if quota != nil {
                Text("%")
                    .font(.system(size: signSize, weight: .semibold, design: .rounded))
                    .opacity(size > 20 ? 0.75 : 1)
            }
        }
        .foregroundStyle(color)
        .lineLimit(1)
        .fixedSize()
    }

    private var color: Color {
        guard let quota, !isMuted else { return AppTheme.secondaryText }
        return quota.remainingPercent < AppTheme.quotaAttentionUpperBound
            ? AppTheme.quotaPalette(for: quota.remainingPercent).text : AppTheme.primaryText
    }
}

struct QuotaProgressBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let quota: QuotaWindow?
    var height: CGFloat = 6
    var isMuted = false

    var body: some View {
        let percent = quota?.remainingPercent ?? 0
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(AppTheme.track)
                if percent > 0 {
                    Capsule()
                        .fill(
                            isMuted
                                ? AnyShapeStyle(AppTheme.hintText)
                                : AnyShapeStyle(AppTheme.quotaPalette(for: percent).accent)
                        )
                        .frame(width: max(height, proxy.size.width * CGFloat(percent) / 100))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: AppTheme.Motion.refresh), value: percent)
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
