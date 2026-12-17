//
//  UpdaterTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

struct AppVersionTests {
    @Test func parsesReleaseVersions() {
        #expect(AppVersion("1.5")?.components == [1, 5, 0])
        #expect(AppVersion("v1.5.1")?.components == [1, 5, 1])
        #expect(AppVersion("2")?.components == [2, 0, 0])
        #expect(AppVersion("v1.5.1")?.description == "1.5.1")
    }

    @Test func rejectsOddTags() {
        for tag in ["", "v", "1.", "1..2", "1.2.3.4", "1.5-beta", "latest", "1.5 ", "-1.2"] {
            #expect(AppVersion(tag) == nil, "\(tag) should not parse")
        }
    }

    @Test func comparesNumerically() throws {
        let v = { (s: String) in try #require(AppVersion(s)) }
        #expect(try v("1.5.1") > v("1.5"))
        #expect(try v("1.10") > v("1.9.9"))
        #expect(try v("1.5") == v("1.5.0"))
        #expect(try !(v("1.5") > v("1.5.0")))
    }
}

struct ReleaseFeedTests {
    @Test func readsTheRepositoryManifest() throws {
        let json = Data("""
            {"version": "1.7", "tag": "v1.7", "notes": "### New\\n- A thing",
             "archives": {"AppleSilicon": {"name": "Pairfoil-1.7-AppleSilicon.zip", "size": 10, "sha256": "ABC"},
                          "Intel": {"name": "Pairfoil-1.7-Intel.zip", "size": 11, "sha256": "DEF"}}}
            """.utf8)
        let manifest = try JSONDecoder().decode(UpdateManifest.self, from: json)
        let found = try #require(ReleaseFeed.available(from: manifest))
        #expect(found.version == AppVersion("1.7"))
        #expect(found.archiveURL.absoluteString == "https://github.com/harshmandan/pairfoil/releases/download/v1.7/Pairfoil-1.7-\(ReleaseFeed.architectureLabel).zip")
        #expect(found.archiveSHA256 == (ReleaseFeed.architectureLabel == "Intel" ? "def" : "abc"))
    }

    @Test func offersNothingWithoutAZipForThisMac() throws {
        let json = Data(#"{"version": "1.7", "tag": "v1.7", "notes": "", "archives": {}}"#.utf8)
        #expect(ReleaseFeed.available(from: try JSONDecoder().decode(UpdateManifest.self, from: json)) == nil)
    }
}

struct UpdateChecksTests {
    private func macOS(_ major: Int, _ minor: Int = 0, _ patch: Int = 0) -> OperatingSystemVersion {
        OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch)
    }

    @Test func refusesAReleaseForANewerMacOS() {
        #expect(UpdateInstaller.newerMacOSNeeded(minimum: "26.0", running: macOS(15, 6, 1)) == "26.0")
        #expect(UpdateInstaller.newerMacOSNeeded(minimum: "15.2", running: macOS(15, 1)) == "15.2")
        #expect(UpdateInstaller.newerMacOSNeeded(minimum: "15.0", running: macOS(15)) == nil)
        #expect(UpdateInstaller.newerMacOSNeeded(minimum: "15.0", running: macOS(26, 1)) == nil)
        #expect(UpdateInstaller.newerMacOSNeeded(minimum: nil, running: macOS(15)) == nil)
    }

    @Test func doesntOfferAReleaseForANewerMacOS() throws {
        func manifest(_ minimum: String) throws -> UpdateManifest {
            let zip = #"{"name": "P.zip", "size": 1, "sha256": "a"}"#
            let json = #"{"version": "9.0", "tag": "v9.0", "notes": "", "minimumMacOS": "\#(minimum)", "#
                + #""archives": {"AppleSilicon": \#(zip), "Intel": \#(zip)}}"#
            return try JSONDecoder().decode(UpdateManifest.self, from: Data(json.utf8))
        }
        #expect(ReleaseFeed.available(from: try manifest("999.0")) == nil)
        #expect(ReleaseFeed.available(from: try manifest("15.0")) != nil)
    }

    /// Cancel while the download is being checked: the running app stays.
    @Test func cancellingWhileVerifyingLeavesTheAppAlone() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("pairfoil-update-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let installed = root.appendingPathComponent("Applications/Pairfoil.app", isDirectory: true)
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        let new = root.appendingPathComponent("New/Pairfoil.app", isDirectory: true)
        for folder in [installed, staging, new] { try fileManager.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("old".utf8).write(to: installed.appendingPathComponent("marker"))
        try Data("new".utf8).write(to: new.appendingPathComponent("marker"))
        let zip = staging.appendingPathComponent("new.zip")
        let ditto = try Process.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-c", "-k", "--keepParent", new.path, zip.path])
        ditto.waitUntilExit()

        let installer = UpdateInstaller(bundleURL: installed, stagingDirectory: staging)
        let release = AvailableRelease(version: AppVersion("9.0")!, tag: "v9.0", notes: "", pageURL: ReleaseFeed.releasesPage,
                                       archiveURL: ReleaseFeed.releasesPage, archiveSize: 1, archiveSHA256: nil)
        let install = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await installer.replace(with: zip, digest: "", release: release) { _ in }
        }
        // Not wrongApp, which is what checking this app would end in.
        await #expect(throws: CancellationError.self) { try await install.value }
        #expect(try String(contentsOf: installed.appendingPathComponent("marker"), encoding: .utf8) == "old")
    }
}

/// Installs a real signed build over another, end to end. Needs fixtures that
/// scripts/test-updater.sh builds, so it's skipped otherwise:
///
///   PAIRFOIL_UPDATE_FIXTURE  folder with old.app, new.zip (1.5.1) and adhoc.zip
///   PAIRFOIL_UPDATE_SERVER   http:// URL serving that folder
@Suite(.serialized) struct UpdateInstallerTests {
    static let fixture = ProcessInfo.processInfo.environment["PAIRFOIL_UPDATE_FIXTURE"].map(URL.init(fileURLWithPath:))
    static let server = ProcessInfo.processInfo.environment["PAIRFOIL_UPDATE_SERVER"].flatMap(URL.init(string:))

    private func prepare() throws -> (UpdateInstaller, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let apps = root.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        let installed = apps.appendingPathComponent("Pairfoil.app")
        try FileManager.default.copyItem(at: Self.fixture!.appendingPathComponent("old.app"), to: installed)
        return (UpdateInstaller(bundleURL: installed, stagingDirectory: root.appendingPathComponent("Staging")), installed)
    }

    private func release(_ zip: String, sha256: String? = nil) throws -> AvailableRelease {
        let data = try Data(contentsOf: Self.fixture!.appendingPathComponent(zip))
        return AvailableRelease(
            version: AppVersion("1.5.1")!,
            tag: "v1.5.1",
            notes: "",
            pageURL: Self.server!,
            archiveURL: Self.server!.appendingPathComponent(zip),
            archiveSize: Int64(data.count),
            archiveSHA256: sha256
        )
    }

    private func version(at app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    @Test(.enabled(if: fixture != nil && server != nil))
    func installsASignedUpdate() async throws {
        let (installer, installed) = try prepare()
        let zip = try Data(contentsOf: Self.fixture!.appendingPathComponent("new.zip"))
        let digest = SHA256Hex.of(zip)
        try await installer.install(try release("new.zip", sha256: digest)) { _ in }
        #expect(version(at: installed) == "1.5.1")
    }

    @Test(.enabled(if: fixture != nil && server != nil))
    func refusesAnUnsignedUpdate() async throws {
        let (installer, installed) = try prepare()
        await #expect(throws: UpdateFailure.untrustedSignature) {
            try await installer.install(try release("adhoc.zip")) { _ in }
        }
        #expect(version(at: installed) == "1.5.0")
    }

    @Test(.enabled(if: fixture != nil && server != nil))
    func refusesADamagedDownload() async throws {
        let (installer, installed) = try prepare()
        await #expect(throws: UpdateFailure.checksumMismatch) {
            try await installer.install(try release("new.zip", sha256: String(repeating: "0", count: 64))) { _ in }
        }
        #expect(version(at: installed) == "1.5.0")
    }
}

import CryptoKit

private enum SHA256Hex {
    static func of(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
