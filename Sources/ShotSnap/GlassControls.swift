import AppKit
import QuartzCore

@MainActor
enum LooseInk {
    static let action = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 56/255, green: 189/255, blue: 248/255, alpha: 1)
            : NSColor(srgbRed: 0, green: 91/255, blue: 197/255, alpha: 1)
    }
    static let hudSurface = NSColor(srgbRed: 17/255, green: 21/255, blue: 30/255, alpha: 1)
    static let hudAction = NSColor(srgbRed: 56/255, green: 189/255, blue: 248/255, alpha: 1)
    static let onHUDAction = NSColor(srgbRed: 9/255, green: 33/255, blue: 55/255, alpha: 1)
}

@MainActor
enum FloatingPanelStyle {
    static func closeButton(at origin: NSPoint) -> GlassButton {
        GlassButton(frame: NSRect(origin: origin, size: NSSize(width: 24, height: 24)),
                    symbolName: "xmark", style: .iconOnly, fontSize: 11, cornerRadius: 12)
    }

    static func apply(to view: NSView) {
        view.wantsLayer = true
        view.layer?.cornerRadius = 16
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true

        // Translucent macOS HUD material (solidifies when Reduce Transparency is on).
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if reduceTransparency {
            view.layer?.backgroundColor = LooseInk.hudSurface.cgColor
        } else {
            let glassView = NSVisualEffectView(frame: view.bounds)
            glassView.autoresizingMask = [.width, .height]
            glassView.material = .hudWindow
            glassView.blendingMode = .behindWindow
            glassView.state = .active
            glassView.appearance = NSAppearance(named: .darkAqua)
            glassView.wantsLayer = true
            glassView.layer?.cornerRadius = 16
            glassView.layer?.cornerCurve = .continuous
            glassView.layer?.masksToBounds = true
            view.addSubview(glassView)

            // Subtle dark tint layer for reliable vibrancy contrast.
            let tintOverlay = NSView(frame: view.bounds)
            tintOverlay.autoresizingMask = [.width, .height]
            tintOverlay.wantsLayer = true
            tintOverlay.layer?.backgroundColor = LooseInk.hudSurface.withAlphaComponent(0.55).cgColor
            view.addSubview(tintOverlay)
        }

        view.layer?.borderWidth = 0.75
        view.layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.18).cgColor
    }
}

/// Custom Apple-HIG translucent glass button with immediate pointer-down response,
/// crisp hover luminance lift, SF Symbol alignment, and zero jarring Light-Mode bezels.
final class GlassButton: NSView {
    enum Style {
        case secondary
        case activeTint(NSColor)
        case primary
        case iconOnly
    }

    var title: String {
        didSet { updateAppearance() }
    }
    var symbolName: String? {
        didSet { updateAppearance() }
    }
    var style: Style {
        didSet { updateAppearance() }
    }
    var isEnabled: Bool = true {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.36
            updateAppearance()
        }
    }
    var fontSize: CGFloat = 11.5
    var cornerRadius: CGFloat = 8
    var onClick: (() -> Void)?

    private var isHovered = false
    private var isPressed = false
    private var trackingAreaRef: NSTrackingArea?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")

    init(
        frame: NSRect,
        title: String = "",
        symbolName: String? = nil,
        style: Style = .secondary,
        fontSize: CGFloat = 11.5,
        cornerRadius: CGFloat = 8
    ) {
        self.title = title
        self.symbolName = symbolName
        self.style = style
        self.fontSize = fontSize
        self.cornerRadius = cornerRadius
        super.init(frame: frame)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5

        iconView.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.cell?.usesSingleLineMode = true
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.alignment = .center
        addSubview(iconView)
        addSubview(titleLabel)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        // Center the visible group as a unit, including icon-only states such
        // as OCR progress. Control the icon box independently of symbol bearings.
        let side = iconView.isHidden ? 0 : max(0, min(bounds.height - 6, ceil(fontSize + 3)))
        let gap: CGFloat = titleLabel.isHidden || iconView.isHidden ? 0 : 5
        let label = titleLabel.attributedStringValue.size()
        let width = titleLabel.isHidden ? 0 : max(0, min(ceil(label.width), bounds.width - 10 - side - gap))
        let left = (bounds.width - side - gap - width) / 2
        iconView.frame = NSRect(x: left, y: (bounds.height - side) / 2, width: side, height: side)
        // The text field reserves space on both sides of its drawing rect.
        // Keep that space outside the visible group, even on a 1x screen.
        let height = ceil(titleLabel.intrinsicContentSize.height)
        titleLabel.frame = NSRect(x: left + side + gap - 4, y: (bounds.height - height) / 2,
                                  width: width + 8, height: height)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func accessibilityLabel() -> String? {
        toolTip ?? (title.isEmpty ? nil : title)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let onClick else { return false }
        onClick()
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        let weight: NSFont.Weight = {
            if case .primary = style { return .semibold }
            return .medium
        }()
        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        titleLabel.isHidden = title.isEmpty

        if let symbolName {
            let cfg = NSImage.SymbolConfiguration(pointSize: fontSize + 1, weight: weight)
            iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
                .withSymbolConfiguration(cfg)
            iconView.isHidden = iconView.image == nil
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }

        needsLayout = true
        let fg: NSColor
        let bg: NSColor
        let border: NSColor

        switch style {
        case .primary:
            fg = LooseInk.onHUDAction
            let accent = LooseInk.hudAction
            if isPressed {
                bg = accent.blended(withFraction: 0.15, of: .black) ?? accent
            } else if isHovered {
                bg = accent.blended(withFraction: 0.10, of: .white) ?? accent
            } else {
                bg = accent
            }
            border = NSColor(calibratedWhite: 1.0, alpha: 0.24)

        case .activeTint(let tint):
            fg = .white
            if isPressed {
                bg = tint.withAlphaComponent(0.42)
            } else if isHovered {
                bg = tint.withAlphaComponent(0.36)
            } else {
                bg = tint.withAlphaComponent(0.28)
            }
            border = tint.withAlphaComponent(0.55)

        case .secondary:
            fg = NSColor(calibratedWhite: 0.95, alpha: 0.96)
            if isPressed {
                bg = NSColor(calibratedWhite: 1.0, alpha: 0.20)
            } else if isHovered {
                bg = NSColor(calibratedWhite: 1.0, alpha: 0.14)
            } else {
                bg = NSColor(calibratedWhite: 1.0, alpha: 0.085)
            }
            border = NSColor(calibratedWhite: 1.0, alpha: isHovered ? 0.18 : 0.10)

        case .iconOnly:
            fg = NSColor(calibratedWhite: 0.86, alpha: 0.92)
            if isPressed {
                bg = NSColor(calibratedWhite: 1.0, alpha: 0.20)
            } else if isHovered {
                bg = NSColor(calibratedWhite: 1.0, alpha: 0.13)
            } else {
                bg = NSColor(calibratedWhite: 1.0, alpha: 0.07)
            }
            border = NSColor(calibratedWhite: 1.0, alpha: isHovered ? 0.18 : 0.08)
        }

        titleLabel.textColor = fg
        iconView.contentTintColor = fg
        layer?.backgroundColor = bg.cgColor
        layer?.borderColor = border.cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        if isEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        if isPressed {
            isPressed = false
            animateScale(1.0)
        }
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        updateAppearance()
        animateScale(0.965)
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let wasPressed = isPressed
        isPressed = false
        animateScale(1.0)
        updateAppearance()
        let pt = convert(event.locationInWindow, from: nil)
        if wasPressed && bounds.contains(pt) {
            onClick?()
        }
    }

    private func animateScale(_ scale: CGFloat) {
        guard let layer else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer.transform = CATransform3DIdentity
            return
        }
        let cx = bounds.midX
        let cy = bounds.midY
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, cx, cy, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)

        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = layer.presentation()?.transform ?? layer.transform
        anim.toValue = t
        anim.duration = scale < 1.0 ? 0.10 : 0.16
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.transform = t
        layer.add(anim, forKey: "press")
    }
}
