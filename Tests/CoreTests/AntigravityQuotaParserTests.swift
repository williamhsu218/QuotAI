import Foundation
import Testing

@testable import QuotAICore

private func cliQuotaReport(command: String = "usage", turns: Int = 0, tokens: Int = 0) -> Data {
    Data(
        #"""
        {
          "status":"SUCCESS", "num_turns":\#(turns),
          "usage":{"input_tokens":\#(tokens),"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":\#(tokens)},
          "command":{"name":"\#(command)","data":{"groups":[
            {"name":"Gemini Models","buckets":[
              {"id":"gemini-5h","window":"5h","remaining_fraction":0.42,"reset_time":"2026-08-20T13:05:00Z"},
              {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.72}
            ]},
            {"name":"Claude and GPT models","buckets":[
              {"id":"3p-5h","window":"5h","remaining_fraction":0},
              {"id":"3p-weekly","window":"weekly","remaining_fraction":1,"disabled":true}
            ]},
            {"name":"Gemini 4 Argon","buckets":[
              {"id":"gemini-argon-wtu-weekly","window":"weekly","remaining_fraction":0.83}
            ]}
          ]}}
        }
        """#.utf8)
}

@Test("Reads structured CLI quota, reset times and independent model access")
func parsesAntigravityCLIQuota() throws {
    let models = Data("gemini-4-argon-high\tGemini 4 Argon\ngpt-oss-120b-medium\tGPT-OSS\n".utf8)
    let snapshot = try AntigravityQuotaParser.parseCLIReport(cliQuotaReport(), modelList: models)
    #expect(snapshot.source == .cli)
    #expect(snapshot.panelGroups.map(\.id) == ["gemini", "gemini-argon-wtu", "3p"])
    #expect(snapshot.panelGroup(id: "gemini")?.fiveHour?.remainingPercent == 42)
    #expect(
        snapshot.panelGroup(id: "gemini")?.fiveHour?.resetsAt
            == ISO8601DateFormatter().date(from: "2026-08-20T13:05:00Z"))
    #expect(snapshot.panelGroup(id: "gemini-argon-wtu")?.orderedQuotas.map(\.kind) == [.sevenDay])
    #expect(snapshot.panelGroup(id: "3p")?.fiveHour?.remainingPercent == 0)
    #expect(snapshot.panelGroup(id: "3p")?.isExhausted == true)
    #expect(snapshot.panelGroup(id: "3p")?.sevenDay == nil)
}

@Test("Antigravity CLI full quota with an epoch reset stays current")
func antigravityCLIEpochReset() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let report = Data(
        #"""
        {
          "status":"SUCCESS", "num_turns":0,
          "usage":{"input_tokens":0,"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":0},
          "command":{"name":"usage","data":{"groups":[
            {"name":"Gemini Models","buckets":[
              {"id":"gemini-5h","window":"5h","remaining_fraction":1,"reset_time":"2026-11-26T06:30:00Z"}
            ]},
            {"name":"Claude and GPT models","buckets":[
              {"id":"3p-5h","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},
              {"id":"3p-weekly","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00.000Z"}
            ]}
          ]}}
        }
        """#.utf8)
    let models = Data("gemini-4-neon-high\tGemini 4 Neon\nclaude-opus-5-5-high\tClaude Opus 5.5\n".utf8)
    let snapshot = try AntigravityQuotaParser.parseCLIReport(report, modelList: models, fetchedAt: now)
    let claude = try #require(snapshot.panelGroup(id: "3p"))
    #expect(claude.orderedQuotas.map(\.remainingPercent) == [100, 100])
    #expect(claude.orderedQuotas.allSatisfy { $0.resetsAt == nil })
    #expect(claude.menuBarLines(for: .both, now: now) == ["5h 100%", "7d 100%"])
    #expect(snapshot.panelGroup(id: "gemini")?.fiveHour?.isExpired(at: now) == true)
}

@Test("CLI quota buckets alone do not prove access to Argon or third-party models")
func antigravityCLIRequiresIndependentModelAccess() throws {
    let models = Data("gemini-4-hydrogen-high\tGemini 4 Hydrogen\n".utf8)
    let denied = try AntigravityQuotaParser.parseCLIReport(cliQuotaReport(), modelList: models)
    #expect(denied.panelGroups.map(\.id) == ["gemini"])
    #expect(denied.thirdPartyAvailability == .unavailable && denied.argonAvailability == .unavailable)

    let unknown = try AntigravityQuotaParser.parseCLIReport(cliQuotaReport(), modelList: nil)
    #expect(unknown.thirdPartyAvailability == .unknown && unknown.argonAvailability == .unknown)
    #expect(unknown.panelGroup(id: "3p")?.orderedQuotas.isEmpty == true)
    #expect(unknown.panelGroup(id: "gemini-argon-wtu")?.orderedQuotas.isEmpty == true)
}

@Test("Rejects CLI output that is not a zero-turn structured usage report")
func rejectsAntigravityCLINonQuotaResults() {
    for invalid in [cliQuotaReport(command: "model"), cliQuotaReport(turns: 1), cliQuotaReport(tokens: 1)] {
        #expect(throws: AntigravityQuotaParserError.missingResponse) {
            try AntigravityQuotaParser.parseCLIReport(invalid, modelList: nil)
        }
    }
}

@Test("Antigravity CLI queries quota without starting a model lookup")
func antigravityCLIReadsQuotaIndependently() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "quotai-quota-cli-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    try cliQuotaReport().write(to: directory.appendingPathComponent("quota.output"))
    let executable = directory.appendingPathComponent("agy")
    let script = #"""
        #!/bin/sh
        set -eu
        fixture_dir=${0%/*}
        case "$1" in
          --version) printf '1.5.13\n'; exit 0 ;;
          --settings)
            [ "$3" = "--print-timeout" ] && [ "$4" = "28s" ] || exit 2
            printf 'Reading quota diagnostic\n' >&2
            /bin/cat "$fixture_dir/quota.output" ;;
          models|--output-format) : > "$fixture_dir/models.called"; exit 2 ;;
          *) exit 2 ;;
        esac
        """#
    try script.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

    let snapshot = try await AntigravityCLI.fetch(executable: executable)
    #expect(snapshot.panelGroups.map(\.id) == ["gemini", "gemini-argon-wtu", "3p"])
    #expect(snapshot.argonAvailability == .unknown && snapshot.thirdPartyAvailability == .unknown)
    #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("models.called").path))
}

@Test(
    "Antigravity distinguishes sign-in errors from other command failures",
    arguments: [
        (1, "", "Authentication required", AntigravityQuotaClientError.cliAuthenticationRequired),
        (1, #"{"status":"ERROR","error":"Authentication required"}"#, "", .cliAuthenticationRequired),
        (0, #"{"status":"ERROR","error":"Authentication required"}"#, "", .cliAuthenticationRequired),
        (1, "", "Unable to reach service", .cliQueryFailed)
    ])
func antigravityCLIReportsSignInRequirement(
    exitStatus: Int, output: String, diagnostic: String, expected: AntigravityQuotaClientError
) async throws {
    let directory = try TemporaryDirectory()
    defer { directory.remove() }
    try output.write(to: directory.file("stdout"), atomically: true, encoding: .utf8)
    // A large preceding diagnostic must not block stdout or hide the final login error.
    var diagnostics = Data(repeating: 65, count: 128 * 1024)
    diagnostics.append(contentsOf: "\n\(diagnostic)\n".utf8)
    try diagnostics.write(to: directory.file("stderr"))
    let executable = directory.file("agy")
    let script = #"""
        #!/bin/sh
        case "$1" in
          --version) printf '1.5.13\n' ;;
          --settings)
            /bin/cat "${0%/*}/stderr" >&2
            /bin/cat "${0%/*}/stdout"
            exit \#(exitStatus) ;;
          *) exit 2 ;;
        esac
        """#
    try script.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

    await #expect(throws: expected) { try await AntigravityCLI.fetch(executable: executable) }
}

@Test("Antigravity CLI reports a distinct error when the quota read times out")
func antigravityCLIReportsQuotaTimeout() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "quotai-timeout-cli-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("agy")
    let script = """
        #!/bin/sh
        case "$1" in
          --version) printf '1.5.13\\n' ;;
          --settings) exec /bin/sleep 5 ;;
          *) exit 2 ;;
        esac
        """
    try script.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

    await #expect(throws: AntigravityQuotaClientError.cliTimedOut) {
        try await AntigravityCLI.fetch(executable: executable, usageTimeout: 0.2)
    }
}

@Test("Parses Antigravity CLI plan fields without requiring them for the quota report")
func parsesAntigravityCLIPlanMetadata() throws {
    let reportWithPlan = Data(
        #"""
        {
          "status":"SUCCESS", "num_turns":0,
          "usage":{"input_tokens":0,"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":0},
          "command":{"name":"usage","data":{"plan_tier":12,"plan_name":"Google AI Ultra","groups":[
            {"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.9}]}
          ]}}
        }
        """#.utf8)
    let snapshot = try AntigravityQuotaParser.parseCLIReport(reportWithPlan, modelList: nil)
    #expect(snapshot.subscriptionPlan?.displayName == "Ultra")
    #expect(AntigravityQuotaParser.cliSubscriptionPlan("Pro")?.displayName == "Pro")
    #expect(AntigravityQuotaParser.cliSubscriptionPlan("Google AI Free")?.displayName == "Free")
    #expect(AntigravityQuotaParser.cliSubscriptionPlan("Gemini Enterprise")?.displayName == "Enterprise")
}

@Test("Antigravity CLI subscription probe reads plan_tier via ephemeral statusLine settings")
func antigravityCLISubscriptionProbeReadsPlanTier() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "quotai-plan-probe-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }

    let executable = directory.appendingPathComponent("agy")
    let script = #"""
        #!/bin/sh
        set -eu
        if [ "$1" = "--version" ]; then
          printf '1.5.14\n'
          exit 0
        fi
        [ -t 0 ] && [ -t 1 ] && [ -t 2 ] || exit 2
        settings=""
        while [ "$#" -gt 0 ]; do
          if [ "$1" = "--settings" ]; then
            shift
            settings="$1"
          fi
          shift
        done
        cmd=$(printf '%s' "$settings" | /usr/bin/plutil -extract statusLine.command raw -expect string -o - -- -)
        printf '{"agent_state":"error"}\n' | /bin/sh -c "$cmd" >/dev/null
        printf '{"agent_state":"idle"}\n' | /bin/sh -c "$cmd" >/dev/null
        /bin/sleep 2
        printf '{"agent_state":"idle","plan_tier":"Google AI Pro","email":"private@example.invalid"}\n' | /bin/sh -c "$cmd" >/dev/null
        """#
    try script.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

    let plan = try await AntigravityCLI.fetchSubscriptionPlan(executable: executable)
    #expect(plan?.displayName == "Pro")
}

@Test("Parses Antigravity groups without merging them into Codex usage")
func parsesAntigravityQuotaGroups() throws {
    let json = #"""
        {
          "response": {
            "description": "Quota summary",
            "groups": [
              {
                "displayName": "Gemini Models",
                "description": "Gemini group",
                "buckets": [
                  {"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.61,"resetTime":"2026-08-25T01:00:00Z"},
                  {"bucketId":"gemini-5h","window":"5h","remainingFraction":0.82,"resetTime":"2026-08-20T13:05:00Z"}
                ]
              },
              {
                "displayName": "Claude and GPT models",
                "buckets": [
                  {"bucketId":"3p-weekly","window":"weekly","remainingFraction":0.28,"resetTime":"2026-08-24T09:30:00Z"},
                  {"bucketId":"3p-5h","window":"5h","remainingFraction":0.44,"resetTime":"2026-08-20T14:18:00Z"}
                ]
              }
            ]
          }
        }
        """#

    let fetchedAt = Date(timeIntervalSince1970: 1_787_190_000)
    let snapshot = try AntigravityQuotaParser.parse(
        data: try #require(json.data(using: .utf8)),
        fetchedAt: fetchedAt
    )

    #expect(snapshot.fetchedAt == fetchedAt)
    #expect(snapshot.groups.map(\.id) == ["gemini", "3p"])
    #expect(snapshot.groups[0].fiveHour?.remainingPercent == 82)
    #expect(snapshot.groups[0].sevenDay?.remainingPercent == 61)
    #expect(snapshot.groups[1].fiveHour?.remainingPercent == 44)
    #expect(snapshot.groups[1].sevenDay?.remainingPercent == 28)
    #expect(snapshot.groups[0].orderedQuotas.map(\.kind) == [.fiveHour, .sevenDay])
}

@Test("Uses the existing 5h and 7d menu bar display mode for Antigravity")
func formatsAntigravityMenuBarLines() {
    let geminiGroup = AntigravityQuotaSnapshot.preview.groups[0]
    #expect(geminiGroup.menuBarLines(for: .both) == ["5h 76%", "7d 61%"])
    #expect(geminiGroup.menuBarLines(for: .fiveHour) == ["5h 76%"])
    #expect(geminiGroup.menuBarLines(for: .sevenDay) == ["7d 61%"])

    let thirdPartyGroup = AntigravityQuotaSnapshot.preview.groups[1]
    #expect(thirdPartyGroup.menuBarLines(for: .both) == ["5h 44%", "7d 28%"])
}

@Test("Hides the 5-hour quota when Antigravity group omits it")
func antigravityOmitsMissingFiveHourWindow() {
    let group = AntigravityQuotaGroup(
        id: "gemini",
        displayName: "Gemini",
        fiveHour: nil,
        sevenDay: QuotaWindow(kind: .sevenDay, remainingPercent: 88, resetsAt: Date())
    )
    #expect(group.menuBarLines(for: .both) == ["7d 88%"])
    #expect(group.menuBarLines(for: .fiveHour) == ["5h --"])
    #expect(group.menuBarLines(for: .sevenDay) == ["7d 88%"])
}

@Test("Antigravity quota tabs preserve separate pools and fall back for a missing selection")
func antigravityQuotaTabSelection() {
    let snapshot = AntigravityQuotaSnapshot.preview
    #expect(snapshot.panelGroup(id: "gemini")?.fiveHour?.remainingPercent == 76)
    #expect(snapshot.panelGroup(id: "3p")?.fiveHour?.remainingPercent == 44)
    #expect(snapshot.panelGroup(id: "3p")?.sevenDay?.remainingPercent == 28)
    #expect(snapshot.panelGroup(id: "removed")?.id == "gemini")
    #expect(snapshot.panelGroup(id: nil)?.id == "gemini")
    #expect(snapshot.panelGroup(id: "")?.id == "gemini")
    let single = AntigravityQuotaSnapshot(
        fetchedAt: snapshot.fetchedAt, groups: [snapshot.groups[1]], thirdPartyAvailability: .available)
    #expect(single.panelGroup(id: "gemini")?.id == "3p")
    let empty = AntigravityQuotaSnapshot(fetchedAt: snapshot.fetchedAt, groups: [])
    #expect(empty.panelGroup(id: "gemini") == nil)
}

@Test("Antigravity tabs use compact labels and a preference separate from the menu bar")
func antigravityQuotaTabPreferences() throws {
    let suite = "QuotAI.tab-tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("gemini", forKey: DefaultsKey.menuBarAntigravityGroup)
    defaults.set("3p", forKey: DefaultsKey.panelAntigravityGroup)
    #expect(defaults.string(forKey: DefaultsKey.menuBarAntigravityGroup) == "gemini")
    #expect(defaults.string(forKey: DefaultsKey.panelAntigravityGroup) == "3p")
    #expect(AntigravityQuotaTab.allCases.map(\.title) == ["Gemini", "Argon", "Claude"])
    #expect(AntigravityQuotaTab.allCases.map(\.rawValue) == ["gemini", "gemini-argon-wtu", "3p"])
}

@Test("The two quota tabs never substitute an unknown pool for a known model family")
func antigravityQuotaTabRejectsUnknownPool() {
    let future = AntigravityQuotaGroup(
        id: "future", displayName: "Future models",
        fiveHour: .init(kind: .fiveHour, remainingPercent: 99, resetsAt: nil), sevenDay: nil)
    let known = AntigravityQuotaSnapshot.preview
    let reordered = AntigravityQuotaSnapshot(
        fetchedAt: known.fetchedAt,
        groups: [future, known.groups[1], known.groups[0]], thirdPartyAvailability: .available)
    #expect(reordered.panelGroup(id: "future")?.id == "gemini")
    #expect(reordered.panelGroup(id: "3p")?.fiveHour?.remainingPercent == 44)
    let unknownOnly = AntigravityQuotaSnapshot(fetchedAt: known.fetchedAt, groups: [future])
    #expect(unknownOnly.panelGroup(id: "gemini") == nil)
    #expect(unknownOnly.group(id: "future")?.id == "future")  // Menu bar behavior stays intact.
}

@Test("Accepts a direct quota response and clamps out-of-range fractions")
func parsesDirectAntigravityQuotaResponse() throws {
    let json = #"""
        {
          "groups": [
            {
              "displayName": "Future Group",
              "buckets": [
                {"bucketId":"future_5h","window":"unknown","remainingFraction":1.4,"resetTime":null},
                {"bucketId":"future-monthly","window":"monthly","remainingFraction":0.5,"resetTime":null}
              ]
            }
          ]
        }
        """#

    let snapshot = try AntigravityQuotaParser.parse(
        data: try #require(json.data(using: .utf8))
    )
    #expect(snapshot.groups.count == 1)
    #expect(snapshot.groups[0].id == "future")
    #expect(snapshot.groups[0].fiveHour?.remainingPercent == 100)
    #expect(snapshot.groups[0].sevenDay == nil)
}

@Test("Rejects responses with no recognizable Antigravity windows")
func rejectsUnrecognizedAntigravityQuotaResponse() throws {
    let json =
        #"{"response":{"groups":[{"displayName":"Future","buckets":[{"bucketId":"future-monthly","window":"monthly","remainingFraction":0.5}]}]}}"#

    #expect(throws: AntigravityQuotaParserError.missingRecognizableQuotas) {
        try AntigravityQuotaParser.parse(
            data: try #require(json.data(using: .utf8))
        )
    }
}

@Test("Parses Antigravity subscription plan when present in response")
func parsesAntigravitySubscriptionPlan() throws {
    let json = #"""
        {
          "response": {
            "planType": "ultra",
            "groups": [
              {
                "displayName": "Gemini Models",
                "buckets": [
                  {"bucketId":"gemini-5h","window":"5h","remainingFraction":0.82,"resetTime":"2026-08-20T13:05:00Z"}
                ]
              }
            ]
          }
        }
        """#

    let snapshot = try AntigravityQuotaParser.parse(
        data: try #require(json.data(using: .utf8))
    )
    #expect(snapshot.subscriptionPlan?.identifier == "ultra")
    #expect(snapshot.subscriptionPlan?.displayName == "Ultra")
}

@Test("Parses Antigravity user tier and plan status from GetUserStatus payload")
func parsesAntigravityUserStatusPayload() throws {
    let quotaJson = #"""
        {
          "response": {
            "groups": [
              {
                "displayName": "Gemini Models",
                "buckets": [
                  {"bucketId":"gemini-5h","window":"5h","remainingFraction":0.93,"resetTime":"2026-08-24T11:10:40Z"}
                ]
              }
            ]
          }
        }
        """#

    let userStatusJson = #"""
        {
          "userStatus": {
            "planStatus": {
              "planInfo": {
                "planName": "Pro",
                "teamsTier": "TEAMS_TIER_PRO"
              }
            },
            "userTier": {
              "id": "g1-pro-tier",
              "name": "Google AI Pro",
              "description": "Google AI Pro"
            }
          }
        }
        """#

    let snapshot = try AntigravityQuotaParser.parse(
        data: try #require(quotaJson.data(using: .utf8)),
        userStatusData: userStatusJson.data(using: .utf8)
    )

    #expect(snapshot.subscriptionPlan?.displayName == "Pro")
}

@Test("Antigravity 2.25 Argon weekly quota stays separate from Gemini and third-party pools")
func parsesDedicatedArgonWeeklyPool() throws {
    // Vendor schema observed on 2026-10-23; percentages are synthetic and deliberately distinct.
    let json =
        #"{"response":{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.94},{"bucketId":"gemini-5h","window":"5h","remainingFraction":1}]},{"displayName":"Claude and GPT models","buckets":[{"bucketId":"3p-weekly","window":"weekly","remainingFraction":0.82}]},{"displayName":"Gemini 4 Argon","buckets":[{"bucketId":"gemini-argon-wtu-weekly","window":"weekly","remainingFraction":0.37,"resetTime":"2026-10-30T02:58:21Z"}]}]}}"#
    let status =
        #"{"userStatus":{"planStatus":{"planInfo":{"teamsTier":"TEAMS_TIER_PRO"}},"cascadeModelConfigData":{"clientModelConfigs":[{"modelId":"gemini-4-argon-high","allowedTiers":["TEAMS_TIER_PRO"]},{"modelId":"claude-opus-5-5-high"}]}}}"#
    let snapshot = try AntigravityQuotaParser.parse(data: Data(json.utf8), userStatusData: Data(status.utf8))
    let argonID = "gemini-argon-wtu"
    #expect(snapshot.argonAvailability == .available)
    #expect(snapshot.panelGroups.map(\.id) == ["gemini", argonID, "3p"])
    let argon = try #require(snapshot.panelGroup(id: argonID))
    #expect(argon.id == argonID)
    #expect(argon.fiveHour == nil)
    #expect(argon.sevenDay?.remainingPercent == 37)
    #expect(argon.sevenDay?.resetsAt == ISO8601DateFormatter().date(from: "2026-10-30T02:58:21Z"))
    #expect(snapshot.panelGroup(id: "gemini")?.sevenDay?.remainingPercent == 94)
    #expect(snapshot.panelGroup(id: "3p")?.sevenDay?.remainingPercent == 82)
    for mode in MenuBarQuotaDisplayMode.allCases {
        let menu = MenuBarPresentation(
            provider: .antigravity, antigravityEnabled: true, antigravityAvailable: true,
            selectedGroupID: argonID, mode: mode, codexSnapshot: .preview, antigravitySnapshot: snapshot,
            isStayAwakeActive: false)
        #expect(menu.groupID == argonID && menu.icon == .antigravity)
        #expect(menu.lines == (mode == .fiveHour ? ["5h --"] : ["7d 37%"]))
        #expect(menu.detail.contains("Gemini 4 Argon"))
    }
}

@Test("Zero Argon quota remains visible with its reset time and access")
func argonZeroQuota() throws {
    let data = Data(
        #"{"groups":[{"displayName":"Gemini 4 Argon","buckets":[{"bucketId":"gemini-argon-wtu-weekly","window":"weekly","remainingFraction":0,"resetTime":"2026-10-30T02:58:21Z"}]}]}"#
            .utf8)
    let status = Data(
        #"{"cascadeModelConfigData":{"clientModelConfigs":[{"modelId":"gemini-4-argon-medium","quotaInfo":{"remainingFraction":0}}]}}"#
            .utf8)
    let snapshot = try AntigravityQuotaParser.parse(data: data, userStatusData: status)
    let group = try #require(snapshot.panelGroup(id: "gemini-argon-wtu"))
    #expect(group.id == "gemini-argon-wtu" && group.isExhausted)
    #expect(group.sevenDay?.remainingPercent == 0 && group.sevenDay?.resetsAt != nil)
    #expect(snapshot.argonAvailability == .available)
}
