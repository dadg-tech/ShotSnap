import AppKit
import AVFoundation
import ImageIO

/// Snapshot the display and appearance on the main actor. Read and decode files off it.
struct DesktopWallpaper: Sendable {
    var file: URL?
    var useSystemSelection = false
    var displayUUID: String?
    var dark = false
    var portrait = false

    @MainActor
    static func current(displayID: CGDirectDisplayID?) -> Self {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        } ?? NSScreen.main
        guard let screen else { return Self() }
        let uuid = displayID.flatMap { CGDisplayCreateUUIDFromDisplayID($0)?.takeRetainedValue() }
        return Self(
            file: NSWorkspace.shared.desktopImageURL(for: screen),
            useSystemSelection: true,
            displayUUID: uuid.map { CFUUIDCreateString(nil, $0) as String },
            dark: NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
            portrait: screen.frame.height > screen.frame.width
        )
    }

    private static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.apple.wallpaper")
    private typealias Dictionary = [String: Any]
    struct Asset: Decodable {
        let id: String
        let subcategories: [String]?
        let variant: [String: String]?
    }
    private struct Catalog: Decodable { let assets: [Asset] }
    private static let assets: [Asset] = {
        let url = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions/WallpaperAerialsExtension.appex/Contents/Resources/entries.json")
        guard let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else { return [] }
        return catalog.assets
    }()

    // Aerials can expose DefaultDesktop.heic through NSWorkspace even for a different selection.
    private func aerialID() -> String? {
        func plist(_ data: Data?) -> Dictionary? {
            guard let data else { return nil }
            return try? PropertyListSerialization.propertyList(from: data, format: nil) as? Dictionary
        }
        guard let index = plist(try? Data(contentsOf: Self.root.appendingPathComponent("Store/Index.plist"))) else { return nil }
        let displays = index["Displays"] as? [String: Dictionary]
        let selection = displayUUID.flatMap { displays?[$0] } ?? index["AllSpacesAndDisplays"] as? Dictionary
        guard let desktop = selection?["Desktop"] as? Dictionary,
              let content = desktop["Content"] as? Dictionary,
              let choice = (content["Choices"] as? [Dictionary])?.first,
              choice["Provider"] as? String == "com.apple.wallpaper.choice.aerials",
              let config = plist(choice["Configuration"] as? Data),
              let id = config["assetID"] as? String, UUID(uuidString: id) != nil else { return nil }
        let options = plist(content["EncodedOptionValues"] as? Data)
        let mode = ["values", "aerialVariant", "picker", "_0", "id"].reduce(options as Any?) {
            ($0 as? Dictionary)?[$1]
        } as? String
        return variantID(for: id, mode: mode, assets: Self.assets)
    }

    func variantID(for id: String, mode: String?, assets: [Asset]) -> String {
        let appearance: String
        switch mode {
        case "light": appearance = "light"
        case "dark": appearance = "dark"
        default: appearance = dark ? "dark" : "light"
        }
        let variants = assets.filter {
            $0.subcategories?.contains(id) == true &&
                $0.variant?["appearance"] == appearance
        }
        let match = variants.first {
            $0.variant?["orientation"] == (portrait ? "portrait" : "landscape")
        } ?? variants.first
        return match?.id ?? id
    }

    func image(maxSize: Int, preview: Bool = false) -> CGImage? {
        if useSystemSelection, let id = aerialID() {
            let movie = Self.root.appendingPathComponent("aerials/videos/\(id).mov")
            if !preview, FileManager.default.fileExists(atPath: movie.path) {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: maxSize, height: maxSize)
                if let image = try? generator.copyCGImage(at: .zero, actualTime: nil) { return image }
            }
            return thumbnail(Self.root.appendingPathComponent("aerials/thumbnails/\(id).png"), maxSize)
        }
        guard let file, file.isFileURL else { return nil }
        return thumbnail(file, maxSize)
    }

    private func thumbnail(_ url: URL, _ size: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size
        ] as CFDictionary)
    }
}
