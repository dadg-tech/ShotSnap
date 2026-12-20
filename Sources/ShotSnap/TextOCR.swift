import CoreGraphics
import Foundation
import ImageIO
import Vision

enum TextOCR {
    private struct Segment {
        let text: String
        let bounds: CGRect
    }

    static func extractText(fromEncodedData data: Data) -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return ""
        }
        return extractText(from: image)
    }

    static func extractText(from image: CGImage) -> String {
        autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["ru-RU", "en-US"]
            request.usesLanguageCorrection = true

            do {
                try VNImageRequestHandler(cgImage: image).perform([request])
            } catch {
                return ""
            }

            guard let observations = request.results else { return "" }
            var segments = observations.compactMap { observation -> Segment? in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                return Segment(text: text, bounds: observation.boundingBox)
            }
            segments.sort { $0.bounds.maxY > $1.bounds.maxY }

            var output = ""
            var row: [Segment] = []
            for segment in segments {
                if let anchor = row.first {
                    let lineHeight = max(anchor.bounds.height, segment.bounds.height)
                    if abs(anchor.bounds.midY - segment.bounds.midY) > lineHeight / 2 {
                        appendRow(&row, to: &output)
                        row.removeAll(keepingCapacity: true)
                    }
                }
                row.append(segment)
            }
            appendRow(&row, to: &output)
            return output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func appendRow(_ row: inout [Segment], to output: inout String) {
        guard !row.isEmpty else { return }
        row.sort { $0.bounds.minX < $1.bounds.minX }
        if !output.isEmpty { output.append("\n") }
        for (index, segment) in row.enumerated() {
            if index > 0 { output.append(" ") }
            output.append(segment.text)
        }
    }
}
