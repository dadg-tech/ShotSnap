import AppKit
import AVKit
import ImageIO
import XCTest
@testable import ShotSnap

final class ClipTrimTests: XCTestCase {
    private func centerColor(_ image: CGImage) throws -> [Int] {
        let center = CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1)
        let pixel = try XCTUnwrap(image.cropping(to: center))
        let rgb = try XCTUnwrap(NSBitmapImageRep(cgImage: pixel).colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
        return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Int(($0 * 255).rounded()) }
    }

    @MainActor
    private func centerColor(_ url: URL, at time: CMTime) async throws -> [Int] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let sample = try await generator.image(at: time)
        return try centerColor(sample.image)
    }

    @MainActor
    func testExpandedFrameFitsSecondaryScreen() {
        let screen = CGRect(x: -1400, y: -80, width: 1280, height: 800)
        let toast = CGRect(x: -490, y: -50, width: 344, height: 308)
        let frame = EditorAnchor.frame(size: CGSize(width: 600, height: 448), from: toast, within: screen)
        XCTAssertTrue(screen.contains(frame))
        XCTAssertEqual(frame.maxX, toast.maxX)
        XCTAssertEqual(frame.minY, toast.minY)
        XCTAssertGreaterThan(frame.width, toast.width)
    }

    @MainActor
    func testNativeTrimFromGIFAndMP4() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        let app = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let spool = RawClipSpool(directory: directory.appendingPathComponent("frames"))
        // Distinct solid frames make an off-by-one seek observable, including
        // when the trim starts partway through the frame at 0.2 seconds.
        let colors: [UInt32] = [0xffff0000, 0xff00ff00, 0xff0000ff, 0xffffff00, 0xffff00ff,
                                0xff00ffff, 0xff990000, 0xff009900, 0xff000099, 0xff999999]
        for (i, color) in colors.enumerated() {
            let frame = Array(repeating: color, count: 128 * 96)
            XCTAssertTrue(try frame.withUnsafeBytes {
                try spool.append(bgra: XCTUnwrap($0.baseAddress), bytesPerRow: 512,
                                 width: 128, height: 96, time: Double(i) / 5)
            })
        }
        var style = ConfigStore().snapshot(forElement: true)
        style.saveToDisk = false
        style.autoCopy = false
        style.theme = .iris
        style.stripPostUI = false
        style.autoTrimMargins = false
        style.alignment = .center
        style.aspectRatio = .auto
        style.padding = .compact
        let session = spool.session(duration: 2, scaleFactor: 1, config: style, colorSpaceName: CGColorSpace.sRGB)
        let trim = PreviewToast.Trim(session: session, style: style, range: 0.25...1.75)
        XCTAssertEqual(trim.selection(start: .nan, end: .nan), 0...2)
        XCTAssertNil(trim.selection(start: 2, end: 1))
        for format in ClipFormat.allCases {
            style.clipFormat = format
            let clip = try await ClipEncoder.encode(session: session, config: style, to: session.exportURL(format: format), trim: trim.range)
            let delegate = AppDelegate()
            delegate.showClipPreview(clip, at: clip.url, saved: false, config: style, trim: trim.range, copied: false)
            let panel = try XCTUnwrap(app.windows.first {
                $0.isVisible && $0.contentView?.subviews.contains { $0 is ThemeSwatchButton } == true
            })
            let buttons = try XCTUnwrap(panel.contentView).previewButtons
            defer { buttons.first { $0.symbolName == "xmark" }?.performClick(nil) }
            try await Task.sleep(for: .milliseconds(550))
            let initial = panel.frame
            let trimButton = try XCTUnwrap(buttons.first { $0.symbolName == "scissors" })
            let tools = buttons.filter { $0.superview === trimButton.superview && !$0.isHiddenOrHasHiddenAncestor }
            XCTAssertEqual(tools.count, 3)
            for button in tools {
                XCTAssertEqual(button.bounds.width, 102, accuracy: 0.5)
                XCTAssertEqual(button.bounds.height, trimButton.bounds.height, accuracy: 0.5)
                XCTAssertGreaterThan(try XCTUnwrap(button.layer).borderWidth, 0, button.symbolName)
            }
            func activeTrim() throws -> ClipTrimEditor {
                try XCTUnwrap(app.windows.compactMap { $0 as? ClipTrimEditor }.first {
                    $0.contentView?.subviews.contains { ($0 as? NSImageView)?.image != nil } == true
                })
            }
            trimButton.onClick?()
            let editor = try activeTrim()
            XCTAssertNil(editor.contentView?.subviews.first { $0 is AVPlayerView })
            let poster = try XCTUnwrap(editor.contentView?.subviews.compactMap { $0 as? NSImageView }.first)
            let openingFrame = try XCTUnwrap(poster.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let opening = try centerColor(openingFrame)
            XCTAssertGreaterThan(opening[1], 225)
            XCTAssertLessThan(opening[0], 40)
            XCTAssertLessThan(opening[2], 40)
            XCTAssertFalse(panel.isVisible)
            XCTAssertFalse(poster.isHidden)
            XCTAssertFalse(try XCTUnwrap(editor.toolbar?.items.first { $0.itemIdentifier == .markupDone }).isEnabled)
            for _ in 0..<300 where !poster.isHidden {
                try await Task.sleep(for: .milliseconds(40))
            }
            let view = try XCTUnwrap(editor.contentView?.subviews.compactMap { $0 as? AVPlayerView }.first)
            XCTAssertTrue(view.isReadyForDisplay)
            XCTAssertTrue(poster.isHidden)
            try await Task.sleep(for: .milliseconds(550))
            let apply = try XCTUnwrap(editor.toolbar?.items.first { $0.itemIdentifier == .markupDone })
            XCTAssertEqual(editor.toolbarStyle, .unified)
            XCTAssertTrue(editor.isVisible)
            XCTAssertGreaterThan(editor.frame.width, initial.width)
            XCTAssertEqual(editor.frame.maxX, initial.maxX, accuracy: 1)
            XCTAssertEqual(editor.frame.minY, initial.minY, accuracy: 1)
            let item = try XCTUnwrap(view.player?.currentItem)
            let url = try XCTUnwrap((item.asset as? AVURLAsset)?.url)
            XCTAssertEqual(item.currentTime().seconds, trim.range.lowerBound, accuracy: 0.001)
            let live = try await centerColor(url, at: item.currentTime())
            for (a, b) in zip(opening, live) { XCTAssertEqual(a, b, accuracy: 12) }
            XCTAssertNotEqual(url, clip.url)
            XCTAssertEqual(url.pathExtension, "mp4")
            XCTAssertEqual(item.reversePlaybackEndTime.seconds, 0.25, accuracy: 0.01)
            XCTAssertEqual(item.forwardPlaybackEndTime.seconds, 1.75, accuracy: 0.01)
            // The local AVKit timeline is 600 pt wide with its left handle at 0.25 s.
            // Dispatch only to the synthetic panel, never to the system event stream.
            for (type, x) in [(NSEvent.EventType.leftMouseDown, 143), (.leftMouseDragged, 200), (.leftMouseUp, 200)] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 38),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: editor.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                editor.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertTrue(apply.isEnabled)
            XCTAssertTrue(app.sendAction(try XCTUnwrap(apply.action), to: apply.target, from: apply))
            var returnColor: [Int]?
            for _ in 0..<80 where !panel.isVisible || panel.ignoresMouseEvents {
                if editor.isCollapsing, let frame = editor.posterImage, returnColor == nil {
                    returnColor = try centerColor(frame)
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTAssertEqual(panel.frame, initial)
            XCTAssertTrue(panel.isVisible)
            XCTAssertFalse(panel.ignoresMouseEvents)
            XCTAssertEqual(panel.alphaValue, 1, accuracy: 0.01)
            XCTAssertFalse(editor.isVisible)
            XCTAssertTrue(buttons.contains { $0.window === panel && $0.symbolName == "doc.on.doc" })
            XCTAssertNil(view.player)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: clip.url.path))
            let copy = try XCTUnwrap(buttons.first { $0.symbolName == "doc.on.doc" })
            for _ in 0..<120 where !copy.isEnabled {
                try await Task.sleep(for: .milliseconds(40))
            }
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            // Directory enumeration can return a different URL representation of the input.
            let exports = files.filter {
                $0.pathExtension == format.fileExtension && $0.lastPathComponent != clip.url.lastPathComponent
            }
            XCTAssertEqual(exports.count, 1)
            let output = try XCTUnwrap(exports.first)
            let exported: [Int]
            if format == .mp4 {
                let duration = try await AVURLAsset(url: output).load(.duration)
                XCTAssertGreaterThan(duration.seconds, 0)
                XCTAssertLessThan(duration.seconds, trim.range.upperBound - trim.range.lowerBound)
                exported = try await centerColor(output, at: .zero)
            } else {
                let gif = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
                exported = try centerColor(XCTUnwrap(CGImageSourceCreateImageAtIndex(gif, 0, nil)))
            }
            // The editor always works from the full source, even after a committed cut.
            trimButton.onClick?()
            let reopened = try activeTrim()
            XCTAssertNil(reopened.contentView?.subviews.first { $0 is AVPlayerView })
            let still = try XCTUnwrap(reopened.contentView?.subviews.compactMap { $0 as? NSImageView }.first)
            for _ in 0..<300 where !still.isHidden { try await Task.sleep(for: .milliseconds(40)) }
            let player = try XCTUnwrap(reopened.contentView?.subviews.compactMap { $0 as? AVPlayerView }.first)
            let original = try XCTUnwrap(player.player?.currentItem)
            XCTAssertEqual(original.currentTime().seconds, original.reversePlaybackEndTime.seconds, accuracy: 0.001)
            let source = try XCTUnwrap((original.asset as? AVURLAsset)?.url)
            let playerColor = try await centerColor(source, at: original.currentTime())
            let reopening = try centerColor(XCTUnwrap(reopened.posterImage))
            // H.264 and the GIF palette can shift individual channels. All
            // four frames should still be blue, never green or yellow.
            for sample in [returnColor, reopening, playerColor, exported].compactMap({ $0 }) {
                XCTAssertGreaterThan(sample[2], 225)
                XCTAssertLessThan(sample[0], 65)
                XCTAssertLessThan(sample[1], 65)
            }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { XCTAssertNotNil(returnColor) }
            XCTAssertEqual(original.duration.seconds, session.duration, accuracy: 0.02)
            XCTAssertGreaterThan(original.reversePlaybackEndTime.seconds, trim.range.lowerBound)
            XCTAssertEqual(original.forwardPlaybackEndTime.seconds, trim.range.upperBound, accuracy: 0.02)
            reopened.setFrameOrigin(CGPoint(x: reopened.frame.minX - 120, y: reopened.frame.minY + 80))
            let stop = try XCTUnwrap(reopened.toolbar?.items.first { $0.itemIdentifier == .markupCancel })
            XCTAssertTrue(app.sendAction(try XCTUnwrap(stop.action), to: stop.target, from: stop))
            if reopened.isCollapsing {
                XCTAssertTrue(panel.ignoresMouseEvents)
                XCTAssertEqual(panel.alphaValue, 0, accuracy: 0.01)
            }
            for _ in 0..<80 where !panel.isVisible || panel.ignoresMouseEvents {
                try await Task.sleep(for: .milliseconds(40))
            }
            // Cancellation during preparation must not resurface a stale editor later.
            trimButton.onClick?()
            let loading = try activeTrim()
            let abort = try XCTUnwrap(loading.toolbar?.items.first { $0.itemIdentifier == .markupCancel })
            XCTAssertTrue(app.sendAction(try XCTUnwrap(abort.action), to: abort.target, from: abort))
            try await Task.sleep(for: .milliseconds(550))
            XCTAssertTrue(panel.isVisible)
            XCTAssertFalse(panel.ignoresMouseEvents)
            XCTAssertEqual(panel.frame, initial)
            XCTAssertFalse(app.windows.contains { $0 is ClipTrimEditor && $0.isVisible })
        }
    }
}
