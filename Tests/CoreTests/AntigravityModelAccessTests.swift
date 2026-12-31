import Foundation
import Testing

@testable import QuotAICore

@Test("A CLI error or an unrelated JSON response does not deny model access")
func rejectsInvalidCLIModelListing() {
    for (status, command, turns) in [("ERROR", "models", 0), ("SUCCESS", "usage", 0), ("SUCCESS", "models", 1)] {
        let report = Data(
            #"{"status":"\#(status)","num_turns":\#(turns),"command":{"name":"\#(command)","data":{"models":[{"id":"gemini-4-hydrogen-high"}]}}}"#
                .utf8)
        #expect(AntigravityModelAccessParser.argonAvailability(cliModelList: report) == .unknown)
    }
}

@Test(
    "A listing of familiar models without Argon denies Argon access",
    arguments: [["gemini-3-8-flash"], ["gemini-3-8-flash", "claude-opus-5-5", "gpt-oss-120b-medium"]])
func listingWithoutArgonDeniesAccess(models: [String]) {
    let listing = antigravityCLIModelList(models)
    #expect(AntigravityModelAccessParser.argonAvailability(cliModelList: listing) == .unavailable)
}

@Test("Missing, empty and unfamiliar listings remain unknown rather than denying access")
func modelAccessReadFailure() {
    for data: Data? in [
        nil, Data("invalid".utf8), antigravityCLIModelList([]),
        antigravityCLIModelList(["gemini-3-8-flash", "future-family"])
    ] {
        #expect(AntigravityModelAccessParser.argonAvailability(cliModelList: data) == .unknown)
    }
}

@Test("The third-party pool is dropped, and a saved choice of it shows Gemini everywhere")
func thirdPartyPoolIsNotShown() throws {
    let gemini = #"{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.76}]}"#
    // An exhausted pool must not surface through the lowest-quota row, reminders or history either.
    let thirdParty = #"{"name":"Claude and GPT","buckets":[{"id":"3p-5h","window":"5h","remaining_fraction":0}]}"#
    let models = antigravityCLIModelList(["gemini-3-8-flash", "claude-opus-5-5", "gpt-oss-120b-medium"])
    let snapshot = try AntigravityQuotaParser.parseCLIReport(
        antigravityCLIUsageReport(groups: "[\(thirdParty),\(gemini)]"), modelList: models)
    #expect(snapshot.groups.map(\.id) == ["gemini"])
    #expect(snapshot.displayGroups == snapshot.groups && snapshot.panelGroups == snapshot.groups)
    #expect(snapshot.panelGroup(id: "3p")?.id == "gemini")
    let menu = MenuBarPresentation(
        provider: .antigravity, antigravityEnabled: true, antigravityAvailable: true,
        selectedGroupID: "3p", mode: .both, codexSnapshot: .preview, antigravitySnapshot: snapshot,
        isStayAwakeActive: false)
    #expect(menu.groupID == "gemini" && menu.lines == ["5h 76%"])
    #expect(!menu.detail.contains("Claude"))

    // Without a Gemini pool there is nothing to show, which is a read failure rather than a zero.
    #expect(throws: AntigravityQuotaParserError.missingRecognizableQuotas) {
        try AntigravityQuotaParser.parseCLIReport(
            antigravityCLIUsageReport(groups: "[\(thirdParty)]"), modelList: models)
    }
}

@Test("Only a real zero fraction means exhausted")
func exhaustedQuotaNeedsRealZero() throws {
    for fraction in [0.0, 0.001] {
        let quota = antigravityCLIUsageReport(
            groups: #"[{"buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":\#(fraction)}]}]"#)
        let snapshot = try AntigravityQuotaParser.parseCLIReport(quota, modelList: nil)
        #expect(snapshot.panelGroup(id: "gemini")?.fiveHour?.remainingPercent == 0)
        #expect(snapshot.panelGroup(id: "gemini")?.isExhausted == (fraction == 0))
    }
}

@Test(
    "Argon access follows the CLI model listing",
    arguments: ["gemini-4-argon-low", "gemini-4-argon-medium", "gemini-4-argon-high"])
func argonAccountAccess(model: String) {
    let listing = antigravityCLIModelList([model, "future-family"])
    #expect(AntigravityModelAccessParser.argonAvailability(cliModelList: listing) == .available)
}

@Test("An Argon bucket never proves entitlement, and denial falls back for display only")
func argonSafePresentationAndFallback() throws {
    let base = AntigravityQuotaSnapshot.preview
    let argon = AntigravityQuotaGroup(
        id: AntigravityQuotaTab.argon.rawValue, displayName: "Gemini 4 Argon",
        fiveHour: nil, sevenDay: .init(kind: .sevenDay, remainingPercent: 37, resetsAt: nil))

    let unknown = AntigravityQuotaSnapshot(
        fetchedAt: base.fetchedAt, groups: base.groups + [argon])
    #expect(unknown.panelGroup(id: argon.id)?.orderedQuotas.isEmpty == true)
    #expect(unknown.panelGroups.map(\.id) == ["gemini", argon.id])
    let menu = MenuBarPresentation(
        provider: .antigravity, antigravityEnabled: true, antigravityAvailable: true,
        selectedGroupID: argon.id, mode: .both, codexSnapshot: .preview, antigravitySnapshot: unknown,
        isStayAwakeActive: false)
    #expect(menu.groupID == argon.id && menu.icon == .antigravity && menu.lines == ["--"])
    #expect(menu.detail.contains(try #require(unknown.modelStatusMessage(for: argon.id))))
    #expect(!menu.detail.contains("37%"))

    let denied = AntigravityQuotaSnapshot(
        fetchedAt: base.fetchedAt, groups: base.groups + [argon], argonAvailability: .unavailable)
    #expect(denied.panelGroups.map(\.id) == ["gemini"])
    #expect(denied.panelGroup(id: argon.id)?.id == "gemini")

    // Ultra-style shared quota must not invent a second Argon pool.
    let shared = AntigravityQuotaSnapshot(
        fetchedAt: base.fetchedAt, groups: base.groups, argonAvailability: .available)
    #expect(shared.panelGroups.map(\.id) == ["gemini"])
}
