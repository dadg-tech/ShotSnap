import AppKit
import CoreGraphics
import Darwin
import Foundation

@MainActor
enum SoundEffects {
    private static let shutter = NSSound(
        contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif",
        byReference: true
    ) ?? NSSound(named: "Pop")

    static func playShutter() {
        guard let shutter else { return }
        if shutter.isPlaying { shutter.stop() }
        shutter.play()
    }

    static func playTick() {
        guard let tick = NSSound(named: "Tink") else { return }
        tick.volume = 0.35
        tick.play()
    }
}

@MainActor
struct ClipClipboard {
    let pasteboard: NSPasteboard
    private var lastWrite: (url: URL, changeCount: Int)?
    var lastCopiedURL: URL? { lastWrite?.url }

    init(pasteboard: NSPasteboard) {
        self.pasteboard = pasteboard
    }

    @discardableResult
    mutating func copy(_ url: URL) -> Int? {
        pasteboard.clearContents()
        let wroteFile = pasteboard.writeObjects([url as NSURL])
        let changeCount = pasteboard.changeCount
        lastWrite = wroteFile ? (url, changeCount) : nil
        return wroteFile ? changeCount : nil
    }

    func beginReplacement(of url: URL) -> Int? {
        guard let lastWrite, lastWrite.url == url, lastWrite.changeCount == pasteboard.changeCount else { return nil }
        // Keep the previous file available until its replacement is ready.
        return lastWrite.changeCount
    }

    mutating func copyReplacement(_ url: URL, ifUnchangedSince changeCount: Int?) -> Bool {
        guard let changeCount, pasteboard.changeCount == changeCount else { return false }
        copy(url)
        return lastWrite != nil
    }
}

/// Keep the two newest exports for in-flight readers. A URL copied before
/// automatic copying was disabled can still be referenced by the clipboard,
/// even while a temporary paste has replaced it.
struct TemporaryClipFiles {
    private var exports: [URL] = []

    mutating func track(_ url: URL, preserving copied: URL?) {
        exports.append(url)
        let recent = Set(exports.suffix(2))
        exports.removeAll { old in
            guard old != copied, !recent.contains(old) else { return false }
            try? FileManager.default.removeItem(at: old)
            return true
        }
    }
}

/// Writes unsaved preview images into a private per-file temp directory (0700 dir, 0600 file)
/// and removes them once the viewer app terminates or the app exits.
@MainActor
final class TemporaryPreviewFileStore {
    typealias Completion = @MainActor @Sendable (_ pid: pid_t?, _ didFail: Bool) -> Void
    typealias OpenHandler = @MainActor @Sendable (URL, @escaping Completion) -> Void

    private struct Entry {
        let fileURL: URL
        let directoryURL: URL
        var openedByPID: pid_t?
        var openedAt: Date?
        var observedWindow: Bool = false
        var onOpened: (@MainActor (Bool) -> Void)?
    }

    private let rootDirectory: URL
    private let fileManager: FileManager
    private let openHandler: OpenHandler
    private var entries: [URL: Entry] = [:]
    private var terminationObserver: NSObjectProtocol?
    private var windowCheckTask: Task<Void, Never>?

    init(
        rootDirectory: URL = FileManager.default.temporaryDirectory,
        fileManager: FileManager = .default,
        openHandler: OpenHandler? = nil
    ) {
        self.rootDirectory = rootDirectory
        self.fileManager = fileManager
        if let openHandler {
            self.openHandler = openHandler
        } else {
            self.openHandler = { url, completion in
                NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration()) { app, error in
                    let pid = app?.processIdentifier
                    let didFail = error != nil
                    Task { @MainActor in
                        completion(pid, didFail)
                    }
                }
            }
        }
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            guard let pid else { return }
            Task { @MainActor [weak self] in
                self?.handleApplicationTerminated(pid: pid)
            }
        }
    }

    @discardableResult
    func openPreview(
        data: Data,
        fileExtension: String,
        onOpened: (@MainActor (Bool) -> Void)? = nil
    ) -> URL? {
        guard let fileURL = writePreviewFile(data: data, fileExtension: fileExtension) else {
            return nil
        }
        let directoryURL = fileURL.deletingLastPathComponent()
        entries[fileURL] = Entry(
            fileURL: fileURL,
            directoryURL: directoryURL,
            openedByPID: nil,
            openedAt: nil,
            onOpened: onOpened
        )
        openHandler(fileURL) { [weak self] pid, didFail in
            self?.completeOpen(fileURL: fileURL, pid: pid, didFail: didFail)
        }
        return fileURL
    }

    func handleApplicationTerminated(pid: pid_t) {
        let urls = entries.values.filter { $0.openedByPID == pid }.map(\.fileURL)
        for url in urls {
            removeEntry(at: url)
        }
        stopWindowCheckIfIdle()
    }

    func cleanupAll() {
        for url in Array(entries.keys) {
            removeEntry(at: url)
        }
        stopWindowCheck()
    }

    private func completeOpen(fileURL: URL, pid: pid_t?, didFail: Bool) {
        guard var entry = entries[fileURL] else { return }
        let callback = entry.onOpened
        entry.onOpened = nil
        if didFail {
            removeEntry(at: fileURL)
        } else if let pid {
            entry.openedByPID = pid
            entry.openedAt = Date()
            entries[fileURL] = entry
            startWindowCheckIfNeeded()
        } else {
            entries[fileURL] = entry
        }
        callback?(!didFail)
    }

    private func removeEntry(at fileURL: URL) {
        guard let entry = entries.removeValue(forKey: fileURL) else { return }
        try? fileManager.removeItem(at: entry.fileURL)
        try? fileManager.removeItem(at: entry.directoryURL)
        stopWindowCheckIfIdle()
    }

    /// Polls every 2s only while a temp preview opened by an app is tracked, then stops completely.
    private func startWindowCheckIfNeeded() {
        guard windowCheckTask == nil else { return }
        guard entries.values.contains(where: { $0.openedByPID != nil }) else { return }
        windowCheckTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                guard let self else { return }
                self.checkOpenedWindows()
                if !self.entries.values.contains(where: { $0.openedByPID != nil }) {
                    self.stopWindowCheck()
                    return
                }
            }
        }
    }

    private func stopWindowCheck() {
        windowCheckTask?.cancel()
        windowCheckTask = nil
    }

    private func stopWindowCheckIfIdle() {
        guard !entries.values.contains(where: { $0.openedByPID != nil }) else { return }
        stopWindowCheck()
    }

    private func checkOpenedWindows() {
        let now = Date()
        let windowInfos = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        var shouldRemove: [URL] = []
        for fileURL in Array(entries.keys) {
            guard var entry = entries[fileURL], let pid = entry.openedByPID else { continue }
            let filename = entry.fileURL.lastPathComponent
            var sawTitledWindow = false
            var sawNormalWindow = false
            var matchedTitle = false
            for info in windowInfos {
                guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                      ownerPID == pid else { continue }
                let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
                if layer == 0 {
                    sawNormalWindow = true
                }
                guard let title = info[kCGWindowName as String] as? String else { continue }
                sawTitledWindow = true
                if title.contains(filename) {
                    matchedTitle = true
                    break
                }
            }
            if matchedTitle {
                if !entry.observedWindow {
                    entry.observedWindow = true
                    entries[fileURL] = entry
                }
            } else if entry.observedWindow {
                shouldRemove.append(fileURL)
            } else if let openedAt = entry.openedAt, now.timeIntervalSince(openedAt) >= 3,
                      sawTitledWindow || !sawNormalWindow {
                shouldRemove.append(fileURL)
            }
        }
        for url in shouldRemove {
            removeEntry(at: url)
        }
    }

    private func sanitizedExtension(_ fileExtension: String) -> String {
        let filtered = fileExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        return filtered.isEmpty ? "png" : filtered
    }

    private func writePreviewFile(data: Data, fileExtension: String) -> URL? {
        let directoryURL = rootDirectory.appendingPathComponent(
            "shotsnap-preview-\(UUID().uuidString)",
            isDirectory: true
        )
        let createdDirectory = directoryURL.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return mkdir(path, 0o700) == 0
        }
        guard createdDirectory else { return nil }

        let ext = sanitizedExtension(fileExtension)
        let fileURL = directoryURL.appendingPathComponent("ShotSnap-Preview-\(UUID().uuidString).\(ext)")
        let fd = fileURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        }
        guard fd >= 0 else {
            try? fileManager.removeItem(at: directoryURL)
            return nil
        }

        var writeOK = true
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let total = rawBuffer.count
            var offset = 0
            while offset < total {
                let written = write(fd, base + offset, total - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    writeOK = false
                    break
                }
                offset += written
            }
        }
        if close(fd) != 0 {
            writeOK = false
        }
        guard writeOK else {
            try? fileManager.removeItem(at: fileURL)
            try? fileManager.removeItem(at: directoryURL)
            return nil
        }
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        return fileURL
    }
}

enum ScreenshotSaver {
    static func saveDirectory() -> URL {
        let suite = UserDefaults(suiteName: "com.apple.screencapture")
        for key in ["location-screenshot", "location"] {
            if let location = suite?.string(forKey: key) {
                let path = (location as NSString).expandingTildeInPath
                if !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    static func save(
        pngData: Data,
        overwriting existingURL: URL? = nil,
        fileExtension: String = "png"
    ) -> URL? {
        save(
            pngData: pngData,
            overwriting: existingURL,
            fileExtension: fileExtension,
            directory: existingURL?.deletingLastPathComponent() ?? saveDirectory(),
            date: Date()
        )
    }

    static func save(
        pngData: Data,
        overwriting existingURL: URL? = nil,
        fileExtension: String = "png",
        directory: URL,
        date: Date
    ) -> URL? {
        publish(overwriting: existingURL, fileExtension: fileExtension, directory: directory, date: date) {
            try pngData.write(to: $0, options: .atomic)
        }
    }

    static func saveClip(from source: URL) -> URL? {
        publish(fileExtension: source.pathExtension, directory: saveDirectory(), date: Date(), prefix: "Clip") {
            try FileManager.default.copyItem(at: source, to: $0)
        }
    }

    private static func publish(
        overwriting existingURL: URL? = nil, fileExtension: String, directory: URL, date: Date,
        prefix: String = "Screenshot", write: (URL) throws -> Void
    ) -> URL? {
        do {
            if let existingURL, existingURL.pathExtension.caseInsensitiveCompare(fileExtension) == .orderedSame {
                try write(existingURL)
                return existingURL
            }

            let fileManager = FileManager.default
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

            let basename: String
            if let existingURL {
                // Preserve the existing timestamp when the export format changes (e.g. PNG -> JPG).
                basename = existingURL.deletingPathExtension().lastPathComponent
            } else {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
                basename = "\(prefix) \(formatter.string(from: date))"
            }

            // Publish the complete file without replacing a concurrent macOS or ShotSnap capture.
            let temporary = directory.appendingPathComponent(".shotsnap-\(UUID().uuidString)")
            defer { try? fileManager.removeItem(at: temporary) }
            try write(temporary)

            var index = 1
            while true {
                let suffix = index == 1 ? "" : " \(index)"
                let destination = directory.appendingPathComponent("\(basename)\(suffix).\(fileExtension)")
                let result = temporary.withUnsafeFileSystemRepresentation { source in
                    destination.withUnsafeFileSystemRepresentation { target in
                        guard let source, let target else { return EINVAL }
                        return renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                    }
                }
                if result == 0 {
                    if let existingURL, existingURL != destination {
                        do {
                            try fileManager.removeItem(at: existingURL)
                        } catch {
                            let nsError = error as NSError
                            let alreadyAbsent = (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileNoSuchFileError)
                                || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT))
                            if !alreadyAbsent {
                                // Old-file cleanup failed: roll back the newly published file.
                                try? fileManager.removeItem(at: destination)
                                return nil
                            }
                        }
                    }
                    return destination
                }
                guard result == EEXIST else { return nil }
                index += 1
            }
        } catch {
            return nil
        }
    }
}
