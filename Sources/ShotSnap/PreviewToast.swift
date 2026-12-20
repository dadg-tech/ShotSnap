import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import UniformTypeIdentifiers

/// Native macOS-styled interactive floating preview pill (Control Center / HUD glass aesthetic).
/// Supports hover-to-pause, click-to-open-in-Preview, drag-to-share, live gradient theme swatches,
/// Clean/Raw toggle, OCR, Pin, Edit, Finder, Copy, and Send.
/// Tears down its panel and all image buffers completely on dismiss (zero idle RAM).
@MainActor
final class PreviewToast {
    struct Actions {
        var onSelectTheme: (BackgroundTheme) -> Void
        var onToggleClean: () -> Void
        var onSend: () -> Void
        var onCopy: () -> Void
        var onRevealInFinder: () -> Void
        var onOpenPreview: () -> Void
        var onOCR: () -> Bool
        var onPin: () -> Void
        var onEdit: () -> Void
        var onDismiss: () -> Void
    }

    private var panel: NSPanel?
    private var contentView: ToastContentView?
    private var dismissWork: DispatchWorkItem?
    private var onCleanup: (() -> Void)?
    private var isHovering = false
    private let autoDismissDelay: TimeInterval = 5.0

    func show(
        pngData: Data,
        width: Int,
        height: Int,
        statusText: String,
        currentTheme: BackgroundTheme,
        cleanEnabled: Bool,
        sendLabel: String,
        hasSavedFile: Bool = false,
        actions: Actions
    ) {
        if let existingPanel = panel, let existingView = contentView {
            existingView.update(
                pngData: pngData,
                width: width,
                height: height,
                statusText: statusText,
                currentTheme: currentTheme,
                cleanEnabled: cleanEnabled,
                sendLabel: sendLabel,
                hasSavedFile: hasSavedFile
            )
            scheduleDismiss()
            existingPanel.orderFrontRegardless()
            return
        }

        dismiss()

        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let panelW: CGFloat = 344
        let panelH: CGFloat = 282
        let margin: CGFloat = 18
        let targetFrame = NSRect(
            x: screen.visibleFrame.maxX - panelW - margin,
            y: screen.visibleFrame.minY + margin,
            width: panelW,
            height: panelH
        )

        let p = NSPanel(
            contentRect: targetFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.appearance = NSAppearance(named: .darkAqua)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let root = ToastContentView(
            frame: NSRect(origin: .zero, size: targetFrame.size),
            pngData: pngData,
            width: width,
            height: height,
            statusText: statusText,
            currentTheme: currentTheme,
            cleanEnabled: cleanEnabled,
            sendLabel: sendLabel,
            hasSavedFile: hasSavedFile,
            actions: actions,
            onHoverChanged: { [weak self] hovering in
                self?.isHovering = hovering
                if hovering {
                    self?.dismissWork?.cancel()
                    self?.dismissWork = nil
                } else {
                    self?.scheduleDismiss()
                }
            }
        )

        p.contentView = root
        p.alphaValue = 0.0
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduceMotion {
            p.setFrame(targetFrame.offsetBy(dx: 0, dy: -8), display: false)
        }
        p.orderFrontRegardless()
        panel = p
        contentView = root
        onCleanup = actions.onDismiss

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduceMotion ? 0.12 : 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().alphaValue = 1.0
            if !reduceMotion {
                p.animator().setFrame(targetFrame, display: true)
            }
        }

        scheduleDismiss()
    }

    private func scheduleDismiss() {
        dismissWork?.cancel()
        dismissWork = nil
        guard !isHovering else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.dismiss()
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + autoDismissDelay, execute: work)
    }

    func dismiss() {
        dismissWork?.cancel()
        dismissWork = nil
        isHovering = false
        let cleanup = onCleanup
        onCleanup = nil
        if let p = panel {
            p.orderOut(nil)
            p.contentView = nil
            panel = nil
            contentView = nil
            cleanup?()
        }
    }
}

/// Custom Apple-HIG translucent glass button with immediate pointer-down response,
/// crisp hover luminance lift, SF Symbol alignment, and zero jarring Light-Mode bezels.
private final class GlassButton: NSView {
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

    private let contentStack = NSStackView()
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

        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5

        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 4.5
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.alignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        contentStack.addArrangedSubview(iconView)
        contentStack.addArrangedSubview(titleLabel)
        addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            iconView.widthAnchor.constraint(lessThanOrEqualToConstant: 14),
            iconView.heightAnchor.constraint(lessThanOrEqualToConstant: 14)
        ])

        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func updateAppearance() {
        let weight: NSFont.Weight = {
            if case .primary = style { return .semibold }
            return .medium
        }()
        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        titleLabel.isHidden = title.isEmpty

        if let symbolName {
            let cfg = NSImage.SymbolConfiguration(pointSize: fontSize - 0.5, weight: weight)
            iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
                .withSymbolConfiguration(cfg)
            iconView.isHidden = false
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }

        let fg: NSColor
        let bg: NSColor
        let border: NSColor

        switch style {
        case .primary:
            fg = .white
            if isPressed {
                bg = NSColor(calibratedRed: 0.04, green: 0.42, blue: 0.90, alpha: 1.0)
            } else if isHovered {
                bg = NSColor(calibratedRed: 0.14, green: 0.56, blue: 1.0, alpha: 1.0)
            } else {
                bg = NSColor(calibratedRed: 0.08, green: 0.49, blue: 0.98, alpha: 0.96)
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
        anim.duration = scale < 1.0 ? 0.08 : 0.14
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.transform = t
        layer.add(anim, forKey: "press")
    }
}

/// Crisp circular theme swatch displaying the real theme gradient (macOS color-picker ring style).
private final class ThemeSwatchButton: NSView {
    let theme: BackgroundTheme
    var isSelected: Bool = false {
        didSet { updateRing() }
    }
    var onClick: ((BackgroundTheme) -> Void)?

    private let dotLayer = CAGradientLayer()
    private let checkIcon = NSImageView()
    private let ringLayer = CALayer()
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false

    init(frame: NSRect, theme: BackgroundTheme, selected: Bool) {
        self.theme = theme
        self.isSelected = selected
        super.init(frame: frame)
        wantsLayer = true
        toolTip = theme.title

        let outer = bounds
        ringLayer.frame = outer
        ringLayer.cornerRadius = outer.width * 0.5
        ringLayer.borderWidth = 1.5
        layer?.addSublayer(ringLayer)

        let dotInset: CGFloat = 3.0
        let dotRect = outer.insetBy(dx: dotInset, dy: dotInset)
        dotLayer.frame = dotRect
        dotLayer.cornerRadius = dotRect.width * 0.5
        dotLayer.startPoint = CGPoint(x: 0, y: 1)
        dotLayer.endPoint = CGPoint(x: 1, y: 0)

        if theme.isTransparent {
            dotLayer.colors = [
                NSColor(calibratedWhite: 0.30, alpha: 1).cgColor,
                NSColor(calibratedWhite: 0.20, alpha: 1).cgColor
            ]
            checkIcon.frame = dotRect.insetBy(dx: 2.5, dy: 2.5)
            checkIcon.image = NSImage(systemSymbolName: "checkerboard.rectangle", accessibilityDescription: "Clean")
            checkIcon.contentTintColor = NSColor(calibratedWhite: 0.92, alpha: 0.95)
            checkIcon.imageScaling = .scaleProportionallyDown
            addSubview(checkIcon)
        } else {
            let s = theme.gradientColors.start
            let e = theme.gradientColors.end
            dotLayer.colors = [
                NSColor(srgbRed: s.0, green: s.1, blue: s.2, alpha: 1).cgColor,
                NSColor(srgbRed: e.0, green: e.1, blue: e.2, alpha: 1).cgColor
            ]
        }
        dotLayer.borderWidth = 0.5
        dotLayer.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.22).cgColor
        layer?.addSublayer(dotLayer)
        if !theme.isTransparent {
            checkIcon.isHidden = true
        }
        updateRing()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func updateRing() {
        if isSelected {
            ringLayer.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.95).cgColor
        } else if isHovered {
            ringLayer.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.40).cgColor
        } else {
            ringLayer.borderColor = NSColor.clear.cgColor
        }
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
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateRing()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateRing()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onClick?(theme)
        }
    }
}

private final class PassiveImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class ToastContentView: NSView, NSDraggingSource {
    private var pngData: Data
    private var previewImage: NSImage?
    private var imgWidth: Int
    private var imgHeight: Int
    private var statusText: String
    private var currentTheme: BackgroundTheme
    private var cleanEnabled: Bool
    private var sendLabel: String
    private var hasSavedFile: Bool
    private let actions: PreviewToast.Actions
    private let onHoverChanged: (Bool) -> Void

    private var trackingAreaRef: NSTrackingArea?
    private var copyFeedbackReset: DispatchWorkItem?
    private var ocrFeedbackReset: DispatchWorkItem?
    private var thumbMouseDownPoint: NSPoint?
    private var didStartThumbDrag = false

    private let glassView = NSVisualEffectView()
    private let thumbContainer = NSView()
    private let thumbView = PassiveImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let dimensionLabel = NSTextField(labelWithString: "")
    private let closeButton: GlassButton
    private let cleanButton: GlassButton
    private let ocrButton: GlassButton
    private let pinButton: GlassButton
    private let editButton: GlassButton
    private let revealButton: GlassButton
    private let copyButton: GlassButton
    private let sendButton: GlassButton
    private var swatchButtons: [ThemeSwatchButton] = []

    init(
        frame: NSRect,
        pngData: Data,
        width: Int,
        height: Int,
        statusText: String,
        currentTheme: BackgroundTheme,
        cleanEnabled: Bool,
        sendLabel: String,
        hasSavedFile: Bool,
        actions: PreviewToast.Actions,
        onHoverChanged: @escaping (Bool) -> Void
    ) {
        self.pngData = pngData
        self.previewImage = NSImage(data: pngData)
        self.imgWidth = width
        self.imgHeight = height
        self.statusText = statusText
        self.currentTheme = currentTheme
        self.cleanEnabled = cleanEnabled
        self.sendLabel = sendLabel
        self.hasSavedFile = hasSavedFile
        self.actions = actions
        self.onHoverChanged = onHoverChanged

        let inset: CGFloat = 14
        let gap: CGFloat = 7
        let w = frame.width
        let h = frame.height

        self.closeButton = GlassButton(
            frame: NSRect(x: w - inset - 22, y: h - 30, width: 22, height: 22),
            symbolName: "xmark",
            style: .iconOnly,
            fontSize: 10,
            cornerRadius: 11
        )

        let toolsY: CGFloat = 50
        let toolH: CGFloat = 26
        let cleanW: CGFloat = 80
        let ocrW: CGFloat = 88
        let smallW: CGFloat = (w - inset * 2 - gap * 3 - cleanW - ocrW) / 2

        self.cleanButton = GlassButton(
            frame: NSRect(x: inset, y: toolsY, width: cleanW, height: toolH),
            title: cleanEnabled ? "Clean" : "Raw",
            symbolName: "scissors",
            style: cleanEnabled ? .activeTint(.systemTeal) : .secondary,
            fontSize: 11,
            cornerRadius: 8
        )
        self.ocrButton = GlassButton(
            frame: NSRect(x: inset + cleanW + gap, y: toolsY, width: ocrW, height: toolH),
            title: "OCR",
            symbolName: "text.viewfinder",
            style: .secondary,
            fontSize: 11,
            cornerRadius: 8
        )
        self.pinButton = GlassButton(
            frame: NSRect(x: inset + cleanW + ocrW + gap * 2, y: toolsY, width: smallW, height: toolH),
            title: "Pin",
            symbolName: "pin",
            style: .secondary,
            fontSize: 11,
            cornerRadius: 8
        )
        self.editButton = GlassButton(
            frame: NSRect(x: inset + cleanW + ocrW + smallW + gap * 3, y: toolsY, width: smallW, height: toolH),
            title: "Edit",
            symbolName: "pencil.tip",
            style: .secondary,
            fontSize: 11,
            cornerRadius: 8
        )

        let actionY: CGFloat = 14
        let actionH: CGFloat = 30
        let revealW: CGFloat = 34
        let copyW: CGFloat = 82
        let sendX = inset + revealW + gap + copyW + gap

        self.revealButton = GlassButton(
            frame: NSRect(x: inset, y: actionY, width: revealW, height: actionH),
            symbolName: "folder",
            style: .secondary,
            fontSize: 12,
            cornerRadius: 9
        )
        self.copyButton = GlassButton(
            frame: NSRect(x: inset + revealW + gap, y: actionY, width: copyW, height: actionH),
            title: "Copy",
            symbolName: "doc.on.doc",
            style: .secondary,
            fontSize: 11.5,
            cornerRadius: 9
        )
        self.sendButton = GlassButton(
            frame: NSRect(x: sendX, y: actionY, width: w - sendX - inset, height: actionH),
            title: sendLabel,
            symbolName: "paperplane.fill",
            style: .primary,
            fontSize: 11.5,
            cornerRadius: 9
        )

        super.init(frame: frame)
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupUI() {
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        // Translucent macOS HUD material (solidifies when Reduce Transparency is on).
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if reduceTransparency {
            layer?.backgroundColor = NSColor(calibratedWhite: 0.13, alpha: 0.98).cgColor
        } else {
            glassView.frame = bounds
            glassView.autoresizingMask = [.width, .height]
            glassView.material = .hudWindow
            glassView.blendingMode = .behindWindow
            glassView.state = .active
            glassView.appearance = NSAppearance(named: .darkAqua)
            glassView.wantsLayer = true
            glassView.layer?.cornerRadius = 16
            glassView.layer?.cornerCurve = .continuous
            glassView.layer?.masksToBounds = true
            addSubview(glassView)

            // Subtle dark tint layer for reliable vibrancy contrast.
            let tintOverlay = NSView(frame: bounds)
            tintOverlay.wantsLayer = true
            tintOverlay.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.42).cgColor
            addSubview(tintOverlay)
        }

        // Specular 0.5pt outer glass rim.
        layer?.borderWidth = 0.75
        layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.18).cgColor

        let inset: CGFloat = 14
        let h = bounds.height
        let w = bounds.width

        // Header row
        statusLabel.frame = NSRect(x: inset, y: h - 28, width: w - inset * 2 - 28, height: 18)
        statusLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        statusLabel.textColor = NSColor(calibratedWhite: 0.96, alpha: 0.96)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.stringValue = statusText
        addSubview(statusLabel)

        closeButton.toolTip = "Close"
        closeButton.onClick = { [weak self] in self?.actions.onDismiss() }
        addSubview(closeButton)

        // Thumbnail preview well
        let thumbTop = h - 38
        let thumbBottom: CGFloat = 112
        thumbContainer.frame = NSRect(x: inset, y: thumbBottom, width: w - inset * 2, height: thumbTop - thumbBottom)
        thumbContainer.wantsLayer = true
        thumbContainer.layer?.cornerRadius = 10
        thumbContainer.layer?.cornerCurve = .continuous
        thumbContainer.layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.34).cgColor
        thumbContainer.layer?.borderWidth = 0.5
        thumbContainer.layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.10).cgColor
        thumbContainer.layer?.masksToBounds = true
        addSubview(thumbContainer)

        thumbView.frame = thumbContainer.bounds.insetBy(dx: 4, dy: 4)
        thumbView.imageScaling = .scaleProportionallyUpOrDown
        thumbView.image = previewImage
        thumbContainer.addSubview(thumbView)

        // Theme gradient swatches row
        let swatchY: CGFloat = 84
        let swatchSize: CGFloat = 22
        let swatchGap: CGFloat = 7
        for (i, theme) in BackgroundTheme.allCases.enumerated() {
            let sw = ThemeSwatchButton(
                frame: NSRect(x: inset + CGFloat(i) * (swatchSize + swatchGap), y: swatchY, width: swatchSize, height: swatchSize),
                theme: theme,
                selected: theme == currentTheme
            )
            sw.onClick = { [weak self] selectedTheme in
                self?.actions.onSelectTheme(selectedTheme)
            }
            addSubview(sw)
            swatchButtons.append(sw)
        }

        let dimX = inset + CGFloat(BackgroundTheme.allCases.count) * (swatchSize + swatchGap) + 8
        dimensionLabel.frame = NSRect(x: dimX, y: swatchY + 4, width: w - dimX - inset, height: 14)
        dimensionLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        dimensionLabel.textColor = NSColor(calibratedWhite: 0.72, alpha: 0.88)
        dimensionLabel.alignment = .right
        dimensionLabel.stringValue = "\(imgWidth)×\(imgHeight)"
        addSubview(dimensionLabel)

        // Tools row
        cleanButton.toolTip = "Toggle Smart Post Cleanup"
        cleanButton.onClick = { [weak self] in self?.actions.onToggleClean() }
        addSubview(cleanButton)

        ocrButton.toolTip = "Copy text from screenshot (EN/RU)"
        ocrButton.onClick = { [weak self] in self?.handleOCRClick() }
        addSubview(ocrButton)

        pinButton.toolTip = "Pin floating screenshot on screen"
        pinButton.onClick = { [weak self] in self?.actions.onPin() }
        addSubview(pinButton)

        editButton.toolTip = "Pixelate or annotate screenshot"
        editButton.onClick = { [weak self] in self?.actions.onEdit() }
        addSubview(editButton)

        // Bottom primary action row
        revealButton.toolTip = "Reveal in Finder"
        revealButton.isEnabled = hasSavedFile
        revealButton.onClick = { [weak self] in self?.actions.onRevealInFinder() }
        addSubview(revealButton)

        copyButton.toolTip = "Copy PNG to clipboard"
        copyButton.onClick = { [weak self] in self?.handleCopyClick() }
        addSubview(copyButton)

        sendButton.toolTip = sendLabel
        sendButton.onClick = { [weak self] in self?.actions.onSend() }
        addSubview(sendButton)
    }

    func update(
        pngData: Data,
        width: Int,
        height: Int,
        statusText: String,
        currentTheme: BackgroundTheme,
        cleanEnabled: Bool,
        sendLabel: String,
        hasSavedFile: Bool
    ) {
        self.pngData = pngData
        self.previewImage = NSImage(data: pngData)
        self.imgWidth = width
        self.imgHeight = height
        self.statusText = statusText
        self.currentTheme = currentTheme
        self.cleanEnabled = cleanEnabled
        self.sendLabel = sendLabel
        self.hasSavedFile = hasSavedFile

        thumbView.image = previewImage
        statusLabel.stringValue = statusText
        dimensionLabel.stringValue = "\(width)×\(height)"
        sendButton.title = sendLabel
        sendButton.toolTip = sendLabel
        revealButton.isEnabled = hasSavedFile

        cleanButton.title = cleanEnabled ? "Clean" : "Raw"
        cleanButton.style = cleanEnabled ? .activeTint(.systemTeal) : .secondary

        for sw in swatchButtons {
            sw.isSelected = (sw.theme == currentTheme)
        }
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
        addCursorRect(thumbContainer.frame, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged(false)
    }

    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if thumbContainer.frame.contains(loc) {
            thumbMouseDownPoint = loc
            didStartThumbDrag = false
        } else {
            thumbMouseDownPoint = nil
            didStartThumbDrag = false
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = thumbMouseDownPoint, !didStartThumbDrag else { return }
        let loc = convert(event.locationInWindow, from: nil)
        guard hypot(loc.x - start.x, loc.y - start.y) >= 5 else { return }
        didStartThumbDrag = true
        let pbItem = NSPasteboardItem()
        pbItem.setData(pngData, forType: .png)
        let draggingItem = NSDraggingItem(pasteboardWriter: pbItem)
        draggingItem.setDraggingFrame(thumbContainer.frame, contents: previewImage)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            thumbMouseDownPoint = nil
            didStartThumbDrag = false
        }
        guard thumbMouseDownPoint != nil, !didStartThumbDrag else { return }
        let loc = convert(event.locationInWindow, from: nil)
        if thumbContainer.frame.contains(loc) {
            actions.onOpenPreview()
        }
    }

    private func handleOCRClick() {
        ocrFeedbackReset?.cancel()
        let found = actions.onOCR()
        ocrButton.title = found ? "Copied" : "No Text"
        ocrButton.symbolName = found ? "checkmark" : "exclamationmark.circle"
        ocrButton.style = found ? .activeTint(.systemGreen) : .secondary
        let reset = DispatchWorkItem { [weak self] in
            self?.ocrButton.title = "OCR"
            self?.ocrButton.symbolName = "text.viewfinder"
            self?.ocrButton.style = .secondary
            self?.ocrFeedbackReset = nil
        }
        ocrFeedbackReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: reset)
    }

    private func handleCopyClick() {
        actions.onCopy()
        copyFeedbackReset?.cancel()
        copyButton.title = "Copied"
        copyButton.symbolName = "checkmark"
        copyButton.style = .activeTint(.systemGreen)
        let reset = DispatchWorkItem { [weak self] in
            self?.copyButton.title = "Copy"
            self?.copyButton.symbolName = "doc.on.doc"
            self?.copyButton.style = .secondary
            self?.copyFeedbackReset = nil
        }
        copyFeedbackReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: reset)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        actions.onDismiss()
    }
}
