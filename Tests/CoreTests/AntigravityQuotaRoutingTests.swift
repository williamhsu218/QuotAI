import Foundation
import Testing

@testable import QuotAICore

@Test("Antigravity CLI quota does not require a desktop runtime")
func antigravityCLIPrecedesDesktopDiscovery() async throws {
    let discoveryCalls = CallLog<Bool>()
    let client = AntigravityQuotaClient(
        discover: {
            await discoveryCalls.append(true)
            throw AntigravityQuotaClientError.notRunning
        },
        cli: { .preview })

    let snapshot = try await client.fetch()
    #expect(snapshot == .preview)
    #expect(await discoveryCalls.values.isEmpty)
}

@Test("Antigravity uses desktop RPC only when the CLI is unavailable")
func antigravityDesktopFallbackDoesNotMaskCLIErrors() async throws {
    let cliFailure = LockedValue(AntigravityQuotaClientError.cliUnavailable)
    let discoveryCalls = CallLog<Bool>()
    let rpcCalls = CallLog<String>()
    let runtime = AntigravityQuotaClient.Runtime(
        processID: 1, host: "127.0.0.1", port: 10_000, scheme: "http", csrfToken: "fixture")
    let client = AntigravityQuotaClient(
        discover: {
            await discoveryCalls.append(true)
            return .localService([runtime])
        },
        isAlive: { _ in true },
        rpc: { _, path, _ in
            await rpcCalls.append(path)
            return Data(
                #"{"groups":[{"displayName":"Gemini","buckets":[{"bucketId":"gemini-5h","window":"5h","remainingFraction":0.42}]}]}"#
                    .utf8)
        },
        cli: { throw cliFailure.value })

    let fallback = try await client.fetch()
    #expect(fallback.groups.first?.fiveHour?.remainingPercent == 42)

    let failures: [AntigravityQuotaClientError] = [
        .cliQueryFailed, .cliTimedOut, .cliAuthenticationRequired, .protocolChanged
    ]
    for error in failures {
        cliFailure.value = error
        await #expect(throws: error) { try await client.fetch() }
    }
    #expect(await discoveryCalls.values.count == 1)
    #expect(await rpcCalls.values.count == 2)
}

@Test("Antigravity caches CLI capability until the executable changes")
func antigravityCLIVersionCheckCachesByExecutable() async throws {
    let directory = try TemporaryDirectory()
    defer { directory.remove() }
    let executable = directory.file("agy")
    let versionCalls = directory.file("version.calls")

    func writeExecutable(version: String) throws {
        let script = #"""
            #!/bin/sh
            set -eu
            case "$1" in
              --version)
                printf 'probe\n' >> "${0%/*}/version.calls"
                printf '%s\n' '\#(version)' ;;
              --output-format)
                [ "$2" = "json" ] && [ "$3" = "models" ] || exit 2
                printf '%s\n' '{"status":"SUCCESS","num_turns":0,"command":{"name":"models","data":{"models":[{"id":"gemini-4-argon-high","label":"Gemini 4 Argon"},{"id":"gpt-oss-120b-medium","label":"GPT-OSS"}]}}}' ;;
              *) exit 2 ;;
            esac
            """#
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }

    try writeExecutable(version: "1.5.13")
    let original = try #require(AntigravityCLI.ExecutableIdentity(executable: executable))
    let models = try await AntigravityCLI.fetchModelAccess(executable: executable)
    #expect(models.thirdParty == .available && models.argon == .available)
    _ = try await AntigravityCLI.fetchModelAccess(executable: executable)
    #expect(try String(contentsOf: versionCalls, encoding: .utf8) == "probe\n")

    try writeExecutable(version: "1.5.12")
    #expect(AntigravityCLI.ExecutableIdentity(executable: executable) != original)
    await #expect(throws: AntigravityQuotaClientError.cliUnavailable) {
        try await AntigravityCLI.fetchModelAccess(executable: executable)
    }
    #expect(try String(contentsOf: versionCalls, encoding: .utf8) == "probe\nprobe\n")
}
