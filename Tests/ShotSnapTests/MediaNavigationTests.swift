import XCTest
@testable import ShotSnap

final class MediaNavigationTests: XCTestCase {
    private typealias Node = ElementPath.Node
    private let screen = CGRect(x: 2000, y: 0, width: 1300, height: 1000)
    private let post = CGRect(x: 2142, y: 87, width: 598, height: 598)
    private let video = CGRect(x: 2207, y: 134, width: 285, height: 506)

    private func playerPath(height: CGFloat, sibling: Node?) -> ElementPath {
        var nodes = [6, 5, 2].map { Node(role: "AXGroup", frame: video, children: $0) }
        nodes.append(Node(role: "AXGroup", frame: CGRect(x: 2206, y: 133, width: 518, height: height), children: 2))
        nodes.append(Node(role: "AXGroup", frame: post, subrole: "AXDocumentArticle", children: 8))
        let point = CGPoint(x: video.midX, y: video.midY)
        ArticleBounds.filterMediaWrapper(&nodes, point: point) { _ in sibling }
        return ElementPath(nodes: nodes, point: point, bounds: screen).choosingSmart()
    }

    func testBothPortraitPlayersTakeOneStep() {
        for height: CGFloat in [508, 2323] {
            var path = playerPath(height: height, sibling: Node(role: "AXGroup", frame: video))
            XCTAssertEqual(path.selected, post)
            path.move(by: -1)
            XCTAssertEqual(path.selected, video)
            path.move(by: 1)
            XCTAssertEqual(path.selected, post)
        }
    }

    func testKeepUnknownSiblingAdjacentContentAndCaption() {
        let adjacent = Node(role: "AXGroup", frame: CGRect(x: 2500, y: 134, width: 200, height: 506))
        XCTAssertEqual(playerPath(height: 508, sibling: adjacent).depths, [0, 3, 4])
        XCTAssertEqual(playerPath(height: 508, sibling: nil).depths, [0, 3, 4])
        XCTAssertEqual(playerPath(height: 514, sibling: Node(role: "AXGroup", frame: video)).depths, [0, 3, 4])
    }

    func testSingleImageAndQuoteRemainSeparate() {
        let box = CGRect(x: 2206, y: 133, width: 518, height: 508)
        var nodes = [Node(role: "AXImage", frame: video), Node(role: "AXGroup", frame: box, children: 1),
                     Node(role: "AXLink", frame: box), Node(role: "AXArticle", frame: post)]
        let point = CGPoint(x: video.midX, y: video.midY)
        ArticleBounds.filterMediaWrapper(&nodes, point: point) { _ in nil }
        XCTAssertEqual(ElementPath(nodes: nodes, point: point, bounds: screen).depths, [0, 2, 3])
    }

    func testGalleryTracksOnlyManualImageChoiceWithinOneGallery() {
        let gallery = CGRect(x: 2142, y: 150, width: 598, height: 576)
        let article = CGRect(x: 2142, y: -14, width: 598, height: 782)
        let left = CGRect(x: 2207, y: 153, width: 255, height: 570)
        let right = CGRect(x: 2467, y: 153, width: 256, height: 570)
        let id = UUID()
        func hit(_ image: CGRect?, group: UUID = id) -> ElementPath {
            var nodes = [Node]()
            if let image {
                nodes = ["AXImage", "AXGroup", "AXLink"].map { Node(role: $0, frame: image) }
            }
            nodes.append(Node(role: "AXTabGroup", frame: gallery, children: 2, galleryID: group))
            nodes.append(Node(role: "AXGroup", frame: article, subrole: "AXDocumentArticle", children: 9))
            return ElementPath(nodes: nodes, point: CGPoint(x: image?.midX ?? 2464, y: 300),
                               bounds: screen).choosingSmart()
        }
        var path = hit(left)
        let automatic = article.intersection(screen)
        XCTAssertEqual(hit(right).preservingParent(from: path).selected, automatic)
        path.move(by: -1)
        XCTAssertEqual(hit(right).preservingParent(from: path).selected, gallery)
        path.move(by: -1)
        XCTAssertEqual(path.selected, left)
        XCTAssertEqual(hit(right, group: UUID()).preservingParent(from: path).selected, automatic)
        XCTAssertEqual(hit(right).preservingParent(from: path).selected, right)
        let gap = hit(nil).preservingParent(from: path)
        var next = hit(right).preservingParent(from: gap)
        XCTAssertEqual(next.selected, right)
        next.move(by: 1)
        XCTAssertEqual(next.selected, gallery)
        XCTAssertEqual(hit(left).preservingParent(from: next).selected, gallery)
        let outside = playerPath(height: 2323, sibling: nil).preservingParent(from: path)
        XCTAssertEqual(outside.selected, post)
        XCTAssertEqual(hit(right).preservingParent(from: outside).selected, automatic)
    }
}
