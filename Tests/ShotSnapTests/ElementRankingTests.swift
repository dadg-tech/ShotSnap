import XCTest
@testable import ShotSnap

final class ElementRankingTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1359, height: 1070)
    private let point = CGPoint(x: 500, y: 450)
    private let image = CGRect(x: 387, y: 350, width: 516, height: 313)
    private let post = CGRect(x: 323, y: 280, width: 598, height: 425)

    private func pick(_ nodes: [ElementPath.Node]) -> ElementPath {
        ElementPath(nodes: nodes, point: point, bounds: screen).choosingSmart()
    }

    func testImageToArticleSkipsOversizedWrappersAndKeepsFeed() {
        let link = CGRect(x: 387, y: -1800, width: 516, height: 3554)
        let feed = CGRect(x: 323, y: -11000, width: 598, height: 26057)
        let nodes: [ElementPath.Node] = [
            .init(role: "AXImage", frame: image),
            .init(role: "AXGroup", frame: image),
            .init(role: "AXGroup", frame: image),
            .init(role: "AXLink", frame: link),
            .init(role: "AXGroup", frame: link.insetBy(dx: -1, dy: -1)),
            .init(role: "AXGroup", frame: post, subrole: "AXDocumentArticle"),
            .init(role: "AXGroup", frame: feed),
            .init(role: "AXScrollArea", frame: screen)
        ]
        var path = pick(nodes)
        XCTAssertEqual(path.selected, post)
        XCTAssertEqual(path.depths, [0, 5, 6, 7])
        path.move(by: -1)
        XCTAssertEqual(path.selected, image)
        XCTAssertEqual(pick(nodes).preservingParent(from: path).selected, image)
        path.move(by: 1)
        XCTAssertEqual(path.selected, post)
        path.move(by: 1)
        XCTAssertEqual(path.selected, feed.intersection(screen))
    }

    func testCompareAllFourEdgesAgainstOriginalWithoutChaining() {
        let larger = image.insetBy(dx: -3, dy: -3)
        let shifted = larger.offsetBy(dx: 4, dy: 0)
        let path = pick([
            .init(role: "AXImage", frame: image),
            .init(role: "AXGroup", frame: image.insetBy(dx: -2, dy: -2)),
            .init(role: "AXGroup", frame: larger),
            .init(role: "AXGroup", frame: shifted)
        ])
        XCTAssertEqual(path.frames, [image, larger, shifted])
    }

    func testArticleWinsIdenticalGroupAndNestedArticle() {
        let text = CGRect(x: 390, y: 340, width: 490, height: 178)
        let group = CGRect(x: 376, y: 339, width: 518, height: 180)
        var path = pick([
            .init(role: "AXStaticText", frame: text),
            .init(role: "AXGroup", frame: group),
            .init(role: "AXGroup", frame: post),
            .init(role: "AXGroup", frame: post, subrole: "AXDocumentArticle"),
            .init(role: "AXArticle", frame: post.insetBy(dx: -40, dy: -60))
        ])
        XCTAssertEqual(path.selectedDepth, 3)
        path.move(by: -1)
        XCTAssertEqual(path.selected, group)
        path.move(by: -1)
        XCTAssertEqual(path.selected, text)
    }

    func testScrollBoundaryAndHalfVisibleWrapperRemainSelectable() {
        let viewport = CGRect(x: 300, y: 285, width: 640, height: 450)
        let content = CGRect(x: 387, y: -3000, width: 516, height: 6000)
        let path = pick([
            .init(role: "AXGroup", frame: content),
            .init(role: "AXScrollArea", frame: viewport),
            .init(role: "AXGroup", frame: viewport.insetBy(dx: -10, dy: -10))
        ])
        XCTAssertEqual(path.selected, content.intersection(viewport))
        let link = post.insetBy(dx: 0, dy: -post.height / 2)
        XCTAssertEqual(pick([.init(role: "AXLink", frame: link),
                             .init(role: "AXArticle", frame: post)]).depths, [0, 1])
    }

    func testGenericCardNeedsEvidenceAndClearLead() {
        let leaf = ElementPath.Node(role: "AXImage", frame: image)
        let card = ElementPath.Node(role: "AXGroup", frame: post, children: 4, mixedChildren: true)
        XCTAssertEqual(pick([leaf, card]).selected, post)
        let outer = ElementPath.Node(role: "AXGroup", frame: post.insetBy(dx: -20, dy: -20),
                                     children: 4, mixedChildren: true)
        XCTAssertEqual(pick([leaf, card, outer]).selected, image)
        XCTAssertEqual(pick([leaf, .init(role: "AXGroup", frame: post, children: 1)]).selected, image)
    }
}
