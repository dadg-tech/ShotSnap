import AppKit
import AVKit
import XCTest
@testable import ShotSnap

final class ClipTrimTests: XCTestCase {
    @MainActor
    func testExpandedFrameFitsSecondaryScreen() {
        let screen = CGRect(x: -1400, y: -80, width: 1280, height: 800)
        let toast = CGRect(x: -490, y: -50, width: 344, height: 308)
        let frame = ClipTrimEditor.expandedFrame(from: toast, within: screen)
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
        for i in 0..<10 {
            let frame = Data(repeating: UInt8(20 * i), count: 128 * 96 * 4)
            XCTAssertTrue(try frame.withUnsafeBytes {
                try spool.append(bgra: XCTUnwrap($0.baseAddress), bytesPerRow: 512,
                                 width: 128, height: 96, time: Double(i) / 5)
            })
        }
        var style = ConfigStore().snapshot(forElement: true)
        style.saveToDisk = false
        style.autoCopy = false
        style.theme = .iris
        let session = spool.session(duration: 2, scaleFactor: 1, config: style, colorSpaceName: CGColorSpace.sRGB)
        let trim = PreviewToast.Trim(session: session, style: style, range: 0.25...1.75)
        XCTAssertEqual(trim.selection(start: .nan, end: .nan), 0...2)
        XCTAssertNil(trim.selection(start: 2, end: 1))
        for format in ClipFormat.allCases {
            style.clipFormat = format
            let clip = try await ClipEncoder.encode(session: session, config: style, to: session.exportURL(format: format))
            let delegate = AppDelegate()
            delegate.showClipPreview(clip, at: clip.url, saved: false, config: style, trim: trim.range, copied: false)
            let panel = try XCTUnwrap(app.windows.first {
                $0.isVisible && $0.contentView?.subviews.contains { $0 is ThemeSwatchButton } == true
            })
            let buttons = try XCTUnwrap(panel.contentView).previewButtons
            defer { buttons.first { $0.symbolName == "xmark" }?.performClick(nil) }
            try await Task.sleep(for: .milliseconds(300))
            let initial = panel.frame
            let trimButton = try XCTUnwrap(buttons.first { $0.symbolName == "scissors" })
            let tools = buttons.filter { $0.superview === trimButton.superview && !$0.isHiddenOrHasHiddenAncestor }
            XCTAssertEqual(tools.count, 3)
            for button in tools {
                XCTAssertEqual(button.bounds.width, 102, accuracy: 0.5)
                XCTAssertEqual(button.bounds.height, trimButton.bounds.height, accuracy: 0.5)
                XCTAssertGreaterThan(try XCTUnwrap(button.layer).borderWidth, 0, button.symbolName)
            }
            trimButton.performClick(nil)
            let editor = try XCTUnwrap(panel.contentView as? ClipTrimEditor)
            let view = try XCTUnwrap(editor.subviews.compactMap { $0 as? AVPlayerView }.first)
            for _ in 0..<300 where view.isHidden && panel.contentView === editor {
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTAssertFalse(view.isHidden)
            try await Task.sleep(for: .milliseconds(600))
            func buttonsIn(_ parent: NSView) -> [NSButton] {
                parent.subviews.compactMap { $0 as? NSButton } + parent.subviews.flatMap(buttonsIn)
            }
            let nativeButtons = buttonsIn(view)
            let cancel = try XCTUnwrap(nativeButtons.first { $0.keyEquivalent == "\u{1B}" })
            let apply = try XCTUnwrap(nativeButtons.first { $0.keyEquivalent == "\r" })
            XCTAssertGreaterThan(panel.frame.width, initial.width)
            let item = try XCTUnwrap(view.player?.currentItem)
            let url = try XCTUnwrap((item.asset as? AVURLAsset)?.url)
            XCTAssertNotEqual(url, clip.url)
            XCTAssertEqual(url.pathExtension, "mp4")
            XCTAssertEqual(item.reversePlaybackEndTime.seconds, 0.25, accuracy: 0.01)
            XCTAssertEqual(item.forwardPlaybackEndTime.seconds, 1.75, accuracy: 0.01)
            if format == .mp4 {
                // The local AVKit timeline is 600 pt wide with its left handle at 0.25 s.
                // Dispatch only to the synthetic panel, never to the system event stream.
                for (type, x) in [(NSEvent.EventType.leftMouseDown, 143), (.leftMouseDragged, 200), (.leftMouseUp, 200)] {
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 38),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                    panel.sendEvent(event)
                }
                try await Task.sleep(for: .milliseconds(500))
                XCTAssertTrue(apply.isEnabled)
                apply.performClick(nil)
            } else {
                cancel.performClick(nil)
            }
            for _ in 0..<80 where panel.contentView === editor {
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTAssertEqual(panel.frame, initial)
            XCTAssertTrue(buttons.contains { $0.window === panel && $0.symbolName == "doc.on.doc" })
            XCTAssertNil(view.player)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: clip.url.path))
            if format == .mp4 {
                let copy = try XCTUnwrap(buttons.first { $0.symbolName == "doc.on.doc" })
                for _ in 0..<120 where !copy.isEnabled {
                    try await Task.sleep(for: .milliseconds(40))
                }
                let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                // Directory enumeration can return a different URL representation of the input.
                let exports = files.filter {
                    $0.pathExtension == "mp4" && $0.lastPathComponent != clip.url.lastPathComponent
                }
                XCTAssertEqual(exports.count, 1)
                let output = try XCTUnwrap(exports.first)
                let duration = try await AVURLAsset(url: output).load(.duration)
                XCTAssertGreaterThan(duration.seconds, 0)
                XCTAssertLessThan(duration.seconds, trim.range.upperBound - trim.range.lowerBound)
            }
        }
    }
}
