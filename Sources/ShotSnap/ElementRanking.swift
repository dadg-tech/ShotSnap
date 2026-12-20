import Foundation

/// AX reports the hit first, followed by its ancestors. Keep one navigation
/// step per distinct capture and rank each step by its strongest candidate.
struct ElementRanking {
    struct Level {
        let depth: Int
        let rect: CGRect
        var score: Int
        let article: Bool

        func matches(_ other: CGRect) -> Bool {
            abs(rect.minX - other.minX) <= 2 && abs(rect.maxX - other.maxX) <= 2 &&
            abs(rect.minY - other.minY) <= 2 && abs(rect.maxY - other.maxY) <= 2
        }
    }

    private(set) var levels = [Level]()

    var smartDepth: Int? {
        if let article = levels.first(where: { $0.article && $0.score > 0 }) { return article.depth }
        let ranked = levels.sorted { $0.score == $1.score ? $0.depth < $1.depth : $0.score > $1.score }
        guard let best = ranked.first else { return nil }
        let second = ranked.dropFirst().first?.score ?? 0
        return best.score >= 85 || (best.score >= 65 && best.score - second >= 15)
            ? best.depth : levels.first?.depth
    }

    init(nodes: [ElementPath.Node], point: CGPoint, clip: CGRect) {
        // Work inward so an impossible wrapper cannot validate another wrapper.
        // Compare original frames: clipping first can disguise a multi-page link.
        var parent: CGRect?
        var candidates = [Level]()
        for depth in nodes.indices.reversed() {
            let node = nodes[depth]
            if node.mediaWrapper { continue }
            if node.viewport { parent = nil }
            guard let frame = node.frame else { continue }
            let rect = frame.intersection(clip)
            guard rect.contains(point), rect.width >= 4, rect.height >= 4 else { continue }
            if let parent, !node.article, ["AXLink", "AXGroup"].contains(node.role),
               frame.width > parent.width || frame.height > parent.height {
                let overlap = frame.intersection(parent)
                if (overlap.width / frame.width) * (overlap.height / frame.height) < 0.5 {
                    continue
                }
            }
            if node.article || (node.isContainer && rect.width >= 80 && rect.height >= 32) {
                parent = frame
            }
            let height = frame.height.rounded()
            let parentHeight = nodes.dropFirst(depth + 1).lazy.compactMap { $0.frame?.height.rounded() }
                .first { $0 != height }
            let score = node.score(frame: frame, visible: rect, clip: clip, parentHeight: parentHeight)
            candidates.append(Level(depth: depth, rect: rect, score: score, article: node.article))
        }

        for level in candidates.reversed() {
            guard let i = levels.firstIndex(where: { $0.matches(level.rect) }) else {
                levels.append(level)
                continue
            }
            // Prefer the original image over a thin border. For identical bounds
            // keep the article's identity even when a plain group came first.
            if level.article && !levels[i].article && level.score > 0 {
                levels[i] = level
            } else if !levels[i].article {
                levels[i].score = max(levels[i].score, level.score)
            }
        }
    }
}

private extension ElementPath.Node {
    var isContainer: Bool {
        ["AXGroup", "AXRow", "AXCell"].contains(role) &&
        subrole?.hasPrefix("AXLandmark") != true &&
        subrole != "AXApplicationGroup" && subrole != "AXEmptyGroup"
    }

    func score(frame: CGRect, visible: CGRect, clip: CGRect, parentHeight: CGFloat?) -> Int {
        let w = visible.width.rounded(), h = visible.height.rounded()
        let coverage = (100 * w * h / max(1, clip.width * clip.height)).rounded()
        // A confirmed feed boundary lets us select a useful visible fragment
        // without trusting the inflated heights of arbitrary web containers.
        let partial = article && verifiedArticleBounds && h >= 96 && frame.height <= clip.height
        guard article || isContainer, w >= 80, h >= 32, coverage < 85,
              partial || frame.height.rounded() <= h * 2, frame.width.rounded() <= w * 2 else { return 0 }

        var value = article ? 50 : 15
        if w >= 180 && h >= 54 { value += 15 }
        if w >= 240 && h >= 90 && coverage <= 70 { value += 15 }
        if (3...20).contains(children ?? 0) { value += 15 }
        if children == 1 { value -= 15 }
        if mixedChildren == true { value += 20 }
        if peerWidth == true { value += 20 }
        if let parentHeight, parentHeight >= 3 * frame.height.rounded() { value += 10 }
        return min(100, max(0, value))
    }
}
