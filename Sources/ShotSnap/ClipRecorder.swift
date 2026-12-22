import AVFoundation
import Compression
import CoreGraphics
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

struct RecordedClip: Sendable {
    let url: URL
    let format: ClipFormat
    let duration: TimeInterval
    let pixelWidth: Int
    let pixelHeight: Int
    let fileSizeBytes: Int64
    let pngData: Data
    let session: ClipSession?
}

enum ClipError: Error {
    case noFrames
    case encodingFailed
}

enum ClipEncoder {
    static func encode(frames: [CGImage], format: ClipFormat, to url: URL) async throws {
        guard let first = frames.first else { throw ClipError.noFrames }
        let fps = format.framesPerSecond
        switch format {
        case .gif:
            let times = frames.indices.map { Double($0) / Double(fps) }
            try DeltaGIFEncoder.encode(to: url, width: first.width, height: first.height,
                                       frameTimes: times, duration: Double(frames.count) / Double(fps)) { frames[$0] }
        case .mp4:
            let encoder = try MP4ClipWriter(url: url, width: first.width, height: first.height, fps: fps)
            do {
                for (index, frame) in frames.enumerated() {
                    try await encoder.appendWhenReady(frame, at: CMTime(value: Int64(index), timescale: fps))
                }
                try await encoder.finish(at: CMTime(value: Int64(frames.count), timescale: fps))
            } catch {
                encoder.cancel()
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }
    }

    // Use the same source sample and framing for the returning preview and export.
    static func openingFrame(session: ClipSession, config: StyleConfig, range: ClosedRange<TimeInterval>) throws
        -> (index: Int, compositor: ClipFrameCompositor, image: CGImage) {
        guard range.lowerBound >= 0, range.upperBound <= session.duration, range.upperBound > range.lowerBound,
              let startIndex = session.frameTimes.lastIndex(where: { $0 <= range.lowerBound }) else {
            throw ClipError.noFrames
        }
        let first = try session.frame(at: 0)
        let start = startIndex == 0 ? first : try session.frame(at: startIndex)
        guard let compositor = ClipFrameCompositor(firstFrame: first, scaleFactor: session.scaleFactor, config: config),
              let poster = compositor.renderFrame(start) else {
            throw ClipError.encodingFailed
        }
        return (startIndex, compositor, poster)
    }

    static func encode(session: ClipSession, config: StyleConfig, to url: URL,
                       trim: ClosedRange<TimeInterval>? = nil) async throws -> RecordedClip {
        try Task.checkCancellation()
        let range = trim ?? 0...session.duration
        let duration = range.upperBound - range.lowerBound
        let sourceTimes = session.frameTimes
        let (startIndex, compositor, poster) = try openingFrame(session: session, config: config, range: range)
        guard let png = pngData(for: poster) else { throw ClipError.encodingFailed }
        func styledFrame(_ index: Int) throws -> CGImage {
            if index == startIndex { return poster }
            return try autoreleasepool {
                guard let image = try compositor.renderFrame(session.frame(at: index)) else {
                    throw ClipError.encodingFailed
                }
                return image
            }
        }
        var indices = [startIndex]
        var times: [Double] = [0]
        if config.clipFormat == .gif {
            let fps = Double(ClipFormat.gif.framesPerSecond)
            var index = startIndex
            for tick in 1..<max(1, Int(ceil(duration * fps))) {
                let time = Double(tick) / fps
                let sourceTime = range.lowerBound + time
                guard sourceTime < range.upperBound else { break }
                while index + 1 < sourceTimes.count, sourceTimes[index + 1] <= sourceTime {
                    index += 1
                }
                if index != indices.last {
                    indices.append(index)
                    times.append(time)
                }
            }
        } else {
            for index in (startIndex + 1)..<sourceTimes.count {
                guard sourceTimes[index] < range.upperBound else { break }
                indices.append(index)
                times.append(sourceTimes[index] - range.lowerBound)
            }
        }
        do {
            switch config.clipFormat {
            case .gif:
                try DeltaGIFEncoder.encode(to: url, width: poster.width, height: poster.height,
                                           frameTimes: times, duration: duration) { try styledFrame(indices[$0]) }
            case .mp4:
                let writer = try MP4ClipWriter(url: url, width: poster.width, height: poster.height,
                                               fps: ClipFormat.mp4.framesPerSecond)
                do {
                    for (index, seconds) in zip(indices, times) {
                        try Task.checkCancellation()
                        let time = CMTime(seconds: seconds, preferredTimescale: 60_000)
                        try await writer.appendWhenReady(styledFrame(index), at: time)
                    }
                    try await writer.finish(at: CMTime(seconds: duration, preferredTimescale: 60_000))
                } catch {
                    writer.cancel()
                    throw error
                }
            }
            let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
            return RecordedClip(url: url, format: config.clipFormat, duration: duration,
                                pixelWidth: poster.width, pixelHeight: poster.height,
                                fileSizeBytes: size?.int64Value ?? 0, pngData: png, session: session)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    static func pngData(for image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData,
                                                                 UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

final class MP4ClipWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let width: Int
    private let height: Int
    private let frameDuration: CMTime
    private var lastFrame: (CGImage, CMTime)?

    init(url: URL, width: Int, height: Int, fps: Int32) throws {
        guard width > 0, height > 0, width.isMultiple(of: 2), height.isMultiple(of: 2) else {
            throw ClipError.encodingFailed
        }
        self.width = width
        self.height = height
        frameDuration = CMTime(value: 1, timescale: fps)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoAverageBitRateKey: max(500_000, width * height * 4)
            ]
        ])
        input.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        guard writer.canAdd(input) else { throw ClipError.encodingFailed }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? ClipError.encodingFailed }
        writer.startSession(atSourceTime: .zero)
    }

    func append(_ image: CGImage, at time: CMTime) throws -> Bool {
        guard writer.status == .writing, image.width == width, image.height == height else {
            throw writer.error ?? ClipError.encodingFailed
        }
        guard input.isReadyForMoreMediaData else { return false }
        var buffer: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
              let buffer else { throw ClipError.encodingFailed }
        try Self.withBitmap(buffer, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) { context in
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw writer.error ?? ClipError.encodingFailed
        }
        lastFrame = (image, time)
        return true
    }

    func appendWhenReady(_ image: CGImage, at time: CMTime) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while try !append(image, at: time) {
            guard ContinuousClock.now < deadline else { throw ClipError.encodingFailed }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func finish(at time: CMTime) async throws {
        // ScreenCaptureKit may emit just one frame while the target stays still.
        // Anchor the final frame near the requested endpoint so it holds until Stop.
        if let (image, lastPTS) = lastFrame, time - lastPTS > frameDuration {
            try await appendWhenReady(image, at: time - CMTimeMultiplyByFloat64(frameDuration, multiplier: 0.5))
        }
        lastFrame = nil
        writer.endSession(atSourceTime: time)
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? ClipError.encodingFailed }
    }

    func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
    }

    static func withBitmap<T>(
        _ buffer: CVPixelBuffer, flags: CVPixelBufferLockFlags = [], colorSpace: CGColorSpace,
        _ body: (CGContext) throws -> T
    ) throws -> T {
        guard CVPixelBufferLockBaseAddress(buffer, flags) == kCVReturnSuccess else { throw ClipError.encodingFailed }
        defer { CVPixelBufferUnlockBaseAddress(buffer, flags) }
        guard let address = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(data: address, width: CVPixelBufferGetWidth(buffer),
                                      height: CVPixelBufferGetHeight(buffer), bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: colorSpace,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                                          | CGImageAlphaInfo.noneSkipFirst.rawValue) else {
            throw ClipError.encodingFailed
        }
        return try body(context)
    }
}

@MainActor
final class ClipRecorder {
    nonisolated static let captureFPS: Int32 = 24
    nonisolated static let limit: TimeInterval = 15
    private static let temporaryRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("shotsnap-clips", isDirectory: true)
    private static let temporaryDirectory = temporaryRoot.appendingPathComponent(
        "\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)", isDirectory: true
    )

    static func pruneTemporaryClips() {
        let files = FileManager.default
        guard let entries = try? files.contentsOfDirectory(at: temporaryRoot, includingPropertiesForKeys: nil) else {
            return
        }
        for entry in entries {
            if let prefix = entry.lastPathComponent.split(separator: "-", maxSplits: 1).first,
               let pid = Int32(prefix), pid > 0, kill(pid, 0) == 0 || errno == EPERM {
                continue
            }
            try? files.removeItem(at: entry)
        }
    }

    static func cleanTemporaryClips() {
        try? FileManager.default.removeItem(at: temporaryDirectory)
    }

    private let target: CaptureTarget
    private let config: StyleConfig
    private let spoolByteLimit: Int
    private var stream: SCStream?
    private var output: ClipStreamOutput?

    init(target: CaptureTarget, config: StyleConfig, spoolByteLimit: Int = RawClipSpool.defaultByteLimit) {
        self.target = target
        self.config = config
        self.spoolByteLimit = spoolByteLimit
    }

    func start(onStorageLimit: @escaping @Sendable () -> Void = {},
               onFailure: @escaping @Sendable (Error) -> Void) async throws {
        try Task.checkCancellation()
        let (filter, settings, scale, displayID) = try await CaptureEngine.captureSettings(
            target: target, includeCursor: config.includeCursor, excludeOwnWindow: true
        )
        try Task.checkCancellation()
        var resolvedConfig = config
        if resolvedConfig.theme.usesWallpaper {
            resolvedConfig.wallpaper = .current(displayID: displayID)
        }
        settings.minimumFrameInterval = CMTime(value: 1, timescale: ClipRecorder.captureFPS)
        settings.queueDepth = 4
        let directory = Self.temporaryDirectory
        try FileManager.default.createDirectory(at: Self.temporaryRoot, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let cropWindowContent: Bool
        switch target.kind {
        case .window: cropWindowContent = true
        case .region, .element: cropWindowContent = false
        }
        let output = ClipStreamOutput(
            directory: directory, config: resolvedConfig, scale: scale, displayID: displayID,
            cropWindowContent: cropWindowContent,
            colorSpaceName: settings.colorSpaceName, spoolByteLimit: spoolByteLimit,
            onStorageLimit: onStorageLimit, onFailure: onFailure
        )
        let stream = SCStream(filter: filter, configuration: settings, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
        self.stream = stream
        self.output = output
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                stream.startCapture { @Sendable error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
            var initialFrames = output.initialFrame.makeAsyncIterator()
            let hasInitialFrame = await initialFrames.next() != nil
            try Task.checkCancellation()
            guard hasInitialFrame else { throw ClipError.noFrames }
        } catch {
            _ = try? await stop(cancelled: true)
            throw error
        }
    }

    func stop(cancelled: Bool) async throws -> RecordedClip? {
        guard let stream, let output else { return nil }
        self.stream = nil
        self.output = nil
        let end = ProcessInfo.processInfo.systemUptime
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            stream.stopCapture { @Sendable _ in continuation.resume() }
        }
        try? stream.removeStreamOutput(output, type: .screen)
        return try await output.finish(at: end, cancelled: cancelled)
    }
}

// The SCStream callback and all mutable frame state are confined to the serial sample queue.
private final class ClipStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "ShotSnap.clip.frames", qos: .userInitiated)
    let initialFrame: AsyncStream<Void>
    private let initialFrameContinuation: AsyncStream<Void>.Continuation
    private let config: StyleConfig
    private let scale: CGFloat
    private let displayID: CGDirectDisplayID?
    private let cropWindowContent: Bool
    private let colorSpaceName: CFString
    private let onStorageLimit: @Sendable () -> Void
    private let onFailure: @Sendable (Error) -> Void
    private let spool: RawClipSpool
    private var firstPTS: CMTime?
    private var firstUptime: TimeInterval = 0
    private var lastTime: CMTime = .invalid
    private var hasFailed = false
    private var closed = false

    init(directory: URL, config: StyleConfig, scale: CGFloat, displayID: CGDirectDisplayID?,
         cropWindowContent: Bool, colorSpaceName: CFString,
         spoolByteLimit: Int, onStorageLimit: @escaping @Sendable () -> Void,
         onFailure: @escaping @Sendable (Error) -> Void) {
        (initialFrame, initialFrameContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.config = config
        self.scale = scale
        self.displayID = displayID
        self.cropWindowContent = cropWindowContent
        self.colorSpaceName = colorSpaceName
        self.onStorageLimit = onStorageLimit
        self.onFailure = onFailure
        spool = RawClipSpool(directory: directory.appendingPathComponent("\(UUID().uuidString).frames"),
                             byteLimit: spoolByteLimit)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onFailure(error)
        initialFrameContinuation.finish()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !closed, !hasFailed, sample.isValid,
              let attachmentArray = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let attachments = attachmentArray.first, let rawStatus = attachments[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus),
              status == .complete || status == .started,
              let buffer = sample.imageBuffer, sample.presentationTimeStamp.isNumeric else { return }
        let bounds = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        var activeRect = bounds
        if cropWindowContent, let dictionary = attachments[.contentRect] as? [String: Any],
           let contentRect = CGRect(dictionaryRepresentation: dictionary as CFDictionary) {
            let pixelScale = attachments[.scaleFactor] as? CGFloat ?? scale
            activeRect = contentRect.applying(CGAffineTransform(scaleX: pixelScale, y: pixelScale))
                .integral.intersection(bounds)
            guard !activeRect.isEmpty else { return }
        }
        let pts = sample.presentationTimeStamp
        if firstPTS == nil {
            firstPTS = pts
            firstUptime = ProcessInfo.processInfo.systemUptime
        }
        guard let firstPTS else { return }
        let time = pts - firstPTS
        guard time.seconds < ClipRecorder.limit, !lastTime.isValid || time > lastTime else { return }

        autoreleasepool {
            do {
                guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
                    throw ClipError.encodingFailed
                }
                defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
                guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw ClipError.encodingFailed }
                let stride = CVPixelBufferGetBytesPerRow(buffer)
                let origin = base.advanced(by: Int(activeRect.minY) * stride + Int(activeRect.minX) * 4)
                guard try spool.append(bgra: origin, bytesPerRow: stride, width: Int(activeRect.width),
                                       height: Int(activeRect.height), time: time.seconds) else {
                    guard lastTime.isValid else { throw ClipError.noFrames }
                    closed = true
                    onStorageLimit()
                    return
                }
                if !lastTime.isValid {
                    initialFrameContinuation.yield(())
                    initialFrameContinuation.finish()
                }
                lastTime = time
            } catch {
                hasFailed = true
                onFailure(error)
                initialFrameContinuation.finish()
            }
        }
    }

    func finish(at end: TimeInterval, cancelled: Bool) async throws -> RecordedClip? {
        let session: ClipSession? = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.closed = true
                defer { self.spool.releaseBuffers() }
                if cancelled || self.hasFailed || !self.lastTime.isValid {
                    self.spool.cleanup()
                    if cancelled {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(throwing: self.hasFailed ? ClipError.encodingFailed : ClipError.noFrames)
                    }
                    return
                }
                let frameDuration = 1 / Double(ClipRecorder.captureFPS)
                let duration = min(ClipRecorder.limit,
                                   max(end - self.firstUptime, self.lastTime.seconds + frameDuration))
                continuation.resume(returning: self.spool.session(duration: duration, scaleFactor: self.scale,
                                                                 displayID: self.displayID,
                                                                 config: self.config, colorSpaceName: self.colorSpaceName))
            }
        }
        guard let session else { return nil }
        return try await ClipEncoder.encode(session: session, config: config,
                                            to: session.exportURL(format: config.clipFormat))
    }
}

final class ClipSession: Sendable {
    let spoolDirectory: URL
    let frameTimes: [Double]
    let duration: TimeInterval
    let scaleFactor: CGFloat
    let displayID: CGDirectDisplayID?
    let baseConfig: StyleConfig
    private let colorSpace: CGColorSpace

    init(spoolDirectory: URL, frameTimes: [Double], duration: TimeInterval,
         scaleFactor: CGFloat, displayID: CGDirectDisplayID? = nil,
         baseConfig: StyleConfig, colorSpaceName: CFString) {
        self.spoolDirectory = spoolDirectory
        self.frameTimes = frameTimes
        self.duration = duration
        self.scaleFactor = scaleFactor
        self.displayID = displayID
        self.baseConfig = baseConfig
        colorSpace = CGColorSpace(name: colorSpaceName) ?? CGColorSpaceCreateDeviceRGB()
    }

    deinit { try? FileManager.default.removeItem(at: spoolDirectory) }

    func exportURL(format: ClipFormat) -> URL {
        spoolDirectory.deletingLastPathComponent().appendingPathComponent("ShotSnap-Clip-\(UUID().uuidString)")
            .appendingPathExtension(format.fileExtension)
    }

    func frame(at index: Int) throws -> CGImage {
        guard frameTimes.indices.contains(index) else { throw ClipError.noFrames }
        let file = try Data(contentsOf: RawClipSpool.frameURL(in: spoolDirectory, index: index))
        guard file.count > 8 else { throw ClipError.encodingFailed }
        let (width, height) = file.withUnsafeBytes {
            (Int($0.loadUnaligned(as: UInt32.self).littleEndian),
             Int($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian))
        }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard width > 0, height > 0, !overflow, pixels <= Int.max / 4 else { throw ClipError.encodingFailed }
        let length = pixels * 4
        let bgra: Data
        if file.count - 8 == length {
            bgra = Data(file.dropFirst(8))
        } else {
            var decoded = Data(count: length)
            let size = decoded.withUnsafeMutableBytes { destination in
                file.withUnsafeBytes { source in
                    compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, length,
                                              source.bindMemory(to: UInt8.self).baseAddress! + 8, file.count - 8,
                                              nil, COMPRESSION_LZ4)
                }
            }
            guard size == length else { throw ClipError.encodingFailed }
            bgra = decoded
        }
        guard let provider = CGDataProvider(data: bgra as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4,
                                  space: colorSpace,
                                  bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw ClipError.encodingFailed
        }
        return image
    }
}

// Mutable writer used only on the sample queue. Each file has two little-endian
// UInt32 dimensions followed by an LZ4 block or, if compression didn't shrink it, raw BGRA.
final class RawClipSpool {
    static let defaultByteLimit = 512 * 1024 * 1024
    private static let exportReserve = 512 * 1024 * 1024

    private let directory: URL
    private let byteLimit: Int
    private var writtenBytes = 0
    private var frameTimes: [Double] = []
    private var previousWidth = 0, previousHeight = 0
    private var previous = Data()
    private var raw = Data()
    private var compressed = Data()
    private let scratch = UnsafeMutableRawPointer.allocate(
        byteCount: compression_encode_scratch_buffer_size(COMPRESSION_LZ4), alignment: 64
    )

    init(directory: URL, byteLimit: Int = defaultByteLimit) {
        self.directory = directory
        self.byteLimit = byteLimit
    }

    deinit { scratch.deallocate() }

    @discardableResult
    func append(bgra: UnsafeRawPointer, bytesPerRow: Int, width: Int, height: Int, time: Double) throws -> Bool {
        let rowSize = width * 4
        let length = rowSize * height
        if raw.count != length { raw = Data(count: length) }
        raw.withUnsafeMutableBytes { destination in
            guard let base = destination.baseAddress else { return }
            if rowSize == bytesPerRow {
                memcpy(base, bgra, length)
            } else {
                for y in 0..<height {
                    memcpy(base + y * rowSize, bgra + y * bytesPerRow, rowSize)
                }
            }
        }
        guard width != previousWidth || height != previousHeight || raw != previous else { return true }

        if compressed.count != length + 8 { compressed = Data(count: length + 8) }
        let encodedSize = compressed.withUnsafeMutableBytes { destination in
            destination.storeBytes(of: UInt32(width).littleEndian, as: UInt32.self)
            destination.storeBytes(of: UInt32(height).littleEndian, toByteOffset: 4, as: UInt32.self)
            return raw.withUnsafeBytes { source in
                let output = destination.bindMemory(to: UInt8.self).baseAddress! + 8
                let input = source.bindMemory(to: UInt8.self).baseAddress!
                let size = compression_encode_buffer(output, length, input, length, scratch, COMPRESSION_LZ4)
                if size == 0 || size >= length {
                    memcpy(output, input, length)
                    return length
                }
                return size
            }
        }
        let frameBytes = encodedSize + 8
        guard frameBytes <= byteLimit - writtenBytes else { return false }
        let volume = directory.deletingLastPathComponent()
        if let available = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           available < Self.exportReserve + frameBytes {
            return false
        }
        if frameTimes.isEmpty {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        try compressed.prefix(frameBytes).write(to: Self.frameURL(in: directory, index: frameTimes.count))
        writtenBytes += frameBytes
        frameTimes.append(time)
        previousWidth = width
        previousHeight = height
        swap(&previous, &raw)
        return true
    }

    func session(duration: TimeInterval, scaleFactor: CGFloat, displayID: CGDirectDisplayID? = nil,
                 config: StyleConfig, colorSpaceName: CFString) -> ClipSession {
        ClipSession(spoolDirectory: directory, frameTimes: frameTimes, duration: duration, scaleFactor: scaleFactor,
                    displayID: displayID, baseConfig: config, colorSpaceName: colorSpaceName)
    }

    func releaseBuffers() {
        raw = Data()
        previous = Data()
        compressed = Data()
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }

    fileprivate static func frameURL(in directory: URL, index: Int) -> URL {
        directory.appendingPathComponent("\(index).bgra")
    }
}
