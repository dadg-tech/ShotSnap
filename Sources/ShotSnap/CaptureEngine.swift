import AppKit
import CoreGraphics
import Foundation
// The macOS 15 SDK does not annotate ScreenCaptureKit's shareable-content snapshot as Sendable.
@preconcurrency import ScreenCaptureKit

enum CaptureError: Error, LocalizedError {
    case noDisplay
    case windowNotFound
    case emptySelection

    var errorDescription: String? {
        switch self {
        case .noDisplay: return "No matching display found for selection."
        case .windowNotFound: return "Could not locate the selected window."
        case .emptySelection: return "Selection area is too small."
        }
    }
}

struct CaptureTarget: Sendable {
    enum Kind: Sendable {
        case region(quartzRect: CGRect, scaleFactor: CGFloat)
        case element(quartzRect: CGRect, scaleFactor: CGFloat)
        case window(windowID: CGWindowID, scaleFactor: CGFloat)
    }
    let kind: Kind

    var isElement: Bool {
        if case .element = kind { return true }
        return false
    }
}

struct CapturedShot: Sendable {
    let image: CGImage
    let scaleFactor: CGFloat
    let displayID: CGDirectDisplayID?

    @MainActor
    func resolveWallpaper(in config: StyleConfig) -> StyleConfig {
        guard config.theme.usesWallpaper else { return config }
        var result = config
        result.wallpaper = .current(displayID: displayID)
        return result
    }
}

enum CaptureEngine {
    /// Converts AppKit global rect (origin bottom-left of primary screen)
    /// into Quartz global rect (origin top-left of primary screen).
    @MainActor
    static func appKitToQuartz(_ rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens
            .first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? rect.maxY
        return CGRect(
            x: rect.origin.x,
            y: primaryHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// Converts Quartz global rect into AppKit global rect.
    @MainActor
    static func quartzToAppKit(_ rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens
            .first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? rect.maxY
        return CGRect(
            x: rect.origin.x,
            y: primaryHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// Snaps a point-space rect outward to exact physical pixel boundaries so
    /// ScreenCaptureKit performs a 1:1 pixel copy without subpixel resampling.
    static func snapRectToPixels(_ rect: CGRect, scale: CGFloat, bounds: CGRect? = nil) -> CGRect {
        let s = max(1.0, scale)
        var minX = floor(rect.minX * s) / s
        var minY = floor(rect.minY * s) / s
        var maxX = ceil(rect.maxX * s) / s
        var maxY = ceil(rect.maxY * s) / s
        if let bounds {
            let bMinX = ceil(bounds.minX * s) / s
            let bMinY = ceil(bounds.minY * s) / s
            let bMaxX = floor(bounds.maxX * s) / s
            let bMaxY = floor(bounds.maxY * s) / s
            minX = max(minX, bMinX)
            minY = max(minY, bMinY)
            maxX = min(maxX, bMaxX)
            maxY = min(maxY, bMaxY)
        }
        guard maxX > minX, maxY > minY else { return rect }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func colorSpaceName(for displayID: CGDirectDisplayID) -> CFString {
        CGDisplayCopyColorSpace(displayID).isWideGamutRGB ? CGColorSpace.displayP3 : CGColorSpace.sRGB
    }

    @MainActor
    static func capture(target: CaptureTarget, includeCursor: Bool) async throws -> CapturedShot {
        let (filter, configuration, scale, displayID) = try await captureSettings(target: target, includeCursor: includeCursor)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        return CapturedShot(image: image, scaleFactor: scale, displayID: displayID)
    }

    @MainActor
    static func captureSettings(
        target: CaptureTarget, includeCursor: Bool, excludeOwnWindow: Bool = false
    ) async throws -> (SCContentFilter, SCStreamConfiguration, CGFloat, CGDirectDisplayID?) {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        switch target.kind {
        case let .region(quartzRect, scaleFactor), let .element(quartzRect, scaleFactor):
            guard quartzRect.width >= 2, quartzRect.height >= 2 else {
                throw CaptureError.emptySelection
            }
            guard let display = content.displays.max(by: { a, b in
                a.frame.intersection(quartzRect).area < b.frame.intersection(quartzRect).area
            }), display.frame.intersects(quartzRect) else {
                throw CaptureError.noDisplay
            }

            let clipped = display.frame.intersection(quartzRect)
            let localRect = CGRect(
                x: clipped.origin.x - display.frame.origin.x,
                y: clipped.origin.y - display.frame.origin.y,
                width: clipped.width,
                height: clipped.height
            )

            // Exclude our own overlay windows so capture is instant without flicker or sleep.
            let excludedApps = content.applications.filter { $0.processID == myPID }
            let filter = SCContentFilter(
                display: display,
                excludingApplications: excludedApps,
                exceptingWindows: []
            )
            let pixelScale = filter.pointPixelScale > 0
                ? CGFloat(filter.pointPixelScale)
                : max(1.0, scaleFactor)
            let displayBounds = CGRect(origin: .zero, size: display.frame.size)
            let snappedRect = snapRectToPixels(localRect, scale: pixelScale, bounds: displayBounds)

            let cfg = SCStreamConfiguration()
            cfg.sourceRect = snappedRect
            cfg.width = max(1, Int(round(snappedRect.width * pixelScale)))
            cfg.height = max(1, Int(round(snappedRect.height * pixelScale)))
            cfg.captureResolution = .best
            cfg.scalesToFit = false
            cfg.showsCursor = includeCursor
            cfg.capturesAudio = false
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.colorSpaceName = colorSpaceName(for: display.displayID)
            cfg.ignoreShadowsSingleWindow = true

            return (filter, cfg, pixelScale, display.displayID)

        case let .window(windowID, scaleFactor):
            guard let scWindow = content.windows.first(where: {
                $0.windowID == windowID && (!excludeOwnWindow || $0.owningApplication?.processID != myPID)
            }) else {
                throw CaptureError.windowNotFound
            }

            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let pixelScale = filter.pointPixelScale > 0
                ? CGFloat(filter.pointPixelScale)
                : max(1.0, scaleFactor)
            let contentSize = filter.contentRect.width > 0 && filter.contentRect.height > 0
                ? filter.contentRect.size
                : scWindow.frame.size
            let windowDisplay = content.displays.max(by: { a, b in
                a.frame.intersection(scWindow.frame).area < b.frame.intersection(scWindow.frame).area
            })

            let cfg = SCStreamConfiguration()
            cfg.width = max(1, Int(round(contentSize.width * pixelScale)))
            cfg.height = max(1, Int(round(contentSize.height * pixelScale)))
            cfg.captureResolution = .best
            cfg.scalesToFit = false
            cfg.showsCursor = includeCursor
            cfg.capturesAudio = false
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.colorSpaceName = windowDisplay.map { colorSpaceName(for: $0.displayID) } ?? CGColorSpace.sRGB
            cfg.ignoreShadowsSingleWindow = true

            return (filter, cfg, pixelScale, windowDisplay?.displayID)
        }
    }
}

private extension CGRect {
    var area: CGFloat {
        isNull || isEmpty ? 0 : width * height
    }
}
