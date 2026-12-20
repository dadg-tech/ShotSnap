import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ShotSnap

final class CoreTests: XCTestCase {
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
        // Count rows at x=60 with dark luminance (< 200). Must be exactly 1 crisp row.
        var darkRows = 0
        for y in 0..<decoded.height {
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

    private var styleConfig: StyleConfig {
        StyleConfig(
            theme: .light, padding: .none, aspectRatio: .auto, cornerRadius: 0, outerRadius: 0,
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

    private func drawLine(_ text: String, at position: CGPoint, in context: CGContext) {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 26, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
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
