import Foundation
import Testing

@testable import QuotAICore

@Test("A CLI error or an unrelated JSON response does not deny model access")
func rejectsInvalidCLIModelListing() {
    for (status, command, turns) in [("ERROR", "models", 0), ("SUCCESS", "usage", 0), ("SUCCESS", "models", 1)] {
        let report = Data(
            #"{"status":"\#(status)","num_turns":\#(turns),"command":{"name":"\#(command)","data":{"models":[{"id":"gemini-4-hydrogen-high"}]}}}"#
                .utf8)
        let access = AntigravityModelAccessParser.cliAvailability(data: report)
        #expect(access.thirdParty == .unknown && access.argon == .unknown)
    }
}

@Test(
    "CLI model listings grant third-party access independent of model version",
    arguments: ["claude-opus-5-5", "claude-sonnet-4-6", "gpt-oss-120b-medium"])
func thirdPartyModelAccess(model: String) {
    let listing = antigravityCLIModelList(["gemini-3-8-flash", model])
    let access = AntigravityModelAccessParser.cliAvailability(data: listing)
    #expect(access.thirdParty == .available)
}

@Test("A Gemini-only listing explicitly denies third-party and Argon access")
func geminiOnlyListingDeniesAccess() {
    let access = AntigravityModelAccessParser.cliAvailability(data: antigravityCLIModelList(["gemini-3-8-flash"]))
    #expect(access.thirdParty == .unavailable && access.argon == .unavailable)
}

@Test("Missing, empty and unfamiliar listings remain unknown rather than denying access")
func modelAccessReadFailure() {
    for data: Data? in [
        nil, Data("invalid".utf8), antigravityCLIModelList([]),
        antigravityCLIModelList(["gemini-3-8-flash", "future-family"])
    ] {
        let access = AntigravityModelAccessParser.cliAvailability(data: data)
        #expect(access.thirdParty == .unknown && access.argon == .unknown)
    }
}

@Test("A denied pool is hidden despite returned quota, and selections fall back for display only")
func deniedPoolAndSelectionFallback() {
    let base = AntigravityQuotaSnapshot.preview
    let denied = AntigravityQuotaSnapshot(
        fetchedAt: base.fetchedAt, groups: base.groups, thirdPartyAvailability: .unavailable)
    #expect(denied.panelGroups.map(\.id) == ["gemini"])
    #expect(denied.panelGroup(id: "3p")?.id == "gemini")
    #expect(denied.group(id: "3p")?.id == "gemini")
    let unknown = AntigravityQuotaSnapshot(fetchedAt: base.fetchedAt, groups: base.groups)
    #expect(unknown.group(id: "3p")?.orderedQuotas.isEmpty == true)
    #expect(unknown.panelGroups.count == 2)
    #expect(base.panelGroups.count == 2)  // Access restoration brings the tab back.
}

@Test("Model access failures suppress third-party menu numbers without a permission fallback")
func unknownAccessMenuBar() {
    let base = AntigravityQuotaSnapshot.preview
    let unknown = AntigravityQuotaSnapshot(fetchedAt: base.fetchedAt, groups: base.groups)
    let menu = MenuBarPresentation(
        provider: .antigravity, antigravityEnabled: true, antigravityAvailable: true,
        selectedGroupID: "3p", mode: .both, codexSnapshot: .preview, antigravitySnapshot: unknown,
        isStayAwakeActive: false)
    #expect(menu.groupID == "3p")
    #expect(menu.lines == ["--"])
    #expect(menu.detail.contains(unknown.thirdPartyStatusMessage!))
    #expect(!menu.detail.contains("44%"))
    #expect(unknown.group(id: "gemini")?.fiveHour?.remainingPercent == 76)
}

@Test("A missing third-party quota is a read failure even when model access is granted")
func availableModelsWithoutQuota() {
    let base = AntigravityQuotaSnapshot.preview
    let missing = AntigravityQuotaSnapshot(
        fetchedAt: base.fetchedAt, groups: [base.groups[0]], thirdPartyAvailability: .available)
    #expect(missing.panelGroups.map(\.id) == ["gemini", "3p"])
    #expect(missing.group(id: "3p")?.orderedQuotas.isEmpty == true)
}

@Test("Only a real zero fraction means exhausted; small positive fractions do not deny access")
func exhaustedQuotaDoesNotHideTab() throws {
    for fraction in [0.0, 0.001] {
        let quota = antigravityCLIUsageReport(
            groups: #"[{"name":"Claude","buckets":[{"id":"3p-5h","window":"5h","remaining_fraction":\#(fraction)}]}]"#)
        let snapshot = try AntigravityQuotaParser.parseCLIReport(
            quota, modelList: antigravityCLIModelList(["claude-opus-5-5"]))
        #expect(snapshot.thirdPartyAvailability == .available)
        #expect(snapshot.panelGroups.map(\.id) == ["3p"])
        #expect(snapshot.panelGroup(id: "3p")?.fiveHour?.remainingPercent == 0)
        #expect(snapshot.panelGroup(id: "3p")?.isExhausted == (fraction == 0))
    }
}

@Test(
    "Argon access follows the CLI model listing",
    arguments: ["gemini-4-argon-low", "gemini-4-argon-medium", "gemini-4-argon-high"])
func argonAccountAccess(model: String) {
    let access = AntigravityModelAccessParser.cliAvailability(data: antigravityCLIModelList([model]))
    #expect(access.argon == .available)
    // An Argon entry is a known Google model, not an unknown third-party family.
    #expect(access.thirdParty == .unavailable)
}

@Test("An Argon bucket never proves entitlement, and denial falls back for display only")
func argonSafePresentationAndFallback() throws {
    let base = AntigravityQuotaSnapshot.preview
    let argon = AntigravityQuotaGroup(
        id: AntigravityQuotaTab.argon.rawValue, displayName: "Gemini 4 Argon",
        fiveHour: nil, sevenDay: .init(kind: .sevenDay, remainingPercent: 37, resetsAt: nil))

    let unknown = AntigravityQuotaSnapshot(
        fetchedAt: base.fetchedAt, groups: base.groups + [argon],
        thirdPartyAvailability: .available)
    #expect(unknown.panelGroup(id: argon.id)?.orderedQuotas.isEmpty == true)
    #expect(unknown.panelGroups.map(\.id) == ["gemini", argon.id, "3p"])
    let menu = MenuBarPresentation(
        provider: .antigravity, antigravityEnabled: true, antigravityAvailable: true,
        selectedGroupID: argon.id, mode: .both, codexSnapshot: .preview, antigravitySnapshot: unknown,
        isStayAwakeActive: false)
    #expect(menu.groupID == argon.id && menu.icon == .antigravity && menu.lines == ["--"])
    #expect(menu.detail.contains(try #require(unknown.modelStatusMessage(for: argon.id))))
    #expect(!menu.detail.contains("37%"))

    let denied = AntigravityQuotaSnapshot(
        fetchedAt: base.fetchedAt, groups: base.groups + [argon],
        thirdPartyAvailability: .available, argonAvailability: .unavailable)
    #expect(denied.panelGroups.map(\.id) == ["gemini", "3p"])
    #expect(denied.panelGroup(id: argon.id)?.id == "gemini")
    #expect(denied.panelGroup(id: "3p")?.id == "3p")

    // Ultra-style shared quota must not invent a second Argon pool.
    let shared = AntigravityQuotaSnapshot(
        fetchedAt: base.fetchedAt, groups: base.groups,
        thirdPartyAvailability: .available, argonAvailability: .available)
    #expect(shared.panelGroups.map(\.id) == ["gemini", "3p"])
}
