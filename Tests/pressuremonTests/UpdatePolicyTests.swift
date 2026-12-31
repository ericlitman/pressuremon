import CryptoKit
import Foundation
@testable import PressuremonKit
import Testing

private let validKey = Data(repeating: 7, count: 32).base64EncodedString()

struct UpdatePolicyTests {
    struct Configuration {
        var isBundledApp = true
        var feedURL: String? = "https://example.com/appcast.xml"
        var publicEDKey: String? = validKey
        var requireHTTPS = true
        var expected = false
    }

    @Test(arguments: [
        Configuration(expected: true),
        Configuration(requireHTTPS: false, expected: true),
        Configuration(isBundledApp: false),
        Configuration(feedURL: nil),
        Configuration(feedURL: ""),
        Configuration(feedURL: "https://"),
        Configuration(feedURL: "ftp://example.com/appcast.xml"),
        Configuration(feedURL: "http://localhost:8080/appcast.xml"),
        Configuration(feedURL: "http://127.0.0.1:8080/appcast.xml"),
        Configuration(feedURL: "http://[::1]:8080/appcast.xml"),
        Configuration(
            feedURL: "http://LOCALHOST:8080/appcast.xml", requireHTTPS: false, expected: true
        ),
        Configuration(
            feedURL: "http://127.0.0.1:8080/appcast.xml", requireHTTPS: false, expected: true
        ),
        Configuration(
            feedURL: "http://[::1]:8080/appcast.xml", requireHTTPS: false, expected: true
        ),
        Configuration(feedURL: "http://studio2.tail062eee.ts.net/appcast.xml"),
        Configuration(
            feedURL: "http://studio2.tail062eee.ts.net/appcast.xml", requireHTTPS: false
        ),
        Configuration(publicEDKey: nil),
        Configuration(publicEDKey: ""),
        Configuration(publicEDKey: "not base64!"),
        Configuration(publicEDKey: Data(repeating: 7, count: 16).base64EncodedString()),
        Configuration(publicEDKey: Data(repeating: 7, count: 33).base64EncodedString()),
    ])
    func requiresBundleAllowedFeedAndKey(_ configuration: Configuration) {
        #expect(UpdatePolicy.isConfigured(
            isBundledApp: configuration.isBundledApp,
            feedURL: configuration.feedURL,
            publicEDKey: configuration.publicEDKey,
            requireHTTPS: configuration.requireHTTPS
        ) == configuration.expected)
    }

    struct Version {
        var short: String?
        var build: String?
        var expected: String
    }

    @Test(arguments: [
        Version(short: "1.2.3", build: "45", expected: "1.2.3 (45)"),
        Version(short: "1.2.3", build: "1.2.3", expected: "1.2.3"),
        Version(short: "1.2.3", expected: "1.2.3"),
        Version(short: "1.2.3", build: " ", expected: "1.2.3"),
        Version(build: "45", expected: "45"),
        Version(expected: ""),
        Version(short: "", build: "", expected: ""),
    ])
    func formatsVersion(_ version: Version) {
        #expect(UpdatePolicy.formattedVersion(
            shortVersion: version.short, buildVersion: version.build
        ) == version.expected)
    }
}

struct ReleaseSigningTests {
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test(arguments: [
        ["GITHUB_REF_TYPE": "tag", "GITHUB_REF_NAME": "v1.2.3"],
        ["RELEASE_TAG": "v1.2.3"],
        ["INPUT_VERSION": "1.2.3", "GITHUB_REF_TYPE": "branch", "GITHUB_REF_NAME": "main"],
    ])
    func resolvesVersion(environment: [String: String]) throws {
        let result = try runScript(["version"], environment)
        #expect(result.status == 0)
        #expect(result.output == """
        MARKETING_VERSION=1.2.3
        CURRENT_PROJECT_VERSION=1.2.3
        RELEASE_TAG=v1.2.3

        """)
    }

    @Test(arguments: [
        ["INPUT_VERSION": "1.2"],
        ["RELEASE_TAG": "v1.2.3-beta"],
        ["GITHUB_REF_TYPE": "branch", "GITHUB_REF_NAME": "v1.2.3"],
    ])
    func rejectsInvalidVersion(environment: [String: String]) throws {
        #expect(try runScript(["version"], environment).status != 0)
    }

    private static let release = [
        "RELEASE_BUILD": "1",
        "MARKETING_VERSION": "1.2.3",
        "CURRENT_PROJECT_VERSION": "1.2.3",
        "SPARKLE_FEED_URL": "https://example.com/appcast.xml?a=1&b=2",
        "SPARKLE_PUBLIC_ED_KEY": validKey,
        "SIGN_IDENTITY": "Developer ID Application: Example (ABCDE12345)",
    ]

    @Test func unconfiguredDevelopmentPlistOmitsSparkle() throws {
        let plist = try #require(try writePlist([:]))
        let version = try #require(plist["CFBundleShortVersionString"] as? String)
        let package = try String(
            contentsOf: Self.repository.appendingPathComponent(
                "Core/pressuremon-core/package.blood"
            ), encoding: .utf8
        )
        #expect(package.contains("version: \"\(version)\""))
        #expect(plist["CFBundleVersion"] as? String == "1")
        #expect(!plist.keys.contains { $0.hasPrefix("SU") })
    }

    @Test func developmentPlistAcceptsLoopbackFeed() throws {
        let feed = "http://127.0.0.1:8080/appcast.xml"
        let plist = try #require(
            try writePlist(["SPARKLE_FEED_URL": feed, "SPARKLE_PUBLIC_ED_KEY": validKey])
        )
        #expect(plist["SUFeedURL"] as? String == feed)
        #expect(plist["SUPublicEDKey"] as? String == validKey)
        #expect(plist["SUEnableAutomaticChecks"] as? Bool == true)
    }

    @Test func releasePlistCarriesSparkleAndTransportSecurity() throws {
        let plist = try #require(try writePlist(Self.release))
        #expect(plist["CFBundleShortVersionString"] as? String == "1.2.3")
        #expect(plist["CFBundleVersion"] as? String == "1.2.3")
        #expect(plist["SUFeedURL"] as? String == Self.release["SPARKLE_FEED_URL"])
        #expect(plist["SUPublicEDKey"] as? String == validKey)
        #expect(plist["SUEnableAutomaticChecks"] as? Bool == true)
        #expect(plist["CFBundleIdentifier"] as? String == "com.mobilyze.pressuremon")
        #expect(plist["LSUIElement"] as? Bool == true)
        #expect(plist["NSAppTransportSecurity"] as? NSDictionary == [
            "NSAllowsLocalNetworking": true,
            "NSExceptionDomains": [
                "ts.net": [
                    "NSIncludesSubdomains": true, "NSExceptionAllowsInsecureHTTPLoads": true,
                ],
            ],
        ])
    }

    @Test(arguments: [
        ["SPARKLE_FEED_URL": "https://example.com/appcast.xml"],
        ["SPARKLE_PUBLIC_ED_KEY": validKey],
        ["SPARKLE_FEED_URL": "http://host.ts.net/a.xml", "SPARKLE_PUBLIC_ED_KEY": validKey],
        ["MARKETING_VERSION": "1.2"],
        ["CURRENT_PROJECT_VERSION": "0"],
        ["CURRENT_PROJECT_VERSION": "0.0"],
        ["CURRENT_PROJECT_VERSION": "1.2"],
        ["CURRENT_PROJECT_VERSION": "abc"],
        release.merging(["MARKETING_VERSION": ""]) { $1 },
        release.merging(["CURRENT_PROJECT_VERSION": ""]) { $1 },
        release.merging(["SPARKLE_FEED_URL": ""]) { $1 },
        release.merging(["SPARKLE_FEED_URL": "http://127.0.0.1:8080/appcast.xml"]) { $1 },
        release.merging(["SPARKLE_PUBLIC_ED_KEY": ""]) { $1 },
        release.merging(["SPARKLE_PUBLIC_ED_KEY": "AAAA"]) { $1 },
        release.merging(["SIGN_IDENTITY": ""]) { $1 },
        release.merging(["SIGN_IDENTITY": "-"]) { $1 },
    ])
    func rejectsInvalidPlistConfiguration(environment: [String: String]) throws {
        #expect(try writePlist(environment) == nil)
    }

    struct Appcast: CustomTestStringConvertible {
        var testDescription: String
        var url = "https://example.com/v1.2.3/Pressuremon.dmg"
        var lengthOffset = 0
        var version = "1.2.3"
        var shortVersion = "1.2.3"
        var signedContent = "archive"
        var itemCount = 1
        var passes = false
    }

    @Test(arguments: [
        Appcast(testDescription: "valid", passes: true),
        Appcast(testDescription: "tampered signature", signedContent: "tampered"),
        Appcast(testDescription: "wrong URL", url: "https://example.com/other.dmg"),
        Appcast(testDescription: "wrong length", lengthOffset: 1),
        Appcast(testDescription: "wrong version", version: "1.2.4"),
        Appcast(testDescription: "wrong short version", shortVersion: "1.2.4"),
        Appcast(testDescription: "two items", itemCount: 2),
    ])
    func verifiesAppcast(_ appcast: Appcast) throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Curve25519.Signing.PrivateKey()
        let archive = Data("archive".utf8)
        let signature = try key.signature(for: Data(appcast.signedContent.utf8))
        let item = """
        <item>
        <link>https://example.com/v1.2.3</link>
        <sparkle:version>\(appcast.version)</sparkle:version>
        <sparkle:shortVersionString>\(appcast.shortVersion)</sparkle:shortVersionString>
        <enclosure url="\(appcast.url)" length="\(archive.count + appcast.lengthOffset)"
        type="application/octet-stream"
        sparkle:edSignature="\(signature.base64EncodedString())"/>
        </item>
        """
        let xml = """
        <?xml version="1.0"?>
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
        <channel><link>https://example.com/channel</link>
        \(String(repeating: item, count: appcast.itemCount))
        </channel></rss>
        """
        let appcastURL = directory.appendingPathComponent("appcast.xml")
        let archiveURL = directory.appendingPathComponent("Pressuremon.dmg")
        try Data(xml.utf8).write(to: appcastURL)
        try archive.write(to: archiveURL)
        let result = try runScript([
            "verify-appcast", "--appcast", appcastURL.path, "--archive", archiveURL.path,
            "--url", "https://example.com/v1.2.3/Pressuremon.dmg",
            "--release-url", "https://example.com/v1.2.3",
            "--version", "1.2.3", "--short-version", "1.2.3",
            "--public-key", key.publicKey.rawRepresentation.base64EncodedString(),
        ])
        #expect((result.status == 0) == appcast.passes, "\(result.output)")
        #expect(result.output.isEmpty == appcast.passes)
    }

    @Test func cleanupRemovesCredentialsWhenSecurityFails() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let security = directory.appendingPathComponent("security")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: security)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: security.path
        )
        let state = directory.appendingPathComponent("pressuremon-signing")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        for name in ["signing.keychain-db", "certificate.p12", "search-list", "AuthKey.p8"] {
            try Data("\"/login.keychain-db\"\n".utf8).write(to: state.appendingPathComponent(name))
        }
        let path = try #require(ProcessInfo.processInfo.environment["PATH"])
        let result = try runScript(
            ["cleanup"], ["RUNNER_TEMP": directory.path, "PATH": "\(directory.path):\(path)"]
        )
        #expect(result.status != 0)
        #expect(!FileManager.default.fileExists(atPath: state.path))
    }

    private func writePlist(_ environment: [String: String]) throws -> [String: Any]? {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Info.plist")
        guard try runScript(["write-plist", url.path], environment).status == 0 else {
            #expect(!FileManager.default.fileExists(atPath: url.path))
            return nil
        }
        return try PropertyListSerialization
            .propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func runScript(
        _ arguments: [String], _ environment: [String: String] = [:]
    ) throws -> (status: Int32, output: String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = Self.repository
            .appendingPathComponent("scripts/release-signing.sh")
        process.arguments = arguments
        let inherited = ProcessInfo.processInfo.environment
            .filter { ["PATH", "HOME", "TMPDIR", "DEVELOPER_DIR"].contains($0.key) }
        process.environment = inherited.merging(environment) { $1 }
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(bytes: output, encoding: .utf8) ?? "")
    }
}
