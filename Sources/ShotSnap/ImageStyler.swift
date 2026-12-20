import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Darwin

enum ImageStyler {
    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    struct StyledResult: Sendable {
        let pngData: Data
        let pixelWidth: Int
        let pixelHeight: Int
    }

    /// Pure CoreGraphics composite + ImageIO PNG encode.
    /// Zero CoreImage/Metal contexts, zero intermediate NSImage/NSBitmapImageRep copies.
    static func styleAndEncode(
        image: CGImage,
        scaleFactor: CGFloat,
        config: StyleConfig
    ) -> StyledResult? {
        autoreleasepool {
            let scale = max(1.0, scaleFactor)
            let imgW = CGFloat(image.width)
            let imgH = CGFloat(image.height)
            if imgW < 1 || imgH < 1 { return nil }

            let shadowBlur: CGFloat = 28.0 * scale
            let shadowOffsetY: CGFloat = -12.0 * scale

            let pad: CGFloat
            if config.theme.isTransparent {
                // Leave just enough transparent room so the drop shadow never clips.
                let minShadowPad = ceil(shadowBlur * 1.6)
                pad = max(minShadowPad, CGFloat(config.padding.rawValue) * scale)
            } else {
                pad = CGFloat(config.padding.rawValue) * scale
            }

            let outW = Int(ceil(imgW + pad * 2.0))
            let outH = Int(ceil(imgH + pad * 2.0))
            let bytesPerRow = outW * 4

            // Allocate a single bitmap backing buffer via CoreGraphics.
            guard let ctx = CGContext(
                data: nil,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: srgbSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }

            ctx.interpolationQuality = .high
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)

            let fullRect = CGRect(x: 0, y: 0, width: CGFloat(outW), height: CGFloat(outH))
            let innerRect = CGRect(x: pad, y: pad, width: imgW, height: imgH)

            // 1. Optional background gradient (clipped to subtle outer rounded rect).
            if !config.theme.isTransparent {
                let outerR = min(config.outerRadius * scale, min(fullRect.width, fullRect.height) * 0.25)
                if pad > 0 && outerR > 0 {
                    let outerPath = CGPath(
                        roundedRect: fullRect,
                        cornerWidth: outerR,
                        cornerHeight: outerR,
                        transform: nil
                    )
                    ctx.addPath(outerPath)
                    ctx.clip()
                }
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
                ctx.resetClip()
            }

            let innerR = min(config.cornerRadius * scale, min(imgW, imgH) * 0.25)
            let innerPath = CGPath(
                roundedRect: innerRect,
                cornerWidth: innerR,
                cornerHeight: innerR,
                transform: nil
            )

            // 2. Single-pass drop shadow behind the rounded image (only when there is margin).
            if pad > 4 {
                ctx.saveGState()
                let shadowAlpha: CGFloat = config.theme.isTransparent ? 0.36 : 0.42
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

            // 3. Clipped screenshot content.
            ctx.saveGState()
            ctx.addPath(innerPath)
            ctx.clip()
            ctx.draw(image, in: innerRect)
            ctx.restoreGState()

            // 4. Crisp 0.5pt hairline inner border for macOS polish.
            let lineWidth = max(1.0, 0.5 * scale)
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
            let borderAlpha: CGFloat = config.theme.borderIsLight ? 0.22 : 0.14
            let borderLum: CGFloat = config.theme.borderIsLight ? 1.0 : 0.0
            ctx.setStrokeColor(
                CGColor(colorSpace: srgbSpace, components: [borderLum, borderLum, borderLum, borderAlpha])!
            )
            ctx.strokePath()
            ctx.restoreGState()

            guard let outputCGImage = ctx.makeImage() else { return nil }

            // 5. Encode straight into a single dynamically growing NSMutableData via ImageIO.
            // Pre-allocates capacity without imposing CFDataCreateMutable's hard cap.
            let estimatedBytes = max(65_536, (outW * outH) / 4)
            let mutableData = NSMutableData(capacity: estimatedBytes) ?? NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                mutableData as CFMutableData,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                return nil
            }

            let dpi = 72.0 * Double(scale)
            let properties: CFDictionary = [
                kCGImagePropertyDPIWidth: dpi,
                kCGImagePropertyDPIHeight: dpi
            ] as CFDictionary

            CGImageDestinationAddImage(destination, outputCGImage, properties)
            guard CGImageDestinationFinalize(destination) else { return nil }

            return StyledResult(pngData: mutableData as Data, pixelWidth: outW, pixelHeight: outH)
        }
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
                cornerRadius: 12,
                outerRadius: 16,
                includeCursor: false,
                autoPaste: false,
                showPreview: false,
                interceptShortcut: false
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
            cornerRadius: 0,
            outerRadius: 0,
            includeCursor: false,
            autoPaste: false,
            showPreview: false,
            interceptShortcut: false
        )
        guard let zeroRes = styleAndEncode(image: srcImage, scaleFactor: 2.0, config: zeroCfg),
              zeroRes.pixelWidth == w, zeroRes.pixelHeight == h else {
            fputs("FAIL: zero-padding edge case\n", stderr)
            return 1
        }
        print(String(format: "zero-pad    %dx%d  %6.1f KB  OK", zeroRes.pixelWidth, zeroRes.pixelHeight, Double(zeroRes.pngData.count) / 1024.0))
        print(String(format: "RSS start=%.1f MB peak=%.1f MB end=%.1f MB", startRSS, peakRSS, currentResidentMB()))
        return 0
    }
}
