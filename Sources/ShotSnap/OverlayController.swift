import AppKit
import CoreGraphics
import Foundation

private struct WindowCandidate {
    let pid: pid_t
    let windowID: CGWindowID
    let quartzFrame: CGRect
    let appKitFrame: CGRect
}

/// Non-activating borderless overlay panels created strictly on demand and destroyed on completion.
/// Keeps idle RAM at zero for overlay UI and leaves focus in the target chat app.
@MainActor
final class OverlayController {
    var onSelect: ((CaptureTarget, Bool) -> Void)?
    var onClipFormatChanged: ((ClipFormat) -> Void)?
    var onCancel: (() -> Void)?

    private var panels: [OverlayPanel] = []
    private weak var hintView: OverlayView?
    private var windows: [WindowCandidate] = []
    private(set) var isActive: Bool = false
    private(set) var isWindowMode: Bool = false
    private(set) var isSelectingClip = false

    private(set) var clipFormat: ClipFormat = .gif
    private let picker = ElementPicker()
    private var trackingTask: Task<Void, Never>?
    private var path = ElementPath()
    private var selectedWindow: CGWindowID?
    private var scroll = ElementScroll()
    fileprivate private(set) var elementMode = false

    func begin(forClip: Bool = false, clipFormat: ClipFormat = .gif, element: Bool = false) {
        guard !isActive else { return }
        isActive = true
        elementMode = element
        isSelectingClip = element ? false : forClip
        self.clipFormat = clipFormat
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
        moveHint(to: hintView(at: NSEvent.mouseLocation))
        NSCursor.crosshair.push()
        if element {
            trackingTask = Task { [weak self] in
                var lastPoint: CGPoint?
                while !Task.isCancelled, let self, self.elementMode {
                    let point = NSEvent.mouseLocation
                    if point != lastPoint {
                        lastPoint = point
                        await self.trackElement(at: point)
                    }
                    try? await Task.sleep(for: .milliseconds(32))
                }
            }
        }
    }

    private func trackElement(at point: CGPoint) async {
        let view = hintView(at: point)
        moveHint(to: view)
        let location = CaptureEngine.appKitToQuartz(CGRect(origin: point, size: .zero)).origin
        guard let candidate = windowCandidate(atGlobalAppKitPoint: point),
              let screen = panels.first(where: { $0.frame.contains(point) }) else {
            selectedWindow = nil
            showElement(ElementPath())
            return
        }
        let bounds = candidate.quartzFrame.intersection(CaptureEngine.appKitToQuartz(screen.frame))
        let result = await picker.pick(pid: candidate.pid, point: location, bounds: bounds)
        guard !Task.isCancelled, elementMode, NSEvent.mouseLocation == point else { return }
        let next = selectedWindow == candidate.windowID ? result.preservingParent(from: path) : result
        selectedWindow = candidate.windowID
        showElement(next)
    }

    fileprivate func scrollElement(delta: CGFloat, precise: Bool, time: TimeInterval) {
        guard elementMode, path.selected != nil,
              let step = scroll.step(delta: delta, precise: precise, time: time) else { return }
        stepElement(by: step)
    }

    func stepElement(by step: Int) {
        guard elementMode else { return }
        var next = path
        next.move(by: step)
        showElement(next)
    }

    private func showElement(_ selection: ElementPath) {
        if path.frames != selection.frames { scroll = ElementScroll() }
        path = selection
        let rect = selection.selected.map { CaptureEngine.quartzToAppKit($0) }
        for panel in panels {
            panel.overlayView.highlight(rect, onlyContainer: selection.onlyContainer)
        }
    }

    private func stopPicking() {
        trackingTask?.cancel()
        trackingTask = nil
        elementMode = false
        selectedWindow = nil
        scroll = ElementScroll()
        path = ElementPath()
        for panel in panels { panel.overlayView.stopAnimation() }
    }

    func toggleClipMode() {
        setClipMode(!isSelectingClip)
    }

    fileprivate func setClipMode(_ enabled: Bool) {
        guard isActive, !elementMode, isSelectingClip != enabled else { return }
        isSelectingClip = enabled
        for panel in panels { panel.overlayView.updateClipMode() }
    }

    func setClipFormat(_ format: ClipFormat) {
        guard clipFormat != format else { return }
        clipFormat = format
        for panel in panels { panel.overlayView.updateClipMode() }
        onClipFormatChanged?(format)
    }

    func toggleWindowMode() {
        guard isActive else { return }
        if elementMode {
            stopPicking()
            for panel in panels {
                panel.overlayView.setWindowMode(false, cursorGlobal: NSEvent.mouseLocation)
                panel.overlayView.needsDisplay = true
            }
            return
        }
        isWindowMode.toggle()
        let mouse = NSEvent.mouseLocation
        for panel in panels {
            panel.overlayView.setWindowMode(isWindowMode, cursorGlobal: mouse)
        }
        moveHint(to: hintView(at: mouse))
    }

    private func hintView(at point: NSPoint) -> OverlayView? {
        (panels.first { $0.frame.contains(point) } ?? panels.first)?.overlayView
    }

    fileprivate func moveHint(to view: OverlayView?) {
        guard hintView !== view else { return }
        hintView?.showsHint = false
        hintView = view
        view?.showsHint = true
    }

    func cancel() {
        guard isActive else { return }
        let callback = onCancel
        teardown()
        callback?()
    }

    fileprivate func complete(with target: CaptureTarget, flashRect: NSRect) {
        guard isActive else { return }
        let callback = onSelect
        let isClip = isSelectingClip
        teardown()
        Self.flashRect(flashRect)
        callback?(target, isClip)
    }

    private static func flashRect(_ appKitRect: NSRect) {
        let panel = NSPanel(
            contentRect: appKitRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.backgroundColor = .white
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        // CaptureEngine excludes ShotSnap from display captures and isolates window captures.
        let peakAlpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.25 : 0.65
        panel.alphaValue = peakAlpha
        panel.orderFrontRegardless()

        let startedAt = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { timer in
            let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
            if elapsed >= 0.18 {
                timer.invalidate()
                MainActor.assumeIsolated { panel.orderOut(nil) }
            } else {
                let remaining = min(1, (0.18 - elapsed) / 0.12)
                MainActor.assumeIsolated { panel.alphaValue = peakAlpha * CGFloat(remaining) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    fileprivate func windowCandidate(atGlobalAppKitPoint point: NSPoint) -> WindowCandidate? {
        for candidate in windows where candidate.appKitFrame.contains(point) {
            return candidate
        }
        return nil
    }

    private func teardown() {
        stopPicking()
        isActive = false
        isSelectingClip = false
        isWindowMode = false
        hintView = nil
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
                pid: pid, windowID: windowID,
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

private final class CaptureModeControl: NSSegmentedControl {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class ClipFormatButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class OverlayView: NSView {
    private unowned let controller: OverlayController
    private let screenFrame: NSRect
    private let scaleFactor: CGFloat
    private let hintTopInset: CGFloat

    private let modeControl = CaptureModeControl(frame: .zero)
    private let formatButton = ClipFormatButton(frame: .zero)
    private var hintFrame: NSRect = .zero

    var showsHint = false {
        didSet {
            if showsHint != oldValue { updateHint() }
        }
    }

    // Only the drawn frame interpolates. Hit testing and capture always use the AX frame.
    private var animation: Task<Void, Never>?
    private var animatedRect: CGRect?
    private var elementHintText = OverlayView.elementHint
    private var pressedElement: CGRect?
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

    private static let hintAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13, weight: .medium),
        .foregroundColor: NSColor.white
    ]
    private static let elementHint = NSAttributedString(
        string: "Smart  •  Scroll or ↑ ↓ to change level  •  Space for region  •  Esc to cancel",
        attributes: hintAttributes
    )
    private static let unavailableHint = NSAttributedString(
        string: "No accessible element here  •  Space to select a region  •  Esc to cancel", attributes: hintAttributes
    )
    private static let containerHint = NSAttributedString(
        string: "Only the full area is available  •  Click to capture  •  Space to select a region", attributes: hintAttributes
    )
    private static let clipStroke = NSColor.systemPink.withAlphaComponent(0.95).cgColor
    private static let clipFill = NSColor.systemRed.withAlphaComponent(0.16).cgColor

    init(frame: NSRect, screen: NSScreen, controller: OverlayController) {
        self.controller = controller
        self.screenFrame = screen.frame
        self.scaleFactor = screen.backingScaleFactor
        self.hintTopInset = max(40, screen.safeAreaInsets.top + 12)
        super.init(frame: frame)
        wantsLayer = false
        appearance = NSAppearance(named: .darkAqua)
        modeControl.segmentCount = 2
        modeControl.segmentStyle = .capsule
        modeControl.trackingMode = .selectOne
        modeControl.setLabel("Photo", forSegment: 0)
        modeControl.setToolTip("Switch capture mode (G)", forSegment: 0)
        modeControl.setToolTip("Switch capture mode (G)", forSegment: 1)
        modeControl.target = self
        modeControl.action = #selector(selectMode)
        addSubview(modeControl)

        formatButton.title = "GIF / MP4"
        formatButton.bezelStyle = .rounded
        formatButton.controlSize = .small
        formatButton.font = .systemFont(ofSize: 11, weight: .medium)
        formatButton.toolTip = "Switch between GIF and MP4"
        formatButton.target = self
        formatButton.action = #selector(toggleFormat)
        addSubview(formatButton)
        updateHint()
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
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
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
        updateHint()
        dragStart = nil
        currentRect = .null
        hoveredWindow = enabled ? controller.windowCandidate(atGlobalAppKitPoint: cursorGlobal) : nil
        window?.invalidateCursorRects(for: self)
        invalidate(old: old, new: activeDisplayRect())
    }

    override func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard dragStart == nil else { return }
        controller.moveHint(to: self)
        guard windowMode else { return }
        let old = activeDisplayRect()
        let global = convertPointToGlobal(event.locationInWindow)
        let candidate = controller.windowCandidate(atGlobalAppKitPoint: global)
        if candidate?.windowID != hoveredWindow?.windowID {
            hoveredWindow = candidate
            invalidate(old: old, new: activeDisplayRect())
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard controller.elementMode else {
            super.scrollWheel(with: event)
            return
        }
        guard dragStart == nil, event.momentumPhase.isEmpty,
              abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return }
        controller.scrollElement(delta: event.scrollingDeltaY,
                                 precise: event.hasPreciseScrollingDeltas, time: event.timestamp)
    }

    func stopAnimation() {
        animation?.cancel()
        animation = nil
        animatedRect = nil
    }

    func highlight(_ global: CGRect?, onlyContainer: Bool) {
        let hint = global == nil ? Self.unavailableHint : (onlyContainer ? Self.containerHint : Self.elementHint)
        if elementHintText !== hint {
            elementHintText = hint
            updateHint()
        }
        let target = global?.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
            .intersection(bounds) ?? .null
        guard target != currentRect else { return }
        let from = animatedRect ?? currentRect
        stopAnimation()
        currentRect = target
        guard !from.isEmpty, !target.isEmpty, from.intersects(target),
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            invalidate(old: from, new: target)
            return
        }
        animatedRect = from
        let start = ProcessInfo.processInfo.systemUptime
        animation = Task { [weak self] in
            while !Task.isCancelled, let self {
                let t = min(1, (ProcessInfo.processInfo.systemUptime - start) / 0.105)
                let remaining = (1 - t) * (1 - t) * (1 - t)
                let next = CGRect(
                    x: target.minX + (from.minX - target.minX) * remaining,
                    y: target.minY + (from.minY - target.minY) * remaining,
                    width: target.width + (from.width - target.width) * remaining,
                    height: target.height + (from.height - target.height) * remaining
                )
                self.invalidate(old: self.animatedRect ?? from, new: next)
                self.animatedRect = t < 1 ? next : nil
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        if controller.elementMode {
            guard currentRect.contains(event.locationInWindow) else { return }
            if let drawn = animatedRect {
                stopAnimation()
                invalidate(old: drawn, new: currentRect)
            }
            pressedElement = currentRect
            dragStart = event.locationInWindow
            return
        }
        if showsHint, hintFrame.contains(event.locationInWindow) { return }
        dragStart = event.locationInWindow
        guard !windowMode, let pt = dragStart else { return }
        controller.moveHint(to: nil)
        let old = currentRect
        currentRect = NSRect(origin: pt, size: .zero)
        invalidate(old: old, new: currentRect)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !controller.elementMode, !windowMode, let start = dragStart else { return }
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
        guard let start = dragStart else { return }
        dragStart = nil
        if controller.elementMode {
            defer { pressedElement = nil }
            guard currentRect == pressedElement, currentRect.contains(event.locationInWindow) else { return }
        }
        if windowMode {
            let global = convertPointToGlobal(start)
            if let candidate = controller.windowCandidate(atGlobalAppKitPoint: global) {
                controller.complete(
                    with: CaptureTarget(kind: .window(windowID: candidate.windowID, scaleFactor: scaleFactor)),
                    flashRect: candidate.appKitFrame
                )
            } else {
                controller.cancel()
            }
            return
        }

        let local = currentRect.standardized
        if local.width < 4 || local.height < 4 {
            controller.cancel()
            return
        }
        let snappedLocal = CaptureEngine.snapRectToPixels(
            local,
            scale: scaleFactor,
            bounds: CGRect(origin: .zero, size: screenFrame.size)
        )
        let globalAppKit = NSRect(
            x: screenFrame.origin.x + snappedLocal.origin.x,
            y: screenFrame.origin.y + snappedLocal.origin.y,
            width: snappedLocal.width,
            height: snappedLocal.height
        )
        let quartz = CaptureEngine.appKitToQuartz(globalAppKit)
        let kind: CaptureTarget.Kind = controller.elementMode
            ? .element(quartzRect: quartz, scaleFactor: scaleFactor)
            : .region(quartzRect: quartz, scaleFactor: scaleFactor)
        controller.complete(
            with: CaptureTarget(kind: kind),
            flashRect: globalAppKit
        )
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
                    ctx.addRect(bounds)
                    ctx.addRect(localWin)
                    ctx.fillPath(using: .evenOdd)

                    ctx.setFillColor(controller.isSelectingClip ? Self.clipFill : Self.windowHighlightFill)
                    ctx.fill(localWin)
                    ctx.setStrokeColor(controller.isSelectingClip ? Self.clipStroke : Self.windowHighlightStroke)
                    ctx.setLineWidth(2.0)
                    ctx.stroke(localWin.insetBy(dx: 1, dy: 1))
                    drawHint(in: ctx)
                    return
                }
            }
            ctx.fill(dirtyRect)
            drawHint(in: ctx)
            return
        }

        // Region mode: single even-odd fill cuts out the selected rect cleanly.
        ctx.setFillColor(Self.dimColor)
        let displayRect = animatedRect ?? currentRect
        if !displayRect.isNull && displayRect.width >= 1 && displayRect.height >= 1 {
            ctx.beginPath()
            ctx.addRect(bounds)
            ctx.addRect(displayRect)
            ctx.fillPath(using: .evenOdd)

            if controller.elementMode {
                ctx.setFillColor(Self.windowHighlightFill)
                ctx.fill(displayRect)
                drawHint(in: ctx)
                ctx.setStrokeColor(Self.strokeColor)
            } else {
                if controller.isSelectingClip {
                    ctx.setFillColor(Self.clipFill)
                    ctx.fill(displayRect)
                }
                ctx.setStrokeColor(controller.isSelectingClip ? Self.clipStroke : Self.strokeColor)
            }
            ctx.setLineWidth(1.0)
            ctx.stroke(displayRect.insetBy(dx: 0.5, dy: 0.5))

            let snapped = CaptureEngine.snapRectToPixels(
                currentRect,
                scale: scaleFactor,
                bounds: CGRect(origin: .zero, size: screenFrame.size)
            )
            let pxW = Int(round(snapped.width * scaleFactor))
            let pxH = Int(round(snapped.height * scaleFactor))
            drawBadge(text: "\(pxW) × \(pxH)", anchor: displayRect, in: ctx)
        } else {
            ctx.fill(dirtyRect)
            if dragStart == nil { drawHint(in: ctx) }
        }
    }

    @objc private func selectMode() {
        controller.setClipMode(modeControl.selectedSegment == 1)
    }

    @objc private func toggleFormat() {
        controller.setClipFormat(controller.clipFormat.toggled)
    }

    func updateClipMode() {
        updateHint()
        let selection = activeDisplayRect()
        invalidate(old: selection, new: .null)
    }

    private var hintText: NSAttributedString {
        if controller.elementMode { return elementHintText }
        let otherMode = windowMode ? "Region" : "Window"
        return NSAttributedString(string: "Space \(otherMode)  ·  Esc Cancel", attributes: Self.hintAttributes)
    }

    private func updateHint() {
        setNeedsDisplay(hintFrame)
        if controller.elementMode {
            let textSize = hintText.size()
            let width = ceil(textSize.width) + 28
            let height: CGFloat = 38
            hintFrame = NSRect(x: floor(bounds.midX - width / 2), y: bounds.maxY - hintTopInset - height,
                               width: width, height: height)
            modeControl.isHidden = true
            formatButton.isHidden = true
            setNeedsDisplay(hintFrame)
            return
        }
        let isClip = controller.isSelectingClip
        let modeWidth: CGFloat = 120
        let formatWidth: CGFloat = 76
        let width = modeWidth + (isClip ? formatWidth + 4 : 0) + ceil(hintText.size().width) + 28
        let height: CGFloat = 38
        hintFrame = NSRect(x: floor(bounds.midX - width / 2), y: bounds.maxY - hintTopInset - height,
                           width: width, height: height)
        modeControl.frame = NSRect(x: hintFrame.minX + 8, y: hintFrame.minY + 6, width: modeWidth, height: 26)
        modeControl.setLabel(controller.clipFormat.rawValue.uppercased(), forSegment: 1)
        modeControl.selectedSegment = isClip ? 1 : 0
        modeControl.isHidden = !showsHint
        formatButton.frame = NSRect(x: modeControl.frame.maxX + 4, y: hintFrame.minY + 6,
                                    width: formatWidth, height: 26)
        formatButton.isHidden = !showsHint || !isClip
        setNeedsDisplay(hintFrame)
    }

    private func drawHint(in ctx: CGContext) {
        guard showsHint, ctx.boundingBoxOfClipPath.intersects(hintFrame) else { return }
        let radius = hintFrame.height / 2
        let path = CGPath(roundedRect: hintFrame, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.setFillColor(Self.badgeBackground)
        ctx.addPath(path)
        ctx.fillPath()
        let text = hintText
        text.draw(at: NSPoint(x: hintFrame.maxX - ceil(text.size().width) - 12,
                              y: floor(hintFrame.midY - text.size().height / 2)))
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
