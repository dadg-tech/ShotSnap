import AppKit
import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
import os
@testable import ShotSnap

final class CoreTests: XCTestCase {
    func testRecordingHUDDocksBelowTarget() {
        let visible = CGRect(x: -1000, y: 20, width: 1000, height: 780)
        let target = CGRect(x: -800, y: 250, width: 400, height: 200)
        let hud = RecordingHUD.dockedFrame(hudSize: RecordingHUD.panelSize,
                                            targetRect: target, visibleFrame: visible)
        XCTAssertEqual(hud.midX, target.midX)
        XCTAssertEqual(hud.maxY, target.minY - 12)
    }

    func testRecordingHUDFlipsAboveAndClampsAtScreenEdge() {
        let visible = CGRect(x: 0, y: 48, width: 1000, height: 750)
        let target = CGRect(x: 870, y: 72, width: 120, height: 160)
        let hud = RecordingHUD.dockedFrame(hudSize: RecordingHUD.panelSize,
                                            targetRect: target, visibleFrame: visible)
        XCTAssertEqual(hud.minY, target.maxY + 12)
        XCTAssertEqual(hud.maxX, visible.maxX - 12)
    }

    func testRecordingHUDFallsBackToBottomCenterForFullScreen() {
        let visible = CGRect(x: -1000, y: 48, width: 1000, height: 730)
        let target = CGRect(x: -1000, y: 0, width: 1000, height: 800)
        let hud = RecordingHUD.dockedFrame(hudSize: RecordingHUD.panelSize,
                                            targetRect: target, visibleFrame: visible)
        XCTAssertEqual(hud.midX, visible.midX)
        XCTAssertEqual(hud.minY, visible.minY + 12)
        XCTAssertTrue(visible.insetBy(dx: 12, dy: 12).contains(hud))
    }

    func testClipFormatTogglesBetweenGIFAndMP4() {
        XCTAssertEqual(ClipFormat.gif.toggled, .mp4)
        XCTAssertEqual(ClipFormat.mp4.toggled, .gif)
    }

    func testEditorReusesOnlyMatchingPreparedCapture() throws {
        let image = try makeImage(width: 160, height: 140) { context in
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 30, y: 25, width: 100, height: 90))
        }
        var style = styleConfig
        style.showPreview = true
        style.autoTrimMargins = true
        style.stripPostUI = false
        let shot = CapturedShot(image: image, scaleFactor: 1, displayID: nil)
        let prepared = try XCTUnwrap(ImageStyler.styleAndEncode(image: image, scaleFactor: 1, config: style)?.prepared)
        XCTAssertLessThan(prepared.image.width, image.width)
        let source = AppearanceSource.shot(shot, prepared: prepared)
        XCTAssertTrue(source.prepare(style)?.image === prepared.image)
        XCTAssertNil(prepared.matching(shot, trim: true, clean: true))
        let other = CapturedShot(image: try makeImage(width: 160, height: 140), scaleFactor: 1, displayID: nil)
        XCTAssertNil(prepared.matching(other, trim: true, clean: false))
        style.autoTrimMargins = false
        XCTAssertTrue(source.prepare(style)?.image === image)
    }

    func testAutoTrimRemovesWhitespaceWithoutCuttingContent() throws {
        let image = try makeImage(width: 160, height: 140) { context in
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 30, y: 25, width: 100, height: 90))
        }
        let trimmed = ImageStyler.autoTrimUniformMargins(image: image, scaleFactor: 1)
        XCTAssertLessThan(trimmed.width, image.width)
        XCTAssertLessThan(trimmed.height, image.height)
        XCTAssertGreaterThanOrEqual(trimmed.width, 100)
        XCTAssertGreaterThanOrEqual(trimmed.height, 90)
    }

    func testAutoTrimLeavesSolidImageIntact() throws {
        let image = try makeImage(width: 160, height: 140)
        let trimmed = ImageStyler.autoTrimUniformMargins(image: image, scaleFactor: 1)
        XCTAssertEqual(trimmed.width, image.width)
        XCTAssertEqual(trimmed.height, image.height)
    }

    func testStyleAndEncodeUsesRequestedFileFormat() throws {
        let image = try makeImage(width: 120, height: 90)
        let cases: [(ExportFormat, UTType)] = [(.png, .png), (.jpeg, .jpeg)]
        for (format, expectedType) in cases {
            var config = styleConfig
            config.exportFormat = format
            let result = try XCTUnwrap(ImageStyler.styleAndEncode(image: image, scaleFactor: 1, config: config))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(result.data as CFData, nil))
            let detectedType = try XCTUnwrap(CGImageSourceGetType(source)) as String
            XCTAssertEqual(detectedType, expectedType.identifier)
            let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(decoded.width, 120)
            XCTAssertEqual(decoded.height, 90)
        }
    }

    func testSnapRectToPixelsAlignsFractionalCoordinatesOutward() {
        let bounds1x = CGRect(x: 0, y: 0, width: 3440, height: 1440)
        let snapped1x = CaptureEngine.snapRectToPixels(
            CGRect(x: 193.57421875, y: 271.90625, width: 1501.82421875, height: 956.515625),
            scale: 1,
            bounds: bounds1x
        )
        XCTAssertEqual(snapped1x, CGRect(x: 193, y: 271, width: 1503, height: 958))

        let bounds2x = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let snapped2x = CaptureEngine.snapRectToPixels(
            CGRect(x: 100.3, y: 200.7, width: 300.2, height: 400.6),
            scale: 2,
            bounds: bounds2x
        )
        XCTAssertEqual(snapped2x, CGRect(x: 100.0, y: 200.5, width: 300.5, height: 401.0))
        XCTAssertEqual(snapped2x.minX * 2, (snapped2x.minX * 2).rounded())
        XCTAssertEqual(snapped2x.width * 2, (snapped2x.width * 2).rounded())

        let clamped = CaptureEngine.snapRectToPixels(
            CGRect(x: -0.4, y: -0.2, width: 3441.2, height: 1440.9),
            scale: 1,
            bounds: bounds1x
        )
        XCTAssertEqual(clamped, bounds1x)
    }

    func testWallpaperVariantMatchesAppearanceAndDisplayOrientation() {
        let assets = ["light", "dark"].flatMap { appearance in
            ["landscape", "portrait"].map { orientation in
                DesktopWallpaper.Asset(
                    id: "\(appearance)-\(orientation)", subcategories: ["group"],
                    variant: ["appearance": appearance, "orientation": orientation]
                )
            }
        }
        var wallpaper = DesktopWallpaper()
        XCTAssertEqual(wallpaper.variantID(for: "group", mode: "automatic", assets: assets), "light-landscape")
        wallpaper.dark = true
        XCTAssertEqual(wallpaper.variantID(for: "group", mode: "automatic", assets: assets), "dark-landscape")
        wallpaper.portrait = true
        XCTAssertEqual(wallpaper.variantID(for: "group", mode: nil, assets: assets), "dark-portrait")
        XCTAssertEqual(wallpaper.variantID(for: "group", mode: "light", assets: assets), "light-portrait")
        XCTAssertEqual(wallpaper.variantID(for: "standalone", mode: nil, assets: assets), "standalone")
    }

    @MainActor
    func testWallpaperPreservesNativeDetailWhenCanvasAndSourceHaveOppositeOrientations() async throws {
        for portrait in [true, false] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: url) }
            let source = try makeImage(width: portrait ? 1536 : 384, height: portrait ? 384 : 1536) { ctx in
                ctx.setFillColor(gray: 0, alpha: 1)
                for x in stride(from: 0, to: ctx.width, by: 2) {
                    ctx.fill(CGRect(x: x, y: 0, width: 1, height: ctx.height))
                }
                ctx.setFillColor(gray: 0.25, alpha: 1)
                ctx.fill(CGRect(x: ctx.width / 2 - 5, y: 0, width: 10, height: ctx.height))
            }
            let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(writer, source, nil)
            XCTAssertTrue(CGImageDestinationFinalize(writer))
            let shot = try makeImage(width: portrait ? 48 : 240, height: portrait ? 240 : 48)
            let wallpaper = DesktopWallpaper(file: url)
            let palette = WallpaperPreviews(source: wallpaper)
            let renderer = PreviewRenderer(source: .shot(CapturedShot(image: shot, scaleFactor: 1, displayID: nil)))
            var style = styleConfig
            style.theme = .wallpaper
            style.wallpaper = wallpaper
            style.padding = .spacious
            style.shadowPercent = 0
            for ratio in [AspectRatioPreset.auto, portrait ? .portrait4x5 : .landscape16x9, .square] {
                style.aspectRatio = ratio
                let preview = await renderer.render(style, wallpaper: palette.plain)
                let photo = ImageStyler.render(image: shot, scaleFactor: 1, config: style)
                let clip = ClipFrameCompositor(firstFrame: shot, scaleFactor: 1, config: style)?.renderFrame(shot)
                for output in [photo, clip, preview] {
                    let result = try XCTUnwrap(output)
                    let edge = CGRect(x: result.width / 2 - 16, y: 5, width: 32, height: 1)
                    let original = CGRect(x: source.width / 2 - 16, y: 5, width: 32, height: 1)
                    XCTAssertEqual(try pixels(in: edge, of: result), try pixels(in: original, of: source),
                                   "Lost detail in \(result.width)×\(result.height) background")
                }
            }
        }
    }

    func testWallpaperBlurOnlyAffectsBackground() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let stripes = try makeImage(width: 192, height: 192) { context in
            context.setFillColor(gray: 0, alpha: 1)
            for x in stride(from: 0, to: 192, by: 16) {
                context.fill(CGRect(x: x, y: 0, width: 8, height: 192))
            }
        }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, stripes, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let shot = try XCTUnwrap(stripes.cropping(to: CGRect(x: 0, y: 0, width: 48, height: 48)))
        func render(_ theme: BackgroundTheme, wallpaper: URL?) throws -> CGImage {
            var config = styleConfig
            config.theme = theme
            config.padding = .spacious
            config.wallpaper = wallpaper.map { DesktopWallpaper(file: $0) }
            let result = try XCTUnwrap(ImageStyler.styleAndEncode(image: shot, scaleFactor: 1, config: config))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(result.data as CFData, nil))
            return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        }
        let plain = try render(.wallpaper, wallpaper: url)
        let blurred = try render(.blurredWallpaper, wallpaper: url)
        let center = CGRect(x: 80, y: 80, width: 32, height: 32)
        XCTAssertEqual(try pixels(in: center, of: plain), try pixels(in: center, of: blurred))
        let edge = CGRect(x: 32, y: 4, width: 32, height: 1)
        func contrast(_ image: CGImage) throws -> Int {
            let data = try pixels(in: edge, of: image)
            return abs(Int(data[4 * 4]) - Int(data[12 * 4]))
        }
        XCTAssertGreaterThan(try contrast(plain), 200)
        XCTAssertLessThan(try contrast(blurred), 30)
        XCTAssertEqual(try pixels(in: edge, of: render(.wallpaper, wallpaper: nil)),
                       try pixels(in: edge, of: render(.graphite, wallpaper: nil)))
    }

    func testStyleAndEncodePreservesCrispOnePixelLinesWhenCenteredWithOddDelta() throws {
        // 120x91 into 1:1 produces a 120x120 canvas (vertical delta = 29, odd).
        // Without integer-aligned innerOrigin, 1px horizontal lines smear across two rows.
        let image = try makeImage(width: 120, height: 91) { context in
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 10, y: 45, width: 100, height: 1))
        }
        var config = styleConfig
        config.aspectRatio = .square
        let result = try XCTUnwrap(ImageStyler.styleAndEncode(image: image, scaleFactor: 1, config: config))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(result.data as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.width, 120)
        XCTAssertEqual(decoded.height, 120)

        let context = try makeContext(width: decoded.width, height: decoded.height)
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height))
        let data = try XCTUnwrap(context.data?.assumingMemoryBound(to: UInt8.self))
        // Inspect only the content. The extra aspect-ratio margin now contains a shadow.
        var darkRows = 0
        for y in 16..<104 {
            if data[y * context.bytesPerRow + 60 * 4] < 200 {
                darkRows += 1
            }
        }
        XCTAssertEqual(darkRows, 1)
    }

    func testStyleAndEncodeExpandsCanvasToRequestedAspectRatio() throws {
        let image = try makeImage(width: 120, height: 90)
        let cases: [(AspectRatioPreset, Int, Int)] = [
            (.square, 120, 120), (.portrait4x5, 120, 150), (.landscape16x9, 160, 90)
        ]
        for (preset, width, height) in cases {
            var config = styleConfig
            config.aspectRatio = preset
            let result = try XCTUnwrap(ImageStyler.styleAndEncode(image: image, scaleFactor: 1, config: config))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(result.data as CFData, nil))
            let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(decoded.width, width, preset.rawValue)
            XCTAssertEqual(decoded.height, height, preset.rawValue)
        }
    }

    func testSidebarCropDistinguishesLongConnectorsFromFullHeightDividersInBothModes() throws {
        for darkMode in [false, true] {
            for fullHeight in [false, true] {
                let image = try makeImage(width: 640, height: 1200) { context in
                    context.setFillColor(gray: darkMode ? 0.08 : 0.98, alpha: 1)
                    context.fill(CGRect(x: 0, y: 0, width: 640, height: 1200))
                    context.setFillColor(gray: darkMode ? 0.20 : 0.86, alpha: 1)
                    context.fill(CGRect(x: 120, y: fullHeight ? 0 : 40,
                                        width: 1, height: fullHeight ? 1200 : 1120))
                }
                XCTAssertEqual(PostCleaner.cropSidebarDividers(from: image).width, fullHeight ? 517 : 640,
                               "darkMode=\(darkMode), fullHeight=\(fullHeight)")
            }
        }
    }

    func testSidebarCropPreservesThreadAvatarsAndRemovesFullHeightDivider() throws {
        for withDivider in [false, true] {
            let image = try makeImage(width: 640, height: 400) { context in
                context.setFillColor(gray: 0.72, alpha: 1)
                context.fill(CGRect(x: 128, y: 50, width: 2, height: 300))
                context.setFillColor(red: 0.15, green: 0.37, blue: 0.75, alpha: 1)
                context.fillEllipse(in: CGRect(x: 108, y: 9, width: 42, height: 42))
                context.fillEllipse(in: CGRect(x: 108, y: 349, width: 42, height: 42))
                if withDivider {
                    context.setFillColor(gray: 0.82, alpha: 1)
                    context.fill(CGRect(x: 54, y: 0, width: 1, height: 400))
                }
            }
            let expectedLeft = withDivider ? 57 : 0
            XCTAssertEqual(PostCleaner.cropSidebarDividers(from: image).width, 640 - expectedLeft)
            XCTAssertEqual(PostCleaner.computeCleanCropRect(from: image, scaleFactor: 1),
                           CGRect(x: expectedLeft, y: 0, width: 640 - expectedLeft, height: 400))
        }
    }

    func testSidebarCropAllowsOneHeaderGapButNotAConnectorEndingAtAnAvatar() throws {
        for darkMode in [false, true] {
            for gap in [16, 36] {
                for gapAtTop in [false, true] {
                    for avatar in [false, true] {
                        let image = try makeImage(width: 640, height: 400) { context in
                            context.setFillColor(gray: darkMode ? 0.04 : 0.98, alpha: 1)
                            context.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
                            context.setFillColor(gray: darkMode ? 0.20 : 0.86, alpha: 1)
                            let x = avatar ? 126 : 54
                            context.fill(CGRect(x: x, y: gapAtTop ? 0 : gap, width: 1, height: 400 - gap))
                            if avatar {
                                context.setFillColor(red: 0.1, green: 0.3, blue: 0.73, alpha: 1)
                                context.fillEllipse(in: CGRect(x: x - 20, y: gapAtTop ? 400 - gap : gap - 40,
                                                               width: 41, height: 40))
                            }
                        }
                        let label = "dark=\(darkMode), gap=\(gap), top=\(gapAtTop), avatar=\(avatar)"
                        XCTAssertEqual(PostCleaner.cropSidebarDividers(from: image).width, avatar ? 640 : 583, label)
                    }
                }
            }
        }
    }

    @MainActor
    func testClipFormatPersistsAndDefaultsToGIF() throws {
        let name = "ShotSnapTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let config = ConfigStore(defaults: defaults)
        XCTAssertEqual(config.clipFormat, .gif)
        config.clipFormat = .mp4
        XCTAssertEqual(ConfigStore(defaults: defaults).snapshot().clipFormat, .mp4)
    }

    func testClipCompositorCapsDimensionsAndUsesOpaqueCleanBackdrop() throws {
        let frame = try makeImage(width: 1601, height: 919) {
            $0.setFillColor(gray: 0, alpha: 1)
            $0.fill(CGRect(x: 0, y: 0, width: 1601, height: 919))
        }
        for (format, maxWidth) in [(ClipFormat.mp4, 1080), (.gif, 800)] {
            var config = styleConfig
            config.clipFormat = format
            config.theme = .clean
            config.padding = .balanced
            let compositor = try XCTUnwrap(ClipFrameCompositor(firstFrame: frame, scaleFactor: 1, config: config))
            let styled = try XCTUnwrap(compositor.renderFrame(frame))
            XCTAssertEqual(styled.width, maxWidth)
            XCTAssertEqual(styled.height, compositor.pixelHeight)
            if format == .mp4 {
                XCTAssertEqual(styled.width % 2, 0)
                XCTAssertEqual(styled.height % 2, 0)
            }
            let sample = try makeContext(width: 1, height: 1)
            let corner = try XCTUnwrap(styled.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)))
            sample.draw(corner, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let bytes = try XCTUnwrap(sample.data).assumingMemoryBound(to: UInt8.self)
            XCTAssertGreaterThan(bytes[0], 235)
            XCTAssertEqual(bytes[3], 255)
        }
    }

    func testClipCompositorKeepsFirstFrameCrop() throws {
        let first = try makeImage(width: 600, height: 400) {
            $0.setFillColor(gray: 0, alpha: 1)
            $0.fill(CGRect(x: 90, y: 60, width: 420, height: 280))
        }
        let next = try makeImage(width: 600, height: 400)
        var config = styleConfig
        config.autoTrimMargins = true
        let compositor = try XCTUnwrap(ClipFrameCompositor(firstFrame: first, scaleFactor: 1, config: config))
        let nextStyled = try XCTUnwrap(compositor.renderFrame(next))
        XCTAssertEqual(compositor.cropRect, CGRect(x: 80, y: 50, width: 440, height: 300))
        XCTAssertEqual(nextStyled.width, 440)
        XCTAssertEqual(nextStyled.height, 300)

        let smaller = try makeImage(width: 300, height: 200)
        let smallerStyled = try XCTUnwrap(compositor.renderFrame(smaller))
        XCTAssertEqual(smallerStyled.width, nextStyled.width)
        XCTAssertEqual(smallerStyled.height, nextStyled.height)
    }

    @MainActor
    func testNativeGIFEncodesMultipleLoopingFrames() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try makeImage(width: 96, height: 64)
        let second = try makeImage(width: 96, height: 64) {
            $0.setFillColor(gray: 0, alpha: 1)
            $0.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
        }
        try await ClipEncoder.encode(frames: [first, second], format: .gif, to: url)
        let data = try Data(contentsOf: url)
        XCTAssertEqual(String(decoding: data.prefix(6), as: UTF8.self), "GIF89a")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 2)
        let metadata = CGImageSourceCopyProperties(source, nil) as? [String: Any]
        let gif = metadata?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
        XCTAssertEqual(gif?[kCGImagePropertyGIFLoopCount as String] as? Int, 0)
    }

    func testEncodedGIFStaysWithinFifteenSecondLimit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try makeImage(width: 32, height: 32)
        try DeltaGIFEncoder.encode(to: url, width: 32, height: 32,
                                   frameTimes: [0, 14.90, 14.99], duration: 15) { _ in image }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let totalCentiseconds = try (0..<CGImageSourceGetCount(source)).reduce(0) { total, index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            let delay = try XCTUnwrap(gif?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
            XCTAssertGreaterThanOrEqual(delay, 0.02)
            return total + Int((delay * 100).rounded())
        }
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        XCTAssertEqual(totalCentiseconds, 1500)
    }

    func testDeltaGIFDecodesAcrossLZWDictionaryResets() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let width = 512, height = 512
        let context = try makeContext(width: width, height: height)
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt32.self)
        var random: UInt32 = 1
        for index in 0..<(width * height) {
            random = 1_664_525 &* random &+ 1_013_904_223
            data[index] = (random >> 31 == 0) ? 0xff000000 : 0xffffffff
        }
        let image = try XCTUnwrap(context.makeImage())
        try DeltaGIFEncoder.encode(to: url, width: width, height: height, frameTimes: [0], duration: 0.1) { _ in image }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        XCTAssertEqual(try pixels(in: bounds, of: decoded), try pixels(in: bounds, of: image))
    }

    func testDeltaGIFPreservesMovingCardAt18FPS() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let delta = directory.appendingPathComponent("delta.gif")
        let full = directory.appendingPathComponent("full.gif")
        let width = 600, height = 500
        let frames = try (0..<20).map { index in
            try makeImage(width: width, height: height) { context in
                context.setFillColor(red: 0.10, green: 0.17, blue: 0.27, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 22, y: 24, width: 556, height: 452))
                drawLine("ShotSnap", at: CGPoint(x: 54, y: 423), in: context)
                drawLine("A sample post with a moving clip", at: CGPoint(x: 54, y: 375), in: context)
                drawLine("3 replies     19 likes", at: CGPoint(x: 54, y: 63), in: context, fontSize: 16)
                context.setFillColor(red: 0.90, green: 0.93, blue: 0.96, alpha: 1)
                context.fill(CGRect(x: 54, y: 108, width: 492, height: 229))
                context.setFillColor(red: 0.15, green: 0.44, blue: 0.85, alpha: 1)
                context.fill(CGRect(x: 64 + 12 * index, y: 146, width: 160, height: 120))
            }
        }
        let fps = Double(ClipFormat.gif.framesPerSecond)
        XCTAssertEqual(fps, 18)
        let clock = ContinuousClock()
        let deltaStart = clock.now
        try DeltaGIFEncoder.encode(to: delta, width: width, height: height,
                                   frameTimes: frames.indices.map { Double($0) / fps },
                                   duration: Double(frames.count) / fps) { frames[$0] }
        let deltaTime = deltaStart.duration(to: clock.now)
        let fullStart = clock.now
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(full as CFURL, UTType.gif.identifier as CFString,
                                                                  frames.count, nil))
        CGImageDestinationSetProperties(writer, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)
        for (index, frame) in frames.enumerated() {
            let start = (Double(index) * 100 / fps).rounded()
            let end = (Double(index + 1) * 100 / fps).rounded()
            CGImageDestinationAddImage(writer, frame, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: (end - start) / 100]
            ] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let fullTime = fullStart.duration(to: clock.now)

        let deltaData = try Data(contentsOf: delta)
        let fullData = try Data(contentsOf: full)
        let fullSource = try XCTUnwrap(CGImageSourceCreateWithURL(full as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(fullSource), frames.count)
        print("GIF fixture: delta \(deltaData.count) bytes in \(deltaTime); ImageIO \(fullData.count) bytes in \(fullTime)")
        XCTAssertEqual(String(decoding: deltaData.prefix(6), as: UTF8.self), "GIF89a")
        XCTAssertLessThan(deltaData.count, 24_000)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(delta as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), frames.count)
        var centiseconds = 0
        for (index, original) in frames.enumerated() {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
            let info = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            let delay = try XCTUnwrap(info?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
            centiseconds += Int((delay * 100).rounded())
            let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil))
            XCTAssertEqual(decoded.width, width)
            XCTAssertEqual(decoded.height, height)
            let moved = CGRect(x: 70 + 12 * index, y: 265, width: 1, height: 1)
            let vacated = CGRect(x: 66, y: 265, width: 1, height: 1)
            for region in [moved, vacated] {
                XCTAssertEqual(try pixels(in: region, of: decoded), try pixels(in: region, of: original))
            }
            let staticText = CGRect(x: 50, y: 55, width: 200, height: 40)
            let firstDecoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(try pixels(in: staticText, of: decoded), try pixels(in: staticText, of: firstDecoded))
        }
        XCTAssertEqual(centiseconds, 111)
    }

    @MainActor
    func testClipReplacementKeepsOriginalUntilReadyAndPreservesUnrelatedClipboardWrites() {
        let pasteboard = NSPasteboard(name: .init("ShotSnapTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        var clipboard = ClipClipboard(pasteboard: pasteboard)
        let original = URL(fileURLWithPath: "/tmp/original.gif")
        let edited = URL(fileURLWithPath: "/tmp/edited.gif")

        let originalGeneration = clipboard.copy(original)
        let replacementGeneration = clipboard.beginReplacement(of: original)
        XCTAssertEqual(replacementGeneration, originalGeneration)
        XCTAssertEqual(pasteboard.string(forType: .fileURL).flatMap(URL.init(string:)), original)
        XCTAssertTrue(clipboard.copyReplacement(edited, ifUnchangedSince: replacementGeneration))
        XCTAssertEqual(pasteboard.string(forType: .fileURL).flatMap(URL.init(string:)), edited)

        let nextGeneration = clipboard.beginReplacement(of: edited)
        pasteboard.clearContents()
        pasteboard.setString("user copy during encoding", forType: .string)
        XCTAssertFalse(clipboard.copyReplacement(original, ifUnchangedSince: nextGeneration))
        XCTAssertEqual(pasteboard.string(forType: .string), "user copy during encoding")

        clipboard.copy(original)
        pasteboard.clearContents()
        pasteboard.setString("user copy before encoding", forType: .string)
        let unrelatedGeneration = clipboard.beginReplacement(of: original)
        XCTAssertFalse(clipboard.copyReplacement(edited, ifUnchangedSince: unrelatedGeneration))
        XCTAssertEqual(pasteboard.string(forType: .string), "user copy before encoding")
    }

    func testPhotoClipUsesCurrentDeliveryPreferencesAndKeepsPhotoAppearance() {
        var photo = styleConfig
        photo.theme = .ocean
        photo.padding = .compact
        photo.aspectRatio = .portrait4x5
        photo.stripPostUI = true
        photo.autoPaste = true
        photo.pasteTargetBundleID = "test.old"
        photo.pasteTargetName = "Old"
        var current = styleConfig
        current.theme = .sunset
        current.autoPaste = false
        current.pasteTargetBundleID = "test.new"
        current.pasteTargetName = "New"
        current.saveToDisk = false
        current.showPreview = false
        current.clipFormat = .mp4

        let clip = current.withAppearance(of: photo)
        XCTAssertEqual(clip.theme, .ocean)
        XCTAssertEqual(clip.padding, .compact)
        XCTAssertEqual(clip.aspectRatio, .portrait4x5)
        XCTAssertTrue(clip.stripPostUI)
        XCTAssertFalse(clip.autoPaste)
        XCTAssertEqual(clip.pasteTargetBundleID, "test.new")
        XCTAssertEqual(clip.pasteTargetName, "New")
        XCTAssertFalse(clip.saveToDisk)
        XCTAssertFalse(clip.showPreview)
        XCTAssertEqual(clip.clipFormat, .mp4)
    }

    func testClipSpoolStopsBeforeExceedingItsBudgetAndExportsStoredFrames() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let width = 64, height = 48
        let byteLimit = width * height * 4 + 8
        let directory = root.appendingPathComponent("frames")
        let spool = RawClipSpool(directory: directory, byteLimit: byteLimit)
        var value: UInt32 = 1
        let pixels = (0..<(width * height)).map { _ in
            value ^= value << 13
            value ^= value >> 17
            value ^= value << 5
            return value | 0xff000000
        }
        for (time, frame, accepted) in [(0.0, pixels, true), (0.1, pixels, true),
                                        (0.2, pixels.map { ~$0 | 0xff000000 }, false)] {
            let stored = try frame.withUnsafeBytes {
                try spool.append(bgra: XCTUnwrap($0.baseAddress), bytesPerRow: width * 4,
                                 width: width, height: height, time: time)
            }
            XCTAssertEqual(stored, accepted, "frame at \(time)")
        }
        let frames = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
        let bytes = try frames.reduce(0) { try $0 + ($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        XCTAssertLessThanOrEqual(bytes, byteLimit)
        var style = styleConfig
        style.clipFormat = .gif
        style.stripPostUI = false
        style.autoTrimMargins = false
        let session = spool.session(duration: 0.2, scaleFactor: 1, config: style, colorSpaceName: CGColorSpace.sRGB)
        let clip = try await ClipEncoder.encode(session: session, config: style, to: session.exportURL(format: .gif))
        let gif = try XCTUnwrap(CGImageSourceCreateWithURL(clip.url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(gif), 1)
        let metadata = CGImageSourceCopyPropertiesAtIndex(gif, 0, nil) as? [String: Any]
        let properties = metadata?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
        XCTAssertEqual(try XCTUnwrap(properties?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double),
                       0.2, accuracy: 0.001)
    }

    func testClipSessionSpoolRoundTripAndThemeAndFormatReexport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let spoolDirectory = directory.appendingPathComponent("frames")
        let spool = RawClipSpool(directory: spoolDirectory)
        let width = 128, height = 96, stride = width * 4 + 16
        var bgra = Data(repeating: 0, count: stride * height)
        for (index, time) in [0.0, 0.08, 0.16].enumerated() {
            if index == 2 { bgra[2] = 255 }
            XCTAssertTrue(try bgra.withUnsafeBytes {
                try spool.append(bgra: XCTUnwrap($0.baseAddress), bytesPerRow: stride,
                                 width: width, height: height, time: time)
            })
        }
        var style = styleConfig
        style.padding = .compact
        style.clipFormat = .gif
        style.theme = .ocean
        style.autoTrimMargins = false
        style.stripPostUI = false
        let session = spool.session(duration: 0.3, scaleFactor: 1, config: style, colorSpaceName: CGColorSpace.sRGB)
        XCTAssertEqual(session.frameTimes, [0, 0.16])
        let payload = try Data(contentsOf: spoolDirectory.appendingPathComponent("1.bgra"))
        XCTAssertLessThan(payload.count, width * height * 4)
        let changed = try session.frame(at: 1)
        XCTAssertEqual(Array(try pixels(in: CGRect(x: 0, y: 0, width: 1, height: 1), of: changed)), [255, 0, 0, 255])

        let gif = try await ClipEncoder.encode(session: session, config: style, to: session.exportURL(format: .gif))
        XCTAssertEqual(gif.format, .gif)
        XCTAssertGreaterThan(gif.fileSizeBytes, 0)
        style.theme = .sunset
        let themed = try await ClipEncoder.encode(session: session, config: style, to: session.exportURL(format: .gif))
        XCTAssertNotEqual(gif.pngData, themed.pngData)
        style.clipFormat = .mp4
        let video = try await ClipEncoder.encode(session: session, config: style, to: session.exportURL(format: .mp4))
        let asset = AVURLAsset(url: video.url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(video.fileSizeBytes, Int64(try Data(contentsOf: video.url).count))
    }

    @MainActor
    func testClipTrimKeepsTheFrameAlreadyVisibleAtStartAndExcludesTheEnd() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let spool = RawClipSpool(directory: directory.appendingPathComponent("frames"))
        let width = 64, height = 48
        let colors: [UInt32] = [0xffff0000, 0xff00ff00, 0xff0000ff, 0xff000000]
        let times = [0.0, 0.2, 0.4, 0.6]
        for (color, time) in zip(colors, times) {
            XCTAssertTrue(try Array(repeating: color, count: width * height).withUnsafeBytes {
                try spool.append(bgra: XCTUnwrap($0.baseAddress), bytesPerRow: width * 4,
                                 width: width, height: height, time: time)
            })
        }
        var style = styleConfig
        style.stripPostUI = false
        style.autoTrimMargins = false
        style.clipFormat = .mp4
        let session = spool.session(duration: 0.8, scaleFactor: 1, config: style, colorSpaceName: CGColorSpace.sRGB)
        style.clipFormat = .gif
        let gif = try await ClipEncoder.encode(session: session, config: style, to: session.exportURL(format: .gif),
                                               trim: 0.25...0.6)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(gif.url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 2)
        var delay = 0.0
        let center = CGRect(x: gif.pixelWidth / 2, y: gif.pixelHeight / 2, width: 1, height: 1)
        for (index, expected) in [[0, 255, 0, 255], [0, 0, 255, 255]].enumerated() {
            let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil))
            XCTAssertEqual(try pixels(in: center, of: frame).map(Int.init), expected)
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
            let info = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            delay += try XCTUnwrap(info?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
        }
        XCTAssertEqual(delay, 0.35, accuracy: 0.001)
        style.clipFormat = .mp4
        let video = try await ClipEncoder.encode(session: session, config: style, to: session.exportURL(format: .mp4),
                                                 trim: 0.26...0.38)
        let duration = try await AVURLAsset(url: video.url).load(.duration)
        XCTAssertEqual(duration.seconds, 0.12, accuracy: 0.03)
    }

    func testNativeMP4EncodesPlayableH264Video() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try makeImage(width: 128, height: 96)
        try await ClipEncoder.encode(frames: Array(repeating: image, count: 6), format: .mp4, to: url)
        let data = try Data(contentsOf: url)
        XCTAssertGreaterThan(data.count, 0)
        XCTAssertEqual(String(decoding: data.dropFirst(4).prefix(4), as: UTF8.self), "ftyp")
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 128, height: 96))
        let descriptions = try await track.load(.formatDescriptions)
        XCTAssertEqual(descriptions.first.map(CMFormatDescriptionGetMediaSubType), kCMVideoCodecType_H264)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 0.25, accuracy: 0.05)
    }

    @MainActor
    func testMP4WriterHoldsStaticFrameUntilStop() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try makeImage(width: 128, height: 96)
        let writer = try MP4ClipWriter(url: url, width: 128, height: 96, fps: 24)
        XCTAssertTrue(try writer.append(image, at: .zero))
        try await writer.finish(at: CMTime(seconds: 2, preferredTimescale: 600))
        let duration = try await AVURLAsset(url: url).load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.05)
    }

    func testPostCleanerDoesNotCropProse() throws {
        let image = try makeImage(width: 640, height: 320) { context in
            let prose = "How to show a post in SwiftUI views"
            drawLine(prose, at: CGPoint(x: 24, y: 270), in: context)
            drawLine(prose, at: CGPoint(x: 24, y: 20), in: context)
        }
        let cleaned = PostCleaner.cleanPost(from: image, scaleFactor: 1)
        XCTAssertEqual(cleaned.width, image.width)
        XCTAssertEqual(cleaned.height, image.height)
    }

    func testPostCleanerDoesNotCropTabularData() throws {
        let image = try makeImage(width: 640, height: 320) { context in
            // Space the cells so OCR can return them as separate observations on one baseline.
            drawLine("Latency", at: CGPoint(x: 24, y: 20), in: context)
            drawLine("12.4", at: CGPoint(x: 224, y: 20), in: context)
            drawLine("18.2", at: CGPoint(x: 424, y: 20), in: context)
        }
        let cleaned = PostCleaner.cleanPost(from: image, scaleFactor: 1)
        XCTAssertEqual(cleaned.width, image.width)
        XCTAssertEqual(cleaned.height, image.height)
    }

    func testWarmupCoalescesAndNotifiesConcurrentAndLateCallers() {
        let warmup = VisionWarmup()
        let owners = OSAllocatedUnfairLock(initialState: 0)
        let calls = OSAllocatedUnfairLock(initialState: 0)
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            let start = warmup.begin { success in
                XCTAssertTrue(success && warmup.isReady)
                calls.withLock { $0 += 1 }
            }
            if start { owners.withLock { $0 += 1 } }
        }
        XCTAssertEqual(owners.withLock { $0 }, 1)
        XCTAssertEqual(calls.withLock { $0 }, 0)
        warmup.finish(success: true)
        XCTAssertFalse(warmup.begin { _ in calls.withLock { $0 += 1 } })
        XCTAssertEqual(calls.withLock { $0 }, 9)
    }

    func testFailureIsNotReadyAndNextCaptureCanRetryAfterCooldown() {
        let warmup = VisionWarmup()
        let now = ContinuousClock.now
        XCTAssertTrue(warmup.begin({ XCTAssertFalse($0) }, now: now))
        warmup.finish(success: false, now: now)
        XCTAssertFalse(warmup.isReady)
        XCTAssertFalse(warmup.begin({ XCTAssertFalse($0) }, now: now))
        XCTAssertTrue(warmup.begin(nil, now: now.advanced(by: .seconds(6))))
        warmup.finish(success: true)
        XCTAssertTrue(warmup.isReady)
    }

    func testCleanupOnlyReplacesItsOwnClipboardAndNeverAutoPastesRaw() {
        let clipboard = CaptureClipboard(generation: 3, changeCount: 17)
        XCTAssertTrue(clipboard.owns(3, currentCount: 17))
        XCTAssertFalse(clipboard.owns(2, currentCount: 17))
        XCTAssertFalse(clipboard.owns(3, currentCount: 18))
        XCTAssertFalse(CaptureClipboard.allowsAutoPaste(enabled: true, cleanupPending: true))
        XCTAssertTrue(CaptureClipboard.allowsAutoPaste(enabled: true, cleanupPending: false))
        XCTAssertFalse(CaptureClipboard.allowsAutoPaste(enabled: false, cleanupPending: false))
    }

    @MainActor
    func testEditorDragsApplyEachToolWithoutMovingPanel() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        let app = NSApplication.shared
        let image = try makeImage(width: 480, height: 320) { context in
            context.setFillColor(gray: 0, alpha: 1)
            for x in stride(from: 0, to: 480, by: 2) {
                context.fill(CGRect(x: x, y: 0, width: 1, height: 320))
            }
        }
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap { descendants($0) }
        }
        for tool in AnnotationTool.allCases {
            let symbol = tool.symbol
            let editor = QuickEditorController()
            var output: CGImage?
            editor.open(image: image, onDone: { output = $0 }, onCancel: {})
            let panel = try XCTUnwrap(app.windows.first { $0.delegate === editor })
            defer { if panel.isVisible { panel.close() } }
            let root = try XCTUnwrap(panel.contentView)
            root.layoutSubtreeIfNeeded()
            let toolbar = try XCTUnwrap(panel.toolbar)
            let chrome = try XCTUnwrap(root.superview)
            chrome.layoutSubtreeIfNeeded()
            func item(_ id: NSToolbarItem.Identifier) throws -> NSToolbarItem {
                try XCTUnwrap(toolbar.visibleItems?.first { $0.itemIdentifier == id })
            }
            func press(_ item: NSToolbarItem) throws {
                XCTAssertTrue(item.isEnabled)
                XCTAssertTrue(app.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            }
            let tools = try XCTUnwrap(try item(.markupTools) as? NSToolbarItemGroup)
            let palette = try XCTUnwrap(try item(.markupColors).view)
            let colors = try XCTUnwrap(palette.subviews.compactMap { $0 as? NSSegmentedControl }.first)
            XCTAssertEqual(tools.subitems.count, 4)
            XCTAssertEqual(colors.segmentCount, 4)
            let well = try XCTUnwrap(palette.subviews.compactMap { $0 as? NSColorWell }.first)
            XCTAssertFalse(well.mouseDownCanMoveWindow)
            XCTAssertFalse(well.supportsAlpha)
            XCTAssertEqual(colors.selectedSegment, 0)
            XCTAssertEqual(well.colorWellStyle, .minimal)
            for i in 0..<colors.segmentCount {
                XCTAssertNotNil(colors.image(forSegment: i))
                XCTAssertNotNil(colors.toolTip(forSegment: i))
            }
            XCTAssertEqual(try XCTUnwrap(well.color.usingColorSpace(.sRGB)).redComponent,
                           AnnotationColor.red.r, accuracy: 0.001)
            for subitem in tools.subitems {
                XCTAssertNotNil(subitem.image)
                XCTAssertNotNil(subitem.toolTip)
            }
            XCTAssertTrue(panel.isMovableByWindowBackground)
            let controls = descendants(chrome).compactMap { $0 as? NSControl }.filter {
                !$0.isHiddenOrHasHiddenAncestor && !$0.bounds.isEmpty && !$0.isDescendant(of: root)
            }
            XCTAssertGreaterThanOrEqual(controls.count, 6)
            for control in controls where control is NSButton || control is NSSegmentedControl {
                XCTAssertFalse(control.mouseDownCanMoveWindow)
            }
            colors.selectedSegment = 1
            XCTAssertTrue(colors.sendAction(colors.action, to: colors.target))
            XCTAssertEqual(colors.selectedSegment, 1)
            let amber = well.color
            XCTAssertEqual(tools.selectedIndex, AnnotationTool.arrow.rawValue)
            tools.selectedIndex = tool.rawValue
            try press(tools)
            if tool.usesColor {
                well.color = NSColor(srgbRed: 0.5, green: 0.25, blue: 0.95, alpha: 1)
                XCTAssertTrue(well.sendAction(well.action, to: well.target))
                XCTAssertEqual(colors.selectedSegment, -1)
                XCTAssertEqual(tools.selectedIndex, tool.rawValue)
                well.color = amber
                XCTAssertTrue(well.sendAction(well.action, to: well.target))
                XCTAssertEqual(colors.selectedSegment, 1)
                well.color = NSColor(srgbRed: 0.5, green: 0.25, blue: 0.95, alpha: 1)
                XCTAssertTrue(well.sendAction(well.action, to: well.target))
            }
            let frame = panel.frame
            let start = CGPoint(x: root.bounds.midX - 36, y: root.bounds.midY - 48)
            let end = CGPoint(x: root.bounds.midX + 36, y: root.bounds.midY + 12)
            let canvas = try XCTUnwrap(root.hitTest(start))
            XCTAssertFalse(canvas.mouseDownCanMoveWindow, symbol)
            // Route events through the panel so AppKit chooses the gesture recipient.
            for (type, point) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                panel.sendEvent(event)
                XCTAssertEqual(panel.frame, frame, symbol)
            }
            try press(item(.markupUndo))
            try press(item(.markupRedo))
            try press(item(.markupDone))
            let result = try XCTUnwrap(output)
            if symbol == "crop" {
                XCTAssertLessThan(result.width, image.width)
                XCTAssertLessThan(result.height, image.height)
            } else {
                let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                let data = try pixels(in: bounds, of: result)
                XCTAssertNotEqual(data, try pixels(in: bounds, of: image), symbol)
                if tool.usesColor {
                    let hasExpectedColor = stride(from: 0, to: data.count, by: 4).contains { i in
                        let r = Int(data[i])
                        let g = Int(data[i + 1])
                        let b = Int(data[i + 2])
                        return abs(r - 128) <= 1 && abs(g - 64) <= 1 && abs(b - 242) <= 1
                    }
                    XCTAssertTrue(hasExpectedColor, symbol)
                }
            }
        }
    }

    func testAnnotationsModifyTheirRegionsWithoutResizing() throws {
        let image = try makeImage(width: 128, height: 96) { context in
            context.setFillColor(gray: 0, alpha: 1)
            for x in stride(from: 8, to: 48, by: 2) {
                context.fill(CGRect(x: x, y: 56, width: 1, height: 32))
            }
        }
        let result = AnnotationRenderer.apply(annotations: [
            .pixelate(rect: CGRect(x: 8, y: 56, width: 40, height: 32)),
            .arrow(from: CGPoint(x: 66, y: 72), to: CGPoint(x: 110, y: 72), color: .red),
            .rect(rect: CGRect(x: 66, y: 14, width: 42, height: 30), color: .cyan)
        ], to: image)
        XCTAssertEqual(result.width, image.width)
        XCTAssertEqual(result.height, image.height)

        // CGImage crop regions use a top-left origin, unlike annotation coordinates.
        let regions = [
            CGRect(x: 8, y: 8, width: 40, height: 32),
            CGRect(x: 66, y: 14, width: 44, height: 20),
            CGRect(x: 62, y: 48, width: 50, height: 38)
        ]
        for region in regions {
            XCTAssertNotEqual(try pixels(in: region, of: result), try pixels(in: region, of: image), "\(region)")
        }
        let untouched = CGRect(x: 8, y: 66, width: 40, height: 20)
        XCTAssertEqual(try pixels(in: untouched, of: result), try pixels(in: untouched, of: image))
    }

    func testSaveAddsCollisionSuffixAndAtomicallyOverwritesSelectedPath() throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directory) }

        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let original = Data([1, 2, 3])
        let collision = Data([4, 5, 6])
        let replacement = Data([7, 8])
        let first = try XCTUnwrap(ScreenshotSaver.save(pngData: original, directory: directory, date: date))
        let second = try XCTUnwrap(ScreenshotSaver.save(pngData: collision, directory: directory, date: date))
        XCTAssertEqual(first.pathExtension, "png")
        XCTAssertEqual(second.lastPathComponent, first.deletingPathExtension().lastPathComponent + " 2.png")
        XCTAssertEqual(try Data(contentsOf: first), original)
        XCTAssertEqual(try Data(contentsOf: second), collision)

        // A replacement must leave other links to the original file untouched.
        let originalLink = directory.appendingPathComponent("original-link")
        try fileManager.linkItem(at: first, to: originalLink)
        let overwritten = try XCTUnwrap(ScreenshotSaver.save(pngData: replacement, overwriting: first))
        XCTAssertEqual(overwritten, first)
        XCTAssertEqual(try Data(contentsOf: first), replacement)
        XCTAssertEqual(try Data(contentsOf: originalLink), original)
        XCTAssertEqual(try Data(contentsOf: second), collision)
    }

    func testOCRFromEncodedStyledImageExcludesCroppedOutSecrets() throws {
        let image = try makeImage(width: 1000, height: 400) { context in
            // Vertical divider separates the main post from a right sidebar with secrets.
            context.setFillColor(gray: 0.78, alpha: 1)
            context.fill(CGRect(x: 600, y: 0, width: 1, height: 400))
            drawLine("Visible update 4821", at: CGPoint(x: 40, y: 180), in: context, fontSize: 36)
            drawLine("SECRET 849201", at: CGPoint(x: 640, y: 180), in: context, fontSize: 36)
        }

        let rawText = TextOCR.extractText(from: image).uppercased()
        XCTAssertTrue(rawText.contains("849201"), "Raw OCR should see the sidebar secret, got: \(rawText)")

        var config = styleConfig
        config.stripPostUI = true
        let styled = try XCTUnwrap(ImageStyler.styleAndEncode(image: image, scaleFactor: 1, config: config))
        let encodedText = TextOCR.extractText(fromEncodedData: styled.data).uppercased()
        XCTAssertTrue(
            encodedText.contains("4821") || encodedText.contains("VISIBLE"),
            "Cleaned/styled OCR should preserve visible text, got: \(encodedText)"
        )
        XCTAssertFalse(encodedText.contains("849201"), "Cleaned/styled OCR leaked sidebar secret: \(encodedText)")
        XCTAssertFalse(encodedText.contains("SECRET"), "Cleaned/styled OCR leaked sidebar label: \(encodedText)")
    }

    func testPixelationMakesSecretsUnreadableByOCR() throws {
        let secrets = ["849201", "938472"]
        let labels = ["OTP", "SECRET", "PASS"]
        let sizes: [(fontSize: CGFloat, width: Int, height: Int)] = [
            (26, 560, 160),
            (52, 900, 280)
        ]

        for (fontSize, width, height) in sizes {
            let image = try makeImage(width: width, height: height) { context in
                drawLine(
                    "OTP 849201",
                    at: CGPoint(x: 24, y: CGFloat(height) - fontSize - 24),
                    in: context,
                    fontSize: fontSize
                )
                drawLine(
                    "SECRET 849201",
                    at: CGPoint(x: 24, y: CGFloat(height) / 2 - fontSize / 2),
                    in: context,
                    fontSize: fontSize
                )
                drawLine("PASS 938472", at: CGPoint(x: 24, y: 24), in: context, fontSize: fontSize)
            }

            let rawText = TextOCR.extractText(from: image).uppercased()
            XCTAssertTrue(
                secrets.contains(where: { rawText.contains($0) }),
                "Raw OCR should read a secret at \(fontSize)pt, got: \(rawText)"
            )

            let fullBounds = CGRect(x: 0, y: 0, width: width, height: height)
            let tightBounds = CGRect(
                x: 12,
                y: 12,
                width: min(CGFloat(width) - 24, fontSize * 10),
                height: CGFloat(height) - 24
            )
            for rect in [fullBounds, tightBounds] {
                for blockSize in [nil, 1, 6, 28] as [Int?] {
                    let pixelated = AnnotationRenderer.apply(
                        annotations: [.pixelate(rect: rect, blockSize: blockSize)],
                        to: image
                    )
                    let text = TextOCR.extractText(from: pixelated).uppercased()
                    for secret in secrets {
                        XCTAssertFalse(
                            text.contains(secret),
                            "OCR recovered \(secret) at \(fontSize)pt blockSize \(String(describing: blockSize)): \(text)"
                        )
                    }
                    for label in labels {
                        XCTAssertFalse(
                            text.contains(label),
                            "OCR recovered \(label) at \(fontSize)pt blockSize \(String(describing: blockSize)): \(text)"
                        )
                    }
                }
            }
        }
    }

    func testPixelationRedactsSecretsAtDefaultAndMinimumBlocksIncluding57pxSelection() throws {
        let secrets = ["849201", "938472"]
        let labels = ["OTP", "SECRET", "PASS"]
        let sizes: [(fontSize: CGFloat, width: Int, height: Int)] = [
            (26, 560, 180),
            (52, 900, 320),
            (72, 1200, 420)
        ]
        let blockSizes: [Int?] = [nil, AnnotationRenderer.minPixelBlockSize]

        func assertNoSecretText(_ pixelated: CGImage, context: String) {
            let text = TextOCR.extractText(from: pixelated).uppercased()
            XCTAssertNil(text.rangeOfCharacter(from: .decimalDigits), "OCR recovered digits \(context): \(text)")
            for secret in secrets {
                XCTAssertFalse(text.contains(secret), "OCR recovered \(secret) \(context): \(text)")
            }
            for label in labels {
                XCTAssertFalse(text.contains(label), "OCR recovered \(label) \(context): \(text)")
            }
        }

        for (fontSize, width, height) in sizes {
            let image = try makeImage(width: width, height: height) { context in
                drawLine(
                    "OTP 849201",
                    at: CGPoint(x: 20, y: CGFloat(height) - fontSize - 20),
                    in: context,
                    fontSize: fontSize
                )
                drawLine(
                    "SECRET 849201",
                    at: CGPoint(x: 20, y: CGFloat(height) / 2 - fontSize / 2),
                    in: context,
                    fontSize: fontSize
                )
                drawLine("PASS 938472", at: CGPoint(x: 20, y: 20), in: context, fontSize: fontSize)
            }

            let rawText = TextOCR.extractText(from: image).uppercased()
            XCTAssertTrue(
                secrets.contains(where: { rawText.contains($0) }),
                "Raw OCR should read a secret at \(fontSize)pt, got: \(rawText)"
            )

            let fullBounds = CGRect(x: 0, y: 0, width: width, height: height)
            for blockSize in blockSizes {
                let pixelated = AnnotationRenderer.apply(
                    annotations: [.pixelate(rect: fullBounds, blockSize: blockSize)],
                    to: image
                )
                assertNoSecretText(
                    pixelated,
                    context: "at \(fontSize)pt blockSize \(String(describing: blockSize)) full selection"
                )
            }

            // A 57px-tall selection previously produced undersized 25px tiles at blockSize 32.
            let lineWidth = max(width, 1000)
            let singleLine = try makeImage(width: lineWidth, height: 80) { context in
                drawLine("SECRET 849201", at: CGPoint(x: 20, y: 10), in: context, fontSize: fontSize)
            }
            let rawSingle = TextOCR.extractText(from: singleLine).uppercased()
            XCTAssertTrue(
                rawSingle.contains("849201"),
                "Raw OCR should read the single-line secret at \(fontSize)pt, got: \(rawSingle)"
            )
            let selection57 = CGRect(x: 0, y: 8, width: CGFloat(lineWidth), height: 57)
            for blockSize in blockSizes {
                let pixelated = AnnotationRenderer.apply(
                    annotations: [.pixelate(rect: selection57, blockSize: blockSize)],
                    to: singleLine
                )
                assertNoSecretText(
                    pixelated,
                    context: "at \(fontSize)pt blockSize \(String(describing: blockSize)) 57px-tall selection"
                )
            }
        }
    }

    @MainActor
    func testTemporaryPreviewFileStorePermissionsNamingAndCleanup() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(
            "shotsnap-tests-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: root) }

        let recorder = PreviewStoreRecorder()
        let store = TemporaryPreviewFileStore(rootDirectory: root) { url, completion in
            recorder.openedURLs.append(url)
            recorder.completions[url] = completion
        }

        let firstData = Data([1, 2, 3])
        let first = try XCTUnwrap(store.openPreview(data: firstData, fileExtension: "png"))
        let secondData = Data([4, 5])
        let second = try XCTUnwrap(store.openPreview(data: secondData, fileExtension: "jpg"))

        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(first.deletingLastPathComponent(), second.deletingLastPathComponent())
        XCTAssertTrue(first.lastPathComponent.hasPrefix("ShotSnap-Preview-"))
        XCTAssertTrue(first.lastPathComponent.hasSuffix(".png"))
        XCTAssertTrue(second.lastPathComponent.hasSuffix(".jpg"))
        XCTAssertEqual(recorder.openedURLs, [first, second])
        XCTAssertEqual(try Data(contentsOf: first), firstData)
        XCTAssertEqual(try Data(contentsOf: second), secondData)

        let dirAttributes = try fileManager.attributesOfItem(atPath: first.deletingLastPathComponent().path)
        let dirPermissions = (dirAttributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(dirPermissions & 0o777, 0o700)
        let fileAttributes = try fileManager.attributesOfItem(atPath: first.path)
        let filePermissions = (fileAttributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(filePermissions & 0o777, 0o600)

        let completeFirst = try XCTUnwrap(recorder.completions[first])
        let completeSecond = try XCTUnwrap(recorder.completions[second])
        completeFirst(4242, false)
        completeSecond(4242, false)

        store.handleApplicationTerminated(pid: 9999)
        XCTAssertTrue(fileManager.fileExists(atPath: first.path))
        XCTAssertTrue(fileManager.fileExists(atPath: second.path))

        store.handleApplicationTerminated(pid: 4242)
        XCTAssertFalse(fileManager.fileExists(atPath: first.path))
        XCTAssertFalse(fileManager.fileExists(atPath: second.path))
        XCTAssertFalse(fileManager.fileExists(atPath: first.deletingLastPathComponent().path))
        XCTAssertFalse(fileManager.fileExists(atPath: second.deletingLastPathComponent().path))

        // An open failure deletes the temp file and its private directory immediately.
        let failing = try XCTUnwrap(store.openPreview(data: Data([9]), fileExtension: "png"))
        let failingDir = failing.deletingLastPathComponent()
        let completeFailing = try XCTUnwrap(recorder.completions[failing])
        completeFailing(7777, true)
        XCTAssertFalse(fileManager.fileExists(atPath: failing.path))
        XCTAssertFalse(fileManager.fileExists(atPath: failingDir.path))

        // cleanupAll removes every tracked temp file and private directory.
        let third = try XCTUnwrap(store.openPreview(data: Data([8]), fileExtension: "png"))
        let fourth = try XCTUnwrap(store.openPreview(data: Data([7]), fileExtension: "png"))
        let completeThird = try XCTUnwrap(recorder.completions[third])
        completeThird(5555, false)
        store.cleanupAll()
        XCTAssertFalse(fileManager.fileExists(atPath: third.path))
        XCTAssertFalse(fileManager.fileExists(atPath: fourth.path))
        XCTAssertFalse(fileManager.fileExists(atPath: third.deletingLastPathComponent().path))
        XCTAssertFalse(fileManager.fileExists(atPath: fourth.deletingLastPathComponent().path))
    }

    @MainActor
    func testTemporaryPreviewFileStoreDoesNotOpenWhenWriteFails() throws {
        let fileManager = FileManager.default
        let missingRoot = fileManager.temporaryDirectory.appendingPathComponent(
            "shotsnap-missing-\(UUID().uuidString)",
            isDirectory: true
        )
        let recorder = PreviewStoreRecorder()
        let store = TemporaryPreviewFileStore(rootDirectory: missingRoot) { url, completion in
            recorder.openedURLs.append(url)
            recorder.completions[url] = completion
        }
        XCTAssertNil(store.openPreview(data: Data([1]), fileExtension: "png"))
        XCTAssertTrue(recorder.openedURLs.isEmpty)

        let fileRoot = fileManager.temporaryDirectory.appendingPathComponent(
            "shotsnap-file-\(UUID().uuidString)"
        )
        try Data([0]).write(to: fileRoot)
        defer { try? fileManager.removeItem(at: fileRoot) }
        let fileRootStore = TemporaryPreviewFileStore(rootDirectory: fileRoot) { url, completion in
            recorder.openedURLs.append(url)
            recorder.completions[url] = completion
        }
        XCTAssertNil(fileRootStore.openPreview(data: Data([1]), fileExtension: "png"))
        XCTAssertTrue(recorder.openedURLs.isEmpty)
    }

    func testSaveChangingFormatRemovesOldFile() throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directory) }

        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let pngURL = try XCTUnwrap(ScreenshotSaver.save(pngData: Data([1, 2]), directory: directory, date: date))
        XCTAssertEqual(pngURL.pathExtension, "png")

        let jpgURL = try XCTUnwrap(ScreenshotSaver.save(
            pngData: Data([3, 4]),
            overwriting: pngURL,
            fileExtension: "jpg",
            directory: directory,
            date: date
        ))
        XCTAssertEqual(jpgURL.pathExtension, "jpg")
        XCTAssertEqual(
            jpgURL.deletingPathExtension().lastPathComponent,
            pngURL.deletingPathExtension().lastPathComponent
        )
        XCTAssertFalse(fileManager.fileExists(atPath: pngURL.path))
        XCTAssertEqual(try Data(contentsOf: jpgURL), Data([3, 4]))

        let backURL = try XCTUnwrap(ScreenshotSaver.save(
            pngData: Data([5]),
            overwriting: jpgURL,
            fileExtension: "png"
        ))
        XCTAssertEqual(backURL.pathExtension, "png")
        XCTAssertFalse(fileManager.fileExists(atPath: jpgURL.path))
        XCTAssertEqual(try Data(contentsOf: backURL), Data([5]))
    }

    @MainActor
    func testConfigStoreReplaceRecentFilePath() throws {
        let suiteName = "shotsnap.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ConfigStore(defaults: defaults)

        store.addRecentFilePath("/tmp/a.png")
        store.addRecentFilePath("/tmp/b.png")
        store.replaceRecentFilePath("/tmp/a.png", with: "/tmp/a.jpg")
        XCTAssertEqual(store.recentFilePaths, ["/tmp/a.jpg", "/tmp/b.png"])

        // Replacing with an existing path dedupes and moves it to the front.
        store.replaceRecentFilePath("/tmp/missing.png", with: "/tmp/b.png")
        XCTAssertEqual(store.recentFilePaths, ["/tmp/b.png", "/tmp/a.jpg"])

        // Enforces recentFileLimit (10).
        for index in 0..<12 {
            store.addRecentFilePath("/tmp/file-\(index).png")
        }
        XCTAssertEqual(store.recentFilePaths.count, 10)
        store.replaceRecentFilePath("/tmp/file-11.png", with: "/tmp/replaced.png")
        XCTAssertEqual(store.recentFilePaths.count, 10)
        XCTAssertEqual(store.recentFilePaths.first, "/tmp/replaced.png")
        XCTAssertFalse(store.recentFilePaths.contains("/tmp/file-11.png"))
    }

    @MainActor
    func testURLHandlerIgnoresUnknownHostsAndInvalidCleanValues() throws {
        let suiteName = "shotsnap.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ConfigStore(defaults: defaults)
        store.theme = .ocean
        store.aspectRatio = .auto
        store.stripPostUI = true
        store.autoTrimMargins = true

        let invalidHost = try XCTUnwrap(URL(string: "shotsnap://totally-invalid-host?clean=0&theme=light&ratio=4:5"))
        XCTAssertFalse(ShotSnapURLHandler.handle(url: invalidHost, config: store))
        XCTAssertEqual(store.theme, .ocean)
        XCTAssertEqual(store.aspectRatio, .auto)
        XCTAssertTrue(store.stripPostUI)
        XCTAssertTrue(store.autoTrimMargins)

        let invalidClean = try XCTUnwrap(URL(string: "shotsnap://capture?clean=maybe"))
        XCTAssertTrue(ShotSnapURLHandler.handle(url: invalidClean, config: store))
        XCTAssertTrue(store.stripPostUI)
        XCTAssertTrue(store.autoTrimMargins)
        XCTAssertEqual(store.theme, .ocean)
        XCTAssertEqual(store.aspectRatio, .auto)

        let wrongScheme = try XCTUnwrap(URL(string: "https://capture?clean=0"))
        XCTAssertFalse(ShotSnapURLHandler.handle(url: wrongScheme, config: store))
        XCTAssertTrue(store.stripPostUI)

        let invalidUTF8Host = try XCTUnwrap(URL(string: "shotsnap://%FF?clean=0&theme=light"))
        XCTAssertFalse(ShotSnapURLHandler.handle(url: invalidUTF8Host, config: store))
        XCTAssertEqual(store.theme, .ocean)
        XCTAssertEqual(store.aspectRatio, .auto)
        XCTAssertTrue(store.stripPostUI)
        XCTAssertTrue(store.autoTrimMargins)

        if let malformedHost = URL(string: "shotsnap://%ZZ?clean=0&theme=light")
            ?? NSURL(string: "shotsnap://%ZZ?clean=0&theme=light").map({ $0 as URL }) {
            XCTAssertFalse(ShotSnapURLHandler.handle(url: malformedHost, config: store))
            XCTAssertEqual(store.theme, .ocean)
            XCTAssertEqual(store.aspectRatio, .auto)
            XCTAssertTrue(store.stripPostUI)
            XCTAssertTrue(store.autoTrimMargins)
        }

        let invalidPath = try XCTUnwrap(URL(string: "shotsnap:///invalid?clean=0"))
        XCTAssertFalse(ShotSnapURLHandler.handle(url: invalidPath, config: store))
        XCTAssertEqual(store.theme, .ocean)
        XCTAssertEqual(store.aspectRatio, .auto)
        XCTAssertTrue(store.stripPostUI)
        XCTAssertTrue(store.autoTrimMargins)

        let validCapture = try XCTUnwrap(URL(string: "shotsnap://capture?theme=light&ratio=4:5&clean=0"))
        XCTAssertTrue(ShotSnapURLHandler.handle(url: validCapture, config: store))
        XCTAssertEqual(store.theme, .light)
        XCTAssertEqual(store.aspectRatio, .portrait4x5)
        XCTAssertFalse(store.stripPostUI)
        XCTAssertFalse(store.autoTrimMargins)

        let validRoot = try XCTUnwrap(URL(string: "shotsnap://?clean=yes&theme=graphite&ratio=16:9"))
        XCTAssertTrue(ShotSnapURLHandler.handle(url: validRoot, config: store))
        XCTAssertEqual(store.theme, .graphite)
        XCTAssertEqual(store.aspectRatio, .landscape16x9)
        XCTAssertTrue(store.stripPostUI)
        XCTAssertTrue(store.autoTrimMargins)
    }

    func testAlignmentRedistributesSpaceWithoutChangingCanvas() throws {
        let image = try makeImage(width: 60, height: 40)
        var config = styleConfig
        config.theme = .clean
        config.padding = .compact
        config.shadowPercent = 0
        for ratio in [AspectRatioPreset.auto, .square] {
            config.aspectRatio = ratio
            for alignment in ShotAlignment.allCases {
                config.alignment = alignment
                let output = try XCTUnwrap(ImageStyler.render(image: image, scaleFactor: 1, config: config))
                XCTAssertEqual(output.width, 108)
                XCTAssertEqual(output.height, ratio == .auto ? 88 : 108)
                let x = alignment.rawValue % 3 * 24
                let y = alignment.rawValue / 3 * (ratio == .auto ? 24 : 34)
                let sample = CGRect(x: x + 3, y: y + 3, width: 1, height: 1)
                XCTAssertEqual(try pixels(in: sample, of: output)[3], 255)
                if x > 0 { XCTAssertEqual(try pixels(in: sample.offsetBy(dx: -5, dy: 0), of: output)[3], 0) }
                if y > 0 { XCTAssertEqual(try pixels(in: sample.offsetBy(dx: 0, dy: -5), of: output)[3], 0) }
            }
        }
    }

    func testShadowAndRoundingDoNotEnlargeOrRoundBackground() throws {
        let image = try makeImage(width: 100, height: 80)
        var config = styleConfig
        config.theme = .custom
        config.customColor = RGB(0x123456)
        config.cornerRadius = 12
        let corner = CGRect(x: 0, y: 0, width: 1, height: 1)
        for strength in [0, 100] {
            config.shadowPercent = strength
            let output = try XCTUnwrap(ImageStyler.render(image: image, scaleFactor: 2, config: config))
            XCTAssertEqual(output.width, 100)
            XCTAssertEqual(output.height, 80)
            XCTAssertEqual(try pixels(in: corner, of: output), Data([0x12, 0x34, 0x56, 255]))
        }
        config.theme = .clean
        config.padding = .compact
        let shadow = try XCTUnwrap(ImageStyler.render(image: image, scaleFactor: 1, config: config))
        config.shadowPercent = 0
        let clear = try XCTUnwrap(ImageStyler.render(image: image, scaleFactor: 1, config: config))
        let edge = corner.offsetBy(dx: 72, dy: 110)
        XCTAssertGreaterThan(try pixels(in: edge, of: shadow)[3], 0)
        XCTAssertEqual(try pixels(in: edge, of: clear)[3], 0)
    }

    @MainActor
    func testDraftDoesNotChangeSettingsOrFollowingCaptures() throws {
        let suite = "ShotSnapTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ConfigStore(defaults: defaults)
        var initial = store.snapshot()
        initial.theme = .clean
        initial.alignment = .topRight
        initial.shadowPercent = 0
        initial.customColor = RGB(0xAF1234)
        store.applyAppearance(initial)
        let raw = CapturedShot(image: try makeImage(width: 96, height: 80), scaleFactor: 1, displayID: nil)
        var accepted: StyleConfig?
        let request = AppearanceRequest(style: store.snapshot(), source: .shot(raw)) { accepted = $0 }
        let editor = AppearanceModel(style: request.style, source: request.source)
        editor.style.theme = .ocean
        editor.style.alignment = .bottom
        editor.style.shadowPercent = 75
        XCTAssertNil(accepted)
        request.apply(editor.resolved)
        XCTAssertEqual(accepted?.theme, .ocean)
        let next = ConfigStore(defaults: defaults).snapshot(forElement: true)
        XCTAssertEqual(next.theme, .clean)
        XCTAssertEqual(next.alignment, .topRight)
        XCTAssertEqual(next.shadowPercent, 0)
        XCTAssertEqual(next.customColor, RGB(0xAF1234))
        XCTAssertFalse(next.stripPostUI)
        XCTAssertFalse(next.autoTrimMargins)
    }

    func testClipAndPhotoPlaceContentAtSamePosition() throws {
        let image = try makeImage(width: 80, height: 64)
        var style = styleConfig
        style.padding = .balanced
        style.theme = .custom
        style.customColor = RGB(0x6229CA)
        style.shadowPercent = 62
        style.cornerRadius = 14
        for position in ShotAlignment.allCases {
            style.alignment = position
            let compositor = try XCTUnwrap(ClipFrameCompositor(firstFrame: image, scaleFactor: 1, config: style))
            let frame = try XCTUnwrap(compositor.renderFrame(image))
            let photo = try XCTUnwrap(ImageStyler.render(image: image, scaleFactor: 1, config: style))
            XCTAssertEqual(frame.width, photo.width)
            XCTAssertEqual(frame.height, photo.height)
            for location in [CGPoint(x: 0, y: 0), CGPoint(x: 24, y: 24), CGPoint(x: 118, y: 108)] {
                let rect = CGRect(origin: location, size: CGSize(width: 1, height: 1))
                XCTAssertEqual(try pixels(in: rect, of: photo), try pixels(in: rect, of: frame))
            }
        }
    }

    func testFramingAtBothDisplayScalesAndEveryAspectRatio() throws {
        let shot = try makeImage(width: 84, height: 60)
        var config = styleConfig
        config.theme = .clean
        config.shadowPercent = 0
        for scale: CGFloat in [1, 2] {
            for ratio in AspectRatioPreset.allCases {
                config.aspectRatio = ratio
                for padding in [PaddingPreset.none, .balanced] {
                    config.padding = padding
                    let margin = CGFloat(padding.rawValue) * scale * 2
                    let w = 84 + margin, h = 60 + margin
                    let width = ratio.ratio.map { ceil(max(w, h * $0)) } ?? w
                    let height = ratio.ratio.map { ceil(max(h, w / $0)) } ?? h
                    for position in ShotAlignment.allCases {
                        config.alignment = position
                        let output = try XCTUnwrap(ImageStyler.render(image: shot, scaleFactor: scale, config: config))
                        XCTAssertEqual(output.width, Int(width))
                        XCTAssertEqual(output.height, Int(height))
                        let x = floor((width - 84) * CGFloat(position.rawValue % 3) / 2)
                        let y = ceil((height - 60) * CGFloat(position.rawValue / 3) / 2)
                        let origin = CGRect(x: x, y: y, width: 1, height: 1)
                        XCTAssertEqual(try pixels(in: origin, of: output)[3], 255)
                        XCTAssertEqual(try pixels(in: origin.offsetBy(dx: 83, dy: 59), of: output)[3], 255)
                    }
                }
            }
        }
    }

    func testNewGradientsRunFromTopLeftToBottomRight() throws {
        let image = try makeImage(width: 44, height: 40)
        var style = styleConfig
        style.padding = .balanced
        style.shadowPercent = 0
        for theme in [BackgroundTheme.iris, .apricot, .jade, .blackCherry] {
            style.theme = theme
            let output = try XCTUnwrap(ImageStyler.render(image: image, scaleFactor: 1, config: style))
            let ends = theme.gradientColors
            for (x, y, rgb) in [(0, 0, ends.start), (output.width - 1, output.height - 1, ends.end)] {
                let point = CGRect(x: x, y: y, width: 1, height: 1)
                let pixel = try pixels(in: point, of: output)
                XCTAssertEqual(CGFloat(pixel[0]), rgb.0 * 255, accuracy: 2)
                XCTAssertEqual(CGFloat(pixel[1]), rgb.1 * 255, accuracy: 2)
                XCTAssertEqual(CGFloat(pixel[2]), rgb.2 * 255, accuracy: 2)
                XCTAssertEqual(pixel[3], 255)
            }
        }
    }

    func testPaletteUsesReferenceColors() {
        XCTAssertEqual(BackgroundTheme.presets.count, 12)
        for (theme, start, end) in [(BackgroundTheme.iris, 0xB9D9FF, 0x9674F5), (.apricot, 0xFFE7AE, 0xFF9479),
                                    (.jade, 0xBCEAC4, 0x218780), (.blackCherry, 0xA94877, 0x251536)] {
            XCTAssertTrue(theme.gradientColors.start == RGB(start).components)
            XCTAssertTrue(theme.gradientColors.end == RGB(end).components)
        }
    }

    @MainActor
    func testPreviewUpdatesDuringEditsAndUsesLatestValue() async throws {
        let raw = try makeImage(width: 2400, height: 1200)
        let source = AppearanceSource.shot(CapturedShot(image: raw, scaleFactor: 2, displayID: nil))
        let model = AppearanceModel(style: styleConfig, source: source, wallpapers: WallpaperPreviews(source: .init()))
        var updates = 0
        model.onFrame = { _ in updates += 1 }
        // A burst of changes before the first render should produce just the latest value.
        for _ in 0..<20 {
            model.style.padding = .compact
            model.style.padding = .balanced
        }
        for _ in 0..<100 where model.output.image == nil { try await Task.sleep(for: .milliseconds(10)) }
        let first = try XCTUnwrap(model.output.image)
        XCTAssertEqual(first.width, 720 + 2 * 29)
        XCTAssertEqual(updates, 1)
        for value in 1...30 {
            model.style.cornerRadius = CGFloat(value)
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertGreaterThan(updates, 1, "Dragging a slider should not defer every frame until release")
        model.style.padding = .none
        XCTAssertFalse(model.frameIsCurrent)
        for _ in 0..<100 where model.output.image?.width != 720 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.output.image?.width, 720)
        XCTAssertTrue(model.frameIsCurrent)
        XCTAssertEqual(ImageStyler.render(image: raw, scaleFactor: 2, config: model.style)?.width, 2400)
    }

    @MainActor
    func testInteractiveRenderingCost() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_BENCHMARK_PREVIEW"] == "1")
        let image = try makeImage(width: 3840, height: 2160) { ctx in
            ctx.setFillColor(gray: 0.25, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 2160))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: file)
        let source = DesktopWallpaper(file: file)
        let previews = WallpaperPreviews(source: source)
        XCTAssertNotNil(previews.plain)
        XCTAssertNotNil(previews.blurred)
        let shot = CapturedShot(image: image, scaleFactor: 2, displayID: nil)
        let renderer = PreviewRenderer(source: .shot(shot))
        var style = styleConfig
        style.padding = .balanced
        for theme in [BackgroundTheme.iris, .wallpaper, .blurredWallpaper] {
            style.theme = theme
            style.wallpaper = theme.usesWallpaper ? source : nil
            for interactive in [false, true] {
                var samples: [Double] = []
                for i in 0...20 {
                    style.cornerRadius = CGFloat(i * 3)
                    style.shadowPercent = i * 5
                    let start = CFAbsoluteTimeGetCurrent()
                    let result = interactive
                        ? await renderer.render(style, wallpaper: previews[theme])
                        : ImageStyler.render(image: image, scaleFactor: 2, config: style)
                    let elapsed = 1000 * (CFAbsoluteTimeGetCurrent() - start)
                    XCTAssertNotNil(result)
                    if i > 0 { samples.append(elapsed) }
                }
                samples.sort()
                print("Preview 4K \(theme) interactive=\(interactive) median=\(samples[10]) ms p95=\(samples[18]) ms")
            }
        }
    }

    private var styleConfig: StyleConfig {
        StyleConfig(
            theme: .light, padding: .none, aspectRatio: .auto, cornerRadius: 0,
            includeCursor: false, autoPaste: false, showPreview: false, interceptShortcut: false,
            autoTrimMargins: false, stripPostUI: false, pasteTargetBundleID: "", pasteTargetName: ""
        )
    }

    private func makeContext(width: Int, height: Int) throws -> CGContext {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        return try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
    }

    private func makeImage(width: Int, height: Int, draw: (CGContext) -> Void = { _ in }) throws -> CGImage {
        let context = try makeContext(width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return try XCTUnwrap(context.makeImage())
    }

    private func drawLine(
        _ text: String,
        at position: CGPoint,
        in context: CGContext,
        fontSize: CGFloat = 26,
        color: CGColor = CGColor(gray: 0, alpha: 1)
    ) {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, fontSize, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributed as CFAttributedString)
        context.textMatrix = .identity
        context.textPosition = position
        CTLineDraw(line, context)
    }

    private func pixels(in region: CGRect, of image: CGImage) throws -> Data {
        let crop = try XCTUnwrap(image.cropping(to: region))
        let context = try makeContext(width: crop.width, height: crop.height)
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        return Data(bytes: try XCTUnwrap(context.data), count: context.bytesPerRow * context.height)
    }
}

@MainActor
private final class PreviewStoreRecorder {
    var openedURLs: [URL] = []
    var completions: [URL: @MainActor @Sendable (pid_t?, Bool) -> Void] = [:]
}
