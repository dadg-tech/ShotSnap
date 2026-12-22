import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import UniformTypeIdentifiers

/// Native controls that work on the first click without activating ShotSnap.
final class PreviewButton: NSButton {
    enum Style { case action, tool, close }
    private let style: Style
    private var hovered = false
    var isActiveTool = false {
        didSet { updateSurface() }
    }
    override var isEnabled: Bool {
        didSet { updateSurface() }
    }
    var onClick: (() -> Void)?
    var symbolName: String {
        didSet { updateSymbol() }
    }

    init(_ symbol: String, title: String = "", style: Style = .action) {
        self.style = style
        symbolName = symbol
        super.init(frame: .zero)
        self.title = title
        target = self
        action = #selector(performAction)
        setButtonType(.momentaryPushIn)
        bezelStyle = .rounded
        imageHugsTitle = true
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: NSFont.systemFontSize, weight: .regular)
        if #available(macOS 26, *) { borderShape = .capsule }
        isBordered = style == .action
        wantsLayer = true
        // Mini-previews belong to a nonactivating panel. Track the pointer
        // even when the intended paste destination is the active application.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways],
                                       owner: self, userInfo: nil))
        updateSymbol()
        updateSurface()
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // AppKit gives borderless symbol buttons different optical insets. Keep the
    // alignment rectangle equal to the hit area for every control in the row.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurface()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateSurface()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateSurface()
    }

    private func updateSurface() {
        guard let layer else { return }
        let highlight = isEnabled && hovered
        let selected = isEnabled && isActiveTool
        let visible = style == .tool || highlight
        let fill: CGFloat = selected ? (highlight ? 0.38 : 0.24) : (highlight ? 0.23 : 0.09)
        let outline: CGFloat = highlight ? 0.60 : (selected ? 0.85 : 0.18)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color: NSColor = selected ? .controlAccentColor : .labelColor
            layer.backgroundColor = visible ? color.withAlphaComponent(isEnabled ? fill : 0.04).cgColor : nil
            layer.borderColor = (highlight ? NSColor.labelColor : color).withAlphaComponent(outline).cgColor
            layer.borderWidth = visible ? (highlight || selected ? 1 : 0.5) : 0
        }
        CATransaction.commit()
    }

    private func updateSymbol() {
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        imagePosition = title.isEmpty ? .imageOnly : .imageLeading
    }

    @objc private func performAction() { onClick?() }
}

@MainActor
private enum PreviewLayout {
    static let buttonHeight = ceil(PreviewButton("doc.on.doc", title: localized("Копировать", "Copy")).intrinsicContentSize.height)
    static let actionsY: CGFloat = 14
    static let toolsY = actionsY + buttonHeight + 6
    static let appearanceY = toolsY + buttonHeight + 6
    static let paletteY = appearanceY + buttonHeight + 6
    static let thumbnailY = paletteY + 30 + 6
}

/// Native macOS-styled interactive floating preview pill (Control Center / HUD glass aesthetic).
/// Supports hover-to-pause, click-to-open-in-Preview, drag-to-share, live gradient theme swatches,
/// Clean/Raw toggle, OCR, Pin, Edit, Finder, Copy, and Send.
/// Releases capture-specific state on dismiss, keeping the editor toolbars warm.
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

    private var editorAnchor: EditorAnchor? {
        panel.flatMap { EditorAnchor($0, thumbnail: contentView?.thumbnailRect, controls: previewControls) }
    }

    func markupAnchor(style: StyleConfig, scale: CGFloat) -> EditorAnchor? {
        guard var anchor = editorAnchor else { return nil }
        anchor.markup = (style, scale)
        anchor.openingThumbnail = contentView?.thumbnailImage
        return anchor
    }

    let markup = QuickEditorController()
    private var previewControls: CGImage?
    private var cachedDraft: AppearancePanel?
    private var preparation: Task<Void, Never>?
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
    private var preparedTrim: ClipTrimEditor?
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
            guard existingView.accepts(theme: currentTheme, cleanEnabled: cleanEnabled) else { return }
            closeTrim()
            preparedTrim = nil
            previewControls = nil
            if editor == nil { cachedDraft?.resetDraft() }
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
        let margin = EditorAnchor.margin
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
        p.becomesKeyOnlyIfNeeded = true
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
        let returning = markup.isCollapsing
        if !reduceMotion && !returning {
            p.setFrame(targetFrame.offsetBy(dx: 0, dy: -8), display: false)
        }
        if returning {
            markup.orderReturningPreview(p, thumbnail: root.thumbnailView)
        } else {
            p.orderFrontRegardless()
        }
        panel = p
        contentView = root
        onCleanup = actions.onDismiss

        if !returning {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = reduceMotion ? 0.12 : 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                p.animator().alphaValue = 1.0
                if !reduceMotion {
                    p.animator().setFrame(targetFrame, display: true)
                }
            }
        }

        scheduleDismiss()
        schedulePreparation()
    }

    private func beginTrim(_ trim: Trim, apply: @escaping (ClosedRange<Double>) -> Void) {
        guard let panel, let anchor = editorAnchor, editor == nil, trimEditor == nil,
              !isExporting, !hiddenForCapture else { return }
        preparation?.cancel()
        dismissWork?.cancel()
        let trimPanel = preparedTrim ?? ClipTrimEditor(anchor: panel)
        preparedTrim = nil
        trimEditor = trimPanel
        panel.orderOut(nil)
        trimPanel.start(trim, from: anchor, image: contentView?.clipPoster) { [weak self, weak trimPanel] range, failed in
            guard let self, let trimPanel, self.trimEditor === trimPanel else { return }
            if let range, range.lowerBound != trim.range.lowerBound, let image = trimPanel.posterImage {
                // Retain the new in-point while the final GIF or MP4 export runs.
                self.contentView?.showDraftThumbnail(image, theme: trim.style.theme)
            }
            trimPanel.collapse(to: anchor) { [weak self, weak trimPanel] in
                guard let self, let trimPanel, self.trimEditor === trimPanel else { return }
                self.closeTrim()
                if failed {
                    self.contentView?.setExporting(nil, failure: localized("Не удалось открыть обрезку", "Could not trim clip"))
                }
                if !self.hiddenForCapture, self.panel?.isVisible == false { self.panel?.orderFrontRegardless() }
                self.scheduleDismiss()
                self.schedulePreparation()
                if let range, range != trim.range { apply(range) }
            }
            if let preview = self.panel, let content = self.contentView {
                trimPanel.orderReturningPreview(preview, thumbnail: content.thumbnailView)
            }
        }
    }

    private func closeTrim() {
        guard let trimEditor else { return }
        self.trimEditor = nil
        trimEditor.discard()
        isHovering = false
    }

    // Let the toast finish sliding in before laying out hidden windows. Separate
    // the two toolbars across run loop turns, and never hold a shot across dismiss.
    private func schedulePreparation() {
        preparation?.cancel()
        guard editor == nil, !isExporting, !hiddenForCapture, trimEditor == nil else { return }
        preparation = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(225))
            guard !Task.isCancelled, let self, let panel, let request = contentView?.appearanceRequest,
                  editor == nil, trimEditor == nil, !hiddenForCapture, !isExporting else { return }
            if let contentView, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                previewControls = contentView.transitionControls(excluding: contentView.thumbnailRect)
            }
            switch request.source {
            case .shot(let shot, let prepared):
                let image = prepared?.matching(shot, trim: request.style.autoTrimMargins, clean: request.style.stripPostUI)
                markup.prepareLayout(image: image ?? shot.image, from: panel)
            case .clip:
                if preparedTrim == nil { preparedTrim = ClipTrimEditor(anchor: panel) }
                preparedTrim?.prepareLayout(from: panel)
            case .sample:
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled, editor == nil, trimEditor == nil, !hiddenForCapture, !isExporting else { return }
            _ = prepareAppearance(panel, request)
        }
    }

    private func prepareAppearance(_ panel: NSPanel, _ request: AppearanceRequest) -> AppearancePanel {
        let draft: AppearancePanel
        if let cachedDraft, cachedDraft.language == AppLanguage.preference.resolved() {
            draft = cachedDraft
        } else {
            draft = AppearancePanel(anchor: panel)
            cachedDraft = draft
        }
        draft.prepare(anchor: panel, request: request)
        return draft
    }

    private func editAppearance(_ request: AppearanceRequest) {
        guard let panel, editor == nil, trimEditor == nil, !isExporting, !hiddenForCapture else { return }
        let anchor = editorAnchor
        preparation?.cancel()
        let draft = prepareAppearance(panel, request)
        editor = draft
        dismissWork?.cancel()
        panel.orderOut(nil)
        draft.present(from: anchor, fallback: contentView?.thumbnailImage) { [weak self] result in
            guard let self, let draft = self.editor, !self.hiddenForCapture else { return }
            if let result, let image = draft.renderedPreview {
                self.contentView?.showDraftThumbnail(image, theme: result.theme)
            }
            draft.collapse(to: anchor) { [weak self, weak draft] in
                guard let self, let draft, self.editor === draft else { return }
                self.closeEditor()
                if !self.hiddenForCapture, self.panel?.isVisible == false { self.panel?.orderFrontRegardless() }
                self.isHovering = false
                self.scheduleDismiss()
                self.schedulePreparation()
                if let result { request.apply(result) }
            }
            if let preview = self.panel, let content = self.contentView {
                draft.orderReturningPreview(preview, thumbnail: content.thumbnailView)
            }
        }
    }

    private func closeEditor() {
        preparation?.cancel()
        let active = editor
        editor = nil
        active?.stopTransition()
        active?.orderOut(nil)
        cachedDraft?.resetDraft()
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
        schedulePreparation()
        scheduleDismiss()
    }

    func hideForCapture() {
        guard panel != nil, !hiddenForCapture else { return }
        guard persistent || isExporting || trimEditor != nil || editor != nil else { dismiss(); return }
        hiddenForCapture = true
        preparation?.cancel()
        trimEditor?.pause()
        trimEditor?.stopTransition()
        trimEditor?.orderOut(nil)
        contentView?.cancelPendingTool()
        editor?.cancelPendingApply()
        editor?.stopTransition()
        editor?.orderOut(nil)
        dismissWork?.cancel()
        panel?.orderOut(nil)
    }

    func restoreAfterCancellation() {
        guard hiddenForCapture else { return }
        hiddenForCapture = false
        if let activeEditor: EditorPanel = editor ?? trimEditor {
            activeEditor.makeKeyAndOrderFront(nil)
        } else {
            panel?.orderFrontRegardless()
        }
        isHovering = false
        scheduleDismiss()
        schedulePreparation()
    }

    func dismiss() {
        previewControls = nil
        closeEditor()
        hiddenForCapture = false
        persistent = false
        dismissWork?.cancel()
        dismissWork = nil
        isHovering = false
        isShowingOCRFeedback = false
        isExporting = false
        closeTrim()
        preparedTrim = nil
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateRing()
    }

    private func updateRing() {
        setAccessibilitySelected(isSelected)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        dotLayer.borderColor = NSColor.labelColor.withAlphaComponent(0.22).cgColor
        if isSelected {
            ringLayer.borderColor = NSColor.controlAccentColor.cgColor
        } else if isHovered {
            ringLayer.borderColor = NSColor.secondaryLabelColor.cgColor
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

extension NSVisualEffectView {
    func configurePreviewMaterial() {
        material = .popover
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = EditorAnchor.previewRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }
}

private final class ToastContentView: NSVisualEffectView, NSDraggingSource {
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

    var thumbnailView: NSView { thumbView }
    var thumbnailRect: NSRect { thumbView.convert(thumbView.bounds, to: nil) }
    // The animated GIF can be anywhere in its loop. The encoder's PNG is
    // always the frame visible at the selected range's lower bound.
    var clipPoster: CGImage? {
        previewImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    var thumbnailImage: CGImage? {
        thumbView.image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    // Keep the applied draft on screen until the full-size export arrives.
    // On failure restoreThumbnail() brings back the original image and theme.
    func showDraftThumbnail(_ image: CGImage, theme: BackgroundTheme) {
        thumbView.animates = false
        thumbView.image = NSImage(cgImage: image, size: .zero)
        for button in swatchButtons { button.isSelected = button.theme == theme }
    }

    private let thumbContainer = NSView()
    private let thumbView = PassiveImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let dimensionLabel = NSTextField(labelWithString: "")
    private let closeButton = PreviewButton("xmark", style: .close)
    private let cleanButton = PreviewButton("eraser", style: .tool)
    private let ocrButton = PreviewButton("text.viewfinder", title: "OCR", style: .tool)
    private let pinButton = PreviewButton("pin", style: .tool)
    private let editButton = PreviewButton("pencil", style: .tool)
    private let liveButton = PreviewButton("record.circle", style: .tool)
    private let trimButton = PreviewButton("scissors", title: localized("Обрезать", "Trim"), style: .tool)
    private let toolRow = NSStackView()
    private let actionRow = NSStackView()
    private var clipTrim: PreviewToast.Trim?
    private(set) var clipURL: URL?
    private var fileSizeBytes: Int64?
    private var isExporting = false
    private let revealButton = PreviewButton("folder")
    private let copyButton = PreviewButton("doc.on.doc", title: localized("Копировать", "Copy"))
    private let sendButton = PreviewButton("doc.on.clipboard", title: localized("Вставить", "Paste"))
    private let appearanceButton = PreviewButton("slider.horizontal.3", title: localized("Оформление", "Appearance"), style: .tool)
    private var swatchButtons: [ThemeSwatchButton] = []
    private var wallpapers: WallpaperPreviews?
    private var wallpaperTask: Task<Void, Never>?
    private var quickPreview: AppearanceModel?
    private var pendingTool: (button: PreviewButton, target: pid_t?, changeCount: Int)?

    private var tools: [PreviewButton] {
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

        super.init(frame: frame)
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupUI() {
        configurePreviewMaterial()

        let inset: CGFloat = 14
        let h = bounds.height
        let w = bounds.width

        // Header row
        statusLabel.frame = NSRect(x: inset, y: h - 28, width: w - inset * 2 - 28, height: 18)
        statusLabel.font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        statusLabel.textColor = .labelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.stringValue = statusText
        addSubview(statusLabel)

        let side = PreviewLayout.buttonHeight
        closeButton.frame = CGRect(x: w - inset - side, y: h - 19 - side / 2, width: side, height: side)
        closeButton.toolTip = localized("Закрыть", "Close")
        closeButton.onClick = onDismissRequested
        closeButton.setAccessibilityLabel(closeButton.toolTip)
        addSubview(closeButton)

        // Thumbnail preview well
        let thumbTop = h - 38
        let thumbBottom = PreviewLayout.thumbnailY
        thumbContainer.frame = NSRect(x: inset, y: thumbBottom, width: w - inset * 2, height: thumbTop - thumbBottom)
        thumbContainer.wantsLayer = true
        thumbContainer.layer?.cornerRadius = 10
        thumbContainer.layer?.cornerCurve = .continuous
        updateThumbnailColors()
        thumbContainer.layer?.borderWidth = 0.5
        thumbContainer.layer?.masksToBounds = true
        addSubview(thumbContainer)

        thumbView.frame = thumbContainer.bounds.insetBy(dx: 4, dy: 4)
        thumbView.imageScaling = .scaleProportionallyUpOrDown
        updateThumbnail()
        thumbContainer.addSubview(thumbView)

        rebuildSwatches()
        appearanceButton.frame = CGRect(x: inset, y: PreviewLayout.appearanceY,
                                        width: ceil(appearanceButton.intrinsicContentSize.width) + 20, height: PreviewLayout.buttonHeight)
        appearanceButton.onClick = { [weak self] in self?.beginAppearance() }
        addSubview(appearanceButton)
        dimensionLabel.lineBreakMode = .byTruncatingTail
        dimensionLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        dimensionLabel.textColor = .secondaryLabelColor
        dimensionLabel.alignment = .right
        updateDimensions()
        addSubview(dimensionLabel)

        for (row, y) in [(toolRow, PreviewLayout.toolsY), (actionRow, PreviewLayout.actionsY)] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 6
            row.frame = NSRect(x: inset, y: y, width: w - 2 * inset, height: PreviewLayout.buttonHeight)
            addSubview(row)
        }
        toolRow.distribution = .fillEqually
        toolRow.spacing = clipURL == nil ? 4 : 5
        actionRow.distribution = .fill
        revealButton.widthAnchor.constraint(equalToConstant: 36).isActive = true
        sendButton.bezelColor = .controlAccentColor
        if #available(macOS 26, *) { sendButton.tintProminence = .primary }
        // Tools row
        updateCleanupButton(enabled: cleanEnabled)
        cleanButton.onClick = { [weak self] in self?.toggleCleanup() }
        toolRow.addArrangedSubview(cleanButton)

        ocrButton.toolTip = localized("Скопировать распознанный текст", "Copy recognized text")
        ocrButton.setAccessibilityLabel(ocrButton.toolTip)
        ocrButton.onClick = { [weak self] in self?.handleOCRClick() }
        toolRow.addArrangedSubview(ocrButton)

        pinButton.toolTip = localized("Закрепить на экране", "Pin to Screen")
        pinButton.onClick = { [weak self] in self?.actions.onPin() }
        toolRow.addArrangedSubview(pinButton)

        editButton.toolTip = localized("Добавить пометки или скрыть часть снимка", "Annotate or redact the screenshot")
        editButton.onClick = { [weak self] in self?.actions.onEdit() }
        toolRow.addArrangedSubview(editButton)

        liveButton.onClick = { [weak self] in
            guard let self else { return }
            if let toggle = self.actions.onToggleClipFormat { toggle() }
            else { self.actions.onLive?() }
        }
        trimButton.toolTip = localized("Выбрать начало и конец клипа", "Select clip start and end")
        trimButton.onClick = { [weak self] in self?.beginTrim() }
        toolRow.addArrangedSubview(trimButton)
        toolRow.addArrangedSubview(liveButton)

        // Bottom primary action row
        revealButton.toolTip = localized("Показать в Finder", "Show in Finder")
        revealButton.isEnabled = hasSavedFile
        revealButton.onClick = { [weak self] in self?.actions.onRevealInFinder() }
        actionRow.addArrangedSubview(revealButton)

        copyButton.toolTip = clipURL == nil ? localized("Скопировать снимок", "Copy Screenshot") : localized("Скопировать файл клипа", "Copy Clip File")
        copyButton.onClick = { [weak self] in self?.handleCopyClick() }
        actionRow.addArrangedSubview(copyButton)

        sendButton.toolTip = sendLabel
        sendButton.setAccessibilityLabel(sendLabel)
        sendButton.onClick = { [weak self] in self?.actions.onSend() }
        actionRow.addArrangedSubview(sendButton)
        copyButton.widthAnchor.constraint(equalTo: sendButton.widthAnchor).isActive = true
        for row in [toolRow, actionRow] {
            for button in row.arrangedSubviews {
                button.heightAnchor.constraint(equalTo: row.heightAnchor).isActive = true
            }
        }

        layoutTools()
        for button in [revealButton, pinButton, editButton] { button.setAccessibilityLabel(button.toolTip) }
        // All tools resolve their actions from the most recently published image
        // or clip URL. Never retain an old export's copy / paste closure.
        // Cleanup, like swatches, can immediately supersede an in-flight quick edit.
        for button in tools where button !== cleanButton {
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
        guard window?.isVisible == true, !isExporting, button.isEnabled, !button.isHiddenOrHasHiddenAncestor else { return }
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

    var appearanceRequest: AppearanceRequest? {
        guard !isExporting, let request = actions.appearance else { return nil }
        return AppearanceRequest(style: request.style, source: request.source, wallpapers: wallpapers,
                                 apply: request.apply)
    }

    private func beginAppearance() {
        if let appearanceRequest { actions.onAppearance(appearanceRequest) }
    }

    private func updateCleanupButton(enabled: Bool) {
        cleanButton.isActiveTool = enabled
        cleanButton.symbolName = enabled ? "eraser.fill" : "eraser"
        cleanButton.toolTip = enabled ? localized("Отключить очистку поста", "Disable post cleanup")
                                      : localized("Включить очистку поста", "Enable post cleanup")
        cleanButton.setAccessibilityLabel(cleanButton.toolTip)
    }

    private func toggleCleanup() {
        let enabled = quickPreview?.style.stripPostUI ?? cleanEnabled
        applyQuickEdit { $0.stripPostUI = !enabled }
    }

    private func selectQuickTheme(_ theme: BackgroundTheme) {
        guard theme != (quickPreview?.style.theme ?? currentTheme) else { return }
        applyQuickEdit { $0.theme = theme }
    }

    private func applyQuickEdit(_ edit: (inout StyleConfig) -> Void) {
        guard !isExporting || quickPreview != nil, let request = actions.appearance else { return }
        cancelPendingTool()
        var next = quickPreview?.style ?? request.style
        edit(&next)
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
        updateCleanupButton(enabled: next.stripPostUI)
        for button in swatchButtons { button.isSelected = button.theme == next.theme }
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

    func accepts(theme: BackgroundTheme, cleanEnabled: Bool) -> Bool {
        // A previous save can finish after the user changed only cleanup.
        guard let style = quickPreview?.style else { return true }
        return style.theme == theme && style.stripPostUI == cleanEnabled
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
        sendButton.setAccessibilityLabel(sendLabel)
        revealButton.isEnabled = hasSavedFile

        updateCleanupButton(enabled: cleanEnabled)
    }

    func setClipFormat(_ format: ClipFormat) {
        let destination = clipURL == nil ? format : format.toggled
        liveButton.title = destination.rawValue.uppercased()
        if clipURL != nil {
            liveButton.toolTip = localized("Экспорт в \(liveButton.title)", "Export as \(liveButton.title)")
            liveButton.title = localized("В ", "To ") + destination.rawValue.uppercased()
            liveButton.symbolName = "arrow.triangle.2.circlepath"
        } else {
            liveButton.symbolName = "record.circle"
            liveButton.toolTip = localized("Записать клип этой области", "Record a clip of this area") + " (\(liveButton.title))"
        }
        liveButton.setAccessibilityLabel(liveButton.toolTip)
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
            updateCleanupButton(enabled: cleanEnabled)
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

        toolRow.isHidden = readOnlyClip
        for button in [ocrButton, pinButton, editButton] { button.isHidden = clipURL != nil }
        trimButton.isHidden = clipURL == nil || clipTrim == nil
        liveButton.isHidden = clipURL == nil ? actions.onLive == nil : readOnlyClip
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateThumbnailColors()
    }

    private func updateThumbnailColors() {
        thumbContainer.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
        thumbContainer.layer?.borderColor = NSColor.separatorColor.cgColor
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
        ocrButton.contentTintColor = nil
        onOCRFeedbackChanged(true)
        actions.onOCR { [weak self] found in
            self?.showOCRResult(found)
        }
    }

    private func showOCRResult(_ found: Bool) {
        isReading = false
        ocrButton.title = found ? "" : localized("Нет", "None")
        ocrButton.symbolName = found ? "checkmark" : "exclamationmark.circle"
        ocrButton.contentTintColor = found ? .systemGreen : nil
        let reset = DispatchWorkItem { [weak self] in
            self?.ocrButton.title = "OCR"
            self?.ocrButton.symbolName = "text.viewfinder"
            self?.ocrButton.contentTintColor = nil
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
        copyButton.contentTintColor = .systemGreen
        let reset = DispatchWorkItem { [weak self] in
            self?.copyButton.title = localized("Копировать", "Copy")
            self?.copyButton.symbolName = "doc.on.doc"
            self?.copyButton.contentTintColor = nil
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
