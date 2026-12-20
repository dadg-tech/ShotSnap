import XCTest
@testable import ShotSnap

final class ArticleBoundsTests: XCTestCase {
    let viewport = CGRect(x: 1819, y: -88, width: 1359, height: 1070)

    func chain(y: CGFloat, height: CGFloat) -> [ElementPath.Node] {
        let article = CGRect(x: 2115, y: y, width: 599, height: height)
        return [
            .init(role: "AXStaticText", frame: CGRect(x: 2179, y: y + 35, width: 244, height: 19)),
            .init(role: "AXGroup", frame: article, subrole: "AXDocumentArticle", children: 12),
            .init(role: "AXGroup", frame: article.union(article.offsetBy(dx: 0, dy: 5)), children: 1),
            .init(role: "AXGroup", frame: CGRect(x: 2115, y: -1116, width: 599, height: 11229),
                  subrole: "AXApplicationGroup", children: 11),
            .init(role: "AXWebArea", frame: CGRect(x: 1819, y: -1281, width: 1359, height: 11394)),
            .init(role: "AXScrollArea", frame: viewport)
        ]
    }

    func testRealFeedFramesAndScroll() throws {
        for (y, height, nextY, expected) in [(77,160,236,160), (236,660,741,505),
                                             (741,1225,1306,565), (31,1225,596,565), (113,1832,720,607)] {
            var nodes = chain(y: CGFloat(y), height: CGFloat(height))
            let point = CGPoint(x: 2230, y: y + 40)
            let next = CGRect(x: 2115, y: nextY, width: 599, height: 1230)
            let bounds = try XCTUnwrap(ArticleBounds(nodes: nodes))
            bounds.apply(to: &nodes, next: next, point: point)
            XCTAssertEqual(nodes[1].frame?.height, CGFloat(expected))
            var path = ElementPath(nodes: nodes, point: point, bounds: viewport).choosingSmart()
            XCTAssertEqual(path.selectedDepth, 1)
            XCTAssertEqual(path.selected?.height, y == 741 ? 241 : CGFloat(expected))
            path.move(by: -1)
            XCTAssertEqual(path.selected, nodes[0].frame)
        }
    }

    func testQuotedVideoAndOuterPostHaveIndependentBounds() {
        var nodes = chain(y: 152, height: 3128)
        nodes.removeFirst()
        let link = CGRect(x: 2179, y: 240, width: 519, height: 609)
        nodes.insert(contentsOf: [
            .init(role: "AXGroup", frame: CGRect(x: 2246, y: 337, width: 386, height: 10), subrole: "AXEmptyGroup"),
            .init(role: "AXGroup", frame: CGRect(x: 2246, y: 337, width: 386, height: 2902), subrole: "AXApplicationGroup"),
            .init(role: "AXGroup", frame: CGRect(x: 2180, y: 241, width: 517, height: 2998), subrole: "AXDocumentArticle"),
            .init(role: "AXLink", frame: link)
        ], at: 0)
        let point = CGPoint(x: 2300, y: 480)
        ArticleBounds.normalize(&nodes, point: point) { index in
            index == 5 ? .init(role: "AXGroup", frame: CGRect(x: 2115, y: 893, width: 599, height: 365)) : nil
        }
        var path = ElementPath(nodes: nodes, point: point, bounds: viewport).choosingSmart()
        XCTAssertEqual(path.selected, link)
        path.move(by: 1)
        XCTAssertEqual(path.selected?.height, 741)
        path.move(by: -1)
        path.move(by: -1)
        XCTAssertEqual(path.selected, CGRect(x: 2246, y: 337, width: 386, height: 512))
    }

    func testStandaloneVideoEndsBeforeActions() {
        var nodes = chain(y: 316, height: 4721)
        nodes[0] = .init(role: "AXGroup", frame: CGRect(x: 2179, y: 544, width: 519, height: 4453),
                         subrole: "AXApplicationGroup")
        let point = CGPoint(x: 2280, y: 600)
        ArticleBounds.normalize(&nodes, point: point) { index in
            .init(role: "AXGroup", frame: index == 2
                  ? CGRect(x: 2115, y: 880, width: 599, height: 484)
                  : CGRect(x: 2171, y: 839, width: 535, height: 4198))
        }
        var path = ElementPath(nodes: nodes, point: point, bounds: viewport).choosingSmart()
        XCTAssertEqual(path.selected?.height, 564)
        path.move(by: -1)
        XCTAssertEqual(path.selected?.height, 295)
    }

    func testQuoteWithImageAndTextWithoutFollowingFeedRow() {
        let link = CGRect(x: 2179, y: 67, width: 519, height: 394)
        let photo = CGRect(x: 2180, y: 164, width: 517, height: 296)
        for leaf in [ElementPath.Node(role: "AXImage", frame: photo),
                     .init(role: "AXStaticText", frame: CGRect(x: 2192, y: 133, width: 313, height: 19))] {
            var nodes = chain(y: 1, height: 3997)
            nodes[0] = .init(role: "AXLink", frame: link)
            nodes.insert(.init(role: "AXGroup", frame: CGRect(x: 2180, y: 68, width: 517, height: 3889),
                               subrole: "AXDocumentArticle"), at: 0)
            nodes.insert(leaf, at: 0)
            let point = CGPoint(x: 2220, y: leaf.frame!.midY)
            ArticleBounds.normalize(&nodes, point: point) { _ in nil }
            var path = ElementPath(nodes: nodes, point: point, bounds: viewport).choosingSmart()
            XCTAssertEqual(path.selected, link)
            path.move(by: -1)
            XCTAssertEqual(path.selected, leaf.frame)
        }
    }

    func testPartialPostRequiresReliableBoundsAndEnoughVisibleContent() {
        for y in [833, 930] {
            var nodes = chain(y: CGFloat(y), height: 2063)
            let point = CGPoint(x: 2220, y: y + 40)
            XCTAssertEqual(ElementPath(nodes: nodes, point: point, bounds: viewport).choosingSmart().selectedDepth, 0)
            ArticleBounds.normalize(&nodes, point: point) { _ in
                .init(role: "AXGroup", frame: CGRect(x: 2115, y: y + 547, width: 599, height: 243))
            }
            let path = ElementPath(nodes: nodes, point: point, bounds: viewport).choosingSmart()
            XCTAssertEqual(path.selectedDepth, y == 833 ? 1 : 0)
        }
    }

    func testCarouselRemainsOneStepBelowArticle() throws {
        var nodes = chain(y: 113, height: 1832)
        let carousel = CGRect(x: 2179, y: 179, width: 519, height: 415)
        nodes[0] = .init(role: "AXGroup", frame: carousel)
        nodes.insert(.init(role: "AXImage", frame: CGRect(x: 2180, y: 180, width: 318, height: 413)), at: 0)
        let point = CGPoint(x: 2300, y: 400)
        let bounds = try XCTUnwrap(ArticleBounds(nodes: nodes))
        bounds.apply(to: &nodes, next: CGRect(x: 2115, y: 720, width: 599, height: 2458), point: point)
        var path = ElementPath(nodes: nodes, point: point, bounds: viewport).choosingSmart()
        XCTAssertEqual(path.selected?.height, 607)
        XCTAssertEqual(path.depths, [0,1,2,4,5])
        path.move(by: -1)
        XCTAssertEqual(path.selected, carousel)
    }

    func testIgnoresUnrelatedRowsAndInvalidBoundaries() throws {
        var nodes = chain(y: 113, height: 1832)
        let bounds = try XCTUnwrap(ArticleBounds(nodes: nodes))
        let original = nodes.map(\.frame)
        for (x,y,w) in [(2125,720,599), (2115,720,450), (2115,120,599), (2115,1960,599), (2115,155,599)] {
            bounds.apply(to: &nodes, next: CGRect(x:x,y:y,width:w,height:300), point: CGPoint(x:2200,y:160))
            XCTAssertEqual(nodes.map(\.frame), original)
        }
        XCTAssertNil(ArticleBounds(nodes: Array(nodes.prefix(4))))
        nodes[1].subrole = nil
        XCTAssertNil(ArticleBounds(nodes: nodes))
    }
}

extension ArticleBoundsTests {
    private func linkedQuote(y: CGFloat, leaf: [ElementPath.Node]) -> [ElementPath.Node] {
        let card = CGRect(x: 2142, y: y, width: 598, height: 692)
        let quote = CGRect(x: 2206, y: y + 92, width: 518, height: 556)
        return leaf + [
            .init(role: "AXLink", frame: quote, children: 9),
            .init(role: "AXGroup", frame: CGRect(x: 2206, y: y + 92, width: 518, height: 1165), children: 2),
            .init(role: "AXGroup", frame: card, subrole: "AXDocumentArticle"),
            .init(role: "AXWebArea", frame: viewport)
        ]
    }

    func testLinkedQuoteSkipsBothInflatedWrappers() {
        let image = CGRect(x: 2207, y: 274, width: 516, height: 374)
        var nodes = linkedQuote(y: 1, leaf: [
            .init(role: "AXImage", frame: image),
            .init(role: "AXGroup", frame: image),
            .init(role: "AXGroup", frame: image),
            .init(role: "AXLink", frame: CGRect(x: 2207, y: 274, width: 516, height: 983))
        ])
        let point = CGPoint(x: 2380, y: 410)
        ArticleBounds.normalize(&nodes, point: point) { _ in nil }
        var path = ElementPath(nodes: nodes, point: point, bounds: viewport).choosingSmart()
        XCTAssertEqual(path.depths, [0, 4, 6, 7])
        XCTAssertEqual(path.selectedDepth, 6)
        path.move(by: -1)
        XCTAssertEqual(path.selected, CGRect(x: 2206, y: 93, width: 518, height: 556))
        path.move(by: -1)
        XCTAssertEqual(path.selected, image)
        path.move(by: 1)
        XCTAssertEqual(path.selectedDepth, 4)
    }

    func testQuoteTextStopsAtMediaBeforeAndAfterScrolling() {
        for y: CGFloat in [1, 695] {
            let text = CGRect(x: 2219, y: y + 158, width: 485, height: 179)
            var nodes = linkedQuote(y: y, leaf: [.init(role: "AXStaticText", frame: text)])
            let point = CGPoint(x: 2300, y: y + 168)
            ArticleBounds.normalize(&nodes, point: point) { index in
                XCTAssertEqual(index, 0)
                return .init(role: "AXLink", frame: CGRect(x: 2207, y: y + 273, width: 516, height: 983))
            }
            XCTAssertEqual(nodes[0].frame?.height, 115)
            let path = ElementPath(nodes: nodes, point: point, bounds: viewport).choosingSmart()
            XCTAssertEqual(path.depths, [0, 1, 3, 4])
        }
    }

    func testQuoteTextStopsAtCenteredPortraitMedia() {
        let text = CGRect(x: 2219, y: 309, width: 478, height: 159)
        let quote = CGRect(x: 2206, y: 243, width: 518, height: 693)
        let point = CGPoint(x: 2300, y: 330)
        for role in ["AXLink", "AXImage", "AXVideo", "AXGroup"] {
            var nodes: [ElementPath.Node] = [
                .init(role: "AXStaticText", frame: text),
                .init(role: "AXLink", frame: quote, children: 9),
                .init(role: "AXGroup", frame: CGRect(x: 2206, y: 243, width: 518, height: 2561)),
                .init(role: "AXGroup", frame: CGRect(x: 2142, y: 157, width: 598, height: 823),
                      subrole: "AXDocumentArticle"),
                .init(role: "AXWebArea", frame: viewport)
            ]
            let media = CGRect(x: 2273, y: 424, width: 384, height: role == "AXLink" ? 2379 : 511)
            ArticleBounds.normalize(&nodes, point: point) { _ in .init(role: role, frame: media) }
            var path = ElementPath(nodes: nodes, point: point, bounds: viewport).choosingSmart()
            path.move(by: -1)
            XCTAssertEqual(path.selected, quote)
            path.move(by: -1)
            XCTAssertEqual(path.selected, CGRect(x: 2219, y: 309, width: 478, height: 115), role)
        }
    }

    func testQuoteTextIgnoresSmallOrOffCenterMedia() {
        let text = CGRect(x: 2219, y: 159, width: 485, height: 179)
        for frame in [CGRect(x: 2435, y: 274, width: 60, height: 60),
                      CGRect(x: 2365, y: 274, width: 200, height: 200),
                      CGRect(x: 2273, y: 274, width: 384, height: 40),
                      CGRect(x: 2207, y: 274, width: 384, height: 374)] {
            var nodes = linkedQuote(y: 1, leaf: [.init(role: "AXStaticText", frame: text)])
            ArticleBounds.normalize(&nodes, point: CGPoint(x: 2300, y: 200)) { _ in
                .init(role: "AXImage", frame: frame)
            }
            XCTAssertEqual(nodes[0].frame, text)
        }
    }

    func testQuoteTextPreservedWhenNextElementIsUncertain() {
        let text = CGRect(x: 2219, y: 159, width: 485, height: 179)
        let box = CGRect(x: 2207, y: 274, width: 516, height: 374)
        let cases: [ElementPath.Node?] = [
            nil, .init(role: "AXButton", frame: box),
            .init(role: "AXImage", frame: CGRect(x: 2207, y: 274, width: 60, height: 60)),
            .init(role: "AXGroup", frame: box.offsetBy(dx: 0, dy: -100)),
            .init(role: "AXLink", frame: box.offsetBy(dx: 0, dy: 70))
        ]
        for next in cases {
            var nodes = linkedQuote(y: 1, leaf: [.init(role: "AXStaticText", frame: text)])
            ArticleBounds.normalize(&nodes, point: CGPoint(x: 2300, y: 200)) { _ in next }
            XCTAssertEqual(nodes[0].frame, text)
        }
    }
}

extension ArticleBoundsTests {
    func testFindsFollowingRowAcrossRetainedFeedPages() {
        let feed = Array(0..<200)
        for row in [0, 62, 63, 64, 127, 180, 198, 199, 250] {
            let next = ArticleBounds.sibling(onlyOther: false, matches: { $0 == row }) { start, count in
                Array(feed.dropFirst(start).prefix(count))
            }
            XCTAssertEqual(next, row < 199 ? row + 1 : nil, "row \(row)")
        }
    }

    func testPageBoundaryRejectsShiftedOrUnavailableRows() {
        for pair: [Int]? in [nil, [63], [64, 65]] {
            let next = ArticleBounds.sibling(onlyOther: false, matches: { $0 == 63 }) { start, count in
                if start == 0 { return Array(0..<count) }
                XCTAssertEqual(start, 63)
                XCTAssertEqual(count, 2)
                return pair
            }
            XCTAssertNil(next)
        }
    }

    func testSiblingLookupStopsWhenPageBudgetExpires() {
        var reads = 0
        let next = ArticleBounds.sibling(onlyOther: false, matches: { $0 == 180 }) { start, count -> [Int]? in
            reads += 1
            guard reads == 1 else { return nil }
            return Array(start..<(start + count))
        }
        XCTAssertNil(next)
        XCTAssertEqual(reads, 2)
    }

    func testOnlyOtherRequiresExactlyTwoChildren() {
        for children in [[1], [1, 2], [2, 1], [1, 2, 3]] {
            let other = ArticleBounds.sibling(onlyOther: true, matches: { $0 == 1 }) { start, count in
                XCTAssertEqual(start, 0)
                return Array(children.prefix(count))
            }
            XCTAssertEqual(other, children.count == 2 ? 2 : nil)
        }
    }
}
