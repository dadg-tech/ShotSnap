import AppKit
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Interactive floating preview pill.
/// Supports hover-to-pause, live theme swatch switching, live Clean/Raw toggle,
/// one-click Copy, Send, or Reveal in Finder, and drag-out PNG export.
/// Destroys its panel and all image references immediately on dismiss (zero idle RAM).
@MainActor
final class PreviewToast {
    struct Actions {
        var onSelectTheme: (BackgroundTheme) -> Void
        var onToggleClean: () -> Void
        var onSend: () -> Void
        var onCopy: () -> Void
        var onRevealInFinder: () -> Void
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
            // Live update in-place when switching themes or Clean/Raw toggle!
            existingView.update(
                pngData: pngData,
                width: width,
                height: height,
                statusText: statusText,
                currentTheme: currentTheme,
                cleanEnabled: cleanEnabled,
                sendLabel: sendLabel,
                hasSavedFile: hasSavedFile,
                actions: actions
            )
            onCleanup = actions.onDismiss
            scheduleDismiss()
            existingPanel.orderFrontRegardless()
            return
        }

        dismiss()

        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let panelW: CGFloat = 296
        let panelH: CGFloat = 256
        let margin: CGFloat = 18
        let frame = NSRect(
            x: screen.visibleFrame.maxX - panelW - margin,
            y: screen.visibleFrame.minY + margin,
            width: panelW,
            height: panelH
        )

        let p = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let root = ToastContentView(
            frame: NSRect(origin: .zero, size: frame.size),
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
        p.orderFrontRegardless()
        panel = p
        contentView = root
        onCleanup = actions.onDismiss

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            p.animator().alphaValue = 1.0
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

private final class ToastContentView: NSView, NSDraggingSource {
    private var pngData: Data
    private var previewImage: NSImage?
    private var imgWidth: Int
    private var imgHeight: Int
    private var statusText: String
    private var currentTheme: BackgroundTheme
    private var cleanEnabled: Bool
    private var sendLabel: String
    private var actions: PreviewToast.Actions
    private let onHoverChanged: (Bool) -> Void

    private var trackingAreaRef: NSTrackingArea?
    private var copyFeedbackReset: DispatchWorkItem?

    private let thumbView = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let cleanButton = NSButton()
    private let revealButton = NSButton()
    private let copyButton = NSButton()
    private let sendButton = NSButton()
    private let closeButton = NSButton()
    private var swatchButtons: [(BackgroundTheme, NSButton)] = []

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
        self.actions = actions
        self.onHoverChanged = onHoverChanged
        super.init(frame: frame)
        setupUI()
        revealButton.isEnabled = hasSavedFile
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupUI() {
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.backgroundColor = NSColor(calibratedWhite: 0.10, alpha: 0.94).cgColor
        layer?.borderWidth = 1.0
        layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.15).cgColor

        // Top row: status label + close button
        statusLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        statusLabel.textColor = NSColor(calibratedWhite: 0.94, alpha: 0.95)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.frame = NSRect(x: 12, y: bounds.height - 27, width: bounds.width - 42, height: 18)
        statusLabel.stringValue = statusText
        addSubview(statusLabel)

        closeButton.frame = NSRect(x: bounds.width - 28, y: bounds.height - 28, width: 20, height: 20)
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        closeButton.contentTintColor = NSColor(calibratedWhite: 0.72, alpha: 0.9)
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        addSubview(closeButton)

        // Draggable thumbnail preview area
        thumbView.frame = NSRect(x: 12, y: 74, width: bounds.width - 24, height: bounds.height - 108)
        thumbView.imageScaling = .scaleProportionallyUpOrDown
        thumbView.image = previewImage
        thumbView.wantsLayer = true
        thumbView.layer?.cornerRadius = 8
        thumbView.layer?.masksToBounds = true
        thumbView.layer?.backgroundColor = NSColor(calibratedWhite: 0.05, alpha: 0.5).cgColor
        addSubview(thumbView)

        // Theme swatches row
        let themes = BackgroundTheme.allCases
        let swatchSize: CGFloat = 18
        let gap: CGFloat = 8
        let startX: CGFloat = 12
        let swatchY: CGFloat = 46
        for (i, theme) in themes.enumerated() {
            let btn = NSButton(frame: NSRect(x: startX + CGFloat(i) * (swatchSize + gap), y: swatchY, width: swatchSize, height: swatchSize))
            btn.isBordered = false
            btn.title = ""
            btn.tag = i
            btn.toolTip = theme.title
            btn.wantsLayer = true
            btn.layer?.cornerRadius = swatchSize * 0.5
            btn.target = self
            btn.action = #selector(swatchClicked(_:))
            styleSwatch(btn, theme: theme, selected: theme == currentTheme)
            addSubview(btn)
            swatchButtons.append((theme, btn))
        }

        // Clean / Raw toggle pill on the right of swatch row
        cleanButton.frame = NSRect(x: bounds.width - 96, y: swatchY - 2, width: 84, height: 22)
        cleanButton.bezelStyle = .rounded
        cleanButton.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        cleanButton.controlSize = .small
        cleanButton.target = self
        cleanButton.action = #selector(cleanClicked)
        updateCleanButton()
        addSubview(cleanButton)

        // Fixed widths keep Copy feedback from shifting the action row.
        let actionInset: CGFloat = 12
        let actionY: CGFloat = 12
        let actionHeight: CGFloat = 26
        let actionGap: CGFloat = 6

        let revealTitle = "Reveal in Finder"
        revealButton.frame = NSRect(x: actionInset, y: actionY, width: 34, height: actionHeight)
        revealButton.bezelStyle = .rounded
        revealButton.image = NSImage(systemSymbolName: "folder", accessibilityDescription: revealTitle)
        revealButton.imagePosition = .imageOnly
        revealButton.toolTip = revealTitle
        revealButton.setAccessibilityLabel(revealTitle)
        revealButton.target = self
        revealButton.action = #selector(revealClicked)
        addSubview(revealButton)

        copyButton.frame = NSRect(x: revealButton.frame.maxX + actionGap, y: actionY, width: 74, height: actionHeight)
        copyButton.bezelStyle = .rounded
        copyButton.imagePosition = .imageLeading
        copyButton.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        copyButton.target = self
        copyButton.action = #selector(copyClicked)
        updateCopyButton(isCopied: false)
        addSubview(copyButton)

        let sendX = copyButton.frame.maxX + actionGap
        sendButton.frame = NSRect(x: sendX, y: actionY, width: bounds.width - sendX - actionInset, height: actionHeight)
        sendButton.bezelStyle = .rounded
        sendButton.bezelColor = NSColor.systemBlue
        sendButton.title = sendLabel
        sendButton.toolTip = sendLabel
        sendButton.cell?.lineBreakMode = .byTruncatingTail
        sendButton.image = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: "Send")
        sendButton.imagePosition = .imageLeading
        sendButton.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        sendButton.target = self
        sendButton.action = #selector(sendClicked)
        addSubview(sendButton)
    }

    private func styleSwatch(_ btn: NSButton, theme: BackgroundTheme, selected: Bool) {
        if theme.isTransparent {
            btn.layer?.backgroundColor = NSColor(calibratedWhite: 0.25, alpha: 1.0).cgColor
            btn.image = NSImage(systemSymbolName: "checkerboard.rectangle", accessibilityDescription: "Clean")
            btn.contentTintColor = .white
        } else {
            let c = theme.gradientColors.start
            let e = theme.gradientColors.end
            btn.layer?.backgroundColor = NSColor(
                calibratedRed: (c.0 + e.0) * 0.5,
                green: (c.1 + e.1) * 0.5,
                blue: (c.2 + e.2) * 0.5,
                alpha: 1.0
            ).cgColor
            btn.image = nil
        }
        btn.layer?.borderWidth = selected ? 2.5 : 1.0
        btn.layer?.borderColor = selected
            ? NSColor.white.cgColor
            : NSColor(calibratedWhite: 1.0, alpha: 0.25).cgColor
    }

    private func updateCleanButton() {
        cleanButton.title = cleanEnabled ? "✂ Clean" : "Raw"
        cleanButton.bezelColor = cleanEnabled ? NSColor.systemTeal : nil
    }

    private func updateCopyButton(isCopied: Bool) {
        copyButton.title = isCopied ? "Copied" : "Copy"
        copyButton.image = NSImage(
            systemSymbolName: isCopied ? "checkmark" : "doc.on.doc",
            accessibilityDescription: nil
        )
    }

    func update(
        pngData: Data,
        width: Int,
        height: Int,
        statusText: String,
        currentTheme: BackgroundTheme,
        cleanEnabled: Bool,
        sendLabel: String,
        hasSavedFile: Bool = false,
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
        self.actions = actions

        thumbView.image = previewImage
        statusLabel.stringValue = statusText
        sendButton.title = sendLabel
        sendButton.toolTip = sendLabel
        revealButton.isEnabled = hasSavedFile
        updateCleanButton()
        for (theme, btn) in swatchButtons {
            styleSwatch(btn, theme: theme, selected: theme == currentTheme)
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

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged(false)
    }

    override func mouseDown(with event: NSEvent) {
        // Drag from thumbnail area exports the PNG straight into any chat app.
        let loc = convert(event.locationInWindow, from: nil)
        if thumbView.frame.contains(loc) {
            let pbItem = NSPasteboardItem()
            pbItem.setData(pngData, forType: .png)
            let draggingItem = NSDraggingItem(pasteboardWriter: pbItem)
            draggingItem.setDraggingFrame(thumbView.frame, contents: previewImage)
            beginDraggingSession(with: [draggingItem], event: event, source: self)
        }
    }

    @objc private func swatchClicked(_ sender: NSButton) {
        let idx = sender.tag
        guard idx >= 0, idx < BackgroundTheme.allCases.count else { return }
        actions.onSelectTheme(BackgroundTheme.allCases[idx])
    }

    @objc private func cleanClicked() { actions.onToggleClean() }
    @objc private func revealClicked() { actions.onRevealInFinder() }

    @objc private func copyClicked() {
        actions.onCopy()
        updateCopyButton(isCopied: true)
        copyFeedbackReset?.cancel()
        let reset = DispatchWorkItem { [weak self] in
            self?.updateCopyButton(isCopied: false)
            self?.copyFeedbackReset = nil
        }
        copyFeedbackReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: reset)
    }

    @objc private func sendClicked() { actions.onSend() }
    @objc private func closeClicked() { actions.onDismiss() }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        actions.onDismiss()
    }
}
