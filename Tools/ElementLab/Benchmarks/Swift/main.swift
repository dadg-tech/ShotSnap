import AppKit
import ElementDetection
import ImageIO

func bitmap(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func raster(_ image: CGImage, width: Int) -> CGContext {
    let ctx = bitmap(width, image.height)
    ctx.interpolationQuality = .medium
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
    return ctx
}

func pixels(_ ctx: CGContext) -> Data {
    Data(bytes: ctx.data!, count: ctx.bytesPerRow * ctx.height)
}

func png(_ image: CGImage) throws -> Data {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    return data as Data
}

// Infer the returned crop from the decoded PNG, without trusting its metadata.
// A different encoding is fine. A resampled or modified image is not a match.
func locate(original: String, output: String) throws -> [Int]? {
    func load(_ path: String) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }
    let a = try load(original), b = try load(output)
    guard a.width == b.width, a.height >= b.height else { return nil }
    let stride = a.width * 4
    let source = pixels(raster(a, width: a.width)), result = pixels(raster(b, width: b.width))
    guard let range = source.range(of: result), range.lowerBound % stride == 0 else { return nil }
    return [range.lowerBound / stride, range.upperBound / stride]
}

struct Fixture: Encodable {
    let id: String
    let width, height: Int
    let content, post, detected: [Int]?
    let swiftKind: String
    let swiftColumns: [Int]
    let swiftMS: [Double]
    let previewBytes: [String: Int]
}

@MainActor
func prepare(_ output: URL, _ scratch: URL, _ widths: [Int], _ iterations: Int, _ ocr: Bool) throws {
    var cases = [Fixture]()
    let gallery = bitmap(1320, 912)
    gallery.setFillColor(color(0xe6ecf2).cgColor)
    gallery.fill(CGRect(x: 0, y: 0, width: 1320, height: 912))
    gallery.interpolationQuality = .high
    for scene in Scene.allCases {
        for dark in [false, true] {
            try autoreleasepool {
                let feed = Feed(scene, dark: dark)
                let id = scene.rawValue + (dark ? "-dark" : "-light")
                let image = feed.render()
                try png(image).write(to: output.appendingPathComponent(id + ".png"))
                if let index = ["photo-light", "quote-dark", "short-light"].firstIndex(of: id) {
                    let h = 402 * image.height / image.width
                    gallery.draw(image, in: CGRect(x: 28 + index * 431, y: (912 - h) / 2, width: 402, height: h))
                }
                var sizes = [String: Int]()
                for width in widths {
                    let ctx = raster(image, width: width)
                    let name = id + "-\(width).rgba"
                    try pixels(ctx).write(to: scratch.appendingPathComponent(name))
                    sizes[String(width)] = try png(ctx.makeImage()!).count
                }
                var times = [Double]()
                var selection: Candidate?
                for trial in 0...iterations {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let detection = Detection(image: image, readText: ocr)
                    let path = detection.selection(at: detection.preferredPoint())
                    let best = path[Detection.preferredIndex(in: path)]
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    if ocr && !detection.textAvailable { throw BenchError.visionUnavailable }
                    if trial == 0 { selection = best }
                    else {
                        guard selection == best else { throw BenchError.unstable(id) }
                        times.append(Double(elapsed) / 1_000_000)
                    }
                }
                guard let best = selection else { throw BenchError.usage }
                let bounds = best.kind == .screenshot ? nil : [Int(best.rect.minY), Int(best.rect.maxY)]
                cases.append(Fixture(id: id, width: scene.width, height: scene.height,
                                     content: feed.content, post: feed.post, detected: bounds,
                                     swiftKind: best.kind.rawValue,
                                     swiftColumns: [Int(best.rect.minX), Int(best.rect.maxX)],
                                     swiftMS: times, previewBytes: sizes))
            }
        }
    }
    try png(gallery.makeImage()!).write(to: output.appendingPathComponent("examples.png"))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(cases).write(to: output.appendingPathComponent("fixtures.json"))
}

enum BenchError: Error { case usage, visionUnavailable, unstable(String) }

let args = Array(CommandLine.arguments.dropFirst())
do {
    if args.count == 3, args[0] == "locate" {
        let result = try locate(original: args[1], output: args[2])
        print(result.map { "\($0)" } ?? "null")
    } else if args.count == 6, args[0] == "prepare", let iterations = Int(args[4]), iterations > 0 {
        let widths = args[3].split(separator: ",").compactMap { Int($0) }
        guard !widths.isEmpty, widths.allSatisfy({ (1...1290).contains($0) }) else { throw BenchError.usage }
        try prepare(URL(fileURLWithPath: args[1]), URL(fileURLWithPath: args[2]), widths, iterations, args[5] == "ocr")
    } else {
        throw BenchError.usage
    }
} catch {
    FileHandle.standardError.write(Data("FeedBench failed: \(error)\n".utf8))
    exit(1)
}
