import AppKit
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
        do {
            if let existingURL, existingURL.pathExtension.caseInsensitiveCompare(fileExtension) == .orderedSame {
                try pngData.write(to: existingURL, options: .atomic)
                return existingURL
            }

            let fileManager = FileManager.default
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let basename = "Screenshot \(formatter.string(from: date))"

            // Publish the complete file without replacing a concurrent macOS or ShotSnap capture.
            let temporary = directory.appendingPathComponent(".shotsnap-\(UUID().uuidString)")
            defer { try? fileManager.removeItem(at: temporary) }
            try pngData.write(to: temporary)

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
                if result == 0 { return destination }
                guard result == EEXIST else { return nil }
                index += 1
            }
        } catch {
            return nil
        }
    }
}
