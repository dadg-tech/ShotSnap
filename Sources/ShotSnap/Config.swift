import Carbon.HIToolbox
import CoreGraphics
import Foundation

enum BackgroundTheme: String, CaseIterable, Sendable {
    case clean
    case graphite
    case ocean
    case sunset
    case aurora
    case light
    case iris, apricot, jade
    case blackCherry = "black-cherry"
    case custom
    case wallpaper
    case blurredWallpaper = "wallpaper-blur"

    static let quickPresets: [Self] = [.clean, .wallpaper, .blurredWallpaper, .graphite, .light,
                                       .iris, .apricot, .jade, .blackCherry]
    static let presets = quickPresets + [.ocean, .sunset, .aurora]

    static func quickPalette(current: Self) -> [Self] {
        quickPresets + [quickPresets.contains(current) ? .ocean : current]
    }

    var title: String {
        switch self {
        case .clean: return localized("Прозрачный", "Transparent")
        case .graphite: return "Graphite"
        case .ocean: return "Ocean"
        case .sunset: return "Sunset"
        case .aurora: return "Aurora"
        case .light: return "Minimal Light"
        case .iris: return "Iris"
        case .apricot: return "Apricot"
        case .jade: return "Jade"
        case .blackCherry: return "Black Cherry"
        case .custom: return localized("Свой цвет", "Custom Color")
        case .wallpaper: return localized("Обои", "Wallpaper")
        case .blurredWallpaper: return localized("Обои с размытием", "Blurred Wallpaper")
        }
    }

    var usesWallpaper: Bool { self == .wallpaper || self == .blurredWallpaper }
    var isTransparent: Bool { self == .clean }

    var gradientColors: (start: (CGFloat, CGFloat, CGFloat), end: (CGFloat, CGFloat, CGFloat)) {
        switch self {
        case .iris: return (RGB(0xB9D9FF).components, RGB(0x9674F5).components)
        case .apricot: return (RGB(0xFFE7AE).components, RGB(0xFF9479).components)
        case .jade: return (RGB(0xBCEAC4).components, RGB(0x218780).components)
        case .blackCherry: return (RGB(0xA94877).components, RGB(0x251536).components)
        case .custom, .clean:
            return ((0, 0, 0), (0, 0, 0))
        case .graphite, .wallpaper, .blurredWallpaper:
            return ((0.13, 0.14, 0.17), (0.05, 0.06, 0.08))
        case .ocean:
            return ((0.09, 0.25, 0.48), (0.04, 0.56, 0.62))
        case .sunset:
            return ((0.96, 0.44, 0.34), (0.58, 0.22, 0.56))
        case .aurora:
            return ((0.16, 0.11, 0.38), (0.10, 0.64, 0.52))
        case .light:
            return ((0.96, 0.96, 0.98), (0.87, 0.89, 0.93))
        }
    }

    var borderIsLight: Bool {
        switch self {
        case .clean, .light, .iris, .apricot, .jade, .custom: return false
        case .graphite, .ocean, .sunset, .aurora, .blackCherry, .wallpaper, .blurredWallpaper: return true
        }
    }
}

enum PaddingPreset: Int, CaseIterable, Sendable {
    case none = 0
    case compact = 24
    case balanced = 48
    case spacious = 72

    var title: String {
        switch self {
        case .none: return "None (0 pt)"
        case .compact: return "Compact (24 pt)"
        case .balanced: return "Balanced (48 pt)"
        case .spacious: return "Spacious (72 pt)"
        }
    }
}

enum AspectRatioPreset: String, CaseIterable, Sendable {
    case auto
    case square
    case portrait4x5
    case landscape16x9

    var title: String {
        switch self {
        case .auto: return "Auto (Fit Content)"
        case .square: return "1:1  (Square)"
        case .portrait4x5: return "4:5  (Portrait / Feed)"
        case .landscape16x9: return "16:9  (Widescreen)"
        }
    }

    var ratio: CGFloat? {
        switch self {
        case .auto: return nil
        case .square: return 1.0
        case .portrait4x5: return 4.0 / 5.0
        case .landscape16x9: return 16.0 / 9.0
        }
    }
}

enum ExportFormat: String, CaseIterable, Sendable {
    case png
    case jpeg

    var title: String {
        switch self {
        case .png: return "PNG (Lossless)"
        case .jpeg: return "JPEG (Compact)"
        }
    }

    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        }
    }
}

enum ClipFormat: String, CaseIterable, Sendable {
    case gif, mp4

    var title: String {
        switch self {
        case .gif: "GIF (Universal)"
        case .mp4: "MP4 (Auto-Loop / Chat)"
        }
    }

    var toggled: Self { self == .gif ? .mp4 : .gif }
    var fileExtension: String { rawValue }
    var framesPerSecond: Int32 { self == .mp4 ? 24 : 18 }
}

enum HotkeyPreset: String, CaseIterable, Sendable {
    case cmdShift2
    case optShift4
    case ctrlShift4
    case cmdShift4
    case custom
    case disabled

    var title: String {
        switch self {
        case .cmdShift2: return "⌘⇧2  (Default • Shottr/Xnapper style)"
        case .optShift4: return "⌥⇧4  (Option + Shift + 4)"
        case .ctrlShift4: return "⌃⇧4  (Control + Shift + 4)"
        case .cmdShift4: return "⌘⇧4  (Override macOS)"
        case .custom: return "Custom Shortcut…"
        case .disabled: return "Disabled (Menu Bar Only)"
        }
    }

    var shortLabel: String {
        switch self {
        case .optShift4: return "⌥⇧4"
        case .ctrlShift4: return "⌃⇧4"
        case .cmdShift2: return "⌘⇧2"
        case .cmdShift4: return "⌘⇧4"
        case .custom: return "Custom"
        case .disabled: return "Off"
        }
    }

    var keyCode: Int? {
        switch self {
        case .optShift4, .ctrlShift4, .cmdShift4: return kVK_ANSI_4
        case .cmdShift2: return kVK_ANSI_2
        case .custom, .disabled: return nil
        }
    }

    var flags: CGEventFlags {
        switch self {
        case .optShift4: return [.maskAlternate, .maskShift]
        case .ctrlShift4: return [.maskControl, .maskShift]
        case .cmdShift2, .cmdShift4: return [.maskCommand, .maskShift]
        case .custom, .disabled: return []
        }
    }
}

struct RGB: Sendable, Equatable {
    let hex: Int
    init(_ hex: Int) { self.hex = hex & 0xFFFFFF }

    var components: (CGFloat, CGFloat, CGFloat) {
        (CGFloat(hex >> 16) / 255, CGFloat((hex >> 8) & 255) / 255, CGFloat(hex & 255) / 255)
    }
}

enum ShotAlignment: Int, CaseIterable, Sendable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight

    // Buttons are ordered top down. Quartz bitmap coordinates start at the bottom.
    func origin(freeWidth: CGFloat, freeHeight: CGFloat) -> CGPoint {
        CGPoint(x: floor(freeWidth * CGFloat(rawValue % 3) / 2),
                y: floor(freeHeight * CGFloat(2 - rawValue / 3) / 2))
    }
}

struct StyleConfig: Sendable {
    var theme: BackgroundTheme
    var wallpaper: DesktopWallpaper?
    var padding: PaddingPreset
    var aspectRatio: AspectRatioPreset
    var exportFormat: ExportFormat = .png
    var clipFormat: ClipFormat = .gif
    var cornerRadius: CGFloat
    var alignment: ShotAlignment = .center
    var customColor = RGB(0x9674F5)
    var shadowPercent: Int?
    var autoCopy = true

    var shadowOpacity: CGFloat {
        if let shadowPercent { return CGFloat(shadowPercent) / 100 }
        return theme.isTransparent ? 0.36 : 0.42
    }

    var needsPersistentPreview: Bool {
        !showPreview && !autoCopy && !saveToDisk && !autoPaste
    }

    var includeCursor: Bool
    var autoPaste: Bool
    var showPreview: Bool
    var playSound: Bool = true
    var saveToDisk: Bool = true
    var interceptShortcut: Bool
    var autoTrimMargins: Bool
    var stripPostUI: Bool
    var pasteTargetBundleID: String
    var pasteTargetName: String

    func withAppearance(of photo: StyleConfig) -> Self {
        var style = self
        style.theme = photo.theme
        style.padding = photo.padding
        style.aspectRatio = photo.aspectRatio
        style.cornerRadius = photo.cornerRadius
        style.alignment = photo.alignment
        style.customColor = photo.customColor
        style.shadowPercent = photo.shadowPercent
        style.wallpaper = photo.wallpaper
        style.autoTrimMargins = photo.autoTrimMargins
        style.stripPostUI = photo.stripPostUI
        return style
    }
}

@MainActor
final class ConfigStore {
    static let shared = ConfigStore()

    private let defaults: UserDefaults
    private static let recentFileLimit = 10

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private enum Key {
        static let theme = "shotsnap.theme"
        static let alignment = "shotsnap.alignment"
        static let customColor = "shotsnap.customColor"
        static let shadowPercent = "shotsnap.shadowPercent"
        static let autoCopy = "shotsnap.autoCopy"
        static let keyTitle = "shotsnap.keyTitle"
        static let padding = "shotsnap.padding"
        static let aspectRatio = "shotsnap.aspectRatio"
        static let clipFormat = "shotsnap.clipFormat"
        static let exportFormat = "shotsnap.exportFormat"
        static let cornerRadius = "shotsnap.cornerRadius"
        static let includeCursor = "shotsnap.includeCursor"
        static let autoPaste = "shotsnap.autoPaste"
        static let showPreview = "shotsnap.showPreview"
        static let playSound = "shotsnap.playSound"
        static let saveToDisk = "shotsnap.saveToDisk"
        static let hotkeyPreset = "shotsnap.hotkeyPreset"
        static let customKeyCode = "shotsnap.customKeyCode"
        static let customModifiers = "shotsnap.customModifiers"
        static let recentFilePaths = "shotsnap.recentFilePaths"
        static let lastRegionRect = "shotsnap.lastRegionRect"
        static let lastRegionIsElement = "shotsnap.lastRegionIsElement"
        static let lastRegionScale = "shotsnap.lastRegionScale"
        static let autoTrimMargins = "shotsnap.autoTrimMargins"
        static let stripPostUI = "shotsnap.stripPostUI"
        static let pasteTargetBundleID = "shotsnap.pasteTargetBundleID"
        static let pasteTargetName = "shotsnap.pasteTargetName"
        static let automaticallyChecksForUpdates = "shotsnap.automaticallyChecksForUpdates"
        static let lastUpdateCheckDate = "shotsnap.lastUpdateCheckDate"
        static let skippedUpdateVersion = "shotsnap.skippedUpdateVersion"
    }

    var theme: BackgroundTheme {
        get {
            defaults.string(forKey: Key.theme).flatMap(BackgroundTheme.init(rawValue:)) ?? .clean
        }
        set { defaults.set(newValue.rawValue, forKey: Key.theme) }
    }

    var padding: PaddingPreset {
        get {
            if defaults.object(forKey: Key.padding) == nil { return .balanced }
            return PaddingPreset(rawValue: defaults.integer(forKey: Key.padding)) ?? .balanced
        }
        set { defaults.set(newValue.rawValue, forKey: Key.padding) }
    }

    var aspectRatio: AspectRatioPreset {
        get {
            defaults.string(forKey: Key.aspectRatio).flatMap(AspectRatioPreset.init(rawValue:)) ?? .auto
        }
        set { defaults.set(newValue.rawValue, forKey: Key.aspectRatio) }
    }

    var exportFormat: ExportFormat {
        get {
            defaults.string(forKey: Key.exportFormat).flatMap(ExportFormat.init(rawValue:)) ?? .png
        }
        set { defaults.set(newValue.rawValue, forKey: Key.exportFormat) }
    }

    var clipFormat: ClipFormat {
        get { defaults.string(forKey: Key.clipFormat).flatMap(ClipFormat.init(rawValue:)) ?? .gif }
        set { defaults.set(newValue.rawValue, forKey: Key.clipFormat) }
    }

    var cornerRadius: CGFloat {
        get {
            if defaults.object(forKey: Key.cornerRadius) == nil { return 12 }
            return CGFloat(defaults.double(forKey: Key.cornerRadius))
        }
        set { defaults.set(Double(newValue), forKey: Key.cornerRadius) }
    }

    var includeCursor: Bool {
        get { defaults.bool(forKey: Key.includeCursor) }
        set { defaults.set(newValue, forKey: Key.includeCursor) }
    }

    var autoCopy: Bool {
        get { defaults.object(forKey: Key.autoCopy) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.autoCopy) }
    }

    func applyAppearance(_ style: StyleConfig, replacing old: StyleConfig? = nil) {
        if old?.theme != style.theme { theme = style.theme }
        if old?.padding != style.padding { padding = style.padding }
        if old?.aspectRatio != style.aspectRatio { aspectRatio = style.aspectRatio }
        if old?.cornerRadius != style.cornerRadius { cornerRadius = style.cornerRadius }
        if old?.customColor != style.customColor { defaults.set(style.customColor.hex, forKey: Key.customColor) }
        if old?.alignment != style.alignment { defaults.set(style.alignment.rawValue, forKey: Key.alignment) }
        if old == nil || old?.shadowPercent != style.shadowPercent {
            defaults.set(style.shadowPercent, forKey: Key.shadowPercent)
        }
    }

    var customKeyTitle: String {
        get { defaults.string(forKey: Key.keyTitle) ?? "" }
        set { defaults.set(newValue, forKey: Key.keyTitle) }
    }

    var captureKey: (code: Int?, flags: CGEventFlags, character: String) {
        let preset = hotkeyPreset
        if preset == .custom {
            return (customKeyCode >= 0 ? customKeyCode : nil,
                    CGEventFlags(rawValue: customModifiers), customKeyTitle)
        }
        return (preset.keyCode, preset.flags, preset == .disabled ? "" : preset == .cmdShift2 ? "2" : "4")
    }

    var customShortcutLabel: String {
        let flags = CGEventFlags(rawValue: customModifiers)
        return (flags.contains(.maskControl) ? "⌃" : "") + (flags.contains(.maskAlternate) ? "⌥" : "")
            + (flags.contains(.maskShift) ? "⇧" : "") + (flags.contains(.maskCommand) ? "⌘" : "")
            + customKeyTitle.uppercased()
    }

    func resetShortcuts() {
        for key in [Key.hotkeyPreset, Key.customKeyCode, Key.customModifiers, Key.keyTitle] {
            defaults.removeObject(forKey: key)
        }
    }

    var autoPaste: Bool {
        get {
            if defaults.object(forKey: Key.autoPaste) == nil { return true }
            return defaults.bool(forKey: Key.autoPaste)
        }
        set { defaults.set(newValue, forKey: Key.autoPaste) }
    }

    var showPreview: Bool {
        get {
            if defaults.object(forKey: Key.showPreview) == nil { return true }
            return defaults.bool(forKey: Key.showPreview)
        }
        set { defaults.set(newValue, forKey: Key.showPreview) }
    }

    var playSound: Bool {
        get {
            if defaults.object(forKey: Key.playSound) == nil { return true }
            return defaults.bool(forKey: Key.playSound)
        }
        set { defaults.set(newValue, forKey: Key.playSound) }
    }

    var saveToDisk: Bool {
        get {
            if defaults.object(forKey: Key.saveToDisk) == nil { return true }
            return defaults.bool(forKey: Key.saveToDisk)
        }
        set { defaults.set(newValue, forKey: Key.saveToDisk) }
    }

    var hotkeyPreset: HotkeyPreset {
        get {
            defaults.string(forKey: Key.hotkeyPreset).flatMap(HotkeyPreset.init(rawValue:)) ?? .cmdShift2
        }
        set { defaults.set(newValue.rawValue, forKey: Key.hotkeyPreset) }
    }

    var customKeyCode: Int {
        get { (defaults.object(forKey: Key.customKeyCode) as? NSNumber)?.intValue ?? -1 }
        set { defaults.set(newValue, forKey: Key.customKeyCode) }
    }

    var customModifiers: UInt64 {
        get { (defaults.object(forKey: Key.customModifiers) as? NSNumber)?.uint64Value ?? 0 }
        set { defaults.set(NSNumber(value: newValue), forKey: Key.customModifiers) }
    }

    var recentFilePaths: [String] {
        get {
            let paths = defaults.stringArray(forKey: Key.recentFilePaths) ?? []
            return paths.count <= Self.recentFileLimit ? paths : Array(paths.prefix(Self.recentFileLimit))
        }
        set {
            let paths = newValue.count <= Self.recentFileLimit ? newValue : Array(newValue.prefix(Self.recentFileLimit))
            defaults.set(paths, forKey: Key.recentFilePaths)
        }
    }

    func addRecentFilePath(_ path: String) {
        var paths = recentFilePaths
        paths.removeAll { $0 == path }
        paths.insert(path, at: 0)
        if paths.count > Self.recentFileLimit { paths.removeLast() }
        recentFilePaths = paths
    }

    func replaceRecentFilePath(_ oldPath: String?, with newPath: String) {
        var paths = recentFilePaths
        if let oldPath {
            paths.removeAll { $0 == oldPath }
        }
        paths.removeAll { $0 == newPath }
        paths.insert(newPath, at: 0)
        if paths.count > Self.recentFileLimit { paths.removeLast() }
        recentFilePaths = paths
    }

    var lastRegionRect: CGRect? {
        get {
            guard let values = defaults.array(forKey: Key.lastRegionRect) as? [Double],
                  values.count == 4 else { return nil }
            return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
        }
        set {
            guard let rect = newValue else {
                defaults.removeObject(forKey: Key.lastRegionRect)
                return
            }
            defaults.set(
                [Double(rect.origin.x), Double(rect.origin.y), Double(rect.size.width), Double(rect.size.height)],
                forKey: Key.lastRegionRect
            )
        }
    }

    var lastRegionIsElement: Bool {
        get { defaults.bool(forKey: Key.lastRegionIsElement) }
        set { defaults.set(newValue, forKey: Key.lastRegionIsElement) }
    }

    var lastRegionScale: CGFloat {
        get { (defaults.object(forKey: Key.lastRegionScale) as? NSNumber).map { CGFloat($0.doubleValue) } ?? 1 }
        set { defaults.set(Double(newValue), forKey: Key.lastRegionScale) }
    }

    var interceptShortcut: Bool {
        get { hotkeyPreset != .disabled }
        set { hotkeyPreset = newValue ? .cmdShift2 : .disabled }
    }

    /// Empty string means paste into whatever app is currently focused.
    var pasteTargetBundleID: String {
        get { defaults.string(forKey: Key.pasteTargetBundleID) ?? "" }
        set { defaults.set(newValue, forKey: Key.pasteTargetBundleID) }
    }

    var autoTrimMargins: Bool {
        get {
            if defaults.object(forKey: Key.autoTrimMargins) == nil { return true }
            return defaults.bool(forKey: Key.autoTrimMargins)
        }
        set { defaults.set(newValue, forKey: Key.autoTrimMargins) }
    }

    var stripPostUI: Bool {
        get {
            if defaults.object(forKey: Key.stripPostUI) == nil { return true }
            return defaults.bool(forKey: Key.stripPostUI)
        }
        set { defaults.set(newValue, forKey: Key.stripPostUI) }
    }

    var pasteTargetName: String {
        get { defaults.string(forKey: Key.pasteTargetName) ?? "" }
        set { defaults.set(newValue, forKey: Key.pasteTargetName) }
    }

    var automaticallyChecksForUpdates: Bool {
        get {
            if defaults.object(forKey: Key.automaticallyChecksForUpdates) == nil { return true }
            return defaults.bool(forKey: Key.automaticallyChecksForUpdates)
        }
        set { defaults.set(newValue, forKey: Key.automaticallyChecksForUpdates) }
    }

    var lastUpdateCheckDate: Date? {
        get { defaults.object(forKey: Key.lastUpdateCheckDate) as? Date }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Key.lastUpdateCheckDate)
            } else {
                defaults.removeObject(forKey: Key.lastUpdateCheckDate)
            }
        }
    }

    var skippedUpdateVersion: String {
        get { defaults.string(forKey: Key.skippedUpdateVersion) ?? "" }
        set { defaults.set(newValue, forKey: Key.skippedUpdateVersion) }
    }

    func snapshot(forElement: Bool = false) -> StyleConfig {
        StyleConfig(
            theme: theme,
            padding: padding,
            aspectRatio: aspectRatio,
            exportFormat: exportFormat,
            clipFormat: clipFormat,
            cornerRadius: cornerRadius,
            alignment: ShotAlignment(rawValue: defaults.object(forKey: Key.alignment) as? Int ?? -1) ?? .center,
            customColor: RGB(defaults.object(forKey: Key.customColor) as? Int ?? 0x9674F5),
            shadowPercent: (defaults.object(forKey: Key.shadowPercent) as? Int).map { min(100, max(0, $0)) },
            autoCopy: autoCopy,
            includeCursor: includeCursor,
            autoPaste: autoPaste,
            showPreview: showPreview,
            playSound: playSound,
            saveToDisk: saveToDisk,
            interceptShortcut: interceptShortcut,
            autoTrimMargins: !forElement && autoTrimMargins,
            stripPostUI: !forElement && stripPostUI,
            pasteTargetBundleID: pasteTargetBundleID,
            pasteTargetName: pasteTargetName
        )
    }
}

@MainActor
enum ShotSnapURLHandler {
    /// Applies query items only for `shotsnap://`, `shotsnap://capture`, or `shotsnap:///...` URLs.
    /// Returns `true` when the caller should begin a capture.
    static func handle(url: URL, config: ConfigStore) -> Bool {
        guard url.scheme?.lowercased() == "shotsnap" else { return false }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        if let encodedHost = components.percentEncodedHost {
            let loweredHost = encodedHost.lowercased()
            guard loweredHost.isEmpty || loweredHost == "capture" else { return false }
        }
        let encodedPath = components.percentEncodedPath
        guard encodedPath.isEmpty || encodedPath == "/" else { return false }

        for item in components.queryItems ?? [] {
            guard let value = item.value?.lowercased() else { continue }
            switch item.name.lowercased() {
            case "theme":
                if let theme = BackgroundTheme(rawValue: value) {
                    config.theme = theme
                }
            case "ratio":
                switch value {
                case "auto": config.aspectRatio = .auto
                case "1:1", "square": config.aspectRatio = .square
                case "4:5", "portrait", "portrait4x5": config.aspectRatio = .portrait4x5
                case "16:9", "landscape", "landscape16x9": config.aspectRatio = .landscape16x9
                default: break
                }
            case "clean":
                switch value {
                case "1", "true", "yes":
                    config.stripPostUI = true
                    config.autoTrimMargins = true
                case "0", "false", "no":
                    config.stripPostUI = false
                    config.autoTrimMargins = false
                default:
                    break
                }
            default:
                break
            }
        }
        return true
    }
}
