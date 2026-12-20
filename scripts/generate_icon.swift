import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: generate_icon <output.iconset>\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? FileManager.default.removeItem(at: iconsetURL)
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func renderIcon(size: Int) -> CGImage {
    let s = CGFloat(size)
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: srgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS HIG squircle grid: ~10% transparent margin around main tile.
    let margin = s * 0.095
    let tileRect = CGRect(x: margin, y: margin, width: s - margin * 2, height: s - margin * 2)
    let tileRadius = tileRect.width * 0.225
    let tilePath = CGPath(roundedRect: tileRect, cornerWidth: tileRadius, cornerHeight: tileRadius, transform: nil)

    // Soft ambient shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.038,
        color: CGColor(colorSpace: srgb, components: [0.02, 0.06, 0.14, 0.42])!
    )
    ctx.setFillColor(CGColor(colorSpace: srgb, components: [0, 0, 0, 1])!)
    ctx.addPath(tilePath)
    ctx.fillPath()
    ctx.restoreGState()

    // Rich Ocean → Cyan → Deep Indigo background gradient.
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    let bgColors = [
        CGColor(colorSpace: srgb, components: [0.07, 0.18, 0.44, 1.0])!,
        CGColor(colorSpace: srgb, components: [0.05, 0.44, 0.62, 1.0])!,
        CGColor(colorSpace: srgb, components: [0.10, 0.72, 0.68, 1.0])!
    ] as CFArray
    var bgLocs: [CGFloat] = [0.0, 0.55, 1.0]
    let bgGrad = CGGradient(colorsSpace: srgb, colors: bgColors, locations: &bgLocs)!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: tileRect.minX, y: tileRect.maxY),
        end: CGPoint(x: tileRect.maxX, y: tileRect.minY),
        options: []
    )

    // Subtle top-left specular highlight glow.
    let glowColors = [
        CGColor(colorSpace: srgb, components: [1, 1, 1, 0.22])!,
        CGColor(colorSpace: srgb, components: [1, 1, 1, 0.0])!
    ] as CFArray
    var glowLocs: [CGFloat] = [0.0, 1.0]
    let glow = CGGradient(colorsSpace: srgb, colors: glowColors, locations: &glowLocs)!
    ctx.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: tileRect.minX + tileRect.width * 0.28, y: tileRect.maxY - tileRect.height * 0.22),
        startRadius: 0,
        endCenter: CGPoint(x: tileRect.minX + tileRect.width * 0.28, y: tileRect.maxY - tileRect.height * 0.22),
        endRadius: tileRect.width * 0.72,
        options: []
    )

    // Floating inner rounded card (represents the cleaned, styled post).
    let cardW = tileRect.width * 0.54
    let cardH = tileRect.height * 0.40
    let cardRect = CGRect(
        x: tileRect.midX - cardW * 0.5,
        y: tileRect.midY - cardH * 0.5,
        width: cardW,
        height: cardH
    )
    let cardR = cardH * 0.19
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cardR, cornerHeight: cardR, transform: nil)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.045,
        color: CGColor(colorSpace: srgb, components: [0.02, 0.08, 0.18, 0.45])!
    )
    ctx.setFillColor(CGColor(colorSpace: srgb, components: [0.97, 0.99, 1.0, 0.96])!)
    ctx.addPath(cardPath)
    ctx.fillPath()
    ctx.restoreGState()

    // Subtle UI lines inside the card (evokes a clean post: avatar dot + 2 text bars).
    if size > 32 {
        let avatarR = cardH * 0.11
        let avatarCenter = CGPoint(x: cardRect.minX + cardW * 0.16, y: cardRect.maxY - cardH * 0.30)
        ctx.setFillColor(CGColor(colorSpace: srgb, components: [0.10, 0.48, 0.68, 0.92])!)
        ctx.fillEllipse(in: CGRect(x: avatarCenter.x - avatarR, y: avatarCenter.y - avatarR, width: avatarR * 2, height: avatarR * 2))

        let barH = cardH * 0.085
        let bar1 = CGRect(x: cardRect.minX + cardW * 0.30, y: avatarCenter.y - barH * 0.5, width: cardW * 0.42, height: barH)
        ctx.setFillColor(CGColor(colorSpace: srgb, components: [0.16, 0.24, 0.36, 0.85])!)
        ctx.addPath(CGPath(roundedRect: bar1, cornerWidth: barH * 0.5, cornerHeight: barH * 0.5, transform: nil))
        ctx.fillPath()

        let bar2 = CGRect(x: cardRect.minX + cardW * 0.12, y: cardRect.minY + cardH * 0.27, width: cardW * 0.74, height: barH * 0.88)
        ctx.setFillColor(CGColor(colorSpace: srgb, components: [0.35, 0.44, 0.56, 0.48])!)
        ctx.addPath(CGPath(roundedRect: bar2, cornerWidth: barH * 0.44, cornerHeight: barH * 0.44, transform: nil))
        ctx.fillPath()
    }

    // Crisp viewfinder corner brackets around the card.
    let vfInset = s * (size <= 16 ? 0.075 : 0.055)
    let vfRect = cardRect.insetBy(dx: -vfInset, dy: -vfInset)
    let arm = tileRect.width * 0.115
    let strokeW = max(size <= 16 ? 1.0 : 1.5, s * 0.032)

    ctx.setStrokeColor(CGColor(colorSpace: srgb, components: [1, 1, 1, 0.94])!)
    ctx.setLineWidth(strokeW)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let corners: [(CGPoint, CGPoint, CGPoint)] = [
        // top-left
        (CGPoint(x: vfRect.minX, y: vfRect.maxY - arm), CGPoint(x: vfRect.minX, y: vfRect.maxY), CGPoint(x: vfRect.minX + arm, y: vfRect.maxY)),
        // top-right
        (CGPoint(x: vfRect.maxX - arm, y: vfRect.maxY), CGPoint(x: vfRect.maxX, y: vfRect.maxY), CGPoint(x: vfRect.maxX, y: vfRect.maxY - arm)),
        // bottom-left
        (CGPoint(x: vfRect.minX, y: vfRect.minY + arm), CGPoint(x: vfRect.minX, y: vfRect.minY), CGPoint(x: vfRect.minX + arm, y: vfRect.minY)),
        // bottom-right
        (CGPoint(x: vfRect.maxX - arm, y: vfRect.minY), CGPoint(x: vfRect.maxX, y: vfRect.minY), CGPoint(x: vfRect.maxX, y: vfRect.minY + arm))
    ]
    for (p0, p1, p2) in corners {
        ctx.beginPath()
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.addLine(to: p2)
        ctx.strokePath()
    }

    // Place the sparkle diagonally outside the bracket, clear of its round stroke.
    let sparkleInset = tileRect.width * 0.125
    let sx = tileRect.maxX - sparkleInset
    let sy = tileRect.maxY - sparkleInset
    let sr = tileRect.width * 0.075
    let inner = sr * 0.28
    ctx.setFillColor(CGColor(colorSpace: srgb, components: [1, 1, 1, 0.96])!)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: sx, y: sy + sr))
    ctx.addQuadCurve(to: CGPoint(x: sx + sr, y: sy), control: CGPoint(x: sx + inner, y: sy + inner))
    ctx.addQuadCurve(to: CGPoint(x: sx, y: sy - sr), control: CGPoint(x: sx + inner, y: sy - inner))
    ctx.addQuadCurve(to: CGPoint(x: sx - sr, y: sy), control: CGPoint(x: sx - inner, y: sy - inner))
    ctx.addQuadCurve(to: CGPoint(x: sx, y: sy + sr), control: CGPoint(x: sx - inner, y: sy + inner))
    ctx.closePath()
    ctx.fillPath()

    // Thin inner rim highlight for native glass polish.
    ctx.setStrokeColor(CGColor(colorSpace: srgb, components: [1, 1, 1, 0.28])!)
    ctx.setLineWidth(max(1.0, s * 0.006))
    ctx.addPath(CGPath(roundedRect: tileRect.insetBy(dx: s * 0.004, dy: s * 0.004), cornerWidth: tileRadius, cornerHeight: tileRadius, transform: nil))
    ctx.strokePath()

    ctx.restoreGState()
    return ctx.makeImage()!
}

let entries: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in entries {
    let img = renderIcon(size: px)
    let outURL = iconsetURL.appendingPathComponent(filename)
    guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fputs("Failed to create \(filename)\n", stderr)
        exit(1)
    }
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else {
        fputs("Failed to finalize \(filename)\n", stderr)
        exit(1)
    }
}
print("Generated iconset at \(iconsetURL.path)")
