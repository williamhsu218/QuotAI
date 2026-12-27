import Foundation

/// Synthetic UI fixtures only. This file is excluded from the production target.
enum AntigravityQuotaFixtures {
    static func snapshot(_ scenario: String) -> AntigravityQuotaSnapshot {
        let now = Date()
        let base = AntigravityQuotaSnapshot.preview
        var groups = base.groups.compactMap { group -> AntigravityQuotaGroup? in
            if scenario == "missing", group.id == "3p" { return nil }
            let expired = scenario == "expired" && group.id == "3p"
            let exhausted = (scenario == "exhausted" || expired) && group.id == "3p"
            return AntigravityQuotaGroup(
                id: group.id, displayName: group.displayName,
                fiveHour: .init(
                    kind: .fiveHour,
                    remainingPercent: exhausted ? 0 : scenario == "low" ? 1 : group.fiveHour!.remainingPercent,
                    resetsAt: expired ? now.addingTimeInterval(-5) : group.fiveHour!.resetsAt),
                sevenDay: .init(
                    kind: .sevenDay,
                    remainingPercent: exhausted && !expired
                        ? 0 : scenario == "low" ? 4 : group.sevenDay!.remainingPercent,
                    resetsAt: group.sevenDay!.resetsAt),
                isExhausted: exhausted)
        }
        if scenario.hasPrefix("argon"), scenario != "argon-shared" {
            let exhausted = scenario == "argon-exhausted"
            groups.append(
                .init(
                    id: AntigravityQuotaTab.argon.rawValue, displayName: "Gemini 4 Argon",
                    fiveHour: nil,
                    sevenDay: .init(
                        kind: .sevenDay, remainingPercent: exhausted ? 0 : 37,
                        resetsAt: now.addingTimeInterval(86_400 * 6)),
                    isExhausted: exhausted))
        }
        return AntigravityQuotaSnapshot(
            fetchedAt: now, groups: groups, subscriptionPlan: base.subscriptionPlan,
            thirdPartyAvailability: scenario == "denied" ? .unavailable : scenario == "unknown" ? .unknown : .available,
            argonAvailability: scenario == "argon-denied"
                ? .unavailable : scenario == "argon-unknown" ? .unknown : .available)
    }

    static func failure(_ scenario: String) -> AntigravityQuotaClientError? {
        switch scenario {
        case "signin": .cliAuthenticationRequired
        case "failed": .cliQueryFailed
        default: nil
        }
    }
}
