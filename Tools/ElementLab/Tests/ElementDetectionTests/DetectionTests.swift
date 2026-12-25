import CoreGraphics
import XCTest
@testable import ElementDetection

final class DetectionTests: XCTestCase {
    // Synthetic top-left pixel fixtures. No dependencies on personal screenshots.
    private func fixture(dark: Bool = false, avatar: Bool = true, footer: Bool = true,
                         nested: Bool = false, landscape: Bool = false) throws -> Detection {
        let width = 600, height = landscape ? 400 : 1200
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let bg: CGFloat = dark ? 0 : 1
        let fg = 1 - bg
        let line: CGFloat = dark ? 0.2 : 0.84
        func paint(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ tone: CGFloat) {
            context.setFillColor(gray: tone, alpha: 1)
            context.fill(CGRect(x: x, y: height - y - h, width: w, height: h))
        }
        paint(0, 0, width, height, bg)
        paint(0, 200, width, 1, line)
        paint(0, 910, width, 1, line)
        if avatar { paint(15, 220, 60, 60, fg) }
        paint(95, 225, 245, 18, fg)
        if nested {
            paint(96, 320, 490, 520, line)
            paint(97, 321, 488, 518, bg)
            paint(115, 510, 450, 290, line)
            paint(116, 511, 448, 288, fg)
        }
        if footer {
            for x in [100, 205, 310, 420, 550] { paint(x, 865, 15, 15, fg) }
        }
        return Detection(image: try XCTUnwrap(context.makeImage()), readText: false)
    }

    func testBothThemesAndReactionRow() throws {
        for dark in [false, true] {
            let detection = try fixture(dark: dark)
            let path = detection.selection(at: detection.preferredPoint())
            XCTAssertEqual(path.map(\.kind), [.screenshot, .post, .content])
            XCTAssertEqual(path[Detection.preferredIndex(in: path)].rect, CGRect(x: 0, y: 201, width: 600, height: 658))
            let footer = detection.selection(at: CGPoint(x: 205, y: 870))
            XCTAssertEqual(footer.last?.kind, .post)
        }
    }

    func testNestedImageDoesNotStealTapFromPost() throws {
        let result = try fixture(nested: true)
        let path = result.selection(at: CGPoint(x: 300, y: 625))
        XCTAssertEqual(path.map(\.kind), [.screenshot, .post, .content, .attachment, .photo])
        XCTAssertEqual(path[Detection.preferredIndex(in: path)].kind, .content)
        for (parent, child) in zip(path, path.dropFirst()) {
            XCTAssertTrue(parent.rect.contains(child.rect))
        }
    }

    func testNoFooterPreservesContent() throws {
        let result = try fixture(footer: false)
        let path = result.selection(at: result.preferredPoint())
        XCTAssertEqual(path.count, 2)
        XCTAssertEqual(path.last?.rect.maxY, 910)
    }

    func testConservativeFallback() throws {
        for result in [try fixture(avatar: false), try fixture(landscape: true)] {
            let path = result.selection(at: result.preferredPoint())
            XCTAssertEqual(path, [Candidate(.screenshot, result.bounds)])
            XCTAssertEqual(Detection.preferredIndex(in: path), 0)
        }
    }

    func testTextGroupingDoesNotMergeColumnsOrCounters() {
        let lines = [
            TextLine(rect: CGRect(x: 10, y: 50, width: 60, height: 10), counter: false),
            TextLine(rect: CGRect(x: 110, y: 51, width: 60, height: 10), counter: false),
            TextLine(rect: CGRect(x: 11, y: 64, width: 52, height: 10), counter: false),
            TextLine(rect: CGRect(x: 10, y: 77, width: 20, height: 10), counter: true)
        ]
        let items = TextLayout.paragraphs(lines, bounds: CGRect(x: 0, y: 0, width: 180, height: 100))
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?.rect, CGRect(x: 6, y: 46, width: 68, height: 32))
    }
}
