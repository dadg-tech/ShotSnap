import CoreGraphics
import Foundation

/// Phone feeds with a solid background and thin edge-to-edge rules.
/// The scan is intentionally conservative. Desktop layouts use text + manual selection.
struct Feed {
    private let width: Int
    private let height: Int
    private let pixels: [UInt8]
    private let background: Int

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        guard w >= 240, h > w, h <= 24_000_000 / w,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let data = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let buffer = data.assumingMemoryBound(to: UInt8.self)
        let edge = stride(from: 0, to: h, by: 8).map { Int(buffer[$0 * w]) }.sorted()
        background = edge[edge.count / 2]
        width = w
        height = h
        pixels = Array(UnsafeBufferPointer(start: buffer, count: w * h))
    }

    private func pixel(_ x: Int, _ y: Int) -> Int { Int(pixels[y * width + x]) }

    private struct Rule {
        let y: Int
        let divider: Bool
    }

    private func rules() -> [Rule] {
        var result: [Rule] = []
        let step = max(1, width / 300)
        let samples = stride(from: 0, to: width, by: step)
        let count = (width + step - 1) / step
        for y in 1..<(height - 1) {
            // Test several positions so that floating buttons obscuring a
            // portion of a rule don't split the post or hide its bottom.
            let probes = [width / 4, width / 2, width * 3 / 4].map { pixel($0, y) }.sorted()
            let tone = probes[1]
            guard (14...95).contains(abs(tone - background)) else { continue }
            var same = 0, above = 0, below = 0
            for x in samples where abs(pixel(x, y) - tone) <= 1 {
                same += 1
                if abs(pixel(x, y - 1) - tone) <= 1 { above += 1 }
                if abs(pixel(x, y + 1) - tone) <= 1 { below += 1 }
            }
            guard same >= count / 2, min(above, below) < count / 5 else { continue }
            let divider = abs(pixel(1, y) - tone) < 3 && abs(pixel(width - 2, y) - tone) < 3
            if let previous = result.last, y - previous.y <= 2, previous.divider == divider { continue }
            result.append(Rule(y: y, divider: divider))
        }
        return result
    }

    func candidates(lines: [TextLine]) -> [Candidate] {
        let rules = rules()
        let dividers = rules.filter(\.divider).map(\.y)
        var found: [Candidate] = []
        for (top, bottom) in zip(dividers, dividers.dropFirst() + [height]) {
            guard bottom - top > width / 4 else { continue }
            // Require an author/avatar in the left gutter. A partial previous
            // post under the pinned navigation bar lacks this signal.
            let avatar = (top + width / 28)..<(top + width / 7)
            let ink = avatar.filter { y in
                stride(from: width / 30, to: width / 8, by: 5).contains { abs(pixel($0, y) - background) > 20 }
            }
            guard ink.count > avatar.count / 4 else { continue }
            let inner = rules.filter { !$0.divider && $0.y > top + width / 14 && $0.y < bottom }.map(\.y)
            var end = bottom
            var contentEnd = bottom
            if bottom < height {
                contentEnd = footerStart(top: top, bottom: bottom, lines: lines) ?? bottom
            } else {
                // A bottom tab bar can hide the next divider. Keep a closed
                // attachment, but do not guess where an unfinished post ends.
                guard let first = inner.first, let last = inner.last, last - first > width / 7,
                      first < height - width / 3, last > height - width / 2 else { continue }
                end = min(height, last + width / 50)
                contentEnd = end
            }
            let full = CGRect(x: 0, y: top + 1, width: width, height: end - top - 1)
            found.append(Candidate(.post, full))
            found.append(Candidate(.content, CGRect(x: 0, y: top + 1, width: width, height: contentEnd - top - 1)))
            let borders = inner.filter { $0 < contentEnd }
            guard let first = borders.first, let last = borders.last, last - first > width / 7 else { continue }
            found.append(Candidate(.attachment, attachment(top: first, bottom: last)))
            if borders.count >= 4 {
                let innerTop = borders[1], innerBottom = borders[borders.count - 2]
                if innerBottom - innerTop > width / 7 {
                    found.append(Candidate(.photo, attachment(top: innerTop, bottom: innerBottom, inset: true)))
                }
            }
        }
        return found
    }

    private func attachment(top: Int, bottom: Int, inset: Bool = false) -> CGRect {
        // Locate the rounded card's vertical edges away from its corners.
        let range = (top + width / 20)..<(bottom - width / 20)
        let left = width * (inset ? 18 : 14) / 100
        let right = width * (inset ? 95 : 99) / 100
        func edge(_ x: Int) -> Bool {
            let samples = stride(from: range.lowerBound, to: range.upperBound, by: max(1, range.count / 20))
            return samples.filter { abs(pixel(x, $0) - background) > 5 }.count * 2 >= Array(samples).count
        }
        let x0 = (left..<(left + width / 12)).first(where: edge) ?? left
        let x1 = (right - width / 6...right).reversed().first(where: edge) ?? right
        return CGRect(x: x0, y: top, width: x1 - x0 + 1, height: bottom - top + 1)
    }

    private func footerStart(top: Int, bottom: Int, lines: [TextLine]) -> Int? {
        // Find a sparse band of separate actions at the very bottom. OCR
        // counters help with small icons, but unlabelled buttons work too.
        let band = (bottom - width * 9 / 100)..<(bottom - width / 60)
        let columns = (0..<width).filter { x in
            band.contains { y in abs(pixel(x, y) - background) > 20 }
        }
        guard let left = columns.first, let right = columns.last, right - left > width / 2 else { return nil }
        let gaps = zip(columns, columns.dropFirst()).filter { $1 - $0 > width / 35 }.count
        let counters = lines.filter { $0.counter && band.contains(Int($0.rect.midY)) }
        guard gaps >= 3 || (gaps >= 2 && counters.count >= 2) else { return nil }
        let firstInk = band.first { y in
            stride(from: width / 6, to: width * 3 / 4, by: 2).contains { abs(pixel($0, y) - background) > 20 }
        }
        guard let start = firstInk, start > top + width / 5 else { return nil }
        return max(band.lowerBound, start - width / 100)
    }
}
