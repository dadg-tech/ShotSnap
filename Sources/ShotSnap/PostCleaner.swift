import CoreGraphics
import Foundation
import os
import Vision

/// On-device, zero-idle-RAM social post cleaner (Twitter/X, Threads, etc.).
/// Pipeline:
/// 1. Detect & crop full-height vertical column dividers separating left/right sidebars (Trending/NFL/nav).
/// 2. Detect & crop top feed banners ("Показать 36 постов", "Show N posts", "New posts") + clipped posts above.
/// 3. Detect & crop bottom engagement/stats bars (Views/Likes/Reposts OR Y-grouped icon+counter rows like "💬 42  🔁 12  ♡ 757").
enum PostCleaner {
    private static let topBannerLabels: Set<String> = [
        "new posts", "new post", "see new posts", "новые посты"
    ]

    private static let footerLabels: Set<String> = [
        "translate post", "show more", "show this thread", "post your reply",
        "read more", "copy link", "перевести пост", "показать больше",
        "upvote", "downvote", "repost", "share", "send", "comment", "comments",
        "insights", "see more", "поделиться", "комментировать", "нравится"
    ]

    private static let warmup = VisionWarmup()
    private static let captureLog = Logger(subsystem: "tech.dadg.ShotSnap", category: "capture")

    static var isWarm: Bool { warmup.isReady }

    static func warmUp(onReady: (@Sendable (Bool) -> Void)? = nil) {
        guard warmup.begin(onReady) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let start = DispatchTime.now().uptimeNanoseconds
            let success = autoreleasepool {
                guard let context = CGContext(
                    data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ) else { return false }
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
                guard let image = context.makeImage() else { return false }

                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["ru-RU", "en-US"]
                request.usesLanguageCorrection = false
                do {
                    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                    return true
                } catch {
                    return false
                }
            }
            let durationMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            captureLog.debug("visionWarmupMs=\(durationMs, privacy: .public) success=\(success, privacy: .public)")
            warmup.finish(success: success)
        }
    }

    /// True if an observation looks like a compact social counter, optionally prefixed by a
    /// misread icon glyph (e.g. "42", "1.2K", "O 42", "t7 12", "© 757", "042", "75T").
    private static func isCounterLike(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 10 else { return false }
        // Must not be a timestamp like "0:02 / 0:06" or "12:34"
        if trimmed.contains(":") || trimmed.contains("/") { return false }

        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard tokens.count <= 2, let candidate = tokens.last, candidate.count <= 7 else { return false }
        if tokens.count == 2 {
            let prefix = tokens[0]
            // Quarter labels like "Q1 2026" are not icon-prefixed counters.
            guard prefix.count <= 2, !["q1", "q2", "q3", "q4"].contains(prefix.lowercased()) else { return false }
        }

        var digits = 0
        for ch in candidate.unicodeScalars {
            if ch.value >= 48 && ch.value <= 57 {
                digits += 1
            } else if ch == "." || ch == "," || ch == "K" || ch == "k" || ch == "M" || ch == "m" || ch == "B" || ch == "b" {
                continue
            } else {
                return false
            }
        }
        return digits > 0
    }

    private static func isTopBannerText(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return topBannerLabels.contains(lower)
            || lower.range(of: #"^(?:показать|show)\s+\d+\s+(?:пост(?:а|ов|ы)?|posts?|repl(?:y|ies)?)\b"#, options: .regularExpression) != nil
    }

    private static func isFooterKeywordLine(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if footerLabels.contains(lower) { return true }
        let statPattern = #"^\d[\d.,\s]*[kmb]?\s+(?:views?|likes?|reposts?|retweets?|quotes?|bookmarks?|comments?|upvotes?|shares?|impressions?|reactions?|просмотр\w*|лайк\w*|репост\w*|цитат\w*|заклад\w*|ответ\w*|комментари\w*|реакци\w*|поделил\w*)\b"#
        if lower.range(of: statPattern, options: .regularExpression) != nil { return true }
        return lower.contains("·")
            && lower.range(of: #"(?:\b(?:am|pm)\b|\d:\d\d)"#, options: .regularExpression) != nil
    }

    /// Trims accidental left/right sidebar columns separated by Twitter/X's crisp 1px vertical divider.
    static func cropSidebarDividers(from image: CGImage) -> CGImage {
        let rect = sidebarCropRect(from: image)
        guard rect.width < CGFloat(image.width) else { return image }
        return image.cropping(to: rect) ?? image
    }

    private static func sidebarCropRect(from image: CGImage) -> CGRect {
        let w = image.width
        let h = image.height
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        guard w >= 320, h >= 200 else { return bounds }

        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bytesPerRow = w * 4
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let ptr = ctx.data else {
            return bounds
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = ptr.assumingMemoryBound(to: UInt8.self)

        @inline(__always)
        func lum(_ x: Int, _ y: Int) -> Int {
            let i = y * bytesPerRow + x * 4
            return (Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2])) / 3
        }

        let rowStep = max(1, h / 240)
        let sampledRows = (h + rowStep - 1) / rowStep
        let edgeDepth = min(24, h / 20)

        func isDividerColumn(_ x: Int) -> Bool {
            guard x >= 2, x < w - 2 else { return false }

            func polarity(at y: Int) -> Int {
                let c = lum(x, y)
                let l = lum(x - 2, y)
                let r = lum(x + 2, y)
                guard abs(l - r) <= 8 else { return 0 }
                if l - c >= 3 && r - c >= 3 { return -1 }
                if c - l >= 4 && c - r >= 4 { return 1 }
                return 0
            }

            func reachesEdge(_ band: Range<Int>, sign: Int) -> Bool {
                var hits = 0
                for y in band where polarity(at: y) == sign { hits += 1 }
                return hits * 4 >= band.count * 3
            }

            for sign in [-1, 1] {
                let reachesTop = reachesEdge(2..<edgeDepth, sign: sign)
                let reachesBottom = reachesEdge((h - edgeDepth)..<(h - 2), sign: sign)
                guard reachesTop || reachesBottom else { continue }

                var hits = 0
                var first = h
                var last = 0
                for y in stride(from: 0, to: h, by: rowStep) where polarity(at: y) == sign {
                    if hits == 0 { first = y }
                    last = y
                    hits += 1
                }
                guard hits * 100 >= sampledRows * 88 else { continue }

                func isBackground(_ rows: StrideTo<Int>, nextTo line: Int) -> Bool {
                    let background = (lum(x - 2, line) + lum(x + 2, line)) / 2
                    return rows.allSatisfy { abs(lum(x, $0) - background) <= 8 }
                }

                // A header can interrupt a divider on one edge; an avatar cannot.
                if reachesTop && (reachesBottom || isBackground(stride(from: last + rowStep, to: h, by: rowStep), nextTo: last)) {
                    return true
                }
                if reachesBottom && isBackground(stride(from: 0, to: first, by: rowStep), nextTo: first) {
                    return true
                }
            }
            return false
        }

        var cropLeft = 0
        var cropRight = w

        // Right sidebar divider (e.g. Trending / NFL column)
        let rightMinX = Int(Double(w) * 0.58)
        let rightMaxX = Int(Double(w) * 0.96)
        if rightMaxX > rightMinX {
            for x in stride(from: rightMinX, through: rightMaxX, by: 1) {
                if isDividerColumn(x) {
                    cropRight = max(rightMinX, x - 2)
                    break
                }
            }
        }

        // Left navigation divider (e.g. Home / Explore column)
        let leftMinX = Int(Double(w) * 0.04)
        let leftMaxX = Int(Double(w) * 0.36)
        if leftMaxX > leftMinX {
            for x in stride(from: leftMaxX, through: leftMinX, by: -1) {
                if isDividerColumn(x) {
                    cropLeft = min(leftMaxX, x + 3)
                    break
                }
            }
        }

        let newW = cropRight - cropLeft
        guard newW >= Int(Double(w) * 0.52), newW < w - 12 else {
            return bounds
        }
        return CGRect(x: cropLeft, y: 0, width: newW, height: h)
    }

    private struct RecognizedLine {
        let text: String
        let topY: Int
        let bottomY: Int
        let midX: CGFloat
        var midY: Int { (topY + bottomY) / 2 }
    }

    private static func recognizeLines(in image: CGImage, stripRect: CGRect) -> [RecognizedLine] {
        guard let strip = image.cropping(to: stripRect) else { return [] }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["ru-RU", "en-US"]
        req.usesLanguageCorrection = false
        req.minimumTextHeight = 0.025

        let handler = VNImageRequestHandler(cgImage: strip, options: [:])
        do {
            try handler.perform([req])
        } catch {
            return []
        }

        var lines: [RecognizedLine] = []
        let baseY = Int(stripRect.origin.y)
        let stripH = stripRect.height

        for obs in req.results ?? [] {
            guard let candidate = obs.topCandidates(1).first else { continue }
            let topY = baseY + Int(floor((1.0 - obs.boundingBox.maxY) * stripH))
            let botY = baseY + Int(ceil((1.0 - obs.boundingBox.minY) * stripH))
            lines.append(RecognizedLine(
                text: candidate.string,
                topY: topY,
                bottomY: botY,
                midX: obs.boundingBox.midX
            ))
        }
        return lines
    }

    /// Full social-post chrome cleaner: sidebars + top feed banner + bottom engagement bar.
    static func cleanPost(from image: CGImage, scaleFactor: CGFloat) -> CGImage {
        let rect = computeCleanCropRect(from: image, scaleFactor: scaleFactor)
        guard rect.size != CGSize(width: image.width, height: image.height) else { return image }
        return image.cropping(to: rect) ?? image
    }

    static func computeCleanCropRect(from image: CGImage, scaleFactor: CGFloat) -> CGRect {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let sidebarRect = sidebarCropRect(from: image)
        let sideTrimmed: CGImage
        if sidebarRect != bounds, let cropped = image.cropping(to: sidebarRect) {
            sideTrimmed = cropped
        } else {
            sideTrimmed = image
        }
        let left = sideTrimmed.width == image.width ? 0 : sidebarRect.minX
        let sideBounds = CGRect(x: left, y: 0, width: CGFloat(sideTrimmed.width), height: CGFloat(sideTrimmed.height))
        let w = sideTrimmed.width
        let h = sideTrimmed.height
        guard w >= 240, h >= 150 else { return sideBounds }

        let scale = max(1.0, scaleFactor)
        var cropTop = 0
        var cropBottom = h

        // --- 1. Top feed banner ("Показать 36 постов", "Show N posts", partial post above) ---
        let topStripH = Int(ceil(CGFloat(h) * 0.22))
        let topLines = recognizeLines(in: sideTrimmed, stripRect: CGRect(x: 0, y: 0, width: w, height: topStripH))
        if let banner = topLines.first(where: { isTopBannerText($0.text) }) {
            // Cut halfway between the banner bottom and the start of the post header below it.
            let belowLines = topLines
                .filter { $0.topY > banner.bottomY + 4 }
                .sorted { $0.topY < $1.topY }
            let candidateTop: Int
            if let nextLine = belowLines.first {
                let midGap = (banner.bottomY + nextLine.topY) / 2
                candidateTop = max(banner.bottomY + 6, min(nextLine.topY - Int(round(8.0 * scale)), midGap))
            } else {
                candidateTop = banner.bottomY + Int(round(8.0 * scale))
            }
            let maxTopCrop = Int(Double(h) * 0.24)
            if candidateTop > 8 && candidateTop <= maxTopCrop {
                cropTop = candidateTop
            }
        }

        // --- 2. Bottom engagement/stats bar (keywords OR Y-grouped icon+counter rows) ---
        let botStripH = Int(ceil(CGFloat(h) * 0.22))
        let botStartY = h - botStripH
        let botLines = recognizeLines(in: sideTrimmed, stripRect: CGRect(x: 0, y: botStartY, width: w, height: botStripH))

        var footerCutY: Int?

        // (a) Explicit footer stats, standalone UI labels, or timestamp metadata.
        for line in botLines where isFooterKeywordLine(line.text) {
            if let cur = footerCutY { footerCutY = min(cur, line.topY) } else { footerCutY = line.topY }
        }

        // (b) Y-grouped counter rows (handles Twitter's separate icon+number observations: "O 42", "t7 12", "© 757")
        let rowTolerance = max(12, Int(ceil(CGFloat(h) * 0.025)))
        let counterLines = botLines.filter { isCounterLike($0.text) }
        var rowGroups: [[RecognizedLine]] = []
        for item in counterLines.sorted(by: { $0.midY < $1.midY }) {
            if let idx = rowGroups.firstIndex(where: { abs($0[0].midY - item.midY) <= rowTolerance }) {
                rowGroups[idx].append(item)
            } else {
                rowGroups.append([item])
            }
        }
        for group in rowGroups {
            // Require separated counters in the bottom half of the strip, with no prose on the baseline.
            guard group.count >= 2 else { continue }
            let minX = group.lazy.map(\.midX).min() ?? 0
            let maxX = group.lazy.map(\.midX).max() ?? 0
            let rowTop = group.dropFirst().reduce(group[0].topY) { min($0, $1.topY) }
            guard maxX - minX >= 0.18, rowTop >= botStartY + botStripH / 2 else { continue }
            let baselineY = group[0].midY
            guard !botLines.contains(where: {
                abs($0.midY - baselineY) <= rowTolerance && !isCounterLike($0.text)
            }) else { continue }
            if let cur = footerCutY { footerCutY = min(cur, rowTop) } else { footerCutY = rowTop }
        }

        if let cutY = footerCutY {
            let cutMargin = Int(round(8.0 * scale))
            let proposedBottom = max(0, cutY - cutMargin)
            let minAllowedBottom = cropTop + max(120, Int(ceil(CGFloat(h - cropTop) * 0.62)))
            if proposedBottom >= minAllowedBottom && proposedBottom < h - 8 {
                cropBottom = proposedBottom
            }
        }

        let newH = cropBottom - cropTop
        guard newH >= 120, (cropTop > 0 || cropBottom < h) else {
            return sideBounds
        }
        return CGRect(x: left, y: CGFloat(cropTop), width: CGFloat(w), height: CGFloat(newH))
    }
}

/// One owner runs Vision. Callbacks run outside the lock, including on failure.
final class VisionWarmup: Sendable {
    typealias Completion = @Sendable (Bool) -> Void
    private enum State {
        case cold, warming([Completion]), ready, failed(until: ContinuousClock.Instant)
    }
    private let state = OSAllocatedUnfairLock(initialState: State.cold)

    var isReady: Bool {
        state.withLock {
            if case .ready = $0 { return true }
            return false
        }
    }

    func begin(_ callback: Completion?, now: ContinuousClock.Instant = .now) -> Bool {
        let result = state.withLock { state -> (start: Bool, immediate: Bool?) in
            switch state {
            case .ready: return (false, true)
            case .failed(let until) where now < until: return (false, false)
            case .warming(var callbacks):
                if let callback {
                    callbacks.append(callback)
                    state = .warming(callbacks)
                }
                return (false, nil)
            case .cold, .failed:
                state = .warming(callback.map { [$0] } ?? [])
                return (true, nil)
            }
        }
        if let success = result.immediate { callback?(success) }
        return result.start
    }

    func finish(success: Bool, now: ContinuousClock.Instant = .now) {
        let callbacks = state.withLock { state -> [Completion] in
            guard case let .warming(callbacks) = state else { return [] }
            state = success ? .ready : .failed(until: now.advanced(by: .seconds(5)))
            return callbacks
        }
        for callback in callbacks { callback(success) }
    }
}
