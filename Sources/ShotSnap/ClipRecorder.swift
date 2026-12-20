import AVFoundation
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
    let pngData: Data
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
            try writeGIF(to: url, frameTimes: times, duration: Double(frames.count) / Double(fps)) { frames[$0] }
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

    static func writeGIF(to url: URL, frameTimes: [Double], duration: TimeInterval,
                         frame: (Int) throws -> CGImage) throws {
        let budget = max(2, Int((min(duration, ClipRecorder.limit) * 100).rounded()))
        var remaining = budget
        var delays: [Int] = []
        for index in frameTimes.indices {
            guard remaining >= 2 else { break }
            let end = index + 1 < frameTimes.count ? frameTimes[index + 1] : duration
            let nominal = Int((min(end, ClipRecorder.limit) * 100).rounded())
                - Int((min(frameTimes[index], ClipRecorder.limit) * 100).rounded())
            var delay = min(remaining, max(2, nominal))
            if remaining - delay == 1 { delay += 1 }
            delays.append(delay)
            remaining -= delay
        }

        guard !delays.isEmpty,
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString,
                                                                delays.count, nil) else { throw ClipError.encodingFailed }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)
        for (index, delay) in delays.enumerated() {
            try autoreleasepool {
                let image = try frame(index)
                CGImageDestinationAddImage(destination, image, [
                    kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: Double(delay) / 100]
                ] as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(destination) else { throw ClipError.encodingFailed }

        // ImageIO can label a GIF with loop and frame-control extensions as GIF87a.
        // Those extensions require GIF89a. The block data already uses that format.
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        let signature = try file.read(upToCount: 6)
        if signature == Data("GIF87a".utf8) {
            try file.seek(toOffset: 0)
            try file.write(contentsOf: Data("GIF89a".utf8))
        } else if signature != Data("GIF89a".utf8) {
            throw ClipError.encodingFailed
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
        input.expectsMediaDataInRealTime = true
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
    private var stream: SCStream?
    private var output: ClipStreamOutput?

    init(target: CaptureTarget, config: StyleConfig) {
        self.target = target
        self.config = config
    }

    func start(onFailure: @escaping @Sendable (Error) -> Void) async throws {
        let (filter, settings, scale) = try await CaptureEngine.captureSettings(
            target: target, includeCursor: config.includeCursor, excludeOwnWindow: true
        )
        try Task.checkCancellation()
        settings.minimumFrameInterval = CMTime(value: 1, timescale: config.clipFormat.framesPerSecond)
        settings.queueDepth = 4
        let directory = Self.temporaryDirectory
        try FileManager.default.createDirectory(at: Self.temporaryRoot, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let cropWindowContent: Bool
        switch target.kind {
        case .window: cropWindowContent = true
        case .region: cropWindowContent = false
        }
        let output = ClipStreamOutput(
            directory: directory, config: config, scale: scale, cropWindowContent: cropWindowContent,
            colorSpace: CGColorSpace(name: settings.colorSpaceName) ?? CGColorSpaceCreateDeviceRGB(),
            onFailure: onFailure
        )
        let stream = SCStream(filter: filter, configuration: settings, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
        self.stream = stream
        self.output = output
        do {
            try await stream.startCapture()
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
        try? await stream.stopCapture()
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
    private let cropWindowContent: Bool
    private let colorSpace: CGColorSpace
    private let onFailure: @Sendable (Error) -> Void
    private let url: URL
    private let spool: URL
    private var compositor: ClipFrameCompositor?
    private var poster: Data?
    private var mp4: MP4ClipWriter?
    private var pendingFirstMP4Frame: CGImage?
    private var gifTimes: [Double] = []
    private var firstPTS: CMTime?
    private var firstUptime: TimeInterval = 0
    private var lastTime: CMTime = .invalid
    private var hasFailed = false
    private var closed = false

    init(directory: URL, config: StyleConfig, scale: CGFloat, cropWindowContent: Bool, colorSpace: CGColorSpace,
         onFailure: @escaping @Sendable (Error) -> Void) {
        (initialFrame, initialFrameContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.config = config
        self.scale = scale
        self.cropWindowContent = cropWindowContent
        self.colorSpace = colorSpace
        self.onFailure = onFailure
        url = directory.appendingPathComponent("ShotSnap-Clip-\(UUID().uuidString)")
            .appendingPathExtension(config.clipFormat.fileExtension)
        spool = url.appendingPathExtension("frames")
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
                if let pendingFirstMP4Frame {
                    guard try mp4?.append(pendingFirstMP4Frame, at: .zero) == true else { return }
                    self.pendingFirstMP4Frame = nil
                }
                let styled = try MP4ClipWriter.withBitmap(buffer, flags: .readOnly, colorSpace: colorSpace) { context in
                    guard let raw = context.makeImage(),
                          let activeImage = activeRect == bounds ? raw : raw.cropping(to: activeRect) else {
                        throw ClipError.encodingFailed
                    }
                    if compositor == nil {
                        compositor = ClipFrameCompositor(firstFrame: activeImage, scaleFactor: scale, config: config)
                    }
                    guard let styled = compositor?.renderFrame(activeImage) else { throw ClipError.encodingFailed }
                    return styled
                }
                if poster == nil {
                    guard let png = ClipEncoder.pngData(for: styled) else { throw ClipError.encodingFailed }
                    poster = png
                }
                switch config.clipFormat {
                case .mp4:
                    if mp4 == nil {
                        mp4 = try MP4ClipWriter(url: url, width: styled.width, height: styled.height,
                                                fps: config.clipFormat.framesPerSecond)
                    }
                    if try mp4?.append(styled, at: lastTime.isValid ? time : .zero) != true {
                        guard !lastTime.isValid else { return }
                        pendingFirstMP4Frame = styled
                    }
                case .gif:
                    if gifTimes.isEmpty {
                        try FileManager.default.createDirectory(at: spool, withIntermediateDirectories: false)
                    }
                    // Spool compressed frames so recording memory doesn't grow with clip length.
                    guard let png = gifTimes.isEmpty ? poster : ClipEncoder.pngData(for: styled) else {
                        throw ClipError.encodingFailed
                    }
                    try png.write(to: gifFrameURL(gifTimes.count))
                    gifTimes.append(time.seconds)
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
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.finishOnQueue(at: end, cancelled: cancelled, continuation: continuation)
            }
        }
    }

    private func finishOnQueue(
        at end: TimeInterval, cancelled: Bool, continuation: CheckedContinuation<RecordedClip?, Error>
    ) {
        dispatchPrecondition(condition: .onQueue(queue))
        closed = true
        defer {
            compositor = nil
            poster = nil
            mp4 = nil
            pendingFirstMP4Frame = nil
            gifTimes.removeAll()
            try? FileManager.default.removeItem(at: spool)
        }
        if cancelled || hasFailed || !lastTime.isValid {
            mp4?.cancel()
            try? FileManager.default.removeItem(at: url)
            if cancelled {
                continuation.resume(returning: nil)
            } else {
                continuation.resume(throwing: hasFailed ? ClipError.encodingFailed : ClipError.noFrames)
            }
            return
        }
        guard let compositor, let poster else {
            continuation.resume(throwing: ClipError.noFrames)
            return
        }
        let frameDuration = 1 / Double(config.clipFormat.framesPerSecond)
        let duration = min(ClipRecorder.limit, max(end - firstUptime, lastTime.seconds + frameDuration))
        let result = RecordedClip(url: url, format: config.clipFormat, duration: duration,
                                  pixelWidth: compositor.pixelWidth, pixelHeight: compositor.pixelHeight, pngData: poster)
        if let mp4 {
            Task { [mp4 = MP4Finisher(writer: mp4), pendingFirstMP4Frame] in
                do {
                    if let pendingFirstMP4Frame {
                        try await mp4.writer.appendWhenReady(pendingFirstMP4Frame, at: .zero)
                    }
                    try await mp4.writer.finish(at: CMTime(seconds: duration, preferredTimescale: 60_000))
                    continuation.resume(returning: result)
                } catch {
                    mp4.writer.cancel()
                    try? FileManager.default.removeItem(at: result.url)
                    continuation.resume(throwing: error)
                }
            }
        } else {
            do {
                try ClipEncoder.writeGIF(to: url, frameTimes: gifTimes, duration: duration) { index in
                    guard let source = CGImageSourceCreateWithURL(gifFrameURL(index) as CFURL, nil),
                          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ClipError.encodingFailed }
                    return image
                }
                continuation.resume(returning: result)
            } catch {
                try? FileManager.default.removeItem(at: url)
                continuation.resume(throwing: error)
            }
        }
    }

    private func gifFrameURL(_ index: Int) -> URL {
        spool.appendingPathComponent("\(index).png")
    }
}

// Ownership transfers to the finalization task after the stream output is removed.
private struct MP4Finisher: @unchecked Sendable {
    let writer: MP4ClipWriter
}
