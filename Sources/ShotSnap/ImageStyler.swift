import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Darwin

enum ImageStyler {
    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let displayP3Space = CGColorSpace(name: CGColorSpace.displayP3) ?? srgbSpace

    /// A crop retains the source pixels. Reuse it only for this capture and
    /// these exact options, including provisional renders before Vision warms up.
    struct Prepared: Sendable {
        let source: CGImage
        let scale: CGFloat
        let trim: Bool
        let clean: Bool
        let image: CGImage

        func matching(_ shot: CapturedShot, trim: Bool, clean: Bool) -> CGImage? {
            guard shot.image === source, max(1, shot.scaleFactor) == scale,
                  self.trim == trim, self.clean == clean else { return nil }
            return image
        }
    }

    struct StyledResult: Sendable {
        let data: Data
        let mimeType: UTType
        let pixelWidth: Int
        let pixelHeight: Int

        var prepared: Prepared?
        var pngData: Data { data }
    }

    // CIContext is documented thread-safe for concurrent rendering; macOS 15 SDK does not mark it Sendable.
    private final class BlurContextBox: @unchecked Sendable {
        let context = CIContext(options: [.cacheIntermediates: false])
    }
    private static let blurContextBox = BlurContextBox()
    private static var blurContext: CIContext { blurContextBox.context }

    private static func wallpaper(_ config: StyleConfig, canvas: CGRect) -> CGImage? {
        guard config.theme.usesWallpaper, let wallpaper = config.wallpaper else { return nil }
        let blurred = config.theme == .blurredWallpaper
        guard let image = wallpaper.image(blurred ? .thumbnail(1024) : .filling(canvas.size)) else { return nil }
        return blurred ? blurWallpaper(image) : image
    }

    static func blurWallpaper(_ image: CGImage, strength: CGFloat = 0.045) -> CGImage? {
        let input = CIImage(cgImage: image)
        let radius = min(input.extent.width, input.extent.height) * strength
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: radius)
        return blurContext.createCGImage(output, from: input.extent)
    }

    static func render(
        image: CGImage,
        scaleFactor: CGFloat,
        config: StyleConfig
    ) -> CGImage? {
        let scale = max(1, scaleFactor)
        let prepared = prepare(image: image, scale: scale, config: config)
        return renderPrepared(prepared, scale: scale, config: config)
    }

    static func prepare(image: CGImage, scale: CGFloat, config: StyleConfig) -> CGImage {
        let trimmed = config.autoTrimMargins ? autoTrimUniformMargins(image: image, scaleFactor: scale) : image
        return config.stripPostUI ? PostCleaner.cleanPost(from: trimmed, scaleFactor: scale) : trimmed
    }

    /// Interactive previews supply a pre-scaled image, a proportional point scale
    /// (possibly below 1) and an already decoded wallpaper. Export uses full resolution.
    static func renderPrepared(
        _ workingImage: CGImage, scale: CGFloat, config: StyleConfig, wallpaperImage: CGImage? = nil
    ) -> CGImage? {
        autoreleasepool {
            let imgW = CGFloat(workingImage.width)
            let imgH = CGFloat(workingImage.height)
            if imgW < 1 || imgH < 1 { return nil }

            let size = framing(imageWidth: imgW, imageHeight: imgH, scale: scale, config: config)
            let outW = Int(size.width)
            let outH = Int(size.height)
            let innerOrigin = config.alignment.origin(freeWidth: size.width - imgW, freeHeight: size.height - imgH)
            let bytesPerRow = outW * 4
            let isJPEG = config.exportFormat == .jpeg
            let alphaInfo: CGImageAlphaInfo = isJPEG ? .noneSkipLast : .premultipliedLast
            let outputSpace: CGColorSpace = {
                if let cs = workingImage.colorSpace, cs.model == .rgb, cs.isWideGamutRGB {
                    return displayP3Space
                }
                return srgbSpace
            }()

            // Allocate a single bitmap backing buffer via CoreGraphics.
            guard let ctx = CGContext(
                data: nil,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: outputSpace,
                bitmapInfo: alphaInfo.rawValue
            ) else {
                return nil
            }

            ctx.interpolationQuality = .high
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)

            let fullRect = CGRect(x: 0, y: 0, width: CGFloat(outW), height: CGFloat(outH))
            let innerRect = CGRect(origin: innerOrigin, size: CGSize(width: imgW, height: imgH))

            let innerR = min(config.cornerRadius * scale, min(imgW, imgH) * 0.25)
            drawBackdrop(ctx, fullRect: fullRect, innerRect: innerRect, innerR: innerR,
                         scale: scale, config: config, opaque: isJPEG, wallpaperImage: wallpaperImage)
            drawContent(ctx, image: workingImage, innerRect: innerRect, innerR: innerR,
                        lineWidth: max(1, 0.5 * scale), theme: config.theme, interpolation: .none)

            return ctx.makeImage()
        }
    }

    static func styleAndEncode(image: CGImage, scaleFactor: CGFloat, config: StyleConfig) -> StyledResult? {
        autoreleasepool {
            let scale = max(1, scaleFactor)
            let working = prepare(image: image, scale: scale, config: config)
            guard let outputCGImage = renderPrepared(working, scale: scale, config: config) else { return nil }
            let outW = outputCGImage.width
            let outH = outputCGImage.height
            let isJPEG = config.exportFormat == .jpeg

            // 5. Encode straight into a single dynamically growing NSMutableData via ImageIO.
            // Pre-allocates capacity without imposing CFDataCreateMutable's hard cap.
            let estimatedBytes = max(65_536, (outW * outH) / 4)
            let mutableData = NSMutableData(capacity: estimatedBytes) ?? NSMutableData()
            let mimeType: UTType = isJPEG ? .jpeg : .png
            guard let destination = CGImageDestinationCreateWithData(
                mutableData as CFMutableData,
                mimeType.identifier as CFString,
                1,
                nil
            ) else {
                return nil
            }

            let dpi = 72.0 * Double(scale)
            var properties = [
                kCGImagePropertyDPIWidth: dpi,
                kCGImagePropertyDPIHeight: dpi
            ]
            if isJPEG {
                properties[kCGImageDestinationLossyCompressionQuality] = 0.92
            }

            CGImageDestinationAddImage(destination, outputCGImage, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }

            let prepared = config.showPreview && (config.autoTrimMargins || config.stripPostUI)
                ? Prepared(source: image, scale: scale, trim: config.autoTrimMargins, clean: config.stripPostUI, image: working)
                : nil
            return StyledResult(data: mutableData as Data, mimeType: mimeType, pixelWidth: outW, pixelHeight: outH,
                                prepared: prepared)
        }
    }

    static func framing(
        imageWidth imgW: CGFloat, imageHeight imgH: CGFloat, scale: CGFloat, config: StyleConfig
    ) -> CGSize {
        let pad = ceil(CGFloat(config.padding.rawValue) * scale)
        let minOutW = imgW + pad * 2
        let minOutH = imgH + pad * 2
        var width = minOutW
        var height = minOutH
        if let ratio = config.aspectRatio.ratio {
            width = max(width, height * ratio)
            height = max(height, minOutW / ratio)
        }
        return CGSize(width: ceil(width), height: ceil(height))
    }

    static func previewBackdrop(canvas: CGRect, content: CGRect, radius: CGFloat,
                                scale: CGFloat, density: CGFloat, config: StyleConfig) -> CGImage? {
        let width = Int(ceil(canvas.width * density))
        let height = Int(ceil(canvas.height * density))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: srgbSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let sx = CGFloat(width) / canvas.width
        let sy = CGFloat(height) / canvas.height
        let local = content.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
        drawBackdrop(context, fullRect: CGRect(x: 0, y: 0, width: width, height: height),
                     innerRect: local.applying(CGAffineTransform(scaleX: sx, y: sy)),
                     innerR: radius * density, scale: scale * density, config: config,
                     opaque: config.exportFormat == .jpeg)
        return context.makeImage()
    }

    fileprivate static func drawBackdrop(
        _ ctx: CGContext, fullRect: CGRect, innerRect: CGRect, innerR: CGFloat,
        scale: CGFloat, config: StyleConfig, opaque: Bool, wallpaperImage: CGImage? = nil
    ) {
        let shadowBlur = 28.0 * scale
        let shadowOffsetY = -12.0 * scale
        if opaque && config.theme.isTransparent {
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(fullRect)
        }

        if config.theme == .custom {
            let rgb = config.customColor.components
            ctx.setFillColor(CGColor(colorSpace: srgbSpace, components: [rgb.0, rgb.1, rgb.2, 1])!)
            ctx.fill(fullRect)
        } else if !config.theme.isTransparent {
            if let background = wallpaperImage ?? wallpaper(config, canvas: fullRect) {
                let width = CGFloat(background.width)
                let height = CGFloat(background.height)
                let fill = max(fullRect.width / width, fullRect.height / height)
                let destination = CGRect(x: fullRect.midX - width * fill / 2,
                                         y: fullRect.midY - height * fill / 2,
                                         width: width * fill, height: height * fill)
                ctx.saveGState()
                ctx.interpolationQuality = .high
                ctx.draw(background, in: destination)
                ctx.restoreGState()
            } else {
                // Wallpaper themes fall back to Graphite when macOS supplies no readable image.
                let colors = config.theme.gradientColors
                let cgColors = [
                    CGColor(
                        colorSpace: srgbSpace,
                        components: [colors.start.0, colors.start.1, colors.start.2, 1.0]
                    )!,
                    CGColor(
                        colorSpace: srgbSpace,
                        components: [colors.end.0, colors.end.1, colors.end.2, 1.0]
                    )!
                ] as CFArray
                var locations: [CGFloat] = [0.0, 1.0]
                if let gradient = CGGradient(colorsSpace: srgbSpace, colors: cgColors, locations: &locations) {
                    ctx.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: 0, y: fullRect.height),
                        end: CGPoint(x: fullRect.width, y: 0),
                        options: []
                    )
                }
            }
        }

        let innerPath = CGPath(
            roundedRect: innerRect,
            cornerWidth: innerR,
            cornerHeight: innerR,
            transform: nil
        )

        // 2. Single-pass drop shadow behind the rounded image (only when there is margin).
        if config.shadowOpacity > 0 && innerRect != fullRect {
            ctx.saveGState()
            let shadowAlpha = config.shadowOpacity
            let shadowColor = CGColor(
                colorSpace: srgbSpace,
                components: [0, 0, 0, shadowAlpha]
            )!
            ctx.setShadow(
                offset: CGSize(width: 0, height: shadowOffsetY),
                blur: shadowBlur,
                color: shadowColor
            )
            ctx.setFillColor(
                CGColor(colorSpace: srgbSpace, components: [0, 0, 0, 1.0])!
            )
            ctx.addPath(innerPath)
            ctx.fillPath()
            ctx.restoreGState()
        }

    }

    fileprivate static func drawContent(
        _ ctx: CGContext, image workingImage: CGImage, innerRect: CGRect, innerR: CGFloat,
        lineWidth: CGFloat, theme: BackgroundTheme, interpolation: CGInterpolationQuality
    ) {
        let innerPath = CGPath(
            roundedRect: innerRect,
            cornerWidth: innerR,
            cornerHeight: innerR,
            transform: nil
        )

        // 3. Clipped screenshot content.
        ctx.saveGState()
        ctx.addPath(innerPath)
        ctx.clip()
        ctx.interpolationQuality = interpolation
        ctx.draw(workingImage, in: innerRect)
        ctx.restoreGState()

        // 4. Crisp 0.5pt hairline inner border for macOS polish.
        ctx.saveGState()
        let strokeRect = innerRect.insetBy(dx: lineWidth * 0.5, dy: lineWidth * 0.5)
        let strokeR = max(0, innerR - lineWidth * 0.5)
        let strokePath = CGPath(
            roundedRect: strokeRect,
            cornerWidth: strokeR,
            cornerHeight: strokeR,
            transform: nil
        )
        ctx.addPath(strokePath)
        ctx.setLineWidth(lineWidth)
        let borderAlpha: CGFloat = theme.borderIsLight ? 0.22 : 0.14
        let borderLum: CGFloat = theme.borderIsLight ? 1.0 : 0.0
        ctx.setStrokeColor(
            CGColor(colorSpace: srgbSpace, components: [borderLum, borderLum, borderLum, borderAlpha])!
        )
        ctx.strokePath()
        ctx.restoreGState()

    }

    static func currentResidentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }

    static func currentPhysicalFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }

    /// Runs a headless benchmark verifying output correctness, latency, and RSS.
    static func runSelfTest() -> Int32 {
        let startRSS = currentResidentMB()

        // Generate a synthetic 1600x1000 Retina screenshot-like source image.
        let w = 1600
        let h = 1000
        guard let srcCtx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: srgbSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            fputs("FAIL: could not create source CGContext\n", stderr)
            return 1
        }
        srcCtx.setFillColor(CGColor(colorSpace: srgbSpace, components: [0.11, 0.12, 0.15, 1])!)
        srcCtx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        srcCtx.setFillColor(CGColor(colorSpace: srgbSpace, components: [0.24, 0.56, 0.96, 1])!)
        srcCtx.fill(CGRect(x: 80, y: 120, width: 640, height: 300))
        srcCtx.setFillColor(CGColor(colorSpace: srgbSpace, components: [0.95, 0.96, 0.98, 1])!)
        srcCtx.fill(CGRect(x: 780, y: 500, width: 700, height: 220))
        guard let srcImage = srcCtx.makeImage() else {
            fputs("FAIL: could not snapshot source image\n", stderr)
            return 1
        }

        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var peakRSS = startRSS

        for theme in BackgroundTheme.allCases {
            let cfg = StyleConfig(
                theme: theme,
                padding: .balanced,
                aspectRatio: .auto,
                exportFormat: .png,
                cornerRadius: 12,
                includeCursor: false,
                autoPaste: false,
                showPreview: false,
                playSound: false,
                saveToDisk: false,
                interceptShortcut: false,
                autoTrimMargins: false,
                stripPostUI: false,
                pasteTargetBundleID: "",
                pasteTargetName: ""
            )
            let t0 = DispatchTime.now().uptimeNanoseconds
            guard let res = styleAndEncode(image: srcImage, scaleFactor: 2.0, config: cfg) else {
                fputs("FAIL: theme \(theme.rawValue) returned nil\n", stderr)
                return 1
            }
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
            let header = Array(res.pngData.prefix(8))
            guard header == pngMagic else {
                fputs("FAIL: theme \(theme.rawValue) invalid PNG header\n", stderr)
                return 1
            }
            let expectedMinW = w + PaddingPreset.balanced.rawValue * 2 * 2
            guard res.pixelWidth >= expectedMinW && res.pixelHeight >= h + PaddingPreset.balanced.rawValue * 2 * 2 else {
                fputs("FAIL: theme \(theme.rawValue) unexpected dimensions \(res.pixelWidth)x\(res.pixelHeight)\n", stderr)
                return 1
            }
            let rss = currentResidentMB()
            peakRSS = max(peakRSS, rss)
            let label = theme.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0)
            print(String(
                format: "%@  %dx%d  %6.1f KB  %5.1f ms  rss=%.1f MB",
                label,
                res.pixelWidth,
                res.pixelHeight,
                Double(res.pngData.count) / 1024.0,
                elapsedMs,
                rss
            ))
        }

        // Zero-padding edge case
        let zeroCfg = StyleConfig(
            theme: .ocean,
            padding: .none,
            aspectRatio: .auto,
            exportFormat: .png,
            cornerRadius: 0,
            includeCursor: false,
            autoPaste: false,
            showPreview: false,
            playSound: false,
            saveToDisk: false,
            interceptShortcut: false,
            autoTrimMargins: false,
            stripPostUI: false,
            pasteTargetBundleID: "",
            pasteTargetName: ""
        )
        guard let zeroRes = styleAndEncode(image: srcImage, scaleFactor: 2.0, config: zeroCfg),
              zeroRes.pixelWidth == w, zeroRes.pixelHeight == h else {
            fputs("FAIL: zero-padding edge case\n", stderr)
            return 1
        }
        print(String(format: "zero-pad    %dx%d  %6.1f KB  OK", zeroRes.pixelWidth, zeroRes.pixelHeight, Double(zeroRes.pngData.count) / 1024.0))

        // Fixed framing must add space in only one dimension without losing the requested padding.
        var framingConfig = zeroCfg
        framingConfig.padding = .balanced
        let totalPadding = framingConfig.padding.rawValue * 2 * 2
        let minWidth = w + totalPadding
        let minHeight = h + totalPadding
        let framingCases: [(AspectRatioPreset, Double)] = [
            (.square, 1.0),
            (.portrait4x5, 4.0 / 5.0),
            (.landscape16x9, 16.0 / 9.0)
        ]
        for (preset, ratio) in framingCases {
            framingConfig.aspectRatio = preset
            guard let res = styleAndEncode(image: srcImage, scaleFactor: 2.0, config: framingConfig),
                  abs(Double(res.pixelWidth) / Double(res.pixelHeight) - ratio) < 0.01,
                  res.pixelWidth >= minWidth, res.pixelHeight >= minHeight,
                  res.pixelWidth == minWidth || res.pixelHeight == minHeight else {
                fputs("FAIL: \(preset.title) framing\n", stderr)
                return 1
            }
            peakRSS = max(peakRSS, currentResidentMB())
            print("\(preset.title)  \(res.pixelWidth)x\(res.pixelHeight)  OK")
        }

        // Auto-trim edge case: white margins around a centered dark tweet card should trim tightly.
        guard let trimCtx = CGContext(
            data: nil,
            width: 1200,
            height: 800,
            bitsPerComponent: 8,
            bytesPerRow: 1200 * 4,
            space: srgbSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            fputs("FAIL: could not create trim test context\n", stderr)
            return 1
        }
        trimCtx.setFillColor(CGColor(colorSpace: srgbSpace, components: [1, 1, 1, 1])!)
        trimCtx.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
        trimCtx.setFillColor(CGColor(colorSpace: srgbSpace, components: [0.08, 0.09, 0.12, 1])!)
        trimCtx.fill(CGRect(x: 240, y: 180, width: 720, height: 440))
        guard let trimSrc = trimCtx.makeImage() else {
            fputs("FAIL: could not snapshot trim test image\n", stderr)
            return 1
        }
        let trimmed = autoTrimUniformMargins(image: trimSrc, scaleFactor: 2.0)
        guard trimmed.width < 800, trimmed.height < 520, trimmed.width >= 720, trimmed.height >= 440 else {
            fputs("FAIL: auto-trim unexpected bounds \(trimmed.width)x\(trimmed.height)\n", stderr)
            return 1
        }
        print("auto-trim   1200x800 -> \(trimmed.width)x\(trimmed.height)  OK")

        // Safety guard: solid single-color image must NOT collapse.
        guard let solidCtx = CGContext(
            data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 400 * 4,
            space: srgbSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            fputs("FAIL: could not create solid test context\n", stderr)
            return 1
        }
        solidCtx.setFillColor(CGColor(colorSpace: srgbSpace, components: [1, 1, 1, 1])!)
        solidCtx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        guard let solidImg = solidCtx.makeImage() else { return 1 }
        let untrimmedSolid = autoTrimUniformMargins(image: solidImg, scaleFactor: 2.0)
        guard untrimmedSolid.width == 400 && untrimmedSolid.height == 300 else {
            fputs("FAIL: auto-trim collapsed solid image to \(untrimmedSolid.width)x\(untrimmedSolid.height)\n", stderr)
            return 1
        }
        print("trim-guard  400x300 -> \(untrimmedSolid.width)x\(untrimmedSolid.height)  OK")
        print(String(format: "RSS start=%.1f MB peak=%.1f MB end=%.1f MB", startRSS, peakRSS, currentResidentMB()))
        return 0
    }

    /// Trims accidental uniform outer margins (e.g. extra whitespace around a tweet/card)
    /// while preserving a small breathing border and returning a zero-copy sub-CGImage.
    static func autoTrimUniformMargins(image: CGImage, scaleFactor: CGFloat) -> CGImage {
        let rect = uniformMarginCropRect(image: image, scaleFactor: scaleFactor)
        guard rect.size != CGSize(width: image.width, height: image.height) else { return image }
        return image.cropping(to: rect) ?? image
    }

    fileprivate static func uniformMarginCropRect(image: CGImage, scaleFactor: CGFloat) -> CGRect {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let w = image.width
        let h = image.height
        guard w >= 96, h >= 96 else { return bounds }

        // Downsample-free direct RGBA byte view via a compact scratch context if needed.
        let bytesPerRow = w * 4
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: srgbSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let rawPtr = ctx.data else {
            return bounds
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = rawPtr.assumingMemoryBound(to: UInt8.self)

        @inline(__always)
        func isNear(_ offset: Int, _ r: Int, _ g: Int, _ b: Int) -> Bool {
            let dr = abs(Int(px[offset]) - r)
            let dg = abs(Int(px[offset + 1]) - g)
            let db = abs(Int(px[offset + 2]) - b)
            return dr <= 14 && dg <= 14 && db <= 14
        }

        let xStep = max(1, w / 96)
        let yStep = max(1, h / 96)

        func rowIsUniform(_ y: Int, _ r: Int, _ g: Int, _ b: Int) -> Bool {
            let rowStart = y * bytesPerRow
            var total = 0
            var matching = 0
            var x = 0
            while x < w {
                total += 1
                if isNear(rowStart + x * 4, r, g, b) { matching += 1 }
                x += xStep
            }
            return total > 0 && Double(matching) / Double(total) >= 0.97
        }

        func colIsUniform(_ x: Int, _ r: Int, _ g: Int, _ b: Int) -> Bool {
            var total = 0
            var matching = 0
            var y = 0
            while y < h {
                total += 1
                if isNear(y * bytesPerRow + x * 4, r, g, b) { matching += 1 }
                y += yStep
            }
            return total > 0 && Double(matching) / Double(total) >= 0.97
        }

        let maxTrimX = Int(Double(w) * 0.35)
        let maxTrimY = Int(Double(h) * 0.35)

        // Reference edge colors taken from outer midpoints (immune to tiny corner artifacts).
        let topRef = (w / 2) * 4
        let botRef = (h - 1) * bytesPerRow + (w / 2) * 4
        let leftRef = (h / 2) * bytesPerRow
        let rightRef = (h / 2) * bytesPerRow + (w - 1) * 4

        let tR = Int(px[topRef]), tG = Int(px[topRef + 1]), tB = Int(px[topRef + 2])
        let bR = Int(px[botRef]), bG = Int(px[botRef + 1]), bB = Int(px[botRef + 2])
        let lR = Int(px[leftRef]), lG = Int(px[leftRef + 1]), lB = Int(px[leftRef + 2])
        let rR = Int(px[rightRef]), rG = Int(px[rightRef + 1]), rB = Int(px[rightRef + 2])

        var top = 0
        while top < maxTrimY && rowIsUniform(top, tR, tG, tB) { top += 1 }

        var bottom = h - 1
        while (h - 1 - bottom) < maxTrimY && bottom > top && rowIsUniform(bottom, bR, bG, bB) { bottom -= 1 }

        var left = 0
        while left < maxTrimX && colIsUniform(left, lR, lG, lB) { left += 1 }

        var right = w - 1
        while (w - 1 - right) < maxTrimX && right > left && colIsUniform(right, rR, rG, rB) { right -= 1 }

        // If every side hit the max cap or nothing meaningful trimmed, keep the original.
        let trimDetected = (top >= 8 || (h - 1 - bottom) >= 8 || left >= 8 || (w - 1 - right) >= 8)
        let hitAllCaps = top >= maxTrimY && (h - 1 - bottom) >= maxTrimY && left >= maxTrimX && (w - 1 - right) >= maxTrimX
        guard trimDetected, !hitAllCaps else { return bounds }

        // Keep a balanced breathing margin around trimmed content so rounded corners never clip text.
        let pad = Int(round(10.0 * max(1.0, scaleFactor)))
        let cropLeft = max(0, left - pad)
        let cropTop = max(0, top - pad)
        let cropRight = min(w - 1, right + pad)
        let cropBottom = min(h - 1, bottom + pad)

        let cropW = cropRight - cropLeft + 1
        let cropH = cropBottom - cropTop + 1
        guard cropW >= 48, cropH >= 48, (cropW < w - 8 || cropH < h - 8) else {
            return bounds
        }

        let cropRect = CGRect(x: cropLeft, y: cropTop, width: cropW, height: cropH)
        return cropRect
    }
}

struct ClipFrameCompositor {
    let pixelWidth: Int
    let pixelHeight: Int
    let cropRect: CGRect
    private let backdrop: CGImage
    private let innerRect: CGRect
    private let cornerRadius: CGFloat
    private let theme: BackgroundTheme

    static func crop(firstFrame: CGImage, scaleFactor: CGFloat, config: StyleConfig) -> CGRect? {
        let scale = max(1, scaleFactor)
        let bounds = CGRect(x: 0, y: 0, width: firstFrame.width, height: firstFrame.height)
        let trimRect = config.autoTrimMargins
            ? ImageStyler.uniformMarginCropRect(image: firstFrame, scaleFactor: scale)
            : bounds
        if config.stripPostUI {
            let trimmed = trimRect == bounds ? firstFrame : firstFrame.cropping(to: trimRect)
            guard let trimmed else { return nil }
            let cleanRect = PostCleaner.computeCleanCropRect(from: trimmed, scaleFactor: scale)
            return cleanRect.offsetBy(dx: trimRect.minX, dy: trimRect.minY)
        }
        return trimRect
    }

    init?(firstFrame: CGImage, scaleFactor: CGFloat, config: StyleConfig) {
        let scale = max(1, scaleFactor)
        guard let rect = Self.crop(firstFrame: firstFrame, scaleFactor: scale, config: config) else { return nil }
        cropRect = rect
        let size = ImageStyler.framing(
            imageWidth: cropRect.width, imageHeight: cropRect.height, scale: scale, config: config
        )
        let isMP4 = config.clipFormat == .mp4
        let maxWidth: CGFloat = isMP4 ? 1080 : 800
        let maxHeight: CGFloat = isMP4 ? 1920 : 1280
        let fit = min(1, maxWidth / size.width, maxHeight / size.height)
        pixelWidth = isMP4 ? max(2, Int(size.width * fit) & ~1) : max(1, Int(size.width * fit))
        pixelHeight = isMP4 ? max(2, Int(size.height * fit) & ~1) : max(1, Int(size.height * fit))
        let contentScale = min(fit, CGFloat(pixelWidth) / size.width, CGFloat(pixelHeight) / size.height)
        let w = max(1, floor(cropRect.width * contentScale))
        let h = max(1, floor(cropRect.height * contentScale))
        let origin = config.alignment.origin(freeWidth: CGFloat(pixelWidth) - w, freeHeight: CGFloat(pixelHeight) - h)
        innerRect = CGRect(origin: origin, size: CGSize(width: w, height: h))
        cornerRadius = min(config.cornerRadius * scale * contentScale, min(w, h) * 0.25)
        theme = config.theme

        guard let context = Self.makeContext(width: pixelWidth, height: pixelHeight) else { return nil }
        ImageStyler.drawBackdrop(
            context, fullRect: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight),
            innerRect: innerRect, innerR: cornerRadius, scale: scale * contentScale,
            config: config, opaque: true
        )
        guard let backdrop = context.makeImage() else { return nil }
        self.backdrop = backdrop
    }

    func renderFrame(_ rawFrame: CGImage) -> CGImage? {
        guard let context = Self.makeContext(width: pixelWidth, height: pixelHeight) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: rawFrame.width, height: rawFrame.height)
        let clampedCrop = cropRect.intersection(bounds)
        let image = clampedCrop == bounds || clampedCrop.isEmpty ? rawFrame : rawFrame.cropping(to: clampedCrop)
        guard let image else { return nil }
        context.draw(backdrop, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        ImageStyler.drawContent(context, image: image, innerRect: innerRect, innerR: cornerRadius,
                                lineWidth: 1, theme: theme, interpolation: .high)
        return context.makeImage()
    }

    private static func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }
}
