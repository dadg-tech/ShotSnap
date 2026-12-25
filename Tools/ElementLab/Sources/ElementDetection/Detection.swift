import CoreGraphics
import Foundation
import Vision

/// Original image pixels, origin at the top left. No view coordinates or AX roles.
public struct Candidate: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case post, content, attachment, photo, paragraph, screenshot, manual
    }
    public let kind: Kind
    public let rect: CGRect

    public init(_ kind: Kind, _ rect: CGRect) {
        self.kind = kind
        self.rect = rect.integral
    }
}

public struct Detection: Sendable {
    public let bounds: CGRect
    public let elements: [Candidate]
    public let textAvailable: Bool

    public init(image: CGImage, readText: Bool = true) {
        bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let lines = readText ? TextLayout.lines(in: image) : nil
        textAvailable = lines != nil
        let posts = Feed(image)?.candidates(lines: lines ?? []) ?? []
        elements = posts + TextLayout.paragraphs(lines ?? [], bounds: bounds)
    }

    /// The default is the clean post under the tap. Other steps are strictly
    /// nested, so expanding a paragraph never switches to an adjacent post.
    public func selection(at point: CGPoint) -> [Candidate] {
        let hits = elements.filter { $0.rect.contains(point) }
        let post = hits.first { $0.kind == .post }
        let clean = hits.first { $0.kind == .content }
        let root = post ?? Candidate(.screenshot, bounds)
        var path = [root]
        for hit in hits.sorted(by: { $0.rect.area > $1.rect.area }) {
            guard let parent = path.last, parent.rect != hit.rect, parent.rect.contains(hit.rect) else { continue }
            path.append(hit)
        }
        if post != nil { path.insert(Candidate(.screenshot, bounds), at: 0) }
        // A tap in the footer should retain the footer.
        if clean == nil, post != nil { return Array(path.prefix(2)) }
        return path
    }

    public func preferredPoint() -> CGPoint {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let posts = elements.filter { $0.kind == .content }
        if let hit = posts.first(where: { $0.rect.contains(center) }) {
            return CGPoint(x: hit.rect.midX, y: hit.rect.midY)
        }
        if let best = posts.min(by: { abs($0.rect.midY - center.y) < abs($1.rect.midY - center.y) }) {
            return CGPoint(x: best.rect.midX, y: best.rect.midY)
        }
        return center
    }

    public static func preferredIndex(in path: [Candidate]) -> Int {
        path.firstIndex { $0.kind == .content } ?? path.firstIndex { $0.kind == .post }
            ?? max(0, path.count - 1)
    }
}

private extension CGRect {
    var area: CGFloat { width * height }
}

struct TextLine {
    let rect: CGRect
    let counter: Bool
}

enum TextLayout {
    /// Like PostCleaner, use Vision geometry and short counters, discarding
    /// the recognized strings immediately. Pixel detection works offline even
    /// when the Vision service is unavailable.
    static func lines(in image: CGImage) -> [TextLine]? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        do { try VNImageRequestHandler(cgImage: image).perform([request]) }
        catch { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        return (request.results ?? []).compactMap { observation in
            let b = observation.boundingBox
            guard b.width * w > 4, b.height * h > 4 else { return nil }
            let rect = CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h)
            let text = observation.topCandidates(1).first?.string ?? ""
            let counter = text.count <= 10 && text.contains(where: \.isNumber)
                && !text.contains(":") && !text.contains("/")
            return TextLine(rect: rect, counter: counter)
        }
    }

    static func paragraphs(_ lines: [TextLine], bounds: CGRect) -> [Candidate] {
        var groups: [CGRect] = []
        for line in lines.sorted(by: { $0.rect.minY < $1.rect.minY }) {
            let rect = line.rect
            guard rect.width > 1.5 * rect.height, !line.counter else { continue }
            if let i = groups.lastIndex(where: { group in
                let gap = rect.minY - group.maxY
                return abs(group.minX - rect.minX) < rect.height &&
                    gap > -rect.height * 0.5 && gap < rect.height * 1.1
            }) {
                groups[i] = groups[i].union(rect)
            } else {
                groups.append(rect)
            }
        }
        return groups.map { Candidate(.paragraph, $0.insetBy(dx: -4, dy: -4).intersection(bounds)) }
    }
}
