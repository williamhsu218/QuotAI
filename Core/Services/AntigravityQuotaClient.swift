import Darwin
import Foundation
import OSLog

enum AntigravityQuotaClientError: LocalizedError {
    case protocolChanged
    case cliUnavailable
    case cliTimedOut
    case cliAuthenticationRequired
    case cliQueryFailed

    var errorDescription: String? {
        switch self {
        case .protocolChanged:
            L10n.text(
                "error.antigravity.protocol_changed",
                fallback: "This Antigravity version uses an unsupported quota format."
            )
        case .cliUnavailable:
            L10n.text(
                "error.antigravity.cli_unavailable",
                fallback: "Install or update Antigravity CLI to 1.5.13 or later, then sign in to read quota."
            )
        case .cliTimedOut:
            L10n.text(
                "error.antigravity.cli_timed_out",
                fallback: "Antigravity CLI did not return quota in time. Try again shortly."
            )
        case .cliAuthenticationRequired:
            L10n.text(
                "error.antigravity.cli_authentication_required",
                fallback: "Sign in to Antigravity CLI, then refresh manually."
            )
        case .cliQueryFailed:
            L10n.text(
                "error.antigravity.cli_query_failed",
                fallback: "Antigravity CLI couldn't read quota. Check that you're signed in and try again."
            )
        }
    }
}

/// Reads Antigravity quota only through the official CLI's documented headless `/usage` command.
actor AntigravityQuotaClient {
    static let shared = AntigravityQuotaClient()
    private nonisolated static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.willhsu.QuotAI",
        category: "AntigravityQuota"
    )

    private let cli: @Sendable () async throws -> AntigravityQuotaSnapshot

    init(cli: @escaping @Sendable () async throws -> AntigravityQuotaSnapshot = { try await AntigravityCLI.fetch() }) {
        self.cli = cli
    }

    func fetch() async throws -> AntigravityQuotaSnapshot {
        try Task.checkCancellation()
        let snapshot = try await cli()
        try Task.checkCancellation()
        Self.logger.info(
            "Antigravity CLI quota refresh succeeded; groupCount=\(snapshot.groups.count, privacy: .public)")
        return snapshot
    }
}

enum AntigravityCLI {
    private static let queue = DispatchQueue(
        label: "com.willhsu.QuotAI.antigravity-cli", qos: .utility, attributes: .concurrent)
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.willhsu.QuotAI", category: "AntigravityCLI")
    private static let versionCapability = VersionCapabilityCache()

    struct ExecutableIdentity: Equatable, Sendable {
        fileprivate let url: URL
        private let device: UInt64
        private let inode: UInt64
        private let size: UInt64
        private let modifiedAt: Date

        init?(executable: URL) {
            guard executable.isFileURL else { return nil }
            let resolved = executable.resolvingSymlinksInPath()
            let files = FileManager.default
            guard let attributes = try? files.attributesOfItem(atPath: resolved.path),
                attributes[.type] as? FileAttributeType == .typeRegular,
                files.isExecutableFile(atPath: resolved.path),
                let device = attributes[.systemNumber] as? NSNumber,
                let inode = attributes[.systemFileNumber] as? NSNumber,
                let size = attributes[.size] as? NSNumber,
                let modifiedAt = attributes[.modificationDate] as? Date
            else { return nil }
            self.url = resolved
            self.device = device.uint64Value
            self.inode = inode.uint64Value
            self.size = size.uint64Value
            self.modifiedAt = modifiedAt
        }
    }

    static func executableIdentity() -> ExecutableIdentity? {
        locate().flatMap(ExecutableIdentity.init(executable:))
    }

    static func fetch(executable: URL? = nil, usageTimeout: TimeInterval = 32) async throws -> AntigravityQuotaSnapshot
    {
        do {
            let executable = try await supportedExecutable(executable)
            let quota: Data
            do {
                quota = try await ProcessIO.capture(
                    executable: executable,
                    arguments: [
                        "--settings", #"{"disableSlashCommands":false}"#, "--print-timeout", "28s",
                        "--log-file", "agy.log", "--output-format", "json", "-p", "/usage"
                    ], timeout: usageTimeout, outputLimit: 1_048_576, captureDiagnostics: true, on: queue)
            } catch ProcessIO.CaptureError.timedOut {
                try Task.checkCancellation()
                throw AntigravityQuotaClientError.cliTimedOut
            } catch ProcessIO.CaptureError.unsuccessfulExit(let output, let diagnostics) {
                try Task.checkCancellation()
                if requiresSignIn(output: output, diagnostics: diagnostics) {
                    throw AntigravityQuotaClientError.cliAuthenticationRequired
                }
                throw AntigravityQuotaClientError.cliQueryFailed
            }
            try Task.checkCancellation()
            if requiresSignIn(output: quota) {
                throw AntigravityQuotaClientError.cliAuthenticationRequired
            }
            return try AntigravityQuotaParser.parseCLIReport(quota, modelList: nil)
        } catch ProcessIO.CaptureError.oversizedOutput {
            throw AntigravityQuotaClientError.protocolChanged
        } catch is ProcessIO.CaptureError {
            try Task.checkCancellation()
            throw AntigravityQuotaClientError.cliQueryFailed
        } catch is AntigravityQuotaParserError {
            throw AntigravityQuotaClientError.protocolChanged
        }
    }

    private struct HeadlessFailure: Decodable {
        let status: String
        let error: String
    }

    private static func requiresSignIn(output: Data, diagnostics: Data = Data()) -> Bool {
        let message = "authentication required"
        if String(decoding: diagnostics, as: UTF8.self).range(of: message, options: .caseInsensitive) != nil {
            return true
        }
        guard let failure = try? JSONDecoder().decode(HeadlessFailure.self, from: output), failure.status == "ERROR"
        else {
            return false
        }
        return failure.error.range(of: message, options: .caseInsensitive) != nil
    }

    static func fetchModelAccess(
        executable: URL? = nil
    ) async throws -> (
        thirdParty: AntigravityModelAvailability, argon: AntigravityModelAvailability
    ) {
        do {
            let executable = try await supportedExecutable(executable)
            let models = try await ProcessIO.capture(
                executable: executable, arguments: ["--output-format", "json", "models"], timeout: 12,
                outputLimit: 128 * 1024, on: queue)
            try Task.checkCancellation()
            return AntigravityModelAccessParser.cliAvailability(data: models)
        } catch ProcessIO.CaptureError.timedOut {
            try Task.checkCancellation()
            throw AntigravityQuotaClientError.cliTimedOut
        } catch ProcessIO.CaptureError.oversizedOutput {
            throw AntigravityQuotaClientError.protocolChanged
        } catch is ProcessIO.CaptureError {
            try Task.checkCancellation()
            throw AntigravityQuotaClientError.cliQueryFailed
        }
    }

    /// Reads the authenticated account's subscription tier from Antigravity CLI's
    /// documented `statusLine` JSON payload using an ephemeral `--settings` override
    /// in an isolated temporary directory. Never modifies user settings or sends a prompt.
    static func fetchSubscriptionPlan(
        executable: URL? = nil, timeout: TimeInterval = 20
    ) async throws -> SubscriptionPlan? {
        let verifiedExecutable: URL
        do {
            verifiedExecutable = try await supportedExecutable(executable)
        } catch is ProcessIO.CaptureError {
            try Task.checkCancellation()
            throw AntigravityQuotaClientError.cliQueryFailed
        }

        let control = PlanProbeControl()
        return try await withTaskCancellationHandler {
            try await ProcessIO.run(on: queue) {
                try control.checkCancellation()
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "quotai-agy-plan-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: directory) }

                let tierFile = directory.appendingPathComponent("tier")
                let idleFile = directory.appendingPathComponent("idle")
                let scriptFile = directory.appendingPathComponent("statusline.sh")
                // The callback also receives account and workspace details. Only the tier may leave its stdin.
                let script = #"""
                    #!/bin/sh
                    umask 077
                    directory=${0%/*}
                    payload=$(/usr/bin/head -c 65537) || exit 1
                    [ "${#payload}" -le 65536 ] || exit 1
                    extract() {
                        printf '%s' "$payload" | /usr/bin/plutil -extract "$1" raw -expect string -o - -- - 2>/dev/null
                    }
                    if tier=$(extract plan_tier) && [ -n "$tier" ]; then
                        temporary=$(/usr/bin/mktemp "$directory/tier.XXXXXX") || exit 1
                        printf '%s' "$tier" > "$temporary" && /bin/mv -f "$temporary" "$directory/tier"
                    elif [ "$(extract agent_state)" = idle ]; then
                        /usr/bin/touch "$directory/idle"
                    fi
                    printf 'ok\n'
                    """#
                try Data(script.utf8).write(to: scriptFile, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptFile.path)

                let settingsObject: [String: Any] = [
                    "statusLine": [
                        "type": "command",
                        "command": "'" + scriptFile.path.replacingOccurrences(of: "'", with: "'\\''") + "'",
                        "enabled": true
                    ]
                ]
                let settingsData = try JSONSerialization.data(withJSONObject: settingsObject)
                let settingsJSON = String(decoding: settingsData, as: UTF8.self)

                var masterFD: Int32 = -1
                var slaveFD: Int32 = -1
                var windowSize = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
                guard Darwin.openpty(&masterFD, &slaveFD, nil, nil, &windowSize) == 0 else {
                    logger.error("Could not allocate an Antigravity status line terminal")
                    throw AntigravityQuotaClientError.cliQueryFailed
                }
                defer { Darwin.close(masterFD) }
                _ = fcntl(masterFD, F_SETFD, FD_CLOEXEC)
                _ = fcntl(slaveFD, F_SETFD, FD_CLOEXEC)

                let slaveHandle = FileHandle(fileDescriptor: slaveFD, closeOnDealloc: false)
                let process = Process()
                process.executableURL = verifiedExecutable
                process.currentDirectoryURL = directory
                process.arguments = ["--settings", settingsJSON, "--log-file", "agy.log"]
                var environment = ProcessInfo.processInfo.environment
                environment["TERM"] = "xterm-256color"
                process.environment = environment
                process.standardInput = slaveHandle
                process.standardOutput = slaveHandle
                process.standardError = slaveHandle

                do {
                    try control.launch(process)
                } catch {
                    Darwin.close(slaveFD)
                    if !(error is CancellationError) { logger.error("Could not launch the Antigravity status line") }
                    throw error
                }
                Darwin.close(slaveFD)
                defer { control.stop() }

                let deadline = ProcessInfo.processInfo.systemUptime + timeout
                var buffer = [UInt8](repeating: 0, count: 8_192)

                while ProcessInfo.processInfo.systemUptime < deadline {
                    try control.checkCancellation()

                    var descriptor = pollfd(fd: masterFD, events: Int16(POLLIN | POLLHUP), revents: 0)
                    let ready = Darwin.poll(&descriptor, 1, 150)
                    if ready < 0 && errno != EINTR {
                        logger.error("Could not read the Antigravity status line terminal")
                        throw AntigravityQuotaClientError.cliQueryFailed
                    }
                    if ready > 0 && (descriptor.revents & Int16(POLLIN)) != 0 {
                        _ = Darwin.read(masterFD, &buffer, buffer.count)
                    }

                    let isRunning = process.isRunning
                    if let plan = readPlanTier(tierFile) { return plan }
                    if !isRunning {
                        try control.checkCancellation()
                        let exitStatus = process.terminationStatus
                        if exitStatus == 0 && FileManager.default.fileExists(atPath: idleFile.path) {
                            return nil
                        }
                        logger.error("Antigravity status line exited with status \(exitStatus, privacy: .public)")
                        throw AntigravityQuotaClientError.cliQueryFailed
                    }
                }
                try control.checkCancellation()
                // An idle event without a tier can arrive before account metadata has loaded.
                // Only treat the field as absent after allowing the full callback window.
                if let plan = readPlanTier(tierFile) { return plan }
                if FileManager.default.fileExists(atPath: idleFile.path) { return nil }
                logger.error("Antigravity status line timed out before account metadata arrived")
                throw AntigravityQuotaClientError.cliQueryFailed
            }
        } onCancel: {
            control.cancel()
        }
    }

    private static func readPlanTier(_ url: URL) -> SubscriptionPlan? {
        guard let data = try? Data(contentsOf: url), data.count <= 128,
            let tier = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
            tier.rangeOfCharacter(from: .controlCharacters) == nil
        else { return nil }
        return AntigravityQuotaParser.cliSubscriptionPlan(tier)
    }

    private static func supportsHeadlessUsage(_ data: Data) -> Bool {
        let version = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        return parts.count == 3 && numbers.count == 3 && numbers.allSatisfy { $0 >= 0 }
            && !numbers.lexicographicallyPrecedes([1, 5, 13])
    }

    private static func supportedExecutable(_ executable: URL?) async throws -> URL {
        try Task.checkCancellation()
        guard let url = executable ?? locate(), let identity = ExecutableIdentity(executable: url) else {
            throw AntigravityQuotaClientError.cliUnavailable
        }
        guard try await versionCapability.isSupported(identity) else {
            throw AntigravityQuotaClientError.cliUnavailable
        }
        try Task.checkCancellation()
        return identity.url
    }

    private static func locate() -> URL? {
        ProviderInstallationDetector.antigravityCLI()
    }

    private actor VersionCapabilityCache {
        private var entries: [URL: (identity: ExecutableIdentity, isSupported: Bool)] = [:]

        func isSupported(_ identity: ExecutableIdentity) async throws -> Bool {
            if let cached = entries[identity.url], cached.identity == identity { return cached.isSupported }
            let version = try await ProcessIO.capture(
                executable: identity.url, arguments: ["--version"], timeout: 4, outputLimit: 1024,
                on: AntigravityCLI.queue)
            try Task.checkCancellation()
            guard ExecutableIdentity(executable: identity.url) == identity else {
                throw AntigravityQuotaClientError.cliQueryFailed
            }
            let supported = AntigravityCLI.supportsHeadlessUsage(version)
            entries[identity.url] = (identity, supported)
            return supported
        }
    }
}

private final class PlanProbeControl: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func launch(_ child: Process) throws {
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            do { try child.run() } catch { throw AntigravityQuotaClientError.cliQueryFailed }
            process = child
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let process, process.isRunning { kill(process.processIdentifier, SIGTERM) }
        }
    }

    func checkCancellation() throws {
        try lock.withLock { if cancelled { throw CancellationError() } }
    }

    func stop() {
        let child = lock.withLock { () -> Process? in
            guard let child = process else { return nil }
            process = nil
            return child
        }
        guard let child else { return }
        if child.isRunning {
            kill(child.processIdentifier, SIGTERM)
            let graceDeadline = ProcessInfo.processInfo.systemUptime + 0.5
            while child.isRunning && ProcessInfo.processInfo.systemUptime < graceDeadline {
                usleep(20_000)
            }
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
        child.waitUntilExit()
    }
}
