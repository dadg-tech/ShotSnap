import CoreGraphics
import Foundation
import XCTest
@testable import ShotSnap

final class ElementPickerTests: XCTestCase {
    func testClipsLongPostToScrollAreaAndCurrentDisplay() {
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let post = CGRect(x: -500, y: -150, width: 600, height: 1600)
        let viewport = CGRect(x: -800, y: 120, width: 1000, height: 650)
        let path = ElementPath(nodes: [
            .init(role: "AXGroup", frame: post),
            .init(role: "AXScrollArea", frame: viewport)
        ], point: CGPoint(x: -250, y: 300), bounds: screen)
        XCTAssertEqual(path.selected, CGRect(x: -500, y: 120, width: 500, height: 650))
    }

    func testNavigationSkipsMissingAndDuplicateFramesAndStopsAtEnds() {
        let leaf = CGRect(x: 10, y: 10, width: 40, height: 20)
        let parent = CGRect(x: 0, y: 0, width: 200, height: 150)
        var path = ElementPath(nodes: [
            .init(role: "AXStaticText", frame: leaf),
            .init(role: "AXGroup", frame: nil),
            .init(role: "AXGroup", frame: leaf),
            .init(role: "AXGroup", frame: parent)
        ], point: CGPoint(x: 20, y: 15), bounds: parent)
        XCTAssertEqual(path.selected, leaf)
        path.move(by: 1)
        path.move(by: 1)
        XCTAssertEqual(path.selected, parent)
        path.move(by: -1)
        path.move(by: -1)
        XCTAssertEqual(path.selected, leaf)
    }

    func testNoHitDoesNotSelectWindowByDefault() {
        let rect = CGRect(x: 10, y: 10, width: 50, height: 50)
        let path = ElementPath(nodes: [.init(role: "AXGroup", frame: rect)],
                               point: CGPoint(x: 90, y: 90),
                               bounds: CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertNil(path.selected)
    }

    func testParentStaysSelectedAcrossSiblingsAndTracksNewChild() {
        let page = CGRect(x: 0, y: 0, width: 800, height: 600)
        let card = CGRect(x: 20, y: 20, width: 400, height: 200)
        let text = CGRect(x: 40, y: 40, width: 90, height: 20)
        let button = CGRect(x: 40, y: 140, width: 70, height: 30)
        func path(_ frames: [CGRect]) -> ElementPath {
            ElementPath(nodes: frames.map { .init(role: "AXGroup", frame: $0) },
                        point: CGPoint(x: frames[0].midX, y: frames[0].midY), bounds: page)
        }
        var selection = path([text, card, page])
        XCTAssertEqual(path([button, card, page]).preservingParent(from: selection).selected, button)
        selection.move(by: 1)
        let gap = path([card, page]).preservingParent(from: selection)
        var next = path([button, card, page]).preservingParent(from: gap)
        XCTAssertEqual(next.selected, card)
        XCTAssertEqual(path([page]).preservingParent(from: next).selected, page)
        next.move(by: -1)
        XCTAssertEqual(next.selected, button)
    }

    func testFullAreaAndMissingElementAreDistinct() {
        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let page = ElementPath(nodes: [.init(role: "AXWebArea", frame: frame)],
                               point: CGPoint(x: 50, y: 80), bounds: frame)
        XCTAssertTrue(page.onlyContainer)
        XCTAssertFalse(ElementPath().onlyContainer)
        XCTAssertNil(ElementPath().selected)
    }

    func testMouseDetentsAndTrackpadThreshold() {
        var wheel = ElementScroll()
        XCTAssertEqual(wheel.step(delta: 3, precise: false, time: 0), 1)
        XCTAssertEqual(wheel.step(delta: -1, precise: false, time: 0.01), -1)
        XCTAssertNil(wheel.step(delta: 12, precise: true, time: 1))
        XCTAssertNil(wheel.step(delta: -12, precise: true, time: 1.02))
        XCTAssertEqual(wheel.step(delta: -12, precise: true, time: 1.04), -1)
        XCTAssertNil(wheel.step(delta: -40, precise: true, time: 1.06))
        XCTAssertEqual(wheel.step(delta: 25, precise: true, time: 1.22), 1)
    }

    @MainActor
    func testElementPreservesBoundsWithoutChangingRegionPreferences() throws {
        let suite = "shotsnap.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = ConfigStore(defaults: defaults)
        config.stripPostUI = true
        config.autoTrimMargins = true
        let element = CaptureTarget(kind: .element(quartzRect: .zero, scaleFactor: 2))
        let snapshot = config.snapshot(forElement: element.isElement)
        XCTAssertFalse(snapshot.stripPostUI)
        XCTAssertFalse(snapshot.autoTrimMargins)
        XCTAssertTrue(config.snapshot().stripPostUI)
        XCTAssertTrue(config.snapshot().autoTrimMargins)
        XCTAssertEqual(snapshot.autoPaste, config.autoPaste)
        XCTAssertEqual(snapshot.saveToDisk, config.saveToDisk)
    }
}
