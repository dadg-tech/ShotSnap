import CoreGraphics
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
}
