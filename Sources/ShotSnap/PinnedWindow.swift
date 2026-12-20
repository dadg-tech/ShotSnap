import AppKit
import CoreGraphics
import Foundation
import ImageIO

@MainActor
final class PinnedWindowManager: NSObject, NSWindowDelegate {
    private var panels: [ObjectIdentifier: PinnedPanel] = [:]

    func pin(pngData: Data, pixelWidth: Int, pixelHeight: Int) {
        guard pixelWidth > 0, pixelHeight > 0 else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }

        let visibleFrame = screen.visibleFrame.insetBy(dx: 18, dy: 18)
        let sizing = PinSizing(
            imageAspect: CGFloat(pixelWidth) / CGFloat(pixelHeight),
            availableSize: visibleFrame.size
        )
        let size = sizing.size(forWidth: CGFloat(pixelWidth) / screen.backingScaleFactor)
        guard let thumbnail = makeThumbnail(from: pngData, scale: max(2, screen.backingScaleFactor)) else { return }

        let panel = PinnedPanel(
            contentRect: pinFrame(size: size, in: visibleFrame),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Pinned Screenshot"
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentAspectRatio = NSSize(width: sizing.aspect, height: 1)
        panel.contentView = PinnedContentView(
            frame: NSRect(origin: .zero, size: size),
            pngData: pngData,
            thumbnail: thumbnail,
            sizing: sizing
        )
        panel.delegate = self
        panels[ObjectIdentifier(panel)] = panel
        panel.orderFrontRegardless()
    }

    func closeAll() {
        // close() posts windowWillClose synchronously, removing one panel per iteration.
        while let panel = panels.values.first {
            panel.close()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? PinnedPanel else { return }
        (panel.contentView as? PinnedContentView)?.discardScreenshot()
        panel.contentView = nil
        panels[ObjectIdentifier(panel)] = nil
        if panels.isEmpty { panels = [:] }
    }

    private func pinFrame(size: NSSize, in visibleFrame: NSRect) -> NSRect {
        var frame = NSRect(origin: .zero, size: size)
        let slots = 8
        for slot in 0..<slots {
            let offset = CGFloat((panels.count + slot) % slots) * 18
            frame.origin = NSPoint(
                x: max(visibleFrame.minX, visibleFrame.maxX - size.width - offset),
                y: max(visibleFrame.minY, visibleFrame.maxY - size.height - offset)
            )
            if !panels.values.contains(where: {
                abs($0.frame.minX - frame.minX) < 1 && abs($0.frame.maxY - frame.maxY) < 1
            }) {
                break
            }
        }
        return frame
    }

    private func makeThumbnail(from pngData: Data, scale: CGFloat) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(pngData as CFData, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(ceil(PinSizing.maximumSize.width * scale)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

private struct PinSizing {
    static let maximumSize = NSSize(width: 460, height: 420)
    private static let minimumSize = NSSize(width: 160, height: 100)

    let aspect: CGFloat
    private let minimumWidth: CGFloat
    private let maximumWidth: CGFloat

    init(imageAspect: CGFloat, availableSize: NSSize) {
        let maxWidth = min(Self.maximumSize.width, availableSize.width)
        let maxHeight = min(Self.maximumSize.height, availableSize.height)
        let minWidth = min(Self.minimumSize.width, maxWidth)
        let minHeight = min(Self.minimumSize.height, maxHeight)

        // Letterbox extreme crops rather than squeezing the controls off the panel.
        let aspect = min(max(imageAspect, minWidth / maxHeight), maxWidth / minHeight)
        self.aspect = aspect
        maximumWidth = min(maxWidth, maxHeight * aspect)
        minimumWidth = min(maximumWidth, max(minWidth, minHeight * aspect))
    }

    func size(forWidth width: CGFloat) -> NSSize {
        let width = min(max(width, minimumWidth), maximumWidth)
        return NSSize(width: width, height: width / aspect)
    }

    @MainActor
    func resize(_ window: NSWindow, from frame: NSRect, toWidth width: CGFloat) {
        let size = size(forWidth: width)
        let newFrame = NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
        if newFrame != window.frame {
            window.setFrame(newFrame, display: true)
        }
    }
}

private final class PinnedPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class PinnedContentView: NSView {
    private struct Screenshot {
        let pngData: Data
        let thumbnail: CGImage
    }

    private var screenshot: Screenshot?
    private let sizing: PinSizing
    private let copyButton = PinButton()
    private let closeButton = PinButton()
    private let resizeGrip: PinResizeGrip
    private var copyFeedbackReset: DispatchWorkItem?

    init(frame: NSRect, pngData: Data, thumbnail: CGImage, sizing: PinSizing) {
        screenshot = Screenshot(pngData: pngData, thumbnail: thumbnail)
        self.sizing = sizing
        resizeGrip = PinResizeGrip(sizing: sizing)
        super.init(frame: frame)

        let buttonSize = NSSize(width: 32, height: 28)
        let inset: CGFloat = 6
        closeButton.frame = NSRect(
            x: bounds.maxX - buttonSize.width - inset,
            y: bounds.maxY - buttonSize.height - inset,
            width: buttonSize.width,
            height: buttonSize.height
        )
        copyButton.frame = closeButton.frame.offsetBy(dx: -(buttonSize.width + 4), dy: 0)
        configure(copyButton, symbol: "doc.on.doc", label: "Copy Screenshot", action: #selector(copyScreenshot))
        configure(closeButton, symbol: "xmark.circle.fill", label: "Close Pin", action: #selector(closePin))

        resizeGrip.frame = NSRect(x: bounds.maxX - 28, y: 4, width: 24, height: 24)
        resizeGrip.autoresizingMask = [.minXMargin]
        resizeGrip.isHidden = true
        addSubview(resizeGrip)

        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    required init?(coder: NSCoder) { return nil }

    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        guard let image = screenshot?.thumbnail, let context = NSGraphicsContext.current?.cgContext else { return }
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = min(bounds.width / width, bounds.height / height)
        let rect = NSRect(
            x: bounds.midX - width * scale / 2,
            y: bounds.midY - height * scale / 2,
            width: width * scale,
            height: height * scale
        )
        context.interpolationQuality = .high
        context.draw(image, in: rect)
    }

    override func mouseEntered(with event: NSEvent) { setHover(true) }
    override func mouseExited(with event: NSEvent) { setHover(false) }

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty, let window else { return }
        let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.003 : 0.035
        let change = min(max(event.scrollingDeltaY * sensitivity, -0.2), 0.2)
        let frame = window.frame
        sizing.resize(window, from: frame, toWidth: frame.width * (1 + change))
    }

    func refreshHover() {
        guard let window else { return }
        setHover(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }

    func discardScreenshot() {
        screenshot = nil
        copyFeedbackReset?.cancel()
        copyFeedbackReset = nil
    }

    private func setHover(_ hovering: Bool) {
        copyButton.isHidden = !hovering
        closeButton.isHidden = !hovering
        resizeGrip.isHidden = !hovering && !resizeGrip.isResizing
    }

    private func configure(_ button: PinButton, symbol: String, label: String, action: Selector) {
        button.autoresizingMask = [.minXMargin, .minYMargin]
        button.bezelStyle = .rounded
        button.appearance = NSAppearance(named: .darkAqua)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        button.isHidden = true
        addSubview(button)
    }

    @objc private func closePin() { window?.close() }

    @objc private func copyScreenshot() {
        guard let screenshot else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setData(screenshot.pngData, forType: .png) else { return }

        copyButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        copyFeedbackReset?.cancel()
        let reset = DispatchWorkItem { [weak self] in
            self?.copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
            self?.copyFeedbackReset = nil
        }
        copyFeedbackReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: reset)
    }
}

private final class PinButton: NSButton {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class PinResizeGrip: NSView {
    private let sizing: PinSizing
    private var dragStart: (point: NSPoint, frame: NSRect)?
    var isResizing: Bool { dragStart != nil }

    init(sizing: PinSizing) {
        self.sizing = sizing
        super.init(frame: .zero)
        toolTip = "Resize Pin"
    }

    required init?(coder: NSCoder) { return nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let badge = bounds.insetBy(dx: 2, dy: 2)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5).fill()
        NSColor.white.setStroke()
        let strokes = NSBezierPath()
        strokes.lineWidth = 1.25
        strokes.lineCapStyle = .round
        let corner = NSPoint(x: badge.maxX - 5, y: badge.minY + 5)
        for length in stride(from: CGFloat(5), through: 9, by: 4) {
            strokes.move(to: NSPoint(x: corner.x - length, y: corner.y))
            strokes.line(to: NSPoint(x: corner.x, y: corner.y + length))
        }
        strokes.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        dragStart = (window.convertPoint(toScreen: event.locationInWindow), window.frame)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let dragStart else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let dx = point.x - dragStart.point.x
        let dy = dragStart.point.y - point.y
        let slope = 1 / sizing.aspect
        let widthChange = (dx + dy * slope) / (1 + slope * slope)
        sizing.resize(window, from: dragStart.frame, toWidth: dragStart.frame.width + widthChange)
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
        (superview as? PinnedContentView)?.refreshHover()
    }
}
