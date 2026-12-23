import AppKit
import XCTest
@testable import ShotSnap

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private func response(url: URL, status: Int = 200) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
}

private func releaseJSON(
    tag: String = "v1.3.0",
    body: String = "Release notes",
    draft: Bool = false,
    prerelease: Bool = false,
    htmlURL: String = "https://github.com/dadg-tech/ShotSnap/releases/tag/v1.3.0",
    assets: [(String, String)]? = nil
) -> Data {
    let resolvedAssets = assets ?? [
        ("ShotSnap-macOS-arm64.zip", "https://github.com/dadg-tech/ShotSnap/releases/download/v1.3.0/ShotSnap-macOS-arm64.zip"),
        ("ShotSnap-macOS-arm64.zip.sha256", "https://github.com/dadg-tech/ShotSnap/releases/download/v1.3.0/ShotSnap-macOS-arm64.zip.sha256")
    ]
    let assetJSON = resolvedAssets
        .map { "{\"name\":\"\($0.0)\",\"browser_download_url\":\"\($0.1)\"}" }
        .joined(separator: ",")
    let json = """
    {"tag_name":"\(tag)","html_url":"\(htmlURL)","body":"\(body)","draft":\(draft),"prerelease":\(prerelease),"assets":[\(assetJSON)]}
    """
    return Data(json.utf8)
}

private func makeReleaseInfo(
    version: AppVersion = AppVersion(1, 3, 0),
    tagName: String = "v1.3.0",
    zipURL: URL = URL(string: "https://github.com/dadg-tech/ShotSnap/releases/download/v1.3.0/ShotSnap-macOS-arm64.zip")!,
    sha256URL: URL? = URL(string: "https://github.com/dadg-tech/ShotSnap/releases/download/v1.3.0/ShotSnap-macOS-arm64.zip.sha256")!
) -> ReleaseInfo {
    ReleaseInfo(
        version: version,
        tagName: tagName,
        htmlURL: URL(string: "https://github.com/dadg-tech/ShotSnap/releases/tag/v1.3.0")!,
        notes: "Release notes",
        zipURL: zipURL,
        sha256URL: sha256URL
    )
}

@MainActor
private func makeUpdater(
    config: ConfigStore,
    fetch: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse),
    version: AppVersion = AppVersion(1, 2, 3),
    now: Date = Date(timeIntervalSince1970: 1_000_000),
    canInstall: @escaping @Sendable (URL) -> Bool = { _ in false },
    openURL: @escaping @MainActor @Sendable (URL) -> Bool = { _ in true },
    terminate: @escaping @MainActor @Sendable () -> Void = {},
    temporaryBase: URL = FileManager.default.temporaryDirectory
) -> AppUpdater {
    let installer = UpdateInstaller.live(
        fetch: fetch,
        tempBase: temporaryBase,
        userAgent: "ShotSnap/\(version)"
    )
    let dependencies = UpdaterDependencies(
        currentVersion: version,
        bundleURL: URL(fileURLWithPath: "/Applications/ShotSnap.app"),
        fetch: fetch,
        installer: installer,
        canInstallInPlace: canInstall,
        openURL: openURL,
        terminate: terminate,
        now: { now },
        launchDelay: 8,
        periodicInterval: 6 * 60 * 60,
        automaticCheckInterval: 24 * 60 * 60
    )
    return AppUpdater(config: config, dependencies: dependencies)
}

@MainActor
final class UpdaterTests: XCTestCase {
    private let helloWorld = Data("hello world".utf8)
    private let helloWorldSHA256 = "b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9"

    private func makeConfig() throws -> (ConfigStore, UserDefaults, String) {
        let suite = "ShotSnapUpdaterTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (ConfigStore(defaults: defaults), defaults, suite)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShotSnapUpdaterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: AppVersion

    func testAppVersionParsingComparisonAndDescription() {
        XCTAssertEqual(AppVersion("1.2.3"), AppVersion(1, 2, 3))
        XCTAssertEqual(AppVersion("v1.2.3"), AppVersion(1, 2, 3))
        XCTAssertEqual(AppVersion("V2.0.1"), AppVersion(2, 0, 1))
        XCTAssertEqual(AppVersion("  v10.20.30  "), AppVersion(10, 20, 30))
        XCTAssertEqual(AppVersion(1, 2, 3).description, "1.2.3")

        for invalid in ["", "v", "1", "1.2", "1.2.3.4", "1..3", "1.2.x", "-1.2.3", "1.2.3-beta", "v1.2"] {
            XCTAssertNil(AppVersion(invalid), invalid)
        }

        XCTAssertLessThan(AppVersion(1, 2, 3), AppVersion(1, 2, 4))
        XCTAssertLessThan(AppVersion(1, 2, 3), AppVersion(1, 3, 0))
        XCTAssertLessThan(AppVersion(1, 9, 9), AppVersion(2, 0, 0))
        XCTAssertLessThan(AppVersion(9, 9, 9), AppVersion(10, 0, 0))
        XCTAssertGreaterThan(AppVersion(2, 0, 0), AppVersion(1, 99, 99))
        XCTAssertEqual(AppVersion("v1.2.3"), AppVersion("1.2.3"))
    }

    // MARK: GitHub release parsing

    func testLatestReleaseRequestHeaders() {
        let request = GitHubReleaseParser.latestReleaseRequest(currentVersion: AppVersion(1, 2, 3))
        XCTAssertEqual(request.url?.absoluteString, "https://api.github.com/repos/dadg-tech/ShotSnap/releases/latest")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "ShotSnap/1.2.3")
    }

    func testReleaseParsingSelectsAssetsAndFields() throws {
        let data = releaseJSON(tag: "v1.4.0", body: "Fixes and polish", assets: [
            ("ShotSnap-macOS-arm64.zip", "https://github.com/dadg-tech/ShotSnap/releases/download/v1.4.0/ShotSnap-macOS-arm64.zip"),
            ("ShotSnap-macOS-arm64.zip.sha256", "https://github.com/dadg-tech/ShotSnap/releases/download/v1.4.0/ShotSnap-macOS-arm64.zip.sha256"),
            ("other.txt", "https://example.com/other.txt")
        ])
        let release = try XCTUnwrap(GitHubReleaseParser.parseRelease(data: data, currentVersion: AppVersion(1, 2, 3)))
        XCTAssertEqual(release.version, AppVersion(1, 4, 0))
        XCTAssertEqual(release.tagName, "v1.4.0")
        XCTAssertEqual(release.htmlURL.absoluteString, "https://github.com/dadg-tech/ShotSnap/releases/tag/v1.3.0")
        XCTAssertEqual(release.notes, "Fixes and polish")
        XCTAssertEqual(release.zipURL.absoluteString, "https://github.com/dadg-tech/ShotSnap/releases/download/v1.4.0/ShotSnap-macOS-arm64.zip")
        XCTAssertEqual(release.sha256URL?.absoluteString, "https://github.com/dadg-tech/ShotSnap/releases/download/v1.4.0/ShotSnap-macOS-arm64.zip.sha256")
    }

    func testReleaseParsingIgnoresDraftPrereleaseAndNonNewerVersions() throws {
        let current = AppVersion(1, 2, 3)
        XCTAssertNil(try GitHubReleaseParser.parseRelease(data: releaseJSON(draft: true), currentVersion: current))
        XCTAssertNil(try GitHubReleaseParser.parseRelease(data: releaseJSON(prerelease: true), currentVersion: current))
        XCTAssertNil(try GitHubReleaseParser.parseRelease(data: releaseJSON(tag: "v1.2.3"), currentVersion: current))
        XCTAssertNil(try GitHubReleaseParser.parseRelease(data: releaseJSON(tag: "v1.2.2"), currentVersion: current))
        XCTAssertNotNil(try GitHubReleaseParser.parseRelease(data: releaseJSON(tag: "v1.2.4"), currentVersion: current))
    }

    func testReleaseParsingRequiresHTTPSAndArchiveAsset() throws {
        let current = AppVersion(1, 2, 3)
        let nonHTTPSHTML = releaseJSON(htmlURL: "http://github.com/dadg-tech/ShotSnap/releases/tag/v1.3.0")
        assertReleaseError(.insecureURL, data: nonHTTPSHTML, currentVersion: current)

        let nonHTTPSZip = releaseJSON(assets: [
            ("ShotSnap-macOS-arm64.zip", "http://example.com/ShotSnap-macOS-arm64.zip"),
            ("ShotSnap-macOS-arm64.zip.sha256", "https://example.com/ShotSnap-macOS-arm64.zip.sha256")
        ])
        assertReleaseError(.insecureURL, data: nonHTTPSZip, currentVersion: current)

        let nonHTTPSChecksum = releaseJSON(assets: [
            ("ShotSnap-macOS-arm64.zip", "https://example.com/ShotSnap-macOS-arm64.zip"),
            ("ShotSnap-macOS-arm64.zip.sha256", "http://example.com/ShotSnap-macOS-arm64.zip.sha256")
        ])
        assertReleaseError(.insecureURL, data: nonHTTPSChecksum, currentVersion: current)

        let missingArchive = releaseJSON(assets: [
            ("shot-snap.zip", "https://example.com/shot-snap.zip")
        ])
        assertReleaseError(.missingAsset(GitHubReleaseParser.archiveAssetName), data: missingArchive, currentVersion: current)

        let missingChecksum = releaseJSON(assets: [
            ("ShotSnap-macOS-arm64.zip", "https://github.com/dadg-tech/ShotSnap/releases/download/v1.3.0/ShotSnap-macOS-arm64.zip")
        ])
        let release = try XCTUnwrap(try GitHubReleaseParser.parseRelease(data: missingChecksum, currentVersion: current))
        XCTAssertNil(release.sha256URL)

        XCTAssertThrowsError(try GitHubReleaseParser.parseRelease(data: Data("not json".utf8), currentVersion: current)) { error in
            XCTAssertEqual(error as? UpdateError, .invalidRelease)
        }
        XCTAssertThrowsError(try GitHubReleaseParser.parseRelease(data: releaseJSON(tag: "nightly"), currentVersion: current)) { error in
            XCTAssertEqual(error as? UpdateError, .invalidRelease)
        }
    }

    private func assertReleaseError(_ expected: UpdateError, data: Data, currentVersion: AppVersion, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try GitHubReleaseParser.parseRelease(data: data, currentVersion: currentVersion), file: file, line: line) { error in
            XCTAssertEqual(error as? UpdateError, expected, file: file, line: line)
        }
    }

    // MARK: SHA-256

    func testDigestParsing() {
        XCTAssertEqual(UpdateChecksum.parseDigest(helloWorldSHA256), helloWorldSHA256)
        XCTAssertEqual(UpdateChecksum.parseDigest(helloWorldSHA256.uppercased()), helloWorldSHA256)
        XCTAssertEqual(UpdateChecksum.parseDigest("\(helloWorldSHA256)  ShotSnap-macOS-arm64.zip\n"), helloWorldSHA256)
        XCTAssertEqual(UpdateChecksum.parseDigest("\(helloWorldSHA256) *ShotSnap-macOS-arm64.zip\n"), helloWorldSHA256)
        XCTAssertEqual(UpdateChecksum.parseDigest("  \(helloWorldSHA256)  ShotSnap-macOS-arm64.zip  "), helloWorldSHA256)

        XCTAssertNil(UpdateChecksum.parseDigest(""))
        XCTAssertNil(UpdateChecksum.parseDigest("abc"))
        XCTAssertNil(UpdateChecksum.parseDigest(String(repeating: "a", count: 63)))
        XCTAssertNil(UpdateChecksum.parseDigest(String(repeating: "a", count: 65)))
        XCTAssertNil(UpdateChecksum.parseDigest(String(repeating: "z", count: 64)))
    }

    func testSHA256HexAndVerificationPassAndMismatch() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = directory.appendingPathComponent("ShotSnap-macOS-arm64.zip")
        try helloWorld.write(to: archive)

        XCTAssertEqual(try UpdateChecksum.sha256Hex(of: archive), helloWorldSHA256)

        let goodChecksum = directory.appendingPathComponent("good.sha256")
        try Data("\(helloWorldSHA256)  ShotSnap-macOS-arm64.zip\n".utf8).write(to: goodChecksum)
        XCTAssertNoThrow(try UpdateChecksum.verify(archiveURL: archive, checksumFileURL: goodChecksum))

        let badChecksum = directory.appendingPathComponent("bad.sha256")
        try Data("\(String(repeating: "0", count: 64))  ShotSnap-macOS-arm64.zip\n".utf8).write(to: badChecksum)
        XCTAssertThrowsError(try UpdateChecksum.verify(archiveURL: archive, checksumFileURL: badChecksum)) { error in
            XCTAssertEqual(error as? UpdateError, .checksumMismatch)
        }

        let malformedChecksum = directory.appendingPathComponent("malformed.sha256")
        try Data("not-a-digest".utf8).write(to: malformedChecksum)
        XCTAssertThrowsError(try UpdateChecksum.verify(archiveURL: archive, checksumFileURL: malformedChecksum)) { error in
            XCTAssertEqual(error as? UpdateError, .invalidChecksum)
        }
    }

    // MARK: Eligibility

    func testInPlaceInstallEligibility() {
        let bundle = URL(fileURLWithPath: "/Applications/ShotSnap.app")
        let arm64 = "arm64"
        let writable = { (_: URL) in true }

        XCTAssertTrue(UpdateInstaller.canInstallInPlace(bundleURL: bundle, architecture: arm64, isWritable: writable))
        XCTAssertFalse(UpdateInstaller.canInstallInPlace(bundleURL: bundle, architecture: "x86_64", isWritable: writable))
        XCTAssertFalse(UpdateInstaller.canInstallInPlace(bundleURL: URL(fileURLWithPath: "/Applications/ShotSnap"), architecture: arm64, isWritable: writable))
        XCTAssertFalse(UpdateInstaller.canInstallInPlace(bundleURL: URL(fileURLWithPath: "/Applications/ShotSnap.zip"), architecture: arm64, isWritable: writable))

        let translocated = URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/ABC/d/ShotSnap.app")
        XCTAssertFalse(UpdateInstaller.canInstallInPlace(bundleURL: translocated, architecture: arm64, isWritable: writable))

        var checked: [URL] = []
        let bundleOnlyWritable = { (url: URL) in
            checked.append(url)
            return url.path == bundle.path
        }
        XCTAssertFalse(UpdateInstaller.canInstallInPlace(bundleURL: bundle, architecture: arm64, isWritable: bundleOnlyWritable))
        XCTAssertEqual(checked, [bundle, bundle.deletingLastPathComponent()])

        let parentOnlyWritable = { (url: URL) in
            url.path == bundle.deletingLastPathComponent().path
        }
        XCTAssertFalse(UpdateInstaller.canInstallInPlace(bundleURL: bundle, architecture: arm64, isWritable: parentOnlyWritable))
    }

    // MARK: Config persistence

    func testConfigStoreUpdateDefaultsAndPersistence() throws {
        let (config, defaults, suite) = try makeConfig()
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(config.automaticallyChecksForUpdates)
        XCTAssertNil(config.lastUpdateCheckDate)
        XCTAssertEqual(config.skippedUpdateVersion, "")

        config.automaticallyChecksForUpdates = false
        let checkedAt = Date(timeIntervalSince1970: 123_456)
        config.lastUpdateCheckDate = checkedAt
        config.skippedUpdateVersion = "2.1.0"

        let reloaded = ConfigStore(defaults: defaults)
        XCTAssertFalse(reloaded.automaticallyChecksForUpdates)
        XCTAssertEqual(reloaded.lastUpdateCheckDate, checkedAt)
        XCTAssertEqual(reloaded.skippedUpdateVersion, "2.1.0")

        reloaded.lastUpdateCheckDate = nil
        XCTAssertNil(ConfigStore(defaults: defaults).lastUpdateCheckDate)
    }

    // MARK: AppUpdater state machine

    func testManualCheckReportsUpToDateAndRecordsRequest() async throws {
        let (config, defaults, suite) = try makeConfig()
        defer { defaults.removePersistentDomain(forName: suite) }
        let checkedAt = Date(timeIntervalSince1970: 2_000_000)
        let requests = LockedBox<[URLRequest]>([])
        let updater = makeUpdater(config: config, fetch: { request in
            requests.withLock { $0.append(request) }
            return (releaseJSON(tag: "v1.2.3"), response(url: request.url!))
        }, now: checkedAt)
        var observed: [UpdateState] = []
        updater.onStateChange = { observed.append(updater.state) }

        await updater.checkForUpdates()

        let request = try XCTUnwrap(requests.withLock { $0.first })
        XCTAssertEqual(request.url, GitHubReleaseParser.latestReleaseURL)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "ShotSnap/1.2.3")
        XCTAssertEqual(updater.state, .upToDate(AppVersion(1, 2, 3), checkedAt))
        XCTAssertEqual(observed, [.checking, .upToDate(AppVersion(1, 2, 3), checkedAt)])
        XCTAssertEqual(config.lastUpdateCheckDate, checkedAt)
    }

    func testManualCheckReportsAvailableAndSkip() async throws {
        let (config, defaults, suite) = try makeConfig()
        defer { defaults.removePersistentDomain(forName: suite) }
        let checkedAt = Date(timeIntervalSince1970: 2_000_000)
        let updater = makeUpdater(config: config, fetch: { request in
            (releaseJSON(tag: "v1.3.0", body: "Fixes"), response(url: request.url!))
        }, now: checkedAt)

        await updater.checkForUpdates()

        let release = try XCTUnwrap(updater.availableRelease)
        XCTAssertEqual(release.version, AppVersion(1, 3, 0))
        XCTAssertEqual(release.tagName, "v1.3.0")
        XCTAssertEqual(release.notes, "Fixes")
        XCTAssertEqual(updater.state, .available(release))
        XCTAssertEqual(config.lastUpdateCheckDate, checkedAt)

        updater.skip(release)
        XCTAssertEqual(config.skippedUpdateVersion, "1.3.0")
        XCTAssertEqual(updater.state, .idle)
    }

    func testManualCheckReportsErrors() async throws {
        let (config, defaults, suite) = try makeConfig()
        defer { defaults.removePersistentDomain(forName: suite) }
        let updater = makeUpdater(config: config, fetch: { _ in
            throw URLError(.notConnectedToInternet)
        })

        await updater.checkForUpdates()
        guard case let .error(message) = updater.state else {
            return XCTFail("Expected error state, got \(updater.state)")
        }
        XCTAssertFalse(message.isEmpty)
        XCTAssertNil(config.lastUpdateCheckDate)

        let statusUpdater = makeUpdater(config: config, fetch: { request in
            (Data(), response(url: request.url!, status: 503))
        })
        await statusUpdater.checkForUpdates()
        XCTAssertEqual(statusUpdater.state, .error(AppUpdater.userMessage(for: UpdateError.httpStatus(503))))
        XCTAssertNil(config.lastUpdateCheckDate)
    }

    func testBackgroundCheckIsGatedBy24HourInterval() async throws {
        let (config, defaults, suite) = try makeConfig()
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixedNow = Date(timeIntervalSince1970: 10_000_000)
        let fetchCount = LockedBox(0)
        let presented = LockedBox<[ReleaseInfo]>([])
        let updater = makeUpdater(config: config, fetch: { request in
            fetchCount.withLock { $0 += 1 }
            return (releaseJSON(tag: "v1.3.0"), response(url: request.url!))
        }, now: fixedNow)
        updater.onUpdateAvailable = { release in
            presented.withLock { $0.append(release) }
        }

        // Last check 1 hour ago: skip without fetching.
        config.lastUpdateCheckDate = fixedNow.addingTimeInterval(-3600)
        await updater.performScheduledCheckIfDue()
        XCTAssertEqual(fetchCount.withLock { $0 }, 0)
        XCTAssertEqual(updater.state, .idle)
        XCTAssertTrue(presented.withLock { $0.isEmpty })

        // Last check 25 hours ago: perform the silent background check and notify.
        config.lastUpdateCheckDate = fixedNow.addingTimeInterval(-25 * 3600)
        await updater.performScheduledCheckIfDue()
        XCTAssertEqual(fetchCount.withLock { $0 }, 1)
        guard case let .available(release) = updater.state else {
            return XCTFail("Expected available state, got \(updater.state)")
        }
        XCTAssertEqual(release.version, AppVersion(1, 3, 0))
        XCTAssertEqual(presented.withLock { $0 }, [release])
        XCTAssertEqual(config.lastUpdateCheckDate, fixedNow)
    }

    func testBackgroundCheckHonorsDisabledToggleSkippedVersionAndSilentErrors() async throws {
        let (config, defaults, suite) = try makeConfig()
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixedNow = Date(timeIntervalSince1970: 10_000_000)
        let fetchCount = LockedBox(0)
        let presented = LockedBox<[ReleaseInfo]>([])
        let updater = makeUpdater(config: config, fetch: { request in
            fetchCount.withLock { $0 += 1 }
            return (releaseJSON(tag: "v1.3.0"), response(url: request.url!))
        }, now: fixedNow)
        updater.onUpdateAvailable = { release in
            presented.withLock { $0.append(release) }
        }

        config.automaticallyChecksForUpdates = false
        await updater.performScheduledCheckIfDue()
        XCTAssertEqual(fetchCount.withLock { $0 }, 0)

        config.automaticallyChecksForUpdates = true
        config.skippedUpdateVersion = "1.3.0"
        await updater.performScheduledCheckIfDue()
        XCTAssertEqual(fetchCount.withLock { $0 }, 1)
        XCTAssertEqual(updater.state, .idle)
        XCTAssertTrue(presented.withLock { $0.isEmpty })
        XCTAssertEqual(config.lastUpdateCheckDate, fixedNow)

        let failing = makeUpdater(config: config, fetch: { _ in
            throw URLError(.timedOut)
        }, now: fixedNow)
        config.lastUpdateCheckDate = nil
        await failing.performScheduledCheckIfDue()
        XCTAssertEqual(failing.state, .idle)
        XCTAssertNil(config.lastUpdateCheckDate)
        XCTAssertTrue(presented.withLock { $0.isEmpty })
    }

    func testInstallFallsBackToReleasePageWhenInPlaceIsUnavailable() async throws {
        let (config, defaults, suite) = try makeConfig()
        defer { defaults.removePersistentDomain(forName: suite) }
        let opened = LockedBox<[URL]>([])
        let terminated = LockedBox(0)
        let updater = makeUpdater(config: config, fetch: { request in
            (releaseJSON(tag: "v1.3.0"), response(url: request.url!))
        }, canInstall: { _ in false }, openURL: { url in
            opened.withLock { $0.append(url) }
            return true
        }, terminate: {
            terminated.withLock { $0 += 1 }
        })

        await updater.checkForUpdates()
        let release = try XCTUnwrap(updater.availableRelease)
        updater.install(release)
        // Give any spawned install task a chance to run; fallback is synchronous.
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(opened.withLock { $0 }, [release.htmlURL])
        XCTAssertEqual(terminated.withLock { $0 }, 0)
        XCTAssertEqual(updater.state, .available(release))
    }

    func testInstallDownloadsVerifiesInstallsAndTerminates() async throws {
        let (config, defaults, suite) = try makeConfig()
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempBase = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tempBase) }
        let release = makeReleaseInfo()
        let zipData = helloWorld
        let hash = helloWorldSHA256
        let fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
            let url = request.url!
            if url.lastPathComponent == GitHubReleaseParser.archiveAssetName {
                return (zipData, response(url: url))
            }
            return (Data("\(hash)  ShotSnap-macOS-arm64.zip\n".utf8), response(url: url))
        }
        let spawned = LockedBox<[String]>([])
        let terminated = LockedBox(0)
        let terminatedExpectation = expectation(description: "App terminates after replacement spawn")
        let installer = UpdateInstaller(
            fetch: fetch,
            tempBase: tempBase,
            userAgent: "ShotSnap/1.2.3",
            verifyChecksum: { archiveURL, checksumURL in
                try UpdateChecksum.verify(archiveURL: archiveURL, checksumFileURL: checksumURL)
            },
            extract: { _, _ in },
            validateBundle: { _, _ in },
            spawnReplacement: { _, source, _, tempDirectory in
                spawned.withLock { $0.append("\(source.lastPathComponent)|\(tempDirectory.lastPathComponent)") }
            }
        )
        let destination = tempBase.appendingPathComponent("ShotSnap.app", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let dependencies = UpdaterDependencies(
            currentVersion: AppVersion(1, 2, 3),
            bundleURL: destination,
            fetch: fetch,
            installer: installer,
            canInstallInPlace: { _ in true },
            openURL: { _ in false },
            terminate: {
                terminated.withLock { $0 += 1 }
                terminatedExpectation.fulfill()
            },
            now: { Date(timeIntervalSince1970: 1_000_000) },
            launchDelay: 8,
            periodicInterval: 6 * 60 * 60,
            automaticCheckInterval: 24 * 60 * 60
        )
        let updater = AppUpdater(config: config, dependencies: dependencies)

        updater.install(release)
        await fulfillment(of: [terminatedExpectation], timeout: 5.0)

        XCTAssertEqual(terminated.withLock { $0 }, 1)
        XCTAssertEqual(updater.state, UpdateState.installing(release))
        let spawnCall = try XCTUnwrap(spawned.withLock { $0.first })
        XCTAssertTrue(spawnCall.hasPrefix("ShotSnap.app|.shotsnap-update-"), spawnCall)
    }

    // MARK: Installer

    func testInstallerFailsWhenChecksumAssetIsMissing() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let release = makeReleaseInfo(sha256URL: nil)
        let installer = UpdateInstaller.live(fetch: { _ in
            XCTFail("Should not fetch without a checksum URL")
            throw URLError(.badURL)
        }, tempBase: directory, userAgent: "ShotSnap/1.2.3")

        do {
            _ = try await installer.download(release)
            XCTFail("Expected missingChecksum")
        } catch {
            XCTAssertEqual(error as? UpdateError, .missingChecksum)
        }
    }

    func testInstallerFailsAndCleansUpOnChecksumMismatchAndSucceedsOnMatch() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let release = makeReleaseInfo()
        let zipData = helloWorld
        let validChecksum = helloWorldSHA256

        let mismatched = UpdateInstaller.live(fetch: { request in
            if request.url == release.zipURL {
                return (zipData, response(url: request.url!))
            }
            return (Data("\(String(repeating: "0", count: 64))  ShotSnap-macOS-arm64.zip\n".utf8), response(url: request.url!))
        }, tempBase: directory, userAgent: "ShotSnap/1.2.3")

        do {
            _ = try await mismatched.download(release)
            XCTFail("Expected checksumMismatch")
        } catch {
            XCTAssertEqual(error as? UpdateError, .checksumMismatch)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])

        let valid = UpdateInstaller.live(fetch: { request in
            if request.url == release.zipURL {
                return (zipData, response(url: request.url!))
            }
            return (Data("\(validChecksum)  ShotSnap-macOS-arm64.zip\n".utf8), response(url: request.url!))
        }, tempBase: directory, userAgent: "ShotSnap/1.2.3")

        let downloaded = try await valid.download(release)
        XCTAssertEqual(try Data(contentsOf: downloaded.archiveURL), zipData)
        XCTAssertTrue(downloaded.tempDirectory.path.hasPrefix(directory.path))
        downloaded.cleanUp()
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloaded.tempDirectory.path))
    }

    func testInstallerRunsStepsInOrderAndCleansUpOnValidationFailure() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let release = makeReleaseInfo()
        let downloadedDirectory = directory.appendingPathComponent("download", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadedDirectory, withIntermediateDirectories: true)
        let downloaded = DownloadedUpdate(
            release: release,
            tempDirectory: downloadedDirectory,
            archiveURL: downloadedDirectory.appendingPathComponent("ShotSnap-macOS-arm64.zip")
        )
        let calls = LockedBox<[String]>([])
        let destination = directory.appendingPathComponent("ShotSnap.app", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let installer = UpdateInstaller(
            fetch: { _ in throw URLError(.badURL) },
            tempBase: directory,
            userAgent: "ShotSnap/1.2.3",
            verifyChecksum: { _, _ in calls.withLock { $0.append("verify") } },
            extract: { _, extractDirectory in
                calls.withLock { $0.append("extract") }
                try FileManager.default.createDirectory(at: extractDirectory, withIntermediateDirectories: true)
            },
            validateBundle: { _, version in calls.withLock { $0.append("validate:\(version)") } },
            spawnReplacement: { destination, source, pid, tempDirectory in
                calls.withLock {
                    $0.append("spawn:\(destination.lastPathComponent):\(source.lastPathComponent):\(pid):\(tempDirectory.lastPathComponent.hasPrefix(".shotsnap-update-"))")
                }
            }
        )

        try installer.install(downloaded, destination: destination, pid: 4242)
        XCTAssertEqual(calls.withLock { $0 }, [
            "extract",
            "validate:1.3.0",
            "spawn:ShotSnap.app:ShotSnap.app:4242:true"
        ])
        // Download temp directory is cleaned up once staged on the destination volume.
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloadedDirectory.path))

        try FileManager.default.createDirectory(at: downloadedDirectory, withIntermediateDirectories: true)
        let failing = UpdateInstaller(
            fetch: { _ in throw URLError(.badURL) },
            tempBase: directory,
            userAgent: "ShotSnap/1.2.3",
            verifyChecksum: { _, _ in },
            extract: { _, _ in },
            validateBundle: { _, _ in throw UpdateError.invalidBundle },
            spawnReplacement: { _, _, _, _ in XCTFail("Should not replace bundle after validation failure") }
        )
        XCTAssertThrowsError(try failing.install(downloaded, destination: destination, pid: 4242)) { error in
            XCTAssertEqual(error as? UpdateError, .invalidBundle)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloadedDirectory.path))
    }

    func testReplacementScriptUsesPositionalArgumentsWithoutInterpolation() {
        let script = UpdateInstaller.replacementScript
        XCTAssertTrue(script.contains("dest=\"$1\""))
        XCTAssertTrue(script.contains("staged=\"$2\""))
        XCTAssertTrue(script.contains("old_pid=\"$3\""))
        XCTAssertTrue(script.contains("tx_dir=\"$4\""))
        XCTAssertTrue(script.contains("kill -0 \"$old_pid\""))
        XCTAssertTrue(script.contains("mv \"$dest\" \"$backup\""))
        XCTAssertTrue(script.contains("\"$open_bin\" \"$dest\""))
        XCTAssertTrue(script.contains("rm -rf \"$tx_dir\""))

        let destination = URL(fileURLWithPath: "/Applications/ShotSnap.app")
        let source = URL(fileURLWithPath: "/tmp/update dir/ShotSnap.app")
        let tempDirectory = URL(fileURLWithPath: "/tmp/update-temp-123")
        let arguments = UpdateInstaller.replacementArguments(
            destination: destination,
            source: source,
            pid: 4242,
            tempDirectory: tempDirectory
        )
        XCTAssertEqual(arguments.count, 7)
        XCTAssertEqual(arguments[0], "-c")
        XCTAssertEqual(arguments[1], script)
        XCTAssertEqual(arguments[2], "shotsnap-updater")
        XCTAssertEqual(arguments[3], destination.path)
        XCTAssertEqual(arguments[4], source.path)
        XCTAssertEqual(arguments[5], "4242")
        XCTAssertEqual(arguments[6], tempDirectory.path)
        for value in [destination.path, source.path, tempDirectory.path, "4242"] {
            XCTAssertFalse(script.contains(value))
        }
    }

    func testExtractedBundleValidationChecksVersionAndTeamID() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appendingPathComponent("ShotSnap.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try writeInfoPlist(to: contents.appendingPathComponent("Info.plist"), bundleID: "local.shotsnap.app", version: "1.3.0")
        let executable = macOS.appendingPathComponent("ShotSnap")
        try Data("#!/bin/sh\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        var codesigned: URL?
        try UpdateBundleValidator.validateExtractedBundle(
            at: app,
            expectedVersion: AppVersion(1, 3, 0),
            expectedTeamID: "ABCDE12345",
            teamID: { _ in "ABCDE12345" },
            codesign: { url in codesigned = url }
        )
        XCTAssertEqual(codesigned, app)

        // Version mismatch fails.
        XCTAssertThrowsError(try UpdateBundleValidator.validateExtractedBundle(
            at: app,
            expectedVersion: AppVersion(1, 4, 0),
            codesign: { _ in }
        )) { error in
            XCTAssertEqual(error as? UpdateError, .invalidBundle)
        }

        // Team ID mismatch fails when running app has a real Team ID.
        XCTAssertThrowsError(try UpdateBundleValidator.validateExtractedBundle(
            at: app,
            expectedVersion: AppVersion(1, 3, 0),
            expectedTeamID: "ABCDE12345",
            teamID: { _ in "ZZZZZ99999" },
            codesign: { _ in }
        )) { error in
            XCTAssertEqual(error as? UpdateError, .invalidBundle)
        }

        // Wrong bundle ID fails.
        try writeInfoPlist(to: contents.appendingPathComponent("Info.plist"), bundleID: "com.example.other", version: "1.3.0")
        XCTAssertThrowsError(try UpdateBundleValidator.validateExtractedBundle(
            at: app,
            expectedVersion: AppVersion(1, 3, 0),
            codesign: { _ in }
        )) { error in
            XCTAssertEqual(error as? UpdateError, .invalidBundle)
        }

        // Missing executable fails.
        try writeInfoPlist(to: contents.appendingPathComponent("Info.plist"), bundleID: "local.shotsnap.app", version: "1.3.0")
        try FileManager.default.removeItem(at: executable)
        XCTAssertThrowsError(try UpdateBundleValidator.validateExtractedBundle(
            at: app,
            expectedVersion: AppVersion(1, 3, 0),
            codesign: { _ in }
        )) { error in
            XCTAssertEqual(error as? UpdateError, .invalidBundle)
        }
    }

    func testURLPolicyRejectsDisallowedHostsPortsUserInfoAndRedirects() {
        XCTAssertTrue(UpdateURLPolicy.isAllowedHTMLURL(URL(string: "https://github.com/dadg-tech/ShotSnap/releases/tag/v1.3.0")!))
        XCTAssertFalse(UpdateURLPolicy.isAllowedHTMLURL(URL(string: "https://evil.example/dadg-tech/ShotSnap/releases/tag/v1.3.0")!))
        XCTAssertFalse(UpdateURLPolicy.isAllowedHTMLURL(URL(string: "https://github.com/other/repo/releases/tag/v1.3.0")!))
        XCTAssertFalse(UpdateURLPolicy.isAllowedHTMLURL(URL(string: "https://user@github.com/dadg-tech/ShotSnap/releases/tag/v1.3.0")!))
        XCTAssertFalse(UpdateURLPolicy.isAllowedHTMLURL(URL(string: "https://github.com:8443/dadg-tech/ShotSnap/releases/tag/v1.3.0")!))

        XCTAssertTrue(UpdateURLPolicy.isAllowedDownloadURL(URL(string: "https://github.com/dadg-tech/ShotSnap/releases/download/v1.3.0/ShotSnap-macOS-arm64.zip")!))
        XCTAssertFalse(UpdateURLPolicy.isAllowedDownloadURL(URL(string: "http://github.com/dadg-tech/ShotSnap/releases/download/v1.3.0/ShotSnap-macOS-arm64.zip")!))
        XCTAssertFalse(UpdateURLPolicy.isAllowedDownloadURL(URL(string: "https://objects.githubusercontent.com/file.zip")!))

        XCTAssertTrue(UpdateURLPolicy.isAllowedRedirectURL(URL(string: "https://objects.githubusercontent.com/github-production-release-asset/123")!))
        XCTAssertTrue(UpdateURLPolicy.isAllowedRedirectURL(URL(string: "https://release-assets.githubusercontent.com/asset")!))
        XCTAssertFalse(UpdateURLPolicy.isAllowedRedirectURL(URL(string: "https://githubusercontent.com.evil.example/asset")!))
        XCTAssertFalse(UpdateURLPolicy.isAllowedRedirectURL(URL(string: "http://objects.githubusercontent.com/asset")!))
    }

    func testReplacementScriptSwapsAbortsOnLivePIDAndRollsBackOnOpenFailure() throws {
        func runScript(dest: URL, staged: URL, pid: Int32, txDir: URL, openBin: String) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [
                "-c", UpdateInstaller.replacementScript, "shotsnap-updater",
                dest.path, staged.path, String(pid), txDir.path, openBin
            ]
            var env = ProcessInfo.processInfo.environment
            env["SHOTSNAP_UPDATE_WAIT_TRIES"] = "2"
            process.environment = env
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }

        // 1. Live PID aborts without touching dest and cleans up txDir.
        let dir1 = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir1) }
        let dest1 = dir1.appendingPathComponent("ShotSnap.app", isDirectory: true)
        let tx1 = dir1.appendingPathComponent(".tx1", isDirectory: true)
        let staged1 = tx1.appendingPathComponent("ShotSnap.app", isDirectory: true)
        try FileManager.default.createDirectory(at: dest1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staged1, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: dest1.appendingPathComponent("marker"))
        try Data("new".utf8).write(to: staged1.appendingPathComponent("marker"))
        let statusLive = try runScript(dest: dest1, staged: staged1, pid: ProcessInfo.processInfo.processIdentifier, txDir: tx1, openBin: "/usr/bin/true")
        XCTAssertNotEqual(statusLive, 0)
        XCTAssertEqual(try String(contentsOf: dest1.appendingPathComponent("marker"), encoding: .utf8), "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tx1.path))

        // 2. Open failure rolls back to the original bundle.
        let dir2 = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir2) }
        let dest2 = dir2.appendingPathComponent("ShotSnap.app", isDirectory: true)
        let tx2 = dir2.appendingPathComponent(".tx2", isDirectory: true)
        let staged2 = tx2.appendingPathComponent("ShotSnap.app", isDirectory: true)
        try FileManager.default.createDirectory(at: dest2, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staged2, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: dest2.appendingPathComponent("marker"))
        try Data("new".utf8).write(to: staged2.appendingPathComponent("marker"))
        let statusRollback = try runScript(dest: dest2, staged: staged2, pid: 999_999, txDir: tx2, openBin: "/usr/bin/false")
        XCTAssertNotEqual(statusRollback, 0)
        XCTAssertEqual(try String(contentsOf: dest2.appendingPathComponent("marker"), encoding: .utf8), "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tx2.path))

        // 3. Successful swap replaces dest and removes txDir.
        let dir3 = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir3) }
        let dest3 = dir3.appendingPathComponent("ShotSnap.app", isDirectory: true)
        let tx3 = dir3.appendingPathComponent(".tx3", isDirectory: true)
        let staged3 = tx3.appendingPathComponent("ShotSnap.app", isDirectory: true)
        try FileManager.default.createDirectory(at: dest3, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staged3, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: dest3.appendingPathComponent("marker"))
        try Data("new".utf8).write(to: staged3.appendingPathComponent("marker"))
        let statusSuccess = try runScript(dest: dest3, staged: staged3, pid: 999_999, txDir: tx3, openBin: "/usr/bin/true")
        XCTAssertEqual(statusSuccess, 0)
        XCTAssertEqual(try String(contentsOf: dest3.appendingPathComponent("marker"), encoding: .utf8), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tx3.path))
    }

    func testBusyGuardBlocksInstallBeforeTerminating() async throws {
        let (config, defaults, suite) = try makeConfig()
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempBase = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tempBase) }
        let release = makeReleaseInfo()
        let terminated = LockedBox(0)
        let updater = makeUpdater(
            config: config,
            fetch: { _ in XCTFail("Should not fetch while busy"); throw URLError(.cancelled) },
            canInstall: { _ in true },
            terminate: { terminated.withLock { $0 += 1 } },
            temporaryBase: tempBase
        )
        updater.isWorkflowBusy = { true }
        var reportedErrors: [(ReleaseInfo, String)] = []
        updater.onInstallError = { release, message in
            reportedErrors.append((release, message))
        }
        updater.install(release)
        XCTAssertEqual(terminated.withLock { $0 }, 0)
        if case let .error(message) = updater.state {
            XCTAssertEqual(message, AppUpdater.captureWorkflowBusyMessage)
        } else {
            XCTFail("Expected busy error state, got \(updater.state)")
        }
        XCTAssertEqual(reportedErrors.count, 1)
        XCTAssertEqual(reportedErrors.first?.0, release)
        XCTAssertEqual(reportedErrors.first?.1, AppUpdater.captureWorkflowBusyMessage)
    }

    private func writeInfoPlist(to url: URL, bundleID: String, version: String = "1.3.0") throws {
        let plist: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": version]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url)
    }
}
