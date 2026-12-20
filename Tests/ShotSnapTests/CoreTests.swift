import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
import os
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
