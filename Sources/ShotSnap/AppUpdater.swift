import AppKit
import CryptoKit
import Foundation

// MARK: - Version

struct AppVersion: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    init(_ major: Int, _ minor: Int, _ patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Parses `MAJOR.MINOR.PATCH` with an optional leading `v` or `V`.
    init?(_ raw: String) {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("v") || value.hasPrefix("V") {
            value.removeFirst()
        }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let major = Int(parts[0]),
              let minor = Int(parts[1]),
              let patch = Int(parts[2]) else {
            return nil
        }
        self.init(major, minor, patch)
    }

    var description: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    static var current: AppVersion {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           let version = AppVersion(raw) {
            return version
        }
        return AppVersion(0, 0, 0)
    }
}

// MARK: - Errors

enum UpdateError: Error, Equatable, Sendable, LocalizedError {
    case invalidResponse
    case httpStatus(Int)
    case invalidRelease
    case missingAsset(String)
    case insecureURL
    case missingChecksum
    case invalidChecksum
    case checksumMismatch
    case commandFailed(String, Int32)
    case invalidBundle
    case notEligible

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return localized("Сервер обновлений вернул некорректный ответ.", "The update server returned an invalid response.")
        case let .httpStatus(code):
            return String(format: localized("Сервер обновлений ответил ошибкой %d.", "The update server returned error %d."), code)
        case .invalidRelease:
            return localized("Не удалось прочитать информацию о релизе.", "Could not read the release information.")
        case let .missingAsset(name):
            return String(format: localized("В релизе отсутствует файл %@.", "The release is missing %@."), name)
        case .insecureURL:
            return localized("Ссылка на обновление использует незащищённый протокол.", "The update link does not use HTTPS.")
        case .missingChecksum:
            return localized("В релизе нет контрольной суммы SHA-256.", "The release has no SHA-256 checksum.")
        case .invalidChecksum:
            return localized("Файл контрольной суммы SHA-256 повреждён.", "The SHA-256 checksum file is malformed.")
        case .checksumMismatch:
            return localized("Контрольная сумма загруженного обновления не совпадает.", "The downloaded update failed SHA-256 verification.")
        case let .commandFailed(name, status):
            return String(format: localized("Команда %@ завершилась с кодом %d.", "%@ exited with code %d."), name, status)
        case .invalidBundle:
            return localized("Загруженное приложение не прошло проверку.", "The downloaded app failed validation.")
        case .notEligible:
            return localized("Приложение нельзя обновить на месте.", "The app cannot be updated in place.")
        }
    }
}

// MARK: - URL policy

enum UpdateURLPolicy {
    static let allowedRedirectHosts: Set<String> = [
        "api.github.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "codeload.github.com"
    ]
    static let allowedRedirectSuffixes = [".githubusercontent.com"]

    static func isWellFormedHTTPS(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" else { return false }
        guard url.user == nil, url.password == nil else { return false }
        if let port = url.port, port != 443 { return false }
        guard let host = url.host, !host.isEmpty else { return false }
        return true
    }

    static func isAllowedHTMLURL(_ url: URL) -> Bool {
        guard isWellFormedHTTPS(url), let host = url.host?.lowercased() else { return false }
        return host == "github.com" && url.path.hasPrefix("/dadg-tech/ShotSnap/releases/")
    }

    static func isAllowedDownloadURL(_ url: URL) -> Bool {
        guard isWellFormedHTTPS(url), let host = url.host?.lowercased() else { return false }
        return host == "github.com" && url.path.hasPrefix("/dadg-tech/ShotSnap/releases/download/")
    }

    static func isAllowedRedirectURL(_ url: URL) -> Bool {
        guard isWellFormedHTTPS(url), let host = url.host?.lowercased() else { return false }
        if allowedRedirectHosts.contains(host) { return true }
        return allowedRedirectSuffixes.contains { host.hasSuffix($0) }
    }

    static func validate(_ release: ReleaseInfo) throws {
        guard isAllowedHTMLURL(release.htmlURL),
              isAllowedDownloadURL(release.zipURL) else {
            throw UpdateError.insecureURL
        }
        if let checksumURL = release.sha256URL, !isAllowedDownloadURL(checksumURL) {
            throw UpdateError.insecureURL
        }
    }
}

// MARK: - Release parsing

struct ReleaseInfo: Equatable, Sendable {
    let version: AppVersion
    let tagName: String
    let htmlURL: URL
    let notes: String
    let zipURL: URL
    let sha256URL: URL?
}

enum GitHubReleaseParser {
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/dadg-tech/ShotSnap/releases/latest")!
    static let archiveAssetName = "ShotSnap-macOS-arm64.zip"
    static let checksumAssetName = "ShotSnap-macOS-arm64.zip.sha256"

    private struct Payload: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: String

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let htmlURL: String
        let body: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case body
            case draft
            case prerelease
            case assets
        }
    }

    static func latestReleaseRequest(currentVersion: AppVersion) -> URLRequest {
        var request = URLRequest(url: latestReleaseURL)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ShotSnap/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }

    /// Returns `nil` for drafts, prereleases, malformed version tags, and releases that are not newer
    /// than `currentVersion`. Missing `.sha256` assets are preserved as `nil` so installation fails
    /// gracefully with `.missingChecksum`.
    static func parseRelease(data: Data, currentVersion: AppVersion) throws -> ReleaseInfo? {
        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw UpdateError.invalidRelease
        }
        if payload.draft == true || payload.prerelease == true {
            return nil
        }
        guard let version = AppVersion(payload.tagName) else {
            throw UpdateError.invalidRelease
        }
        guard version > currentVersion else {
            return nil
        }
        guard let htmlURL = URL(string: payload.htmlURL),
              UpdateURLPolicy.isAllowedHTMLURL(htmlURL) else {
            throw UpdateError.insecureURL
        }
        guard let archiveAsset = payload.assets.first(where: { $0.name == archiveAssetName }) else {
            throw UpdateError.missingAsset(archiveAssetName)
        }
        guard let zipURL = URL(string: archiveAsset.browserDownloadURL),
              UpdateURLPolicy.isAllowedDownloadURL(zipURL) else {
            throw UpdateError.insecureURL
        }
        var checksumURL: URL?
        if let checksumAsset = payload.assets.first(where: { $0.name == checksumAssetName }) {
            guard let url = URL(string: checksumAsset.browserDownloadURL),
                  UpdateURLPolicy.isAllowedDownloadURL(url) else {
                throw UpdateError.insecureURL
            }
            checksumURL = url
        }
        return ReleaseInfo(
            version: version,
            tagName: payload.tagName,
            htmlURL: htmlURL,
            notes: payload.body ?? "",
            zipURL: zipURL,
            sha256URL: checksumURL
        )
    }
}

// MARK: - HTTP and checksum helpers

enum UpdateHTTP {
    static func validate(response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.invalidResponse
        }
        guard let url = http.url, UpdateURLPolicy.isAllowedRedirectURL(url) else {
            throw UpdateError.insecureURL
        }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateError.httpStatus(http.statusCode)
        }
    }
}

enum UpdateChecksum {
    /// Parses a raw 64-character hex digest or the first line of `shasum -a 256` output.
    static func parseDigest(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let firstLine = trimmed.split(whereSeparator: { $0.isNewline }).first else {
            return nil
        }
        guard let token = firstLine.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "*" }).first else {
            return nil
        }
        let digest = token.lowercased()
        guard digest.count == 64, digest.allSatisfy({ $0.isHexDigit }) else {
            return nil
        }
        return digest
    }

    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func verify(archiveURL: URL, checksumFileURL: URL) throws {
        let text = try String(contentsOf: checksumFileURL, encoding: .utf8)
        guard let expected = parseDigest(text) else {
            throw UpdateError.invalidChecksum
        }
        let actual = try sha256Hex(of: archiveURL)
        guard actual == expected else {
            throw UpdateError.checksumMismatch
        }
    }
}

enum UpdateProcess {
    static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw UpdateError.commandFailed(executable, -1)
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw UpdateError.commandFailed(executable, process.terminationStatus)
        }
    }

    /// Drains stdout/stderr continuously before waiting so verbose tools cannot fill a pipe buffer.
    static func runCapturingCombinedOutput(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            throw UpdateError.commandFailed(executable, -1)
        }
        try? pipe.fileHandleForWriting.close()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw UpdateError.commandFailed(executable, process.terminationStatus)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Bundle validation

enum UpdateBundleValidator {
    static let expectedBundleIdentifier = "local.shotsnap.app"
    static let appName = "ShotSnap.app"
    static let executablePath = "Contents/MacOS/ShotSnap"

    static func parseTeamIdentifier(from output: String) -> String? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("TeamIdentifier=") else { continue }
            let value = String(line.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
            if value.isEmpty || value == "not set" { return nil }
            return value
        }
        return nil
    }

    static func signingTeamID(of appURL: URL) -> String? {
        guard let output = try? UpdateProcess.runCapturingCombinedOutput("/usr/bin/codesign", ["-dv", appURL.path]) else {
            return nil
        }
        return parseTeamIdentifier(from: output)
    }

    /// Verifies the extracted bundle's identifier, exact version, executable, signature,
    /// and (when the running app has a real Team ID) matching signing team.
    static func validateExtractedBundle(
        at appURL: URL,
        expectedVersion: AppVersion,
        expectedTeamID: String? = nil,
        teamID: (URL) -> String? = { UpdateBundleValidator.signingTeamID(of: $0) },
        codesign: (URL) throws -> Void = { app in
            try UpdateProcess.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        }
    ) throws {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: appURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw UpdateError.invalidBundle
        }
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == expectedBundleIdentifier,
              let versionString = plist["CFBundleShortVersionString"] as? String,
              let version = AppVersion(versionString),
              version == expectedVersion else {
            throw UpdateError.invalidBundle
        }
        let executable = appURL.appendingPathComponent(executablePath)
        guard fileManager.isExecutableFile(atPath: executable.path) else {
            throw UpdateError.invalidBundle
        }
        try codesign(appURL)
        if let expectedTeamID, !expectedTeamID.isEmpty, expectedTeamID != "not set" {
            guard teamID(appURL) == expectedTeamID else {
                throw UpdateError.invalidBundle
            }
        }
    }
}

// MARK: - In-place installer

struct DownloadedUpdate: Sendable {
    let release: ReleaseInfo
    let tempDirectory: URL
    let archiveURL: URL

    func cleanUp() {
        try? FileManager.default.removeItem(at: tempDirectory)
    }
}

struct StagedUpdate: Sendable {
    let stagingDirectory: URL
    let sourceApp: URL

    func cleanUp() {
        try? FileManager.default.removeItem(at: stagingDirectory)
    }
}

final class UpdateRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let url = request.url, UpdateURLPolicy.isAllowedRedirectURL(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

enum UpdateSession {
    static let shared: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        let guardDelegate = UpdateRedirectGuard()
        return URLSession(configuration: configuration, delegate: guardDelegate, delegateQueue: nil)
    }()
}

struct UpdateInstaller: Sendable {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    let fetch: Fetch
    let tempBase: URL
    let userAgent: String
    let verifyChecksum: @Sendable (_ archiveURL: URL, _ checksumURL: URL) throws -> Void
    let extract: @Sendable (_ archiveURL: URL, _ destination: URL) throws -> Void
    let validateBundle: @Sendable (_ appURL: URL, _ expectedVersion: AppVersion) throws -> Void
    let spawnReplacement: @Sendable (_ destination: URL, _ source: URL, _ pid: Int32, _ tempDirectory: URL) throws -> Void

    static let replacementScript = """
    #!/bin/sh
    dest="$1"
    staged="$2"
    old_pid="$3"
    tx_dir="$4"
    open_bin="${5:-/usr/bin/open}"
    backup="$tx_dir/backup.app"
    max_tries="${SHOTSNAP_UPDATE_WAIT_TRIES:-150}"

    tries=0
    while kill -0 "$old_pid" 2>/dev/null && [ "$tries" -lt "$max_tries" ]; do
        sleep 0.2
        tries=$((tries + 1))
    done

    if kill -0 "$old_pid" 2>/dev/null; then
        rm -rf "$tx_dir" 2>/dev/null || true
        exit 1
    fi

    if [ ! -L "$dest" ] && [ -d "$dest" ]; then
        :
    else
        rm -rf "$tx_dir" 2>/dev/null || true
        exit 1
    fi

    if ! mv "$dest" "$backup"; then
        rm -rf "$tx_dir" 2>/dev/null || true
        exit 1
    fi

    if ! mv "$staged" "$dest"; then
        mv "$backup" "$dest" 2>/dev/null || true
        rm -rf "$tx_dir" 2>/dev/null || true
        exit 1
    fi

    if ! "$open_bin" "$dest"; then
        rm -rf "$dest" 2>/dev/null || true
        mv "$backup" "$dest" 2>/dev/null || true
        rm -rf "$tx_dir" 2>/dev/null || true
        exit 1
    fi

    rm -rf "$tx_dir" 2>/dev/null || true
    exit 0
    """

    static func live(
        fetch: @escaping Fetch,
        tempBase: URL = FileManager.default.temporaryDirectory,
        userAgent: String
    ) -> UpdateInstaller {
        UpdateInstaller(
            fetch: fetch,
            tempBase: tempBase,
            userAgent: userAgent,
            verifyChecksum: { archiveURL, checksumURL in
                try UpdateChecksum.verify(archiveURL: archiveURL, checksumFileURL: checksumURL)
            },
            extract: { archiveURL, destination in
                try UpdateProcess.run("/usr/bin/ditto", ["-x", "-k", archiveURL.path, destination.path])
            },
            validateBundle: { appURL, expectedVersion in
                let runningTeamID = UpdateBundleValidator.signingTeamID(of: Bundle.main.bundleURL)
                try UpdateBundleValidator.validateExtractedBundle(
                    at: appURL,
                    expectedVersion: expectedVersion,
                    expectedTeamID: runningTeamID
                )
            },
            spawnReplacement: { destination, source, pid, tempDirectory in
                try UpdateInstaller.spawnReplacement(
                    destination: destination,
                    source: source,
                    pid: pid,
                    tempDirectory: tempDirectory
                )
            }
        )
    }

    static func liveFetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await UpdateSession.shared.data(for: request)
    }

    /// `true` only on arm64, for a `.app` outside App Translocation whose bundle and parent are writable.
    static func canInstallInPlace(
        bundleURL: URL,
        architecture: String = currentArchitecture,
        isWritable: (URL) -> Bool = { FileManager.default.isWritableFile(atPath: $0.path) }
    ) -> Bool {
        guard architecture == "arm64" else { return false }
        guard bundleURL.pathExtension == "app" else { return false }
        guard !bundleURL.path.contains("/AppTranslocation/") else { return false }
        let parent = bundleURL.deletingLastPathComponent()
        return isWritable(bundleURL) && isWritable(parent)
    }

    static var currentArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    private func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    func download(_ release: ReleaseInfo, progress: ((Double) -> Void)? = nil) async throws -> DownloadedUpdate {
        guard let checksumURL = release.sha256URL else {
            throw UpdateError.missingChecksum
        }
        try UpdateURLPolicy.validate(release)
        let fileManager = FileManager.default
        let directory = tempBase.appendingPathComponent("ShotSnapUpdate-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            progress?(0.05)
            let (zipData, zipResponse) = try await fetch(request(for: release.zipURL))
            try UpdateHTTP.validate(response: zipResponse)
            try Task.checkCancellation()
            progress?(0.85)
            let (checksumData, checksumResponse) = try await fetch(request(for: checksumURL))
            try UpdateHTTP.validate(response: checksumResponse)
            try Task.checkCancellation()

            let archiveURL = directory.appendingPathComponent(GitHubReleaseParser.archiveAssetName)
            let checksumFileURL = directory.appendingPathComponent(GitHubReleaseParser.checksumAssetName)
            try zipData.write(to: archiveURL, options: .atomic)
            try checksumData.write(to: checksumFileURL, options: .atomic)
            progress?(0.9)
            let verifyChecksum = self.verifyChecksum
            try await Task.detached(priority: .userInitiated) {
                try verifyChecksum(archiveURL, checksumFileURL)
            }.value
            try Task.checkCancellation()
            progress?(1)
            return DownloadedUpdate(release: release, tempDirectory: directory, archiveURL: archiveURL)
        } catch {
            try? fileManager.removeItem(at: directory)
            throw error
        }
    }

    /// Extracts and validates the update into a private staging directory on the destination volume.
    func stage(_ downloaded: DownloadedUpdate, destination: URL) throws -> StagedUpdate {
        let fileManager = FileManager.default
        let stagingDirectory = destination.deletingLastPathComponent()
            .appendingPathComponent(".shotsnap-update-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(
                at: stagingDirectory,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stagingDirectory.path)
            let extractDirectory = stagingDirectory.appendingPathComponent("extracted", isDirectory: true)
            try fileManager.createDirectory(at: extractDirectory, withIntermediateDirectories: false)
            try extract(downloaded.archiveURL, extractDirectory)
            let extractedApp = extractDirectory.appendingPathComponent(UpdateBundleValidator.appName, isDirectory: true)
            try validateBundle(extractedApp, downloaded.release.version)
            downloaded.cleanUp()
            return StagedUpdate(stagingDirectory: stagingDirectory, sourceApp: extractedApp)
        } catch {
            try? fileManager.removeItem(at: stagingDirectory)
            downloaded.cleanUp()
            throw error
        }
    }

    func installPrepared(_ staged: StagedUpdate, destination: URL, pid: Int32) throws {
        do {
            try spawnReplacement(destination, staged.sourceApp, pid, staged.stagingDirectory)
        } catch {
            staged.cleanUp()
            throw error
        }
    }

    func install(_ downloaded: DownloadedUpdate, destination: URL, pid: Int32) throws {
        let staged = try stage(downloaded, destination: destination)
        try installPrepared(staged, destination: destination, pid: pid)
    }

    static func replacementArguments(
        destination: URL,
        source: URL,
        pid: Int32,
        tempDirectory: URL,
        openExecutable: String? = nil
    ) -> [String] {
        var arguments = [
            "-c",
            replacementScript,
            "shotsnap-updater",
            destination.path,
            source.path,
            String(pid),
            tempDirectory.path
        ]
        if let openExecutable {
            arguments.append(openExecutable)
        }
        return arguments
    }

    /// Launches a detached `/bin/sh` replacement script. Paths and PID are passed as positional
    /// arguments and are never interpolated into the shell source.
    static func spawnReplacement(destination: URL, source: URL, pid: Int32, tempDirectory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = replacementArguments(
            destination: destination,
            source: source,
            pid: pid,
            tempDirectory: tempDirectory
        )
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw UpdateError.commandFailed("/bin/sh", -1)
        }
    }
}

// MARK: - Update state and updater

enum UpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(AppVersion, Date)
    case available(ReleaseInfo)
    case downloading(ReleaseInfo)
    case installing(ReleaseInfo)
    case error(String)
}

struct UpdaterDependencies: Sendable {
    var currentVersion: AppVersion
    var bundleURL: URL
    var fetch: UpdateInstaller.Fetch
    var installer: UpdateInstaller
    var canInstallInPlace: @Sendable (URL) -> Bool
    var openURL: @MainActor @Sendable (URL) -> Bool
    var terminate: @MainActor @Sendable () -> Void
    var now: @Sendable () -> Date
    var launchDelay: TimeInterval
    var periodicInterval: TimeInterval
    var automaticCheckInterval: TimeInterval

    @MainActor
    static func live() -> UpdaterDependencies {
        let version = AppVersion.current
        let bundleURL = Bundle.main.bundleURL
        let userAgent = "ShotSnap/\(version)"
        let installer = UpdateInstaller.live(fetch: UpdateInstaller.liveFetch, userAgent: userAgent)
        return UpdaterDependencies(
            currentVersion: version,
            bundleURL: bundleURL,
            fetch: UpdateInstaller.liveFetch,
            installer: installer,
            canInstallInPlace: { url in UpdateInstaller.canInstallInPlace(bundleURL: url) },
            openURL: { url in NSWorkspace.shared.open(url) },
            terminate: { NSApp.terminate(nil) },
            now: { Date() },
            launchDelay: 8,
            periodicInterval: 6 * 60 * 60,
            automaticCheckInterval: 24 * 60 * 60
        )
    }
}

@MainActor
final class AppUpdater: ObservableObject {
    static let releasesPageURL = URL(string: "https://github.com/dadg-tech/ShotSnap/releases")!

    @Published private(set) var state: UpdateState = .idle

    let config: ConfigStore
    let currentVersion: AppVersion
    let bundleURL: URL

    /// Invoked after a background check discovers a newer release that is not skipped and
    /// presentation is allowed by `canPresentUpdate`.
    var onUpdateAvailable: (@MainActor (ReleaseInfo) -> Void)?
    /// Invoked when an installation fails so callers outside Settings can surface the error.
    var onInstallError: (@MainActor (ReleaseInfo, String) -> Void)?
    /// Returns `false` while capturing/recording or otherwise unable to show an alert.
    var canPresentUpdate: (@MainActor () -> Bool)?
    /// Returns `true` while a capture, recording, or clip encoding is active so installs must wait.
    var isWorkflowBusy: (@MainActor () -> Bool)?
    /// Invoked whenever `state` changes.
    var onStateChange: (@MainActor () -> Void)?

    private let fetch: UpdateInstaller.Fetch
    private let installer: UpdateInstaller
    private let canInstallInPlace: @Sendable (URL) -> Bool
    private let openURL: @MainActor @Sendable (URL) -> Bool
    private let terminate: @MainActor @Sendable () -> Void
    private let now: @Sendable () -> Date
    private let launchDelay: TimeInterval
    private let periodicInterval: TimeInterval
    private let automaticCheckInterval: TimeInterval

    private var launchTask: Task<Void, Never>?
    private var periodicTask: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private var checkToken: UUID?
    private var installTask: Task<Void, Never>?

    init(config: ConfigStore, dependencies: UpdaterDependencies? = nil) {
        let deps = dependencies ?? UpdaterDependencies.live()
        self.config = config
        self.currentVersion = deps.currentVersion
        self.bundleURL = deps.bundleURL
        self.fetch = deps.fetch
        self.installer = deps.installer
        self.canInstallInPlace = deps.canInstallInPlace
        self.openURL = deps.openURL
        self.terminate = deps.terminate
        self.now = deps.now
        self.launchDelay = deps.launchDelay
        self.periodicInterval = deps.periodicInterval
        self.automaticCheckInterval = deps.automaticCheckInterval
    }

    static func canInstallInPlace(bundleURL: URL) -> Bool {
        UpdateInstaller.canInstallInPlace(bundleURL: bundleURL)
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing:
            return true
        default:
            return false
        }
    }

    var availableRelease: ReleaseInfo? {
        if case let .available(release) = state { return release }
        return nil
    }

    var activeRelease: ReleaseInfo? {
        switch state {
        case let .available(release), let .downloading(release), let .installing(release):
            return release
        default:
            return nil
        }
    }

    // MARK: Automatic checks

    /// Schedules the delayed launch check and the periodic 6-hour timer when enabled.
    func startAutomaticChecks() {
        stopAutomaticChecks()
        guard config.automaticallyChecksForUpdates else { return }
        let delay = launchDelay
        launchTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.nanoseconds(delay))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.performScheduledCheckIfDue()
        }
        let interval = periodicInterval
        periodicTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: Self.nanoseconds(interval))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                await self?.performScheduledCheckIfDue()
            }
        }
    }

    func stopAutomaticChecks() {
        launchTask?.cancel()
        launchTask = nil
        periodicTask?.cancel()
        periodicTask = nil
    }

    /// Cancels all background and in-flight work. Safe to call on application termination.
    func stop() {
        stopAutomaticChecks()
        checkTask?.cancel()
        checkTask = nil
        checkToken = nil
        if state == .checking { setState(.idle) }
        installTask?.cancel()
        installTask = nil
    }

    func automaticChecksPreferenceDidChange() {
        if config.automaticallyChecksForUpdates {
            startAutomaticChecks()
        } else {
            stopAutomaticChecks()
            // Cancelling the in-flight check prevents stale results from publishing.
            if checkTask != nil {
                checkTask?.cancel()
                checkTask = nil
                checkToken = nil
                if state == .checking { setState(.idle) }
            }
        }
    }

    /// Runs an automatic check only when enabled and 24 hours have elapsed since the last check.
    func performScheduledCheckIfDue() async {
        guard config.automaticallyChecksForUpdates else { return }
        guard !isBusy else { return }
        let current = now()
        if let last = config.lastUpdateCheckDate,
           current.timeIntervalSince(last) < automaticCheckInterval {
            return
        }
        await performCheck(manual: false)
    }

    // MARK: Manual checks

    /// Performs a user-initiated check. Up-to-date, available, and error results are all
    /// reflected in `state` (and `onUpdateAvailable` is only used for background checks).
    func checkForUpdates() async {
        guard !isBusy else { return }
        await performCheck(manual: true)
    }

    private func performCheck(manual: Bool) async {
        setState(.checking)
        let token = UUID()
        checkToken = token
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.runCheck(manual: manual, token: token)
        }
        checkTask = task
        await task.value
        if checkToken == token {
            checkToken = nil
            checkTask = nil
        }
    }

    private func runCheck(manual: Bool, token: UUID) async {
        let checkedAt = now()
        do {
            let request = GitHubReleaseParser.latestReleaseRequest(currentVersion: currentVersion)
            let (data, response) = try await fetch(request)
            guard checkToken == token else { return }
            guard !Task.isCancelled, manual || config.automaticallyChecksForUpdates else {
                setState(.idle)
                return
            }
            try UpdateHTTP.validate(response: response)
            let release = try GitHubReleaseParser.parseRelease(data: data, currentVersion: currentVersion)
            guard checkToken == token else { return }
            guard !Task.isCancelled, manual || config.automaticallyChecksForUpdates else {
                setState(.idle)
                return
            }
            config.lastUpdateCheckDate = checkedAt
            if let release {
                if !manual, isSkipped(release) {
                    setState(.idle)
                    return
                }
                setState(.available(release))
                if !manual, canPresentUpdate?() ?? true {
                    onUpdateAvailable?(release)
                }
            } else {
                setState(.upToDate(currentVersion, checkedAt))
            }
        } catch is CancellationError {
            if checkToken == token {
                setState(.idle)
            }
        } catch {
            guard checkToken == token else { return }
            if Task.isCancelled || (!manual && !config.automaticallyChecksForUpdates) {
                setState(.idle)
                return
            }
            if manual {
                setState(.error(Self.userMessage(for: error)))
            } else {
                // Background checks stay silent on network/server errors.
                setState(.idle)
            }
        }
    }

    // MARK: Skip / install / release page

    func skip(_ release: ReleaseInfo) {
        config.skippedUpdateVersion = release.version.description
        if case let .available(current) = state, current == release {
            setState(.idle)
        }
    }

    static var captureWorkflowBusyMessage: String {
        localized("Завершите текущий захват или запись перед установкой обновления.", "Finish the current capture or recording before installing the update.")
    }

    private var workflowBusy: Bool {
        isWorkflowBusy?() ?? false
    }

    func install(_ release: ReleaseInfo) {
        guard !isBusy else { return }
        guard !workflowBusy else {
            let message = Self.captureWorkflowBusyMessage
            setState(.error(message))
            onInstallError?(release, message)
            return
        }
        guard canInstallInPlace(bundleURL) else {
            _ = openURL(release.htmlURL)
            return
        }
        setState(.downloading(release))
        installTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let downloaded = try await self.installer.download(release)
                if Task.isCancelled {
                    downloaded.cleanUp()
                    self.setState(.idle)
                    return
                }
                if self.workflowBusy {
                    downloaded.cleanUp()
                    let message = Self.captureWorkflowBusyMessage
                    self.setState(.error(message))
                    self.onInstallError?(release, message)
                    return
                }
                let installer = self.installer
                let destination = self.bundleURL
                let staged = try await Task.detached(priority: .userInitiated) {
                    try installer.stage(downloaded, destination: destination)
                }.value
                if Task.isCancelled {
                    staged.cleanUp()
                    self.setState(.idle)
                    return
                }
                if self.workflowBusy {
                    staged.cleanUp()
                    let message = Self.captureWorkflowBusyMessage
                    self.setState(.error(message))
                    self.onInstallError?(release, message)
                    return
                }
                self.setState(.installing(release))
                let pid = ProcessInfo.processInfo.processIdentifier
                try installer.installPrepared(staged, destination: destination, pid: pid)
                self.terminate()
            } catch is CancellationError {
                self.setState(.idle)
            } catch {
                let message = Self.userMessage(for: error)
                self.setState(.error(message))
                self.onInstallError?(release, message)
            }
        }
    }

    func openReleasePage() {
        let url = activeRelease?.htmlURL ?? Self.releasesPageURL
        _ = openURL(url)
    }

    // MARK: Helpers

    private func isSkipped(_ release: ReleaseInfo) -> Bool {
        let skipped = config.skippedUpdateVersion
        guard !skipped.isEmpty else { return false }
        if let skippedVersion = AppVersion(skipped) {
            return skippedVersion == release.version
        }
        return skipped == release.tagName
    }

    private func setState(_ newState: UpdateState) {
        guard state != newState else { return }
        state = newState
        onStateChange?()
    }

    private static func nanoseconds(_ interval: TimeInterval) -> UInt64 {
        UInt64(max(0, interval) * 1_000_000_000)
    }

    static func userMessage(for error: Error) -> String {
        if let localizedError = error as? LocalizedError, let description = localizedError.errorDescription {
            return description
        }
        return error.localizedDescription
    }
}
