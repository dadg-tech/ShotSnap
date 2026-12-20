import AppKit
import CoreGraphics
import Foundation

private struct WindowCandidate {
    let windowID: CGWindowID
    let quartzFrame: CGRect
    let appKitFrame: CGRect
}

/// Non-activating borderless overlay panels created strictly on demand and destroyed on completion.
/// Keeps idle RAM at zero for overlay UI and leaves focus in the target chat app.
@MainActor
final class OverlayController {
    var onSelect: ((CaptureTarget) -> Void)?
    var onCancel: (() -> Void)?

    private var panels: [OverlayPanel] = []
    private var windows: [WindowCandidate] = []
    private(set) var isActive: Bool = false
    private(set) var isWindowMode: Bool = false

    func begin() {
        guard !isActive else { return }
        isActive = true
        isWindowMode = false
        windows = Self.snapshotWindows()

        // Create one lightweight borderless panel per connected display.
        var created: [OverlayPanel] = []
        created.reserveCapacity(NSScreen.screens.count)

        for screen in NSScreen.screens {
            let panel = OverlayPanel(screen: screen, controller: self)
            panel.orderFrontRegardless()
            created.append(panel)
        }
        panels = created
        NSCursor.crosshair.push()
    }

    func toggleWindowMode() {
        guard isActive else { return }
        isWindowMode.toggle()
        let mouse = NSEvent.mouseLocation
        for panel in panels {
            panel.overlayView.setWindowMode(isWindowMode, cursorGlobal: mouse)
        }
    }

    func cancel() {
        guard isActive else { return }
        let callback = onCancel
        teardown()
        callback?()
    }

    fileprivate func complete(with target: CaptureTarget) {
        guard isActive else { return }
        let callback = onSelect
        teardown()
        callback?(target)
    }

    fileprivate func windowCandidate(atGlobalAppKitPoint point: NSPoint) -> WindowCandidate? {
        for candidate in windows where candidate.appKitFrame.contains(point) {
            return candidate
        }
        return nil
    }

    private func teardown() {
        isActive = false
        isWindowMode = false
        NSCursor.pop()
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panels.removeAll(keepingCapacity: false)
        windows.removeAll(keepingCapacity: false)
    }

    /// Snapshot visible windows once at capture start (never polled per mouse move).
    private static func snapshotWindows() -> [WindowCandidate] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        guard let raw = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        var result: [WindowCandidate] = []
        result.reserveCapacity(min(raw.count, 64))

        for entry in raw {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != myPID,
                  let windowID = entry[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let quartzRect = CGRect(dictionaryRepresentation: boundsDict),
                  quartzRect.width >= 32, quartzRect.height >= 32 else {
                continue
            }
            let appKitRect = CaptureEngine.quartzToAppKit(quartzRect)
            result.append(WindowCandidate(
                windowID: windowID,
                quartzFrame: quartzRect,
                appKitFrame: appKitRect
            ))
        }
        return result
    }
}

private final class OverlayPanel: NSPanel {
    let overlayView: OverlayView

    init(screen: NSScreen, controller: OverlayController) {
        let localFrame = NSRect(origin: .zero, size: screen.frame.size)
        overlayView = OverlayView(frame: localFrame, screen: screen, controller: controller)

        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = overlayView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class OverlayView: NSView {
    private unowned let controller: OverlayController
    private let screenFrame: NSRect
    private let scaleFactor: CGFloat

    private var dragStart: NSPoint?
    private var currentRect: NSRect = .null
    private var hoveredWindow: WindowCandidate?
    private var windowMode: Bool = false
    private var trackingAreaRef: NSTrackingArea?

    private static let dimColor = NSColor(calibratedWhite: 0.0, alpha: 0.28).cgColor
    private static let strokeColor = NSColor(calibratedWhite: 1.0, alpha: 0.92).cgColor
    private static let windowHighlightFill = NSColor(calibratedRed: 0.22, green: 0.56, blue: 1.0, alpha: 0.20).cgColor
    private static let windowHighlightStroke = NSColor(calibratedRed: 0.35, green: 0.68, blue: 1.0, alpha: 0.95).cgColor
    private static let badgeBackground = NSColor(calibratedWhite: 0.08, alpha: 0.82).cgColor
    private static let badgeAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
        .foregroundColor: NSColor.white
    ]

    init(frame: NSRect, screen: NSScreen, controller: OverlayController) {
        self.controller = controller
        self.screenFrame = screen.frame
        self.scaleFactor = screen.backingScaleFactor
        super.init(frame: frame)
        wantsLayer = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: windowMode ? .pointingHand : .crosshair)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setWindowMode(_ enabled: Bool, cursorGlobal: NSPoint) {
        let old = activeDisplayRect()
        windowMode = enabled
        dragStart = nil
        currentRect = .null
        hoveredWindow = enabled ? controller.windowCandidate(atGlobalAppKitPoint: cursorGlobal) : nil
        window?.invalidateCursorRects(for: self)
        invalidate(old: old, new: activeDisplayRect())
    }

    override func mouseMoved(with event: NSEvent) {
        guard windowMode else { return }
        let old = activeDisplayRect()
        let global = convertPointToGlobal(event.locationInWindow)
        let candidate = controller.windowCandidate(atGlobalAppKitPoint: global)
        if candidate?.windowID != hoveredWindow?.windowID {
            hoveredWindow = candidate
            invalidate(old: old, new: activeDisplayRect())
        }
    }

    override func mouseDown(with event: NSEvent) {
        if windowMode {
            let global = convertPointToGlobal(event.locationInWindow)
            if let candidate = controller.windowCandidate(atGlobalAppKitPoint: global) {
                controller.complete(with: CaptureTarget(kind: .window(windowID: candidate.windowID, scaleFactor: scaleFactor)))
            } else {
                controller.cancel()
            }
            return
        }
        let pt = event.locationInWindow
        dragStart = pt
        let old = currentRect
        currentRect = NSRect(origin: pt, size: .zero)
        invalidate(old: old, new: currentRect)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !windowMode, let start = dragStart else { return }
        let old = currentRect
        let cur = event.locationInWindow
        currentRect = NSRect(
            x: min(start.x, cur.x),
            y: min(start.y, cur.y),
            width: abs(cur.x - start.x),
            height: abs(cur.y - start.y)
        )
        invalidate(old: old, new: currentRect)
    }

    override func mouseUp(with event: NSEvent) {
        guard !windowMode, dragStart != nil else { return }
        dragStart = nil
        let local = currentRect.standardized
        if local.width < 4 || local.height < 4 {
            controller.cancel()
            return
        }
        let globalAppKit = NSRect(
            x: screenFrame.origin.x + local.origin.x,
            y: screenFrame.origin.y + local.origin.y,
            width: local.width,
            height: local.height
        )
        let quartz = CaptureEngine.appKitToQuartz(globalAppKit)
        controller.complete(with: CaptureTarget(kind: .region(quartzRect: quartz, scaleFactor: scaleFactor)))
    }

    override func rightMouseDown(with event: NSEvent) {
        controller.cancel()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if windowMode {
            ctx.setFillColor(Self.dimColor)
            if let win = hoveredWindow {
                let localWin = NSRect(
                    x: win.appKitFrame.origin.x - screenFrame.origin.x,
                    y: win.appKitFrame.origin.y - screenFrame.origin.y,
                    width: win.appKitFrame.width,
                    height: win.appKitFrame.height
                ).intersection(bounds)

                if !localWin.isNull && !localWin.isEmpty {
                    ctx.beginPath()
                    ctx.addRect(dirtyRect)
                    ctx.addRect(localWin)
                    ctx.fillPath(using: .evenOdd)

                    ctx.setFillColor(Self.windowHighlightFill)
                    ctx.fill(localWin)
                    ctx.setStrokeColor(Self.windowHighlightStroke)
                    ctx.setLineWidth(2.0)
                    ctx.stroke(localWin.insetBy(dx: 1, dy: 1))
                    drawBadge(text: "Click window  •  Space: Region", anchor: localWin, in: ctx)
                    return
                }
            }
            ctx.fill(dirtyRect)
            return
        }

        // Region mode: single even-odd fill cuts out the selected rect cleanly.
        ctx.setFillColor(Self.dimColor)
        if !currentRect.isNull && currentRect.width >= 1 && currentRect.height >= 1 {
            ctx.beginPath()
            ctx.addRect(dirtyRect)
            ctx.addRect(currentRect)
            ctx.fillPath(using: .evenOdd)

            ctx.setStrokeColor(Self.strokeColor)
            ctx.setLineWidth(1.0)
            ctx.stroke(currentRect.insetBy(dx: 0.5, dy: 0.5))

            let pxW = Int(round(currentRect.width * scaleFactor))
            let pxH = Int(round(currentRect.height * scaleFactor))
            drawBadge(text: "\(pxW) × \(pxH)", anchor: currentRect, in: ctx)
        } else {
            ctx.fill(dirtyRect)
        }
    }

    private func drawBadge(text: String, anchor: NSRect, in ctx: CGContext) {
        let attr = NSAttributedString(string: text, attributes: Self.badgeAttributes)
        let textSize = attr.size()
        let padX: CGFloat = 7
        let padY: CGFloat = 3
        let badgeW = textSize.width + padX * 2
        let badgeH = textSize.height + padY * 2

        var bx = anchor.maxX - badgeW
        var by = anchor.minY - badgeH - 6
        if by < 8 { by = min(bounds.height - badgeH - 8, anchor.maxY + 6) }
        if bx < 8 { bx = 8 }
        if bx + badgeW > bounds.width - 8 { bx = bounds.width - badgeW - 8 }

        let pill = CGRect(x: bx, y: by, width: badgeW, height: badgeH)
        let path = CGPath(roundedRect: pill, cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.setFillColor(Self.badgeBackground)
        ctx.addPath(path)
        ctx.fillPath()
        attr.draw(at: NSPoint(x: pill.origin.x + padX, y: pill.origin.y + padY))
    }

    private func activeDisplayRect() -> NSRect {
        if windowMode, let win = hoveredWindow {
            return NSRect(
                x: win.appKitFrame.origin.x - screenFrame.origin.x,
                y: win.appKitFrame.origin.y - screenFrame.origin.y,
                width: win.appKitFrame.width,
                height: win.appKitFrame.height
            ).intersection(bounds)
        }
        return currentRect
    }

    private func invalidate(old: NSRect, new: NSRect) {
        // Only invalidate the changed area (+ badge margin) instead of the entire 5K screen.
        let margin: CGFloat = 220
        if !old.isNull {
            setNeedsDisplay(old.insetBy(dx: -margin, dy: -48))
        }
        if !new.isNull {
            setNeedsDisplay(new.insetBy(dx: -margin, dy: -48))
        }
    }

    private func convertPointToGlobal(_ localPoint: NSPoint) -> NSPoint {
        NSPoint(
            x: screenFrame.origin.x + localPoint.x,
            y: screenFrame.origin.y + localPoint.y
        )
    }
}
