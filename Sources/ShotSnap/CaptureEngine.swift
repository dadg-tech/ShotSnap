import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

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
        case window(windowID: CGWindowID, scaleFactor: CGFloat)
    }
    let kind: Kind
}

struct CapturedShot: Sendable {
    let image: CGImage
    let scaleFactor: CGFloat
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

    static func capture(target: CaptureTarget, includeCursor: Bool) async throws -> CapturedShot {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        switch target.kind {
        case let .region(quartzRect, scaleFactor):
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

            let cfg = SCStreamConfiguration()
            cfg.sourceRect = localRect
            cfg.width = max(1, Int(ceil(localRect.width * scaleFactor)))
            cfg.height = max(1, Int(ceil(localRect.height * scaleFactor)))
            cfg.showsCursor = includeCursor
            cfg.capturesAudio = false
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.colorSpaceName = CGColorSpace.sRGB
            cfg.ignoreShadowsSingleWindow = true

            let cgImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: cfg
            )
            return CapturedShot(image: cgImage, scaleFactor: scaleFactor)

        case let .window(windowID, scaleFactor):
            guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
                throw CaptureError.windowNotFound
            }

            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let cfg = SCStreamConfiguration()
            cfg.width = max(1, Int(ceil(scWindow.frame.width * scaleFactor)))
            cfg.height = max(1, Int(ceil(scWindow.frame.height * scaleFactor)))
            cfg.showsCursor = includeCursor
            cfg.capturesAudio = false
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.colorSpaceName = CGColorSpace.sRGB
            cfg.ignoreShadowsSingleWindow = true

            let cgImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: cfg
            )
            return CapturedShot(image: cgImage, scaleFactor: scaleFactor)
        }
    }
}

private extension CGRect {
    var area: CGFloat {
        isNull || isEmpty ? 0 : width * height
    }
}
