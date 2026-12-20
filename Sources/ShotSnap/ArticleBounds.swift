import ApplicationServices
import Foundation

/// Some web feeds report a cumulative height for each article and its wrapper.
/// A following row in the same column gives us an independent lower boundary.
struct ArticleBounds {
    let article: Int
    let row: Int
    var parent: Int { row + 1 }

    init?(nodes: [ElementPath.Node]) {
        guard let article = nodes.lastIndex(where: { $0.subrole == "AXDocumentArticle" }),
              let frame = nodes[article].frame,
              nodes.dropFirst(article + 1).contains(where: { $0.role == "AXWebArea" }) else { return nil }

        var row = article
        while row + 1 < nodes.count {
            let outer = nodes[row + 1]
            guard outer.role == "AXGroup", outer.children == 1, let box = outer.frame,
                  abs(box.minY - frame.minY) <= 2, Self.aligned(frame, box) else { break }
            row += 1
        }
        guard row + 1 < nodes.count, let parent = nodes[row + 1].frame,
              ["AXGroup", "AXList"].contains(nodes[row + 1].role),
              (nodes[row + 1].children ?? 0) > 1, Self.aligned(frame, parent) else { return nil }
        self.article = article
        self.row = row
    }

    /// Read bounded pages until the caller stops supplying them. When the
    /// match ends a page, re-read the pair together in case the feed shifted.
    static func sibling<Row>(onlyOther: Bool, matches: (Row) -> Bool,
                             page: (Int, Int) -> [Row]?) -> Row? {
        let count = onlyOther ? 3 : 64
        var offset = 0
        while let rows = page(offset, count) {
            if onlyOther {
                guard rows.count == 2, let index = rows.firstIndex(where: matches) else { return nil }
                return rows[1 - index]
            }
            if let index = rows.firstIndex(where: matches) {
                if index + 1 < rows.count { return rows[index + 1] }
                guard rows.count == count, let pair = page(offset + index, 2),
                      pair.count == 2, matches(pair[0]) else { return nil }
                return pair[1]
            }
            guard rows.count == count else { return nil }
            offset += count
        }
        return nil
    }

    private static func aligned(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 4 && abs(a.maxX - b.maxX) <= 4
    }

    func apply(to nodes: inout [ElementPath.Node], next: CGRect, point: CGPoint) {
        guard let frame = nodes[article].frame, frame.contains(point),
              Self.aligned(frame, next), next.height >= 32,
              next.minY - frame.minY >= 32, point.y < next.minY else { return }
        nodes[article].verifiedArticleBounds = true
        guard frame.maxY - next.minY > 8 else { return }
        // Keep borders and rounding differences intact on correctly sized rows.
        // Clip transparent single-child wrappers too so scrolling up cannot
        // select the original oversized rectangle again.
        for i in article...row {
            guard let box = nodes[i].frame, box.maxY > next.minY else { continue }
            nodes[i].frame = CGRect(x: box.minX, y: box.minY, width: box.width, height: next.minY - box.minY)
        }
    }

    // A quote can also be exposed as a link inside a group, with no
    // nested article role. Use the link only if its enclosing group
    // starts at the same position and the link fits inside the post.
    private static func normalizeQuote(_ nodes: inout [ElementPath.Node], article: Int,
                                       point: CGPoint, nextSibling: (Int) -> ElementPath.Node?) {
        guard article >= 2, let card = nodes[article].frame else { return }
        let group = article - 1
        let link = group - 1
        guard nodes[group].role == "AXGroup", nodes[link].role == "AXLink",
              let wrapper = nodes[group].frame, let quote = nodes[link].frame,
              quote.width >= 80, quote.height >= 32, quote.contains(point),
              card.insetBy(dx: -2, dy: -2).contains(quote),
              aligned(wrapper, quote), abs(wrapper.minY - quote.minY) <= 2,
              wrapper.maxY >= quote.maxY - 2 else { return }

        // Equal bounds are collapsed by ElementRanking. Compare raw frames
        // before clipping so scrolling cannot add extra navigation steps.
        if wrapper.maxY > quote.maxY + 8 { nodes[group].frame = quote }
        guard link > 0 else { return }
        let child = link - 1
        guard let box = nodes[child].frame, box.contains(point),
              box.minY >= quote.minY - 2, box.minX >= quote.minX - 2,
              box.maxX <= quote.maxX + 2 else { return }

        if nodes[child].role == "AXStaticText" {
            guard box.height >= 32, let next = nextSibling(child),
                  ["AXLink", "AXGroup", "AXImage", "AXVideo"].contains(next.role),
                  let media = next.frame, media.height >= 32,
                  media.minY >= box.minY + 12, media.minY + 32 <= quote.maxY,
                  media.minY < box.maxY - 2, point.y < media.minY else { return }
            // Portrait media can have equal gutters. Check the portion inside
            // the quote because Safari may inflate the enclosing link's height.
            let centered = abs(media.midX - quote.midX) <= 4 &&
                media.width >= max(128, quote.width * 0.5) && media.width <= quote.width &&
                media.intersection(quote).height >= 96
            guard aligned(media, quote) || centered else { return }
            nodes[child].frame = CGRect(x: box.minX, y: box.minY, width: box.width,
                                        height: media.minY - box.minY)
        } else if ["AXLink", "AXGroup"].contains(nodes[child].role),
                  box.maxY > quote.maxY + 8 {
            let clipped = box.intersection(quote)
            guard clipped.height >= 32 else { return }
            nodes[child].frame = clipped
        }
    }

    /// A portrait player can sit inside a full-column group with the same
    /// vertical edges. Never infer those edges from viewport-clipped frames.
    static func filterMediaWrapper(_ nodes: inout [ElementPath.Node], point: CGPoint,
                                   sibling: (Int) -> ElementPath.Node?) {
        guard let article = nodes.firstIndex(where: { $0.article }), article >= 2,
              nodes[article].frame?.contains(point) == true,
              !nodes[..<article].contains(where: { $0.role == "AXTabGroup" }) else { return }
        for i in 1..<article {
            let wrapper = nodes[i]
            guard wrapper.role == "AXGroup", (wrapper.subrole ?? "").isEmpty,
                  wrapper.children == 1 || wrapper.children == 2,
                  let box = wrapper.frame, let media = nodes[i - 1].frame,
                  media.contains(point), media.width >= 80, media.height >= 80,
                  box.width > media.width + 4, box.minX <= media.minX + 2,
                  box.maxX >= media.maxX - 2, abs(box.minY - media.minY) <= 2,
                  abs(box.maxY - media.maxY) <= 2 else { continue }

            // Safari sometimes exposes only a stack of coincident anonymous
            // groups for a portrait video, without an AXVideo role.
            let stack = nodes[..<i].reversed().prefix { $0.frame == media }
            let player = stack.count >= 3 && media.height > media.width &&
                stack.allSatisfy { $0.role == "AXGroup" && ($0.subrole ?? "").isEmpty && ($0.children ?? 0) >= 2 }
            guard player || stack.contains(where: { ["AXVideo", "AXImage"].contains($0.role) }) else { continue }
            if wrapper.children == 2 {
                // Only discard a second child if it is an overlay on the media.
                guard let other = sibling(i - 1), let rect = other.frame,
                      media.insetBy(dx: -2, dy: -2).contains(rect),
                      ["AXGroup", "AXButton", "AXSlider"].contains(other.role) else { continue }
            }
            nodes[i].mediaWrapper = true
            return
        }
    }

    // Work from the feed inward. A quoted article has a link around it
    // instead of a following feed row of its own.
    static func normalize(_ nodes: inout [ElementPath.Node], point: CGPoint,
                          nextSibling: (Int) -> ElementPath.Node?) {
        guard nodes.contains(where: { $0.role == "AXWebArea" }) else { return }
        if let feed = ArticleBounds(nodes: nodes), let next = nextSibling(feed.row),
           next.role == nodes[feed.row].role, let frame = next.frame {
            feed.apply(to: &nodes, next: frame, point: point)
        }

        let articles = nodes.indices.filter { nodes[$0].subrole == "AXDocumentArticle" }
        for (inner, outer) in zip(articles, articles.dropFirst()).reversed() {
            guard inner + 1 < outer, nodes[inner + 1].role == "AXLink",
                  let link = nodes[inner + 1].frame, let frame = nodes[inner].frame,
                  let parent = nodes[outer].frame, parent.insetBy(dx: -2, dy: -2).contains(link),
                  link.contains(point), frame.contains(point), aligned(frame, link),
                  abs(frame.minY - link.minY) <= 4, link.height >= 32,
                  frame.maxY > link.maxY + 8 else { continue }
            nodes[inner].frame = link
            nodes[inner].verifiedArticleBounds = true
        }

        // Safari video players can expose a tiny, empty hit target inside
        // a multi-page AXApplicationGroup. Restore the player before ranking.
        guard let article = articles.first, article > 0,
              let card = nodes[article].frame, card.contains(point) else { return }
        normalizeQuote(&nodes, article: article, point: point, nextSibling: nextSibling)
        let player = article - 1
        guard nodes[player].subrole == "AXApplicationGroup", let box = nodes[player].frame,
              box.contains(point), box.minY >= card.minY, box.minX >= card.minX - 2,
              box.maxX <= card.maxX + 2, box.width >= 80, box.maxY > card.maxY + 8 else { return }

        let bottom: CGFloat
        if let next = nextSibling(player), let below = next.frame,
           below.minY <= card.maxY, below.minX <= box.midX, below.maxX >= box.midX {
            bottom = below.minY
        } else if nodes[article].verifiedArticleBounds &&
                    article + 1 < nodes.count && nodes[article + 1].role == "AXLink" {
            // A quoted video can be the last child of its enclosing link.
            bottom = card.maxY
        } else {
            return
        }
        guard bottom - box.minY >= 32, point.y < bottom else { return }
        nodes[player].frame = CGRect(x: box.minX, y: box.minY, width: box.width, height: bottom - box.minY)
    }
}

extension ElementPicker {
    func correctArticleBounds(_ nodes: inout [ElementPath.Node], elements: [AXUIElement], point: CGPoint) {
        ArticleBounds.normalize(&nodes, point: point) { index in
            Self.nextSibling(of: elements[index], in: elements[index + 1])
        }
        ArticleBounds.filterMediaWrapper(&nodes, point: point) { index in
            Self.nextSibling(of: elements[index], in: elements[index + 1], onlyOther: true)
        }
    }

    private static func nextSibling(of element: AXUIElement, in parent: AXUIElement,
                                    onlyOther: Bool = false) -> ElementPath.Node? {
        guard !Task.isCancelled else { return nil }
        AXUIElementSetMessagingTimeout(parent, 0.012)
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(22))
        let sibling: AnyObject? = ArticleBounds.sibling(onlyOther: onlyOther, matches: { CFEqual($0, element) }) { offset, count in
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
            var output: CFArray?
            guard AXUIElementCopyAttributeValues(parent, kAXChildrenAttribute as CFString,
                                                 offset, count, &output) == .success else { return nil }
            return output as? [AnyObject]
        }
        guard let sibling, !Task.isCancelled, CFGetTypeID(sibling) == AXUIElementGetTypeID() else { return nil }
        let next = sibling as! AXUIElement
        AXUIElementSetMessagingTimeout(next, 0.012)
        let keys = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute] as CFArray
        var attributes: CFArray?
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXUIElementCopyMultipleAttributeValues(next, keys, [], &attributes) == .success,
              let values = attributes as? [AnyObject], values.count == 3,
              let role = values[0] as? String,
              CFGetTypeID(values[1]) == AXValueGetTypeID(), CFGetTypeID(values[2]) == AXValueGetTypeID(),
              AXValueGetValue(values[1] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(values[2] as! AXValue, .cgSize, &size),
              origin.x.isFinite, origin.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        return .init(role: role, frame: CGRect(origin: origin, size: size))
    }
}
