import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import UniformTypeIdentifiers

/// Use the current AppKit button metrics for the compact panel's action rows.
@MainActor
private enum PreviewLayout {
    static let buttonHeight = NSButton(title: localized("Копировать", "Copy"), target: nil, action: nil).intrinsicContentSize.height
    static let actionsY: CGFloat = 14
    static let toolsY = actionsY + buttonHeight + 6
    static let appearanceY = toolsY + buttonHeight + 6
    static let paletteY = appearanceY + buttonHeight + 6
    static let thumbnailY = paletteY + 30 + 6
}

/// Native macOS-styled interactive floating preview pill (Control Center / HUD glass aesthetic).
/// Supports hover-to-pause, click-to-open-in-Preview, drag-to-share, live gradient theme swatches,
/// Clean/Raw toggle, OCR, Pin, Edit, Finder, Copy, and Send.
/// Tears down its panel and all image buffers completely on dismiss (zero idle RAM).
@MainActor
final class PreviewToast {
    struct Trim {
        let session: ClipSession
        let style: StyleConfig
        let range: ClosedRange<TimeInterval>

        func selection(start: Double, end: Double) -> ClosedRange<Double>? {
            // AVPlayerItem uses invalid times for an unrestricted endpoint.
            let lower = start.isFinite ? max(0, start) : 0
            let upper = end.isFinite ? min(session.duration, end) : session.duration
            guard lower < upper else { return nil }
            return lower...upper
        }
    }

    @MainActor struct Actions {
        var appearance: AppearanceRequest?
        var ownsClipboard: () -> Bool = { false }
        var onAppearance: (AppearanceRequest) -> Void = { _ in }
        var onSend: () -> Void
        var onCopy: () -> Void
        var onRevealInFinder: () -> Void
        var onOpenPreview: () -> Void
        var onOCR: (@escaping @MainActor (Bool) -> Void) -> Void = { $0(false) }
        var onPin: () -> Void = {}
        var onEdit: () -> Void = {}
        var onLive: (() -> Void)?
        var onToggleClipFormat: (() -> Void)?
        var onTrim: (ClosedRange<TimeInterval>) -> Void = { _ in }
        var onDismiss: () -> Void
    }

    private var editor: AppearancePanel?
    private var panel: NSPanel?
    private var contentView: ToastContentView?
    private var dismissWork: DispatchWorkItem?
    private var onCleanup: (() -> Void)?
    private var persistent = false
    private var hiddenForCapture = false
    private var isHovering = false
    private var isShowingOCRFeedback = false
    private var isExporting = false
    private var trimEditor: ClipTrimEditor?
    private let autoDismissDelay: TimeInterval = 5.0

    func show(
        displayID: CGDirectDisplayID?,
        pngData: Data,
        width: Int,
        height: Int,
        statusText: String,
        currentTheme: BackgroundTheme,
        cleanEnabled: Bool,
        sendLabel: String,
        hasSavedFile: Bool = false,
        clipURL: URL? = nil,
        clipFormat: ClipFormat = .gif,
        fileSizeBytes: Int64? = nil,
        clipTrim: Trim? = nil,
        persistent: Bool = false,
        actions: Actions
    ) {
        var actions = actions
        actions.onAppearance = { [weak self] in self?.editAppearance($0) }
        if let existingPanel = panel, let existingView = contentView,
           (existingView.clipURL == nil) == (clipURL == nil) {
            guard existingView.accepts(theme: currentTheme) else { return }
            closeTrim()
            self.persistent = persistent
            existingView.update(
                pngData: pngData,
                width: width,
                height: height,
                statusText: statusText,
                currentTheme: currentTheme,
                cleanEnabled: cleanEnabled,
                sendLabel: sendLabel,
                hasSavedFile: hasSavedFile,
                clipURL: clipURL,
                fileSizeBytes: fileSizeBytes,
                clipTrim: clipTrim,
                actions: actions
            )
            existingView.refreshWallpaper(displayID: displayID)
            existingView.setClipFormat(clipFormat)
            setExporting(nil, failure: nil)
            onCleanup = actions.onDismiss
            scheduleDismiss()
            if !hiddenForCapture, editor == nil { existingPanel.orderFrontRegardless() }
            return
        }

        dismiss()
        self.persistent = persistent

        let captureScreen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
        guard let screen = captureScreen ?? NSScreen.main ?? NSScreen.screens.first else {
            if clipURL != nil { actions.onDismiss() }
            return
        }
        let panelW: CGFloat = 344
        let panelH = PreviewLayout.thumbnailY + 168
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
        p.hidesOnDeactivate = false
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
            clipURL: clipURL,
            fileSizeBytes: fileSizeBytes,
            clipTrim: clipTrim,
            actions: actions,
            onDismissRequested: { [weak self] in self?.dismiss() },
            onRequestTrim: { [weak self] trim, apply in self?.beginTrim(trim, apply: apply) },
            onHoverChanged: { [weak self] hovering in
                self?.isHovering = hovering
                if hovering {
                    self?.dismissWork?.cancel()
                    self?.dismissWork = nil
                } else {
                    self?.scheduleDismiss()
                }
            },
            onOCRFeedbackChanged: { [weak self] isShowing in
                self?.isShowingOCRFeedback = isShowing
                self?.scheduleDismiss()
            }
        )

        root.setClipFormat(clipFormat)
        root.refreshWallpaper(displayID: displayID)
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

    private func beginTrim(_ trim: Trim, apply: @escaping (ClosedRange<Double>) -> Void) {
        guard let panel, let screen = panel.screen, trimEditor == nil, !isExporting, !hiddenForCapture else { return }
        let frame = ClipTrimEditor.expandedFrame(from: panel.frame, within: screen.visibleFrame)
        let view = ClipTrimEditor(compactFrame: panel.frame, size: frame.size)
        trimEditor = view
        dismissWork?.cancel()
        panel.contentView = nil
        panel.setFrame(frame, display: false)
        panel.contentView = view
        view.start(trim) { [weak self, weak view] range, failed in
            guard let self, let view, self.trimEditor === view else { return }
            self.closeTrim()
            if failed {
                self.contentView?.setExporting(nil, failure: localized("Не удалось открыть обрезку", "Could not trim clip"))
            }
            self.scheduleDismiss()
            if let range, range != trim.range { apply(range) }
        }
    }

    private func closeTrim() {
        guard let trimEditor else { return }
        self.trimEditor = nil
        trimEditor.close()
        panel?.contentView = nil
        panel?.setFrame(trimEditor.compactFrame, display: false)
        panel?.contentView = contentView
        isHovering = false
    }

    private func editAppearance(_ request: AppearanceRequest) {
        guard let panel, editor == nil, !isExporting, !hiddenForCapture else { return }
        let draft = AppearancePanel(anchor: panel, request: request) { [weak self] result in
            guard let self, !self.hiddenForCapture else { return }
            self.closeEditor()
            self.panel?.orderFrontRegardless()
            self.isHovering = false
            self.scheduleDismiss()
            if let result { request.apply(result) }
        }
        editor = draft
        dismissWork?.cancel()
        panel.orderOut(nil)
        draft.makeKeyAndOrderFront(nil)
    }

    private func closeEditor() {
        guard let editor else { return }
        editor.orderOut(nil)
        editor.contentView = nil
        self.editor = nil
    }

    private func scheduleDismiss() {
        dismissWork?.cancel()
        dismissWork = nil
        guard !persistent, !hiddenForCapture, editor == nil, !isHovering, !isShowingOCRFeedback, !isExporting, trimEditor == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.dismiss()
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + autoDismissDelay, execute: work)
    }

    func showCleanupFailure() {
        contentView?.showCleanupFailure()
    }

    func setClipFormat(_ format: ClipFormat) {
        if contentView?.clipURL == nil { contentView?.setClipFormat(format) }
    }

    func setClipEncoding(_ format: ClipFormat?, error: Bool = false) {
        setExporting(format.map { localized("Экспорт \($0.rawValue.uppercased())…", "Exporting \($0.rawValue.uppercased())…") },
                     failure: error ? localized("Ошибка экспорта. Показан прежний клип", "Export failed. Showing previous clip") : nil)
    }

    func setPhotoRendering(_ active: Bool) {
        guard contentView?.clipURL == nil else { return }
        setExporting(active ? localized("Применяю оформление…", "Applying style…") : nil,
                     failure: active ? nil : localized("Не удалось применить оформление", "Could not apply style"))
    }

    private func setExporting(_ message: String?, failure: String?) {
        isExporting = message != nil
        contentView?.setExporting(message, failure: failure)
        scheduleDismiss()
    }

    func hideForCapture() {
        guard panel != nil, !hiddenForCapture else { return }
        guard persistent || isExporting || trimEditor != nil || editor != nil else { dismiss(); return }
        hiddenForCapture = true
        trimEditor?.pause()
        contentView?.cancelPendingTool()
        editor?.orderOut(nil)
        dismissWork?.cancel()
        panel?.orderOut(nil)
    }

    func restoreAfterCancellation() {
        guard hiddenForCapture else { return }
        hiddenForCapture = false
        if let editor { editor.makeKeyAndOrderFront(nil) } else { panel?.orderFrontRegardless() }
        isHovering = false
        scheduleDismiss()
    }

    func dismiss() {
        closeEditor()
        hiddenForCapture = false
        persistent = false
        dismissWork?.cancel()
        dismissWork = nil
        isHovering = false
        isShowingOCRFeedback = false
        isExporting = false
        closeTrim()
        let cleanup = onCleanup
        onCleanup = nil
        if let p = panel {
            contentView?.clearThumbnail()
            p.orderOut(nil)
            p.contentView = nil
            panel = nil
            contentView = nil
            cleanup?()
        }
    }
}

final class ThemeSwatchButton: NSView {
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

    init(frame: NSRect, theme: BackgroundTheme, selected: Bool, customColor: RGB) {
        self.theme = theme
        self.isSelected = selected
        super.init(frame: frame)
        wantsLayer = true
        toolTip = theme.title
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(theme.title)

        let outer = bounds
        ringLayer.frame = outer
        ringLayer.cornerRadius = 9
        ringLayer.borderWidth = 1.5
        layer?.addSublayer(ringLayer)

        let dotInset: CGFloat = 3.0
        let dotRect = outer.insetBy(dx: dotInset, dy: dotInset)
        dotLayer.frame = dotRect
        dotLayer.cornerRadius = 6
        dotLayer.startPoint = CGPoint(x: 0, y: 1)
        dotLayer.endPoint = CGPoint(x: 1, y: 0)

        layer?.addSublayer(dotLayer)
        if theme.isTransparent {
            dotLayer.masksToBounds = true
            dotLayer.backgroundColor = NSColor(white: 0.86, alpha: 1).cgColor
            let checker = CAShapeLayer()
            let path = CGMutablePath()
            let side = dotRect.width / 6
            for y in 0..<6 {
                for x in stride(from: y % 2, to: 6, by: 2) {
                    path.addRect(CGRect(x: CGFloat(x) * side, y: CGFloat(y) * side, width: side, height: side))
                }
            }
            checker.path = path
            checker.fillColor = NSColor(white: 0.55, alpha: 1).cgColor
            dotLayer.addSublayer(checker)
        } else if theme.usesWallpaper {
            dotLayer.colors = [
                NSColor(calibratedWhite: 0.30, alpha: 1).cgColor,
                NSColor(calibratedWhite: 0.20, alpha: 1).cgColor
            ]
            checkIcon.frame = dotRect.insetBy(dx: 2.5, dy: 2.5)
            let symbol = theme == .wallpaper ? "photo.fill" : "aqi.medium"
            checkIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: theme.title)
            checkIcon.contentTintColor = NSColor(calibratedWhite: 0.92, alpha: 0.95)
            checkIcon.imageScaling = .scaleProportionallyDown
            addSubview(checkIcon)
        } else {
            let s = theme == .custom ? customColor.components : theme.gradientColors.start
            let e = theme == .custom ? customColor.components : theme.gradientColors.end
            dotLayer.colors = [
                NSColor(srgbRed: s.0, green: s.1, blue: s.2, alpha: 1).cgColor,
                NSColor(srgbRed: e.0, green: e.1, blue: e.2, alpha: 1).cgColor
            ]
        }
        dotLayer.borderWidth = 0.5
        dotLayer.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.22).cgColor
        updateRing()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setWallpaper(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        checkIcon.isHidden = image != nil
        dotLayer.colors = nil
        dotLayer.backgroundColor = NSColor.darkGray.cgColor
        dotLayer.contents = image
        dotLayer.contentsGravity = .resizeAspectFill
        dotLayer.minificationFilter = .trilinear
        dotLayer.masksToBounds = true
        CATransaction.commit()
    }

    private func updateRing() {
        setAccessibilitySelected(isSelected)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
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

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?(theme)
        return true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onClick?(theme)
        }
    }
}

private final class PassiveImageView: NSImageView {
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .high
        super.draw(dirtyRect)
        NSGraphicsContext.restoreGraphicsState()
    }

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
    private var actions: PreviewToast.Actions
    private let onDismissRequested: () -> Void
    private let onRequestTrim: (PreviewToast.Trim, @escaping (ClosedRange<Double>) -> Void) -> Void
    private let onHoverChanged: (Bool) -> Void
    private let onOCRFeedbackChanged: (Bool) -> Void

    private var trackingAreaRef: NSTrackingArea?
    private var copyFeedbackReset: DispatchWorkItem?
    private var ocrFeedbackReset: DispatchWorkItem?
    private var isReading = false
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
    private let liveButton: GlassButton
    private let trimButton = GlassButton(frame: .zero, title: localized("Обрезать", "Trim"), symbolName: "scissors",
                                         fontSize: NSFont.smallSystemFontSize)
    private var clipTrim: PreviewToast.Trim?
    private(set) var clipURL: URL?
    private var fileSizeBytes: Int64?
    private var isExporting = false
    private let revealButton: GlassButton
    private let copyButton: GlassButton
    private let sendButton: GlassButton
    private let appearanceButton = GlassButton(
        frame: NSRect(x: 14, y: PreviewLayout.appearanceY, width: 124, height: PreviewLayout.buttonHeight),
        title: localized("Оформление", "Appearance"), symbolName: "slider.horizontal.3", fontSize: NSFont.systemFontSize
    )
    private var swatchButtons: [ThemeSwatchButton] = []
    private var wallpapers: WallpaperPreviews?
    private var wallpaperTask: Task<Void, Never>?
    private var quickPreview: AppearanceModel?
    private var pendingTool: (button: GlassButton, target: pid_t?, changeCount: Int)?

    private var tools: [GlassButton] {
        [appearanceButton, cleanButton, ocrButton, pinButton, editButton, liveButton,
         trimButton, revealButton, copyButton, sendButton]
    }

    func refreshWallpaper(displayID: CGDirectDisplayID?) {
        guard wallpaperTask == nil, !swatchButtons.isEmpty else { return }
        let source = actions.appearance?.style.wallpaper ?? DesktopWallpaper.current(displayID: displayID)
        wallpaperTask = Task { [weak self] in
            let images = await Task.detached(priority: .utility) { WallpaperPreviews(source: source) }.value
            guard let self, !Task.isCancelled else { return }
            self.wallpapers = images
            for button in self.swatchButtons where button.theme.usesWallpaper {
                button.setWallpaper(images[button.theme])
            }
        }
    }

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
        clipURL: URL?,
        fileSizeBytes: Int64?,
        clipTrim: PreviewToast.Trim?,
        actions: PreviewToast.Actions,
        onDismissRequested: @escaping () -> Void,
        onRequestTrim: @escaping (PreviewToast.Trim, @escaping (ClosedRange<Double>) -> Void) -> Void,
        onHoverChanged: @escaping (Bool) -> Void,
        onOCRFeedbackChanged: @escaping (Bool) -> Void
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
        self.clipURL = clipURL
        self.fileSizeBytes = fileSizeBytes
        self.clipTrim = clipTrim
        self.onDismissRequested = onDismissRequested
        self.onRequestTrim = onRequestTrim
        self.onHoverChanged = onHoverChanged
        self.onOCRFeedbackChanged = onOCRFeedbackChanged

        let inset: CGFloat = 14
        let gap: CGFloat = 7
        let w = frame.width
        let h = frame.height

        self.closeButton = GlassButton(
            frame: NSRect(x: w - inset - 24, y: h - 31, width: 24, height: 24),
            symbolName: "xmark",
            style: .iconOnly,
            fontSize: 11,
            cornerRadius: 12
        )

        // layoutTools assigns the frames for the current photo or clip.
        let toolFont = NSFont.smallSystemFontSize
        self.cleanButton = GlassButton(frame: .zero, symbolName: "sparkles",
                                       style: cleanEnabled ? .activeTint(.systemTeal) : .secondary, fontSize: toolFont)
        self.ocrButton = GlassButton(frame: .zero, title: "OCR", symbolName: "text.viewfinder", fontSize: toolFont)
        self.pinButton = GlassButton(frame: .zero, symbolName: "pin", fontSize: toolFont)
        self.editButton = GlassButton(frame: .zero, symbolName: "pencil", fontSize: toolFont)
        self.liveButton = GlassButton(frame: .zero, symbolName: "record.circle",
                                      style: .activeTint(.systemRed), fontSize: toolFont)

        let actionY = PreviewLayout.actionsY
        let actionH = PreviewLayout.buttonHeight
        let revealW: CGFloat = 34
        let copyW = (w - inset * 2 - revealW - 2 * gap) / 2
        let sendX = inset + revealW + gap + copyW + gap

        self.revealButton = GlassButton(
            frame: NSRect(x: inset, y: actionY, width: revealW, height: actionH),
            symbolName: "folder",
            style: .secondary,
            fontSize: NSFont.systemFontSize,
            cornerRadius: 9
        )
        self.copyButton = GlassButton(
            frame: NSRect(x: inset + revealW + gap, y: actionY, width: copyW, height: actionH),
            title: localized("Копировать", "Copy"),
            symbolName: "doc.on.doc",
            style: .secondary,
            fontSize: NSFont.systemFontSize,
            cornerRadius: 9
        )
        self.sendButton = GlassButton(
            frame: NSRect(x: sendX, y: actionY, width: w - sendX - inset, height: actionH),
            title: localized("Вставить", "Paste"),
            symbolName: "doc.on.clipboard",
            style: .primary,
            fontSize: NSFont.systemFontSize,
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

        closeButton.toolTip = localized("Закрыть", "Close")
        closeButton.onClick = onDismissRequested
        addSubview(closeButton)

        // Thumbnail preview well
        let thumbTop = h - 38
        let thumbBottom = PreviewLayout.thumbnailY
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
        updateThumbnail()
        thumbContainer.addSubview(thumbView)

        rebuildSwatches()
        appearanceButton.onClick = { [weak self] in self?.beginAppearance() }
        addSubview(appearanceButton)
        dimensionLabel.lineBreakMode = .byTruncatingTail
        dimensionLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        dimensionLabel.textColor = NSColor(calibratedWhite: 0.72, alpha: 0.88)
        dimensionLabel.alignment = .right
        updateDimensions()
        addSubview(dimensionLabel)

        // Tools row
        cleanButton.toolTip = cleanEnabled ? localized("Отключить очистку поста", "Disable post cleanup") : localized("Включить очистку поста", "Enable post cleanup")
        cleanButton.onClick = { [weak self] in self?.beginAppearance(toggleClean: true) }
        addSubview(cleanButton)

        ocrButton.toolTip = localized("Скопировать распознанный текст", "Copy recognized text")
        ocrButton.onClick = { [weak self] in self?.handleOCRClick() }
        addSubview(ocrButton)

        pinButton.toolTip = localized("Закрепить на экране", "Pin to Screen")
        pinButton.onClick = { [weak self] in self?.actions.onPin() }
        addSubview(pinButton)

        editButton.toolTip = localized("Добавить пометки или скрыть часть снимка", "Annotate or redact the screenshot")
        editButton.onClick = { [weak self] in self?.actions.onEdit() }
        addSubview(editButton)

        liveButton.toolTip = localized("Записать клип этой области", "Record a clip of this area")
        liveButton.onClick = { [weak self] in
            guard let self else { return }
            if let toggle = self.actions.onToggleClipFormat { toggle() }
            else { self.actions.onLive?() }
        }
        addSubview(liveButton)
        trimButton.toolTip = localized("Выбрать начало и конец клипа", "Select clip start and end")
        trimButton.onClick = { [weak self] in self?.beginTrim() }
        addSubview(trimButton)
        layoutTools()

        // Bottom primary action row
        revealButton.toolTip = localized("Показать в Finder", "Show in Finder")
        revealButton.isEnabled = hasSavedFile
        revealButton.onClick = { [weak self] in self?.actions.onRevealInFinder() }
        addSubview(revealButton)

        copyButton.toolTip = clipURL == nil ? localized("Скопировать снимок", "Copy Screenshot") : localized("Скопировать файл клипа", "Copy Clip File")
        copyButton.onClick = { [weak self] in self?.handleCopyClick() }
        addSubview(copyButton)

        sendButton.toolTip = sendLabel
        sendButton.onClick = { [weak self] in self?.actions.onSend() }
        addSubview(sendButton)

        // All tools resolve their actions from the most recently published image
        // or clip URL. Never retain an old export's copy / paste closure.
        for button in tools {
            let action = button.onClick
            button.onClick = { [weak self, weak button] in
                guard let self, let button else { return }
                if self.isExporting {
                    self.pendingTool = (button, NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                        NSPasteboard.general.changeCount)
                    self.statusLabel.stringValue = button === self.copyButton ? localized("Готовлю к копированию…", "Preparing to copy…") :
                        (button === self.sendButton ? localized("Готовлю к вставке…", "Preparing to paste…") : localized("Применяю оформление…", "Applying style…"))
                } else {
                    action?()
                }
            }
        }
    }

    func cancelPendingTool() { pendingTool = nil }

    private func runPendingTool() {
        guard let pending = pendingTool else { return }
        pendingTool = nil
        let button = pending.button
        guard window?.isVisible == true, !isExporting, button.isEnabled, !button.isHidden else { return }
        if button === sendButton &&
            (pending.target == nil || pending.target != NSWorkspace.shared.frontmostApplication?.processIdentifier) {
            statusLabel.stringValue = localized("Приложение сменилось. Повторите вставку", "App changed. Try pasting again")
            return
        }
        if (button === sendButton || button === copyButton || button === ocrButton),
           pending.changeCount != NSPasteboard.general.changeCount, !actions.ownsClipboard() {
            statusLabel.stringValue = localized("Буфер изменился. Повторите действие", "Clipboard changed. Try again")
            return
        }
        button.onClick?()
    }

    private func beginAppearance(toggleClean: Bool = false) {
        guard !isExporting, let request = actions.appearance else { return }
        var style = request.style
        if toggleClean {
            style.stripPostUI.toggle()
            style.autoTrimMargins = style.stripPostUI
        }
        actions.onAppearance(AppearanceRequest(style: style, source: request.source, wallpapers: wallpapers,
                                               apply: request.apply))
    }

    private func selectQuickTheme(_ theme: BackgroundTheme) {
        guard !isExporting || quickPreview != nil,
              let request = actions.appearance, theme != (quickPreview?.style.theme ?? currentTheme) else { return }
        cancelPendingTool()
        var next = request.style
        next.theme = theme
        if let quickPreview {
            quickPreview.style = next
        } else {
            let preview = AppearanceModel(style: next, source: request.source, wallpapers: wallpapers)
            quickPreview = preview
            preview.onFrame = { [weak self, weak preview] image in
                guard let self, let preview, self.quickPreview === preview, let image else { return }
                self.thumbView.animates = false
                self.thumbView.image = NSImage(cgImage: image, size: .zero)
            }
        }
        for button in swatchButtons { button.isSelected = button.theme == theme }
        if let quickPreview { request.apply(quickPreview.resolved) }
    }

    private func rebuildSwatches() {
        swatchButtons.forEach { $0.removeFromSuperview() }
        swatchButtons.removeAll()
        guard let style = actions.appearance?.style else { return }
        let themes = BackgroundTheme.quickPalette(current: currentTheme)
        let step = (bounds.width - 28 - 30) / CGFloat(themes.count - 1)
        for (index, theme) in themes.enumerated() {
            let button = ThemeSwatchButton(
                frame: NSRect(x: 14 + (CGFloat(index) * step).rounded(), y: PreviewLayout.paletteY, width: 30, height: 30),
                theme: theme, selected: theme == currentTheme, customColor: style.customColor
            )
            if theme.usesWallpaper, let wallpapers { button.setWallpaper(wallpapers[theme]) }
            button.onClick = { [weak self] in self?.selectQuickTheme($0) }
            addSubview(button)
            swatchButtons.append(button)
        }
    }

    func accepts(theme: BackgroundTheme) -> Bool {
        // Saving the previous image can finish after another swatch was picked.
        quickPreview == nil || quickPreview?.style.theme == theme
    }

    func showCleanupFailure() {
        statusText = localized("Не удалось очистить снимок", "Could not clean up screenshot")
        statusLabel.stringValue = statusText
    }

    func update(
        pngData: Data,
        width: Int,
        height: Int,
        statusText: String,
        currentTheme: BackgroundTheme,
        cleanEnabled: Bool,
        sendLabel: String,
        hasSavedFile: Bool,
        clipURL: URL?,
        fileSizeBytes: Int64?,
        clipTrim: PreviewToast.Trim?,
        actions: PreviewToast.Actions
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
        self.clipURL = clipURL
        self.fileSizeBytes = fileSizeBytes
        self.clipTrim = clipTrim
        rebuildSwatches()
        layoutTools()
        quickPreview = nil
        updateThumbnail()
        statusLabel.stringValue = statusText
        updateDimensions()
        sendButton.title = localized("Вставить", "Paste")
        sendButton.toolTip = sendLabel
        revealButton.isEnabled = hasSavedFile

        cleanButton.toolTip = cleanEnabled ? localized("Отключить очистку поста", "Disable post cleanup") : localized("Включить очистку поста", "Enable post cleanup")
        cleanButton.style = cleanEnabled ? .activeTint(.systemTeal) : .secondary

    }

    func setClipFormat(_ format: ClipFormat) {
        let destination = clipURL == nil ? format : format.toggled
        liveButton.title = destination.rawValue.uppercased()
        if clipURL != nil {
            liveButton.toolTip = localized("Экспорт в \(liveButton.title)", "Export as \(liveButton.title)")
            liveButton.title = localized("В ", "To ") + destination.rawValue.uppercased()
            liveButton.symbolName = "arrow.triangle.2.circlepath"
            liveButton.style = .secondary
        }
    }

    func setExporting(_ message: String?, failure: String?) {
        isExporting = message != nil
        let accessible = !isExporting || quickPreview != nil
        for button in tools { button.isEnabled = accessible }
        revealButton.isEnabled = hasSavedFile && accessible
        thumbMouseDownPoint = nil
        window?.invalidateCursorRects(for: self)
        statusLabel.stringValue = message ?? failure ?? statusText
        if failure != nil {
            quickPreview = nil
            cancelPendingTool()
            restoreThumbnail()
        } else if !isExporting, pendingTool != nil {
            // Let the just-completed clip export release its session first.
            DispatchQueue.main.async { [weak self] in self?.runPendingTool() }
        }
    }

    private func updateDimensions() {
        let dimensions = "\(imgWidth) × \(imgHeight)"
        if let fileSizeBytes {
            let size = ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
            dimensionLabel.stringValue = "\(dimensions) • \(size)"
        } else {
            dimensionLabel.stringValue = dimensions
        }
        dimensionLabel.toolTip = dimensionLabel.stringValue
    }

    private func restoreThumbnail() {
        for button in swatchButtons { button.isSelected = button.theme == currentTheme }
        updateThumbnail()
    }

    private func updateThumbnail() {
        let gif = clipURL.flatMap { $0.pathExtension == "gif" ? NSImage(contentsOf: $0) : nil }
        thumbView.image = gif ?? previewImage
        thumbView.animates = gif != nil
    }

    func clearThumbnail() {
        wallpaperTask?.cancel()
        quickPreview = nil
        cancelPendingTool()
        thumbView.image = nil
        thumbView.animates = false
    }

    private func beginTrim() {
        guard let clipTrim, !isExporting else { return }
        onRequestTrim(clipTrim, actions.onTrim)
    }

    private func layoutTools() {
        let readOnlyClip = clipURL != nil && actions.onToggleClipFormat == nil
        for swatch in swatchButtons { swatch.isHidden = readOnlyClip }
        appearanceButton.isHidden = readOnlyClip
        let dimensionX: CGFloat = readOnlyClip ? 14 : appearanceButton.frame.maxX + 6
        dimensionLabel.frame = CGRect(x: dimensionX, y: readOnlyClip ? PreviewLayout.toolsY : appearanceButton.frame.midY - 7,
                                      width: bounds.width - 14 - dimensionX, height: 14)
        let thumbBottom = readOnlyClip ? PreviewLayout.toolsY + 22 : PreviewLayout.thumbnailY
        thumbContainer.frame = CGRect(x: 14, y: thumbBottom, width: bounds.width - 28,
                                      height: bounds.height - 38 - thumbBottom)
        thumbView.frame = thumbContainer.bounds.insetBy(dx: 4, dy: 4)

        let photoButtons = [cleanButton, ocrButton, pinButton, editButton]
        for button in photoButtons + [liveButton, trimButton] { button.isHidden = true }
        guard !readOnlyClip else { return }
        let buttons: [GlassButton]
        if clipURL == nil {
            buttons = actions.onLive == nil ? photoButtons : photoButtons + [liveButton]
        } else {
            buttons = clipTrim == nil ? [cleanButton, liveButton] : [cleanButton, trimButton, liveButton]
        }
        let visibleCount = buttons.count
        guard visibleCount > 0 else { return }
        let width = (bounds.width - 28 - CGFloat(visibleCount - 1) * 7) / CGFloat(visibleCount)
        for (index, button) in buttons.enumerated() {
            button.isHidden = false
            button.frame = CGRect(x: 14 + CGFloat(index) * (width + 7), y: PreviewLayout.toolsY,
                                  width: width, height: PreviewLayout.buttonHeight)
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
        if !isExporting { addCursorRect(thumbContainer.frame, cursor: .pointingHand) }
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged(false)
    }

    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if !isExporting && thumbContainer.frame.contains(loc) {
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
        let draggingItem: NSDraggingItem
        if let clipURL {
            draggingItem = NSDraggingItem(pasteboardWriter: clipURL as NSURL)
        } else {
            let item = NSPasteboardItem()
            item.setData(pngData, forType: .png)
            draggingItem = NSDraggingItem(pasteboardWriter: item)
        }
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
        guard !isReading else { return }
        ocrFeedbackReset?.cancel()
        ocrFeedbackReset = nil
        isReading = true
        ocrButton.title = ""
        ocrButton.symbolName = "ellipsis"
        ocrButton.style = .secondary
        onOCRFeedbackChanged(true)
        actions.onOCR { [weak self] found in
            self?.showOCRResult(found)
        }
    }

    private func showOCRResult(_ found: Bool) {
        isReading = false
        ocrButton.title = found ? "" : localized("Нет", "None")
        ocrButton.symbolName = found ? "checkmark" : "exclamationmark.circle"
        ocrButton.style = found ? .activeTint(.systemGreen) : .secondary
        let reset = DispatchWorkItem { [weak self] in
            self?.ocrButton.title = "OCR"
            self?.ocrButton.symbolName = "text.viewfinder"
            self?.ocrButton.style = .secondary
            self?.ocrFeedbackReset = nil
            self?.onOCRFeedbackChanged(false)
        }
        ocrFeedbackReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: reset)
    }

    private func handleCopyClick() {
        actions.onCopy()
        copyFeedbackReset?.cancel()
        copyButton.title = localized("Готово", "Done")
        copyButton.symbolName = "checkmark"
        copyButton.style = .activeTint(.systemGreen)
        let reset = DispatchWorkItem { [weak self] in
            self?.copyButton.title = localized("Копировать", "Copy")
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
        if !operation.isEmpty { onDismissRequested() }
    }
}
