import Foundation
import Testing

@testable import QuotAICore

@Suite("Antigravity installation detection")
struct ProviderInstallationTests {
    @Test("Empty homes and leftover Antigravity data do not count as installed")
    func leftoverData() throws {
        let fixture = try InstallationFixture()
        defer { fixture.remove() }
        #expect(!fixture.antigravity())
        try fixture.directory(".antigravity")
        try fixture.directory(".gemini/antigravity")
        try fixture.file(".gemini/antigravity-cli/settings.json")
        try fixture.file("Library/Application Support/Antigravity/User/globalStorage/state.vscdb")
        #expect(!fixture.antigravity())
    }

    @Test("An executable agy enables Antigravity without a desktop app")
    func installedCLI() throws {
        let fixture = try InstallationFixture()
        defer { fixture.remove() }
        let executable = try fixture.file(".local/bin/agy", permissions: 0o755)
        let directories = [executable.deletingLastPathComponent()]
        #expect(fixture.antigravity(cliBinaryDirectories: directories))
        #expect(
            ProviderInstallationDetector.antigravityCLI(searchDirectories: directories)
                == executable.resolvingSymlinksInPath())
        try FileManager.default.removeItem(at: executable)
        #expect(!fixture.antigravity(cliBinaryDirectories: directories))
    }

    @Test("Only links to regular executable CLI files count as installed")
    func linkedCLI() throws {
        let fixture = try InstallationFixture()
        defer { fixture.remove() }
        let directory = try fixture.directory("bin")
        let link = directory.appendingPathComponent("agy")
        let executable = try fixture.file("versions/agy", permissions: 0o644)
        let fileManager = FileManager.default
        try fileManager.createSymbolicLink(at: link, withDestinationURL: executable)
        #expect(!fixture.antigravity(cliBinaryDirectories: [directory]))
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        #expect(fixture.antigravity(cliBinaryDirectories: [directory]))
        try fileManager.removeItem(at: executable)
        #expect(!fixture.antigravity(cliBinaryDirectories: [directory]))
        try fileManager.createDirectory(at: executable, withIntermediateDirectories: true)
        #expect(!fixture.antigravity(cliBinaryDirectories: [directory]))
    }

    @Test(
        "Installed and renamed app bundles are detected by identity",
        arguments: ["Antigravity.app", "Antigravity Personal.app"])
    func installedBundle(name: String) throws {
        let fixture = try InstallationFixture()
        defer { fixture.remove() }
        try fixture.application(name)
        #expect(fixture.antigravity())
    }

    @Test("Empty or unrelated app bundles do not enable Antigravity")
    func invalidBundles() throws {
        let fixture = try InstallationFixture()
        defer { fixture.remove() }
        try fixture.directory("Applications/Antigravity.app")
        #expect(!fixture.antigravity())
        try fixture.application("Antigravity.app", identifier: "com.example.unrelated")
        #expect(!fixture.antigravity())
    }

    @Test("Missing, non-executable, and directory executables are rejected")
    func invalidBundleExecutables() throws {
        let fixture = try InstallationFixture()
        defer { fixture.remove() }
        let bundle = try fixture.application("Antigravity.app", executablePermissions: 0o644)
        #expect(!fixture.antigravity())
        let executable = bundle.appendingPathComponent("Contents/MacOS/Provider")
        try FileManager.default.removeItem(at: executable)
        #expect(!fixture.antigravity())
        try FileManager.default.createDirectory(at: executable, withIntermediateDirectories: true)
        #expect(!fixture.antigravity())
    }

    @Test(
        "The declared executable cannot use an empty name or path traversal",
        arguments: ["", ".", "..", "../Provider", "/Provider"])
    func invalidExecutableName(name: String) throws {
        let fixture = try InstallationFixture()
        defer { fixture.remove() }
        let bundle = try fixture.application("Antigravity.app")
        try fixture.file("Applications/Antigravity.app/Contents/Provider", permissions: 0o755)
        let declaredName =
            name == "/Provider"
            ? try fixture.file("Provider", permissions: 0o755).path
            : name
        try fixture.writeInfo(bundle, identifier: "com.google.antigravity", executableName: declaredName)
        #expect(!fixture.antigravity())
    }

    @Test("Antigravity disappears after uninstall even when data remains")
    func antigravityUninstall() throws {
        let fixture = try InstallationFixture()
        defer { fixture.remove() }
        let bundle = try fixture.application("Antigravity.app")
        try fixture.file("Library/Application Support/Antigravity/User/globalStorage/state.vscdb")
        #expect(fixture.antigravity())
        try FileManager.default.removeItem(at: bundle)
        #expect(!fixture.antigravity())
    }

    @Test("Explicit empty application directories replace default locations")
    func injectedLocationsReplaceDefaults() throws {
        let fixture = try InstallationFixture()
        defer { fixture.remove() }
        try fixture.application("Antigravity.app")
        #expect(fixture.antigravity())
        #expect(
            !ProviderInstallationDetector.antigravity(
                homeDirectory: fixture.home,
                applicationDirectories: [],
                cliBinaryDirectories: []))
    }

    @Test("Cached scans notice a broken or removed installation immediately")
    func cachedUninstall() throws {
        let fixture = try InstallationFixture()
        defer { fixture.remove() }
        let cache = ApplicationInstallationCache()
        let bundle = try fixture.application("Antigravity.app")
        #expect(fixture.antigravity(cache: cache))
        #expect(fixture.antigravity(cache: cache))
        try FileManager.default.removeItem(at: bundle.appendingPathComponent("Contents/MacOS/Provider"))
        #expect(!fixture.antigravity(cache: cache))
        try FileManager.default.removeItem(at: bundle)
        #expect(!fixture.antigravity(cache: cache))
    }

    @Test("Cached scans pick up a bundle added to the application directory")
    func cachedInstall() throws {
        let fixture = try InstallationFixture()
        defer { fixture.remove() }
        let cache = ApplicationInstallationCache()
        #expect(!fixture.antigravity(cache: cache))
        try fixture.directory("Applications")
        #expect(!fixture.antigravity(cache: cache))
        try fixture.application("Antigravity.app")
        #expect(fixture.antigravity(cache: cache))
    }

    @Test("A bundle completed inside an unchanged directory is found after the age limit")
    func cachedIncompleteBundle() throws {
        let fixture = try InstallationFixture()
        defer { fixture.remove() }
        let clock = TestClock()
        let cache = ApplicationInstallationCache(maximumAge: 300, now: { clock.now })
        try fixture.directory("Applications/Antigravity.app")
        #expect(!fixture.antigravity(cache: cache))
        // Filling the existing bundle leaves the parent directory unchanged.
        try fixture.application("Antigravity.app")
        #expect(!fixture.antigravity(cache: cache))
        clock.now = clock.now.addingTimeInterval(301)
        #expect(fixture.antigravity(cache: cache))
        #expect(fixture.antigravity())
    }
}

private final class TestClock: @unchecked Sendable {
    var now = Date()
}

private struct InstallationFixture {
    let home: URL

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuotAI-installation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: home) }

    @discardableResult
    func directory(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    func file(_ path: String, permissions: Int = 0o644) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        return url
    }

    @discardableResult
    func application(
        _ name: String, identifier: String = "com.google.antigravity",
        executablePermissions: Int = 0o755
    ) throws -> URL {
        let bundle = try directory("Applications/\(name)/Contents/MacOS")
            .deletingLastPathComponent().deletingLastPathComponent()
        try writeInfo(bundle, identifier: identifier, executableName: "Provider")
        try file("Applications/\(name)/Contents/MacOS/Provider", permissions: executablePermissions)
        return bundle
    }

    func writeInfo(_ bundle: URL, identifier: String, executableName: String) throws {
        let info = ["CFBundleIdentifier": identifier, "CFBundleExecutable": executableName]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
    }

    func antigravity(
        cliBinaryDirectories: [URL] = [], cache: ApplicationInstallationCache? = nil
    ) -> Bool {
        ProviderInstallationDetector.antigravity(
            homeDirectory: home,
            applicationDirectories: [home.appendingPathComponent("Applications", isDirectory: true)],
            cliBinaryDirectories: cliBinaryDirectories,
            cache: cache)
    }
}
