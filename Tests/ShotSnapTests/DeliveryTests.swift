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
