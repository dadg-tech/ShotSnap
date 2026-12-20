import CoreGraphics
import Foundation

enum DeltaGIFEncoder {
    private struct FrameBlock {
        let image: Data
        let transparentIndex: UInt8?
    }

    static func encode(to url: URL, width: Int, height: Int, frameTimes: [Double],
                       duration: TimeInterval, frameProvider: (Int) throws -> CGImage) throws {
        guard (1...65535).contains(width), (1...65535).contains(height),
              !frameTimes.isEmpty, duration.isFinite, duration > 0 else { throw ClipError.encodingFailed }
        var header = Data("GIF89a".utf8)
        header.word(width)
        header.word(height)
        header.append(contentsOf: [0x70, 0, 0])
        header.append(contentsOf: [0x21, 0xff, 11])
        header.append(contentsOf: "NETSCAPE2.0".utf8)
        header.append(contentsOf: [3, 1, 0, 0, 0])

        guard FileManager.default.createFile(atPath: url.path, contents: header) else {
            throw ClipError.encodingFailed
        }
        do {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.seekToEnd()
            let budget = max(2, Int((min(duration, ClipRecorder.limit) * 100).rounded()))
            var remaining = budget
            var pending: FrameBlock?
            var pendingDelay = 0
            var reference = [UInt32](repeating: 0, count: width * height)
            var canvas = reference

            for index in frameTimes.indices {
                try Task.checkCancellation()
                guard remaining >= 2 else { break }
                let end = index + 1 < frameTimes.count ? frameTimes[index + 1] : duration
                let boundary = Int((min(duration, max(0, end)) * 100).rounded())
                var delay = min(remaining, max(2, boundary - (budget - remaining)))
                if remaining - delay == 1 { delay += 1 }
                remaining -= delay
                let current = try autoreleasepool {
                    try rgbPixels(frameProvider(index), width: width, height: height)
                }
                if let block = imageBlock(current, reference: &reference, canvas: &canvas,
                                          width: width, height: height, first: index == 0) {
                    if let pending { try writeFrame(pending, delay: pendingDelay, to: file) }
                    pending = block
                    pendingDelay = delay
                } else {
                    pendingDelay += delay
                }
            }
            guard let pending else { throw ClipError.encodingFailed }
            try writeFrame(pending, delay: pendingDelay + remaining, to: file)
            try file.write(contentsOf: Data([0x3b]))
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private static func rgbPixels(_ image: CGImage, width: Int, height: Int) throws -> [UInt32] {
        guard image.width == width, image.height == height else { throw ClipError.encodingFailed }
        var pixels = [UInt32](repeating: 0, count: width * height)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                                            | CGImageAlphaInfo.noneSkipFirst.rawValue) else {
                throw ClipError.encodingFailed
            }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    private static func distance(_ lhs: UInt32, _ rhs: UInt32) -> Int {
        abs(channel(lhs, 16) - channel(rhs, 16)) + abs(channel(lhs, 8) - channel(rhs, 8))
            + abs(channel(lhs, 0) - channel(rhs, 0))
    }

    private static func channel(_ color: UInt32, _ shift: Int) -> Int {
        Int((color >> shift) & 255)
    }

    private static func components(_ color: UInt32) -> SIMD3<Int32> {
        SIMD3(Int32(channel(color, 16)), Int32(channel(color, 8)), Int32(channel(color, 0)))
    }

    private static func imageBlock(_ pixels: [UInt32], reference: inout [UInt32], canvas: inout [UInt32],
                                   width: Int, height: Int, first: Bool) -> FrameBlock? {
        var left = width, top = height, right = -1, bottom = -1
        var changed = [Int]()
        var histogram: [UInt32: Int] = [:]
        pixels.withUnsafeBufferPointer { raw in
            reference.withUnsafeBufferPointer { prior in
                for y in 0..<height {
                    let row = y * width
                    if !first, memcmp(raw.baseAddress! + row, prior.baseAddress! + row, width * 4) == 0 {
                        continue
                    }
                    for x in 0..<width {
                        let offset = row + x
                        let color = raw[offset] & 0xffffff
                        let priorColor = prior[offset] & 0xffffff
                        // Hold stable source pixels at their existing palette color.
                        guard first || (color != priorColor && color != canvas[offset]
                                        && distance(color, priorColor) > 4 && distance(color, canvas[offset]) > 4) else {
                            continue
                        }
                        changed.append(offset)
                        histogram[color, default: 0] += 1
                        left = min(left, x)
                        right = max(right, x)
                        top = min(top, y)
                        bottom = max(bottom, y)
                    }
                }
            }
        }
        guard !changed.isEmpty else { return nil }

        let limit = first ? 256 : 255
        let useBuckets = histogram.count > 8192
        let palette = makePalette(histogram, limit: limit, useBuckets: useBuckets)
        var exact: [UInt32: UInt8] = [:]
        for (index, color) in palette.enumerated() {
            exact[color] = UInt8(index)
        }
        var mapping: [UInt32: UInt8] = [:]
        func paletteIndex(for source: UInt32) -> UInt8 {
            if let index = exact[source] { return index }
            let color = useBuckets ? bucketCenter(source) : source
            if let index = mapping[color] { return index }
            var best = Int.max
            var nearest: UInt8 = 0
            for (index, entry) in palette.enumerated() {
                let dr = channel(color, 16) - channel(entry, 16)
                let dg = channel(color, 8) - channel(entry, 8)
                let db = channel(color, 0) - channel(entry, 0)
                let error = dr * dr + dg * dg + db * db
                if error < best {
                    best = error
                    nearest = UInt8(index)
                }
            }
            mapping[color] = nearest
            return nearest
        }
        let boxWidth = right - left + 1, boxHeight = bottom - top + 1
        let transparent = first ? 0 : UInt8(palette.count)
        var indices = [UInt8](repeating: transparent, count: boxWidth * boxHeight)
        var lastOffset = -2
        var error = SIMD3<Int32>.zero
        for offset in changed {
            let color = pixels[offset] & 0xffffff
            let (y, x) = offset.quotientAndRemainder(dividingBy: width)
            var index = paletteIndex(for: color)
            if palette[Int(index)] != color {
                // Carry a small amount of quantization error along changing runs.
                // Reset at gaps and on flat runs so solid fills stay uniform.
                let source = components(color)
                let hasGradient = x > 0 && offset == lastOffset + 1
                    && (pixels[offset - 1] & 0xffffff) != color
                    && (x + 1 == width || (pixels[offset + 1] & 0xffffff) != color)
                let corrected = hasGradient ? (source &+ error).clamped(lowerBound: .zero,
                                                                         upperBound: SIMD3(repeating: 255)) : source
                if corrected != source {
                    index = paletteIndex(for: UInt32(corrected.x) << 16 | UInt32(corrected.y) << 8 | UInt32(corrected.z))
                }
                error = ((corrected &- components(palette[Int(index)])) / 2)
                    .clamped(lowerBound: SIMD3(repeating: -4), upperBound: SIMD3(repeating: 4))
            } else {
                error = .zero
            }
            indices[(y - top) * boxWidth + x - left] = index
            reference[offset] = pixels[offset]
            canvas[offset] = palette[Int(index)]
            lastOffset = offset
        }

        var transparentIndex: UInt8?
        if !first && changed.count < indices.count {
            if palette.count <= 8 {
                let packed = indices.indices.allSatisfy { offset in
                    guard indices[offset] == transparent else { return true }
                    let (y, x) = offset.quotientAndRemainder(dividingBy: boxWidth)
                    return exact[canvas[(y + top) * width + x + left]] != nil
                }
                if packed {
                    for offset in indices.indices where indices[offset] == transparent {
                        let (y, x) = offset.quotientAndRemainder(dividingBy: boxWidth)
                        indices[offset] = exact[canvas[(y + top) * width + x + left]]!
                    }
                } else {
                    transparentIndex = transparent
                }
            } else {
                transparentIndex = transparent
            }
        }
        let lastIndex = palette.count - (transparentIndex == nil ? 1 : 0)
        let colorBits = max(1, Int.bitWidth - lastIndex.leadingZeroBitCount)
        var block = Data([0x2c])
        block.word(left)
        block.word(top)
        block.word(boxWidth)
        block.word(boxHeight)
        block.append(0x80 | UInt8(colorBits - 1))
        for color in palette {
            block.append(contentsOf: [UInt8(truncatingIfNeeded: color >> 16),
                                      UInt8(truncatingIfNeeded: color >> 8), UInt8(truncatingIfNeeded: color)])
        }
        block.append(contentsOf: repeatElement(0, count: ((1 << colorBits) - palette.count) * 3))
        let minCodeSize = max(2, colorBits)
        block.append(UInt8(minCodeSize))
        let compressed = lzw(indices, minCodeSize: minCodeSize)
        for offset in stride(from: 0, to: compressed.count, by: 255) {
            let end = min(offset + 255, compressed.count)
            block.append(UInt8(end - offset))
            block.append(contentsOf: compressed[offset..<end])
        }
        block.append(0)
        return FrameBlock(image: block, transparentIndex: transparentIndex)
    }

    private struct ColorBox {
        let colors: [(color: UInt32, count: Int)]
        let shift: Int
        let range: Int
        let population: Int

        init(_ colors: [(color: UInt32, count: Int)]) {
            self.colors = colors
            var low = [255, 255, 255], high = [0, 0, 0]
            var population = 0
            for sample in colors {
                population += sample.count
                for i in 0..<3 {
                    let value = DeltaGIFEncoder.channel(sample.color, i * 8)
                    low[i] = min(low[i], value)
                    high[i] = max(high[i], value)
                }
            }
            let ranges = (0..<3).map { high[$0] - low[$0] }
            let axis = ranges.indices.max { ranges[$0] < ranges[$1] }!
            shift = axis * 8
            range = ranges[axis]
            self.population = population
        }

        var average: UInt32 {
            var sums = [0, 0, 0]
            for sample in colors {
                for i in 0..<3 { sums[i] += DeltaGIFEncoder.channel(sample.color, i * 8) * sample.count }
            }
            return (0..<3).reduce(0) { $0 | (UInt32((sums[$1] + population / 2) / population) << ($1 * 8)) }
        }
    }

    private static func bucketCenter(_ color: UInt32) -> UInt32 {
        (color & 0xf8f8f8) | 0x040404
    }

    private static func makePalette(_ histogram: [UInt32: Int], limit: Int, useBuckets: Bool) -> [UInt32] {
        guard histogram.count > limit else { return histogram.keys.sorted() }

        // Preserve recurring flat colors before splitting the remaining tones.
        // Exact solid colors stay solid at the edges of gradients and text.
        let samples = histogram.sorted {
            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
        }
        let exact = samples.prefix(limit / 4).prefix { $0.value > 1 }
        var remainder = samples.dropFirst(exact.count).map { (color: $0.key, count: $0.value) }
        if useBuckets {
            var buckets: [UInt32: Int] = [:]
            for (color, count) in remainder {
                buckets[bucketCenter(color), default: 0] += count
            }
            remainder = buckets.map { ($0.key, $0.value) }
        }
        var boxes = [ColorBox(remainder)]
        while boxes.count < limit - exact.count {
            guard let index = boxes.indices.filter({ boxes[$0].colors.count > 1 }).max(by: {
                boxes[$0].range * boxes[$0].population < boxes[$1].range * boxes[$1].population
            }) else { break }
            let box = boxes[index]
            let sorted = box.colors.sorted {
                let a = channel($0.color, box.shift), b = channel($1.color, box.shift)
                return a == b ? $0.color < $1.color : a < b
            }
            var split = 0, count = 0
            repeat {
                count += sorted[split].count
                split += 1
            } while count < box.population / 2 && split < sorted.count - 1
            boxes[index] = ColorBox(Array(sorted[..<split]))
            boxes.append(ColorBox(Array(sorted[split...])))
        }
        return exact.map(\.key) + boxes.map(\.average)
    }

    private static func writeFrame(_ frame: FrameBlock, delay: Int, to file: FileHandle) throws {
        // Disposal 1 keeps the painted canvas between image descriptors.
        var control = Data([0x21, 0xf9, 4, frame.transparentIndex == nil ? 0x04 : 0x05])
        control.word(delay)
        control.append(contentsOf: [frame.transparentIndex ?? 0, 0])
        try file.write(contentsOf: control)
        try file.write(contentsOf: frame.image)
    }

    private static func lzw(_ indices: [UInt8], minCodeSize: Int) -> [UInt8] {
        let clear = 1 << minCodeSize, end = clear + 1
        var next = end + 1, width = minCodeSize + 1
        var table = [Int: Int](minimumCapacity: 4096)
        var bytes = [UInt8]()
        var bits: UInt32 = 0
        var bitCount = 0

        func emit(_ code: Int) {
            bits |= UInt32(code) << bitCount
            bitCount += width
            while bitCount >= 8 {
                bytes.append(UInt8(truncatingIfNeeded: bits))
                bits >>= 8
                bitCount -= 8
            }
        }

        emit(clear)
        var prefix = Int(indices[0])
        for index in indices.dropFirst() {
            let key = (prefix << 8) | Int(index)
            if let code = table[key] {
                prefix = code
                continue
            }
            emit(prefix)
            if next == 4096 {
                emit(clear)
                table.removeAll(keepingCapacity: true)
                next = end + 1
                width = minCodeSize + 1
            } else {
                if next == 1 << width { width += 1 }
                table[key] = next
                next += 1
            }
            prefix = Int(index)
        }
        emit(prefix)
        if width < 12, next == 1 << width { width += 1 }
        emit(end)
        if bitCount > 0 { bytes.append(UInt8(truncatingIfNeeded: bits)) }
        return bytes
    }
}

private extension Data {
    mutating func word(_ value: Int) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }
}
