import AppKit

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

// Procedural attachments, drawn directly into the feed. No files or network access.
extension Feed {
    func artwork(_ top: CGFloat, _ bottom: CGFloat, orbit: Bool, x: CGFloat = 65, w: CGFloat = 325) {
        let y = snap(top), h = snap(bottom) - y
        box(x, y, w, h, rule, 14)
        g.saveGState()
        let frame = CGRect(x: x, y: y, width: w, height: h).insetBy(dx: pixel, dy: pixel)
        g.addPath(CGPath(roundedRect: frame, cornerWidth: 14, cornerHeight: 14, transform: nil))
        g.clip()
        g.translateBy(x: x, y: y)
        if orbit { poster(w, h) } else { lake(w, h) }
        g.restoreGState()
    }

    private func sky(_ palette: [Int], _ height: CGFloat) {
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: palette.map { color($0).cgColor } as CFArray, locations: nil)!
        g.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: height), options: [])
    }

    private func poster(_ w: CGFloat, _ h: CGFloat) {
        sky([0x110e34, 0x31217a, 0x2756cb], h)
        for i in 1...90 {
            let x = CGFloat(i * 197 % 311), y = CGFloat(i * i * 19 % 181)
            box(x, y, 1, 1, 0xb1b5ff)
        }
        g.saveGState()
        g.translateBy(x: w * 0.8, y: h * 0.47)
        g.rotate(by: -0.62)
        let r = h * 0.32
        box(-r, -r, r * 2, r * 2, 0xffab80, r)
        g.setLineWidth(0.65)
        for i in 0..<28 {
            let d = CGFloat(i) * 3
            g.setStrokeColor(color(0xe0ddff).withAlphaComponent(0.85 - d / 150).cgColor)
            g.strokeEllipse(in: CGRect(x: -r - d, y: -0.38 * r - d * 0.65,
                                       width: 2 * (r + d), height: 0.76 * r + d * 1.3))
        }
        g.restoreGState()
        text("ATLAS   /   01", 16, 14, 10, 0xd5dcff, .bold)
        text("Орбита", 13, h - 56, 34, 0xffffff, .heavy)
    }

    private func lake(_ w: CGFloat, _ h: CGFloat) {
        var seed: UInt32 = 79
        func random() -> CGFloat {
            seed = 1664525 &* seed &+ 1013904223
            return CGFloat(seed) / CGFloat(UInt32.max)
        }
        let horizon = snap(h * 0.6)
        sky([0x6379ac, 0xf5ae9b, 0xffdc9d], horizon)
        let sun = w * 0.66, radius = min(h * 0.111, 30)
        box(sun - radius, h * 0.32 - radius, radius * 2, radius * 2, 0xfff3c4, radius)
        for layer in 0...3 {
            g.move(to: CGPoint(x: 0, y: horizon + 1))
            for i in 0...325 {
                let x = CGFloat(i), phase = CGFloat(layer) * 4
                let ridge = sin(x / 31 + phase) * 0.044 + sin(x / 13 + phase) * 0.018
                let valley = abs(x / w - 0.65) * 0.26
                let y = 0.46 + CGFloat(layer) * 0.054 - valley + ridge
                g.addLine(to: CGPoint(x: x, y: min(horizon, y * h - random() * 1.8)))
            }
            g.addLine(to: CGPoint(x: w, y: horizon + 1))
            g.setFillColor(color([0xbd8490, 0x88688a, 0x444e73, 0x213955][layer]).cgColor)
            g.fillPath()
        }
        g.saveGState()
        g.translateBy(x: 0, y: horizon)
        sky([0xfcb59d, 0x7084a0, 0x153956], h - horizon)
        for _ in 0..<1450 {
            let y = random() * (h - horizon)
            let x = random() * w, shine = abs(x - sun) < radius * random()
            g.setAlpha(shine ? 0.72 : random() * 0.28)
            box(x, y, 1 + random() * 10, 0.35 + random() * 0.55, shine ? 0xffebb7 : 0x172b4f)
        }
        g.restoreGState()
        // A boat with two sails and a dark hull.
        let mast = w * 0.55, water = h * 0.74
        for side: CGFloat in [-1, 1] {
            g.move(to: CGPoint(x: mast + side, y: water - 3))
            g.addLine(to: CGPoint(x: mast + side * 10, y: water - 3))
            g.addLine(to: CGPoint(x: mast + side, y: water - (side < 0 ? 28 : 22)))
            g.setFillColor(color(side < 0 ? 0xfff4cf : 0xff845a).cgColor)
            g.fillPath()
        }
        box(mast - 12, water - 2, 24, 3, 0x1a253e, 1.5)
        for i in 0..<50 {
            let x = CGFloat(i) * 2, size = (1 - x / 100) * (24 + random() * 53)
            let y = h * 0.85 - x / 12
            box(x, y - size, 1.3, size, 0x0b2238)
            for j in 1...12 {
                let s = CGFloat(j) / 12
                let spread = s * size * (0.09 + random() * 0.1)
                g.move(to: CGPoint(x: x, y: y - size * (1.1 - s)))
                g.addLine(to: CGPoint(x: x - spread, y: y - size * (0.92 - s)))
                g.addLine(to: CGPoint(x: x + spread, y: y - size * (0.92 - s)))
                g.fillPath()
            }
        }
    }
}
