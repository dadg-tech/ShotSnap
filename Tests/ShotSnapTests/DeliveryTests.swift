import AppKit
import XCTest
@testable import ShotSnap

final class DeliveryTests: XCTestCase {
    @MainActor
    func testAllDeliveryCombinationsAndIndependentDefaults() throws {
        let suite = "ShotSnap-\(UUID().uuidString)"
        let store = ConfigStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        XCTAssertTrue(store.autoCopy)
        for mask in 0..<16 {
            store.autoPaste = mask & 1 != 0
            store.autoCopy = mask & 2 != 0
            store.saveToDisk = mask & 4 != 0
            store.showPreview = mask & 8 != 0
            for element in [false, true] {
                let capture = store.snapshot(forElement: element)
                XCTAssertEqual(capture.autoPaste, mask & 1 != 0)
                XCTAssertEqual(capture.autoCopy, mask & 2 != 0)
                XCTAssertEqual(capture.saveToDisk, mask & 4 != 0)
                XCTAssertEqual(capture.showPreview, mask & 8 != 0)
                XCTAssertEqual(capture.needsPersistentPreview, mask == 0)
            }
        }
    }

    @MainActor
    func testClipboardWritesForRegionElementAndClipAcrossAllSettings() async throws {
        let suite = "ShotSnap-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ConfigStore(defaults: defaults)
        let board = NSPasteboard(name: .init(suite))
        defer { board.releaseGlobally() }
        let data = Data([42, 43])
        let styled = ImageStyler.StyledResult(data: data, mimeType: .png, pixelWidth: 1, pixelHeight: 1)
        let url = URL(fileURLWithPath: "/tmp/ShotSnap-\(UUID().uuidString).mp4")
        for mode in ["region", "element", "clip"] {
            for mask in 0..<16 {
                var config = store.snapshot(forElement: mode == "element")
                config.autoCopy = mask & 1 != 0
                config.autoPaste = mask & 2 != 0
                config.saveToDisk = mask & 4 != 0
                config.showPreview = mask & 8 != 0
                config.pasteTargetBundleID = mask % 3 == 0 ? "" : "test.target"
                let target = config.pasteTargetBundleID
                var sent = 0
                let service = CaptureDelivery(board: board, permitted: { true }, prepare: { $0 == target ? 42 : nil }, send: { pid in
                    XCTAssertEqual(pid, 42)
                    sent += 1
                    if mode == "clip" { XCTAssertEqual(board.string(forType: .fileURL), url.absoluteString) }
                    else { XCTAssertEqual(board.data(forType: .png), data) }
                    return true
                })
                board.clearContents()
                board.setString("previous", forType: .string)
                let initial = board.changeCount
                let payload: CaptureDelivery.Payload = mode == "clip" ? .clip(url) : .image(styled)
                let result = await service.deliver(payload, using: config)
                service.finish()
                XCTAssertFalse(result.failed)
                XCTAssertEqual(sent, config.autoPaste ? 1 : 0)
                XCTAssertEqual(result.count != nil, config.autoCopy)
                if !config.autoCopy {
                    XCTAssertEqual(board.string(forType: .string), "previous")
                    if !config.autoPaste { XCTAssertEqual(board.changeCount, initial) }
                } else if mode == "clip" {
                    XCTAssertEqual(board.string(forType: .fileURL), url.absoluteString)
                } else { XCTAssertEqual(board.data(forType: .png), data) }
            }
        }
    }

    @MainActor
    func testUndeliverableTemporaryPasteDoesNotReplaceClipboard() async throws {
        let board = NSPasteboard(name: .init("ShotSnapTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("unchanged", forType: .string)
        let initial = board.changeCount
        var config = ConfigStore().snapshot()
        config.autoPaste = true
        config.autoCopy = false
        for allowed in [false, true] {
            let service = CaptureDelivery(board: board, permitted: { allowed }, prepare: { _ in nil },
                                          send: { _ in XCTFail(); return false })
            let result = await service.deliver(.clip(URL(fileURLWithPath: "/tmp/shot.gif")), using: config)
            XCTAssertTrue(result.failed)
            XCTAssertNotNil(result.notice)
            XCTAssertEqual(board.changeCount, initial)
        }
    }

    @MainActor
    func testTemporaryDeliveryRollsBackWhenPreparedTargetLosesFocus() async throws {
        let board = NSPasteboard(name: .init(UUID().uuidString))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("original", forType: .string)
        var style = ConfigStore().snapshot()
        style.autoCopy = false
        style.autoPaste = true
        let service = CaptureDelivery(board: board, permitted: { true }, prepare: { _ in 42 }, send: { pid in
            XCTAssertEqual(pid, 42)
            XCTAssertNotNil(board.string(forType: .fileURL))
            return false
        })
        let result = await service.deliver(.clip(URL(fileURLWithPath: "/tmp/clip.gif")), using: style)
        XCTAssertTrue(result.failed)
        XCTAssertEqual(board.string(forType: .string), "original")
    }

    func testTemporaryClipSurvivesLaterCapturesWithCopyDisabled() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = (0..<5).map { directory.appendingPathComponent("\($0).gif") }
        var files = TemporaryClipFiles()
        for url in urls {
            try Data([42]).write(to: url)
            files.track(url, preserving: urls.first)
        }
        XCTAssertEqual(urls.map { FileManager.default.fileExists(atPath: $0.path) }, [true, false, false, true, true])
    }

    @MainActor
    func testTemporaryPasteRestoresAllItemsAndFormats() async throws {
        let board = NSPasteboard(name: .init("ShotSnapTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let original = NSPasteboardItem()
        original.setString("original", forType: .string)
        original.setData(Data([1, 2, 3]), forType: .png)
        let other = NSPasteboardItem()
        other.setString("second", forType: .string)
        XCTAssertTrue(board.writeObjects([original, other]))
        let paste = TemporaryPaste(board: board, delay: .milliseconds(20))
        let file = URL(fileURLWithPath: "/tmp/ShotSnap.mp4")
        let first = await paste.paste(file as NSURL, prepare: { true }, send: {
            XCTAssertEqual(board.string(forType: .fileURL), file.absoluteString)
            return true
        })
        XCTAssertTrue(first)
        let second = await paste.paste("second paste" as NSString, prepare: {
            XCTAssertEqual(board.pasteboardItems?.first?.string(forType: .string), "original")
            return true
        }, send: { true })
        XCTAssertTrue(second)
        paste.finish()
        let restored = try XCTUnwrap(board.pasteboardItems)
        XCTAssertEqual(restored.map { $0.string(forType: .string) }, ["original", "second"])
        XCTAssertEqual(restored.first?.data(forType: .png), Data([1, 2, 3]))
    }

    @MainActor
    func testTemporaryPasteProtectsNewCopiesAndRollsBackFailures() async {
        let board = NSPasteboard(name: .init("ShotSnapTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let paste = TemporaryPaste(board: board)
        board.clearContents()
        let empty = await paste.paste("shot" as NSString, prepare: { true }, send: { true })
        XCTAssertTrue(empty)
        paste.finish()
        XCTAssertTrue(board.pasteboardItems?.isEmpty ?? true)
        board.setString("before", forType: .string)
        let failed = await paste.paste("shot" as NSString, prepare: { true }, send: { false })
        XCTAssertFalse(failed)
        XCTAssertEqual(board.string(forType: .string), "before")
        let missing = await paste.paste("shot" as NSString, prepare: { false }, send: { XCTFail(); return true })
        XCTAssertFalse(missing)
        XCTAssertEqual(board.string(forType: .string), "before")
        let replaced = await paste.paste("shot" as NSString, prepare: {
            board.clearContents()
            board.setString("during activation", forType: .string)
            return true
        }, send: { XCTFail(); return true })
        XCTAssertFalse(replaced)
        XCTAssertEqual(board.string(forType: .string), "during activation")
        let sent = await paste.paste("shot" as NSString, prepare: { true }, send: { true })
        XCTAssertTrue(sent)
        board.clearContents()
        board.setString("after", forType: .string)
        paste.finish()
        XCTAssertEqual(board.string(forType: .string), "after")
    }
}
