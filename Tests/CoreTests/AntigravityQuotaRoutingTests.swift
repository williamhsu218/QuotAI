import Foundation
import Testing

@testable import QuotAICore

@Test("Antigravity quota comes only from the CLI")
func antigravityQuotaUsesCLIOnly() async throws {
    let snapshot = try await AntigravityQuotaClient(cli: { .preview }).fetch()
    #expect(snapshot == .preview)
}

@Test(
    "Every Antigravity CLI failure is reported as-is, with no local-service fallback",
    arguments: [
        AntigravityQuotaClientError.cliUnavailable, .cliQueryFailed, .cliTimedOut, .cliAuthenticationRequired,
        .protocolChanged
    ])
func antigravityCLIFailuresAreNotMasked(error: AntigravityQuotaClientError) async {
    let client = AntigravityQuotaClient(cli: { throw error })
    await #expect(throws: error) { try await client.fetch() }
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
