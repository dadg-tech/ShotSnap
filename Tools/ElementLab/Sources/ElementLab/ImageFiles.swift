import ElementDetection
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageFiles {
    enum Failure: LocalizedError {
        case invalid, write
        var errorDescription: String? {
            switch self {
            case .invalid: "Не удалось открыть изображение."
            case .write: "Не удалось записать PNG."
            }
        }
    }

    static func decode(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure.invalid }
        return image
    }

    static func png(_ image: CGImage) throws -> Data {
        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure.write }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw Failure.write }
        return buffer as Data
    }

    /// One PNG per input. Never overwrite another image, including the source.
    static func batch(_ inputs: [String], directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var failed = false
        for input in inputs {
            do {
                try autoreleasepool {
                    let url = URL(fileURLWithPath: input)
                    let image = try decode(Data(contentsOf: url))
                    let start = Date()
                    let result = Detection(image: image)
                    let ms = Int(-start.timeIntervalSinceNow * 1_000)
                    let path = result.selection(at: result.preferredPoint())
                    let best = path[Detection.preferredIndex(in: path)]
                    guard best.rect != result.bounds, let crop = image.cropping(to: best.rect) else {
                        print("\(url.lastPathComponent) — требуется ручное выделение")
                        failed = true
                        return
                    }
                    let name = url.deletingPathExtension().lastPathComponent + "-crop.png"
                    try png(crop).write(to: directory.appendingPathComponent(name), options: .withoutOverwriting)
                    let r = best.rect
                    print("\(name) \(best.kind) \(Int(r.minX)),\(Int(r.minY)) \(crop.width)×\(crop.height) \(ms)ms")
                }
            } catch {
                print("\(input) — \(error.localizedDescription)")
                failed = true
            }
        }
        if failed { throw Failure.write }
    }
}
