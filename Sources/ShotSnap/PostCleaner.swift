import CoreGraphics
import Foundation
import Vision

/// On-device, zero-idle-RAM bottom UI stripper for social posts (Twitter/X, Threads, etc.).
/// Uses Vision's `.fast` text recognition only on the bottom strip of a capture to locate
/// engagement/stats bars (Views, Likes, Reposts, Bookmarks, action counters) and crop cleanly above them.
enum PostCleaner {
    private static let footerKeywords: [String] = [
        "views", "view", "likes", "reposts", "retweets", "quotes", "bookmarks",
        "translate post", "show more", "show this thread", "post your reply",
        "read more", "copy link", "last edited",
        "просмотров", "просмотр", "лайков", "лайк", "репостов", "репост",
        "цитат", "закладок", "ответов", "перевести", "показать больше"
    ]

    /// Regex-free check for compact engagement counter rows like "12", "4.2K", "1.3M", "89", "·".
    private static func isCounterToken(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s == "·" || s == "•" || s == "|" { return true }
        var hasDigit = false
        for ch in s.unicodeScalars {
            if ch.value >= 48 && ch.value <= 57 { // 0-9
                hasDigit = true
            } else if ch == "." || ch == "," || ch == "K" || ch == "k" || ch == "M" || ch == "m" || ch == "B" || ch == "b" {
                continue
            } else {
                return false
            }
        }
        return hasDigit
    }

    private static func isFooterLine(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return false }

        // Known engagement / metadata phrases
        for kw in footerKeywords where lower.contains(kw) {
            return true
        }

        // Timestamp + bullet metadata line like "12:34 PM · Dec 20, 2026"
        if lower.contains("·") && (lower.contains(" am") || lower.contains(" pm") || lower.contains(":")) {
            return true
        }

        // Row composed entirely of numeric counters (e.g. "12  45  3.2K  18")
        let tokens = lower.split(whereSeparator: { $0.isWhitespace })
        if tokens.count >= 2 && tokens.allSatisfy({ isCounterToken(String($0)) }) {
            return true
        }

        return false
    }

    /// Crops off detected Twitter/X bottom engagement & stats chrome.
    /// Returns the original image untouched if no footer is detected or if cropping would look unsafe.
    static func stripBottomUI(from image: CGImage, scaleFactor: CGFloat) -> CGImage {
        let w = image.width
        let h = image.height
        // Skip tiny captures where bottom 26% wouldn't be meaningful.
        guard w >= 240, h >= 220 else { return image }

        // Inspect only the bottom 26% of the image (top-left origin for CGImage.cropping).
        let stripFraction: CGFloat = 0.26
        let stripH = Int(ceil(CGFloat(h) * stripFraction))
        let stripY = h - stripH
        let stripRect = CGRect(x: 0, y: stripY, width: w, height: stripH)
        guard let stripImage = image.cropping(to: stripRect) else { return image }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.03

        let handler = VNImageRequestHandler(cgImage: stripImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return image
        }

        guard let observations = request.results, !observations.isEmpty else {
            return image
        }

        // Find the topmost (smallest Y in top-left coords) footer line inside the bottom strip.
        // Vision bounding boxes use normalized bottom-left origin: top edge = 1.0 - maxY.
        var earliestFooterTopInStrip: Int?

        for obs in observations {
            guard let topCandidate = obs.topCandidates(1).first else { continue }
            guard isFooterLine(topCandidate.string) else { continue }

            let normTopFromTop = max(0.0, min(1.0, 1.0 - obs.boundingBox.maxY))
            let yInStrip = Int(floor(normTopFromTop * CGFloat(stripH)))

            if let current = earliestFooterTopInStrip {
                earliestFooterTopInStrip = min(current, yInStrip)
            } else {
                earliestFooterTopInStrip = yInStrip
            }
        }

        guard let footerYInStrip = earliestFooterTopInStrip else {
            return image
        }

        // Cut slightly above the footer line so divider hairlines & icons are removed cleanly.
        let cutMargin = Int(round(8.0 * max(1.0, scaleFactor)))
        let newHeight = stripY + max(0, footerYInStrip - cutMargin)

        // Safety guard: never trim more than 30% of the post or leave < 120 px.
        let minAllowedHeight = max(120, Int(ceil(CGFloat(h) * 0.70)))
        guard newHeight >= minAllowedHeight, newHeight < h - 8 else {
            return image
        }

        return image.cropping(to: CGRect(x: 0, y: 0, width: w, height: newHeight)) ?? image
    }
}
