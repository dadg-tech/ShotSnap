import AppKit
import CoreGraphics

enum AnnotationTool: Sendable {
    case pixelate, arrow
}

struct AnnotationColor: Sendable {
    let name: String
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat

    static let red = Self(name: "Red", r: 0.95, g: 0.24, b: 0.28)
    static let amber = Self(name: "Amber", r: 0.98, g: 0.72, b: 0.16)
    static let cyan = Self(name: "Cyan", r: 0.15, g: 0.76, b: 0.90)
    static let white = Self(name: "White", r: 0.98, g: 0.98, b: 0.99)
    static let presets: [Self] = [.red, .amber, .cyan, .white]
}

/// Coordinates are in image pixels, with the origin at the bottom left.
enum Annotation: Sendable {
    case pixelate(rect: CGRect)
    case arrow(from: CGPoint, to: CGPoint, color: AnnotationColor)
}

enum AnnotationRenderer {
    static func apply(annotations: [Annotation], to image: CGImage) -> CGImage {
        guard !annotations.isEmpty else { return image }
        guard let context = bitmap(width: image.width, height: image.height) else {
            preconditionFailure("Unable to allocate the annotation bitmap")
        }
        let bounds = imageBounds(image)
        context.draw(image, in: bounds)
        for annotation in annotations {
            mark(for: annotation, from: image, in: bounds)?.draw(in: context)
        }
        guard let result = context.makeImage() else {
            preconditionFailure("Unable to create the annotated image")
        }
        return result
    }

    fileprivate static func imageBounds(_ image: CGImage) -> CGRect {
        CGRect(x: 0, y: 0, width: image.width, height: image.height)
    }

    /// The canvas caches only these small mosaics and paths, not an edited copy of the screenshot.
    fileprivate enum Mark {
        case mosaic(rect: CGRect, tile: CGImage?)
        case arrow(path: CGPath, transform: CGAffineTransform, color: AnnotationColor, outline: CGFloat)

        var replacesPixels: Bool {
            if case .mosaic = self { return true }
            return false
        }

        func draw(in context: CGContext) {
            context.saveGState()
            defer { context.restoreGState() }
            switch self {
            case let .mosaic(rect, tile):
                context.setBlendMode(.copy)
                context.setShouldAntialias(false)
                context.interpolationQuality = .none
                if let tile {
                    context.draw(tile, in: rect)
                } else {
                    // A failed sample must not reveal the selected pixels.
                    context.setFillColor(gray: 0, alpha: 1)
                    context.fill(rect)
                }
            case let .arrow(path, transform, color, outline):
                context.concatenate(transform)
                context.setFillColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
                context.setStrokeColor(gray: 0, alpha: 0.72)
                context.setLineWidth(outline)
                context.setLineJoin(.round)
                context.addPath(path)
                context.drawPath(using: .fillStroke)
            }
        }
    }

    fileprivate static func mark(for annotation: Annotation, from image: CGImage, in bounds: CGRect) -> Mark? {
        switch annotation {
        case let .pixelate(selection):
            let clipped = selection.intersection(bounds)
            guard !clipped.isEmpty else { return nil }
            let rect = clipped.integral
            let block = max(10, min(image.width, image.height) / 36)
            let sample = CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
            // CGImage cropping uses a top-left origin; its draw destination uses a bottom-left origin.
            let tile: CGImage? = if let crop = image.cropping(to: sample),
                                    let context = bitmap(width: max(2, Int(rect.width) / block),
                                                         height: max(2, Int(rect.height) / block)) {
                downsample(crop, in: context)
            } else {
                nil
            }
            return .mosaic(rect: rect, tile: tile)
        case let .arrow(from, to, color):
            let dx = to.x - from.x
            let dy = to.y - from.y
            let length = hypot(dx, dy)
            guard length > 0, length.isFinite else { return nil }
            let shaft = min(max(3, min(bounds.width, bounds.height) / 145), length * 0.2)
            let head = min(length * 0.45, shaft * 3.5)
            let base = length - head
            let halfHead = head * 0.55
            let halfShaft = shaft / 2
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: halfShaft))
            path.addLine(to: CGPoint(x: base, y: halfShaft))
            path.addLine(to: CGPoint(x: base, y: halfHead))
            path.addLine(to: CGPoint(x: length, y: 0))
            path.addLine(to: CGPoint(x: base, y: -halfHead))
            path.addLine(to: CGPoint(x: base, y: -halfShaft))
            path.addLine(to: CGPoint(x: 0, y: -halfShaft))
            path.addArc(center: .zero, radius: halfShaft, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: true)
            path.closeSubpath()
            let ux = dx / length
            let uy = dy / length
            let transform = CGAffineTransform(a: ux, b: uy, c: -uy, d: ux, tx: from.x, ty: from.y)
            return .arrow(path: path, transform: transform, color: color, outline: max(1, shaft * 0.48))
        }
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func downsample(_ image: CGImage, in context: CGContext) -> CGImage? {
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return context.makeImage()
    }
}

@MainActor
final class QuickEditorController: NSObject, NSWindowDelegate {
    private struct Session {
        let panel: NSPanel
        let canvas: QuickEditorCanvas
        let pixelateButton: GlassButton
        let arrowButton: GlassButton
        let swatchButtons: [EditorSwatchView]
        let swatchStack: NSStackView
        let undoButton: GlassButton
        let onDone: (CGImage) -> Void
        let onCancel: () -> Void
    }

    private var session: Session?

    func open(image: CGImage, onDone: @escaping (CGImage) -> Void, onCancel: @escaping () -> Void) {
        let previousCancel = session?.onCancel
        tearDown()
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else {
            previousCancel?()
            onCancel()
            return
        }

        let bounds = screen.visibleFrame
        let style: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
        let maxWidth = floor(bounds.width * 0.80)
        let maxHeight = floor(bounds.height * 0.80)
        let inset: CGFloat = 14
        let toolbarH: CGFloat = 30
        let headerGap: CGFloat = 12
        let chromeHeight = inset * 2 + toolbarH + headerGap + 1

        let pixelateButton = GlassButton(
            frame: NSRect(x: 0, y: 0, width: 92, height: toolbarH),
            title: "Pixelate",
            symbolName: "checkerboard.rectangle",
            style: .activeTint(.systemTeal),
            fontSize: 11.5,
            cornerRadius: 8
        )
        pixelateButton.toolTip = "Drag over sensitive text to pixelate"

        let arrowButton = GlassButton(
            frame: NSRect(x: 0, y: 0, width: 78, height: toolbarH),
            title: "Arrow",
            symbolName: "arrow.up.right",
            style: .secondary,
            fontSize: 11.5,
            cornerRadius: 8
        )
        arrowButton.toolTip = "Drag from tail to tip to draw an arrow"

        var swatchButtons: [EditorSwatchView] = []
        for (idx, color) in AnnotationColor.presets.enumerated() {
            let sw = EditorSwatchView(
                frame: NSRect(x: 0, y: 0, width: 22, height: 22),
                color: color,
                selected: idx == 0
            )
            sw.widthAnchor.constraint(equalToConstant: 22).isActive = true
            sw.heightAnchor.constraint(equalToConstant: 22).isActive = true
            sw.onClick = { [weak self] chosen in
                self?.selectColor(chosen, index: idx)
            }
            swatchButtons.append(sw)
        }
        let swatchStack = Self.horizontalStack(swatchButtons, spacing: 6)
        swatchStack.alphaValue = 0.35

        let undoButton = GlassButton(
            frame: NSRect(x: 0, y: 0, width: 74, height: toolbarH),
            title: "Undo",
            symbolName: "arrow.uturn.backward",
            style: .secondary,
            fontSize: 11.5,
            cornerRadius: 8
        )
        undoButton.toolTip = "Undo last annotation (⌘Z)"
        undoButton.isEnabled = false

        let cancelButton = GlassButton(
            frame: NSRect(x: 0, y: 0, width: 72, height: toolbarH),
            title: "Cancel",
            style: .secondary,
            fontSize: 11.5,
            cornerRadius: 8
        )
        cancelButton.toolTip = "Discard edits (Esc)"

        let doneButton = GlassButton(
            frame: NSRect(x: 0, y: 0, width: 74, height: toolbarH),
            title: "Done",
            symbolName: "checkmark",
            style: .primary,
            fontSize: 11.5,
            cornerRadius: 8
        )
        doneButton.toolTip = "Apply edits (Return)"

        // Set explicit sizes for stack layout
        for (btn, w) in [(pixelateButton, 92.0), (arrowButton, 78.0), (undoButton, 74.0), (cancelButton, 72.0), (doneButton, 74.0)] {
            btn.widthAnchor.constraint(equalToConstant: w).isActive = true
            btn.heightAnchor.constraint(equalToConstant: toolbarH).isActive = true
        }

        pixelateButton.onClick = { [weak self] in self?.selectTool(.pixelate) }
        arrowButton.onClick = { [weak self] in self?.selectTool(.arrow) }
        undoButton.onClick = { [weak self] in self?.undoAnnotation() }
        cancelButton.onClick = { [weak self] in self?.cancelEditing() }
        doneButton.onClick = { [weak self] in self?.finishEditing() }

        let minToolbarW: CGFloat = 92 + 78 + (4 * 22 + 3 * 6) + 74 + 72 + 74 + 80
        let imageWidth = CGFloat(image.width)
        let imageHeight = CGFloat(image.height)
        let preferredScale = max(1 / screen.backingScaleFactor, 200 / max(imageWidth, imageHeight))
        let scale = min(preferredScale, (maxWidth - 2 * inset) / imageWidth, (maxHeight - chromeHeight) / imageHeight)
        let contentSize = CGSize(
            width: min(maxWidth, max(minToolbarW, ceil(imageWidth * scale) + 2 * inset)),
            height: min(maxHeight, max(240, ceil(imageHeight * scale) + chromeHeight))
        )

        let root = EditorKeyRootView(frame: NSRect(origin: .zero, size: contentSize))
        root.onUndo = { [weak self] in self?.undoAnnotation() }
        root.onCancel = { [weak self] in self?.cancelEditing() }
        root.onDone = { [weak self] in self?.finishEditing() }
        root.wantsLayer = true
        root.layer?.cornerRadius = 16
        root.layer?.cornerCurve = .continuous
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 0.75
        root.layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.18).cgColor

        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            root.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 0.98).cgColor
        } else {
            let glass = NSVisualEffectView(frame: root.bounds)
            glass.autoresizingMask = [.width, .height]
            glass.material = .hudWindow
            glass.blendingMode = .behindWindow
            glass.state = .active
            glass.appearance = NSAppearance(named: .darkAqua)
            root.addSubview(glass)

            let tint = NSView(frame: root.bounds)
            tint.autoresizingMask = [.width, .height]
            tint.wantsLayer = true
            tint.layer?.backgroundColor = NSColor(calibratedWhite: 0.07, alpha: 0.46).cgColor
            root.addSubview(tint)
        }

        let drawingTools = Self.horizontalStack([pixelateButton, arrowButton, swatchStack], spacing: 10)
        let actions = Self.horizontalStack([undoButton, cancelButton, doneButton], spacing: 7)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let toolbar = Self.horizontalStack([drawingTools, spacer, actions], spacing: 10)

        let separator = NSView()
        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor(calibratedWhite: 1.0, alpha: 0.10).cgColor

        let canvasWell = NSView()
        canvasWell.wantsLayer = true
        canvasWell.layer?.cornerRadius = 10
        canvasWell.layer?.cornerCurve = .continuous
        canvasWell.layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.36).cgColor
        canvasWell.layer?.borderWidth = 0.5
        canvasWell.layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.10).cgColor
        canvasWell.layer?.masksToBounds = true

        let canvas = QuickEditorCanvas(image: image)
        canvas.onHistoryChanged = { [weak undoButton] hasAnnotations in
            undoButton?.isEnabled = hasAnnotations
        }

        for view in [toolbar, separator, canvasWell] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvasWell.addSubview(canvas)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor, constant: inset),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            toolbar.heightAnchor.constraint(equalToConstant: toolbarH),
            separator.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: headerGap),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 0.5),
            canvasWell.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: inset),
            canvasWell.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            canvasWell.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            canvasWell.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -inset),
            canvas.topAnchor.constraint(equalTo: canvasWell.topAnchor, constant: 4),
            canvas.leadingAnchor.constraint(equalTo: canvasWell.leadingAnchor, constant: 4),
            canvas.trailingAnchor.constraint(equalTo: canvasWell.trailingAnchor, constant: -4),
            canvas.bottomAnchor.constraint(equalTo: canvasWell.bottomAnchor, constant: -4)
        ])

        let panel = EditorKeyPanel(contentRect: CGRect(origin: .zero, size: contentSize), styleMask: style,
                                   backing: .buffered, defer: false)
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.tabbingMode = .disallowed
        panel.contentView = root
        panel.delegate = self
        panel.setFrameOrigin(CGPoint(x: bounds.midX - contentSize.width / 2, y: bounds.midY - contentSize.height / 2))
        session = Session(
            panel: panel,
            canvas: canvas,
            pixelateButton: pixelateButton,
            arrowButton: arrowButton,
            swatchButtons: swatchButtons,
            swatchStack: swatchStack,
            undoButton: undoButton,
            onDone: onDone,
            onCancel: onCancel
        )
        panel.makeKeyAndOrderFront(nil)
        previousCancel?()
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel, panel === session?.panel else { return }
        let callback = session?.onCancel
        tearDown(closePanel: false)
        callback?()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel, panel === session?.panel else { return }
        session?.canvas.cancelDrag()
    }

    private func selectTool(_ tool: AnnotationTool) {
        guard let s = session else { return }
        let isArrow = (tool == .arrow)
        s.canvas.tool = tool
        s.pixelateButton.style = isArrow ? .secondary : .activeTint(.systemTeal)
        s.arrowButton.style = isArrow ? .activeTint(.systemTeal) : .secondary
        s.swatchStack.alphaValue = isArrow ? 1.0 : 0.35
    }

    private func selectColor(_ color: AnnotationColor, index: Int) {
        guard let s = session else { return }
        s.canvas.color = color
        for (i, sw) in s.swatchButtons.enumerated() {
            sw.isSelected = (i == index)
        }
        if s.canvas.tool != .arrow {
            selectTool(.arrow)
        }
    }

    private func undoAnnotation() {
        session?.canvas.undo()
    }

    private func cancelEditing() {
        let callback = session?.onCancel
        tearDown()
        callback?()
    }

    private func finishEditing() {
        guard let callback = session?.onDone, let result = session?.canvas.renderedImage() else { return }
        tearDown()
        callback(result)
    }

    private func tearDown(closePanel: Bool = true) {
        guard let closing = session else { return }
        session = nil
        closing.canvas.discard()
        closing.panel.delegate = nil
        closing.panel.contentView = nil
        if closePanel {
            closing.panel.close()
        } else {
            closing.panel.orderOut(nil)
        }
    }

    private static func horizontalStack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }
}

private final class EditorKeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class EditorKeyRootView: NSView {
    var onUndo: (() -> Void)?
    var onCancel: (() -> Void)?
    var onDone: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "z" {
            onUndo?()
            return true
        }
        if flags.isEmpty {
            if event.keyCode == 53 { // Esc
                onCancel?()
                return true
            }
            if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
                onDone?()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class EditorSwatchView: NSView {
    let color: AnnotationColor
    var isSelected: Bool {
        didSet { updateRing() }
    }
    var onClick: ((AnnotationColor) -> Void)?

    private let ringLayer = CALayer()
    private let dotLayer = CALayer()
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false

    init(frame: NSRect, color: AnnotationColor, selected: Bool) {
        self.color = color
        self.isSelected = selected
        super.init(frame: frame)
        wantsLayer = true
        toolTip = "\(color.name) arrow"

        ringLayer.frame = bounds
        ringLayer.cornerRadius = bounds.width * 0.5
        ringLayer.borderWidth = 1.5
        layer?.addSublayer(ringLayer)

        let dotRect = bounds.insetBy(dx: 3, dy: 3)
        dotLayer.frame = dotRect
        dotLayer.cornerRadius = dotRect.width * 0.5
        dotLayer.backgroundColor = NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: 1).cgColor
        dotLayer.borderWidth = 0.5
        dotLayer.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.25).cgColor
        layer?.addSublayer(dotLayer)

        updateRing()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func updateRing() {
        if isSelected {
            ringLayer.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.95).cgColor
        } else if isHovered {
            ringLayer.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.42).cgColor
        } else {
            ringLayer.borderColor = NSColor.clear.cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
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
            onClick?(color)
        }
    }
}

@MainActor
private final class QuickEditorCanvas: NSView {
    private struct Drag {
        let start: CGPoint
        var end: CGPoint
        let tool: AnnotationTool
        let color: AnnotationColor
    }

    var tool: AnnotationTool = .pixelate
    var color: AnnotationColor = .red
    var onHistoryChanged: ((Bool) -> Void)?

    private var image: CGImage?
    private let imageBounds: CGRect
    private let hasAlpha: Bool
    private var drag: Drag?
    private var history: [(annotation: Annotation, mark: AnnotationRenderer.Mark)] = []

    init(image: CGImage) {
        self.image = image
        imageBounds = AnnotationRenderer.imageBounds(image)
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: hasAlpha = false
        default: hasAlpha = true
        }
        super.init(frame: .zero)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Screenshot canvas")
    }

    required init?(coder: NSCoder) { nil }

    private var imageRect: CGRect {
        let scale = min(bounds.width / imageBounds.width, bounds.height / imageBounds.height)
        let size = CGSize(width: imageBounds.width * scale, height: imageBounds.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(imageRect, cursor: .crosshair)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let image else { return }
        let rect = imageRect
        guard !rect.isEmpty else { return }
        let draft = draftAnnotation.flatMap { AnnotationRenderer.mark(for: $0, from: image, in: imageBounds) }
        let needsLayer = hasAlpha && (draft?.replacesPixels == true || history.contains { $0.mark.replacesPixels })
        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / imageBounds.width, y: rect.height / imageBounds.height)
        // Isolate replacement blending from the window background for transparent captures.
        if needsLayer { context.beginTransparencyLayer(auxiliaryInfo: nil) }
        context.interpolationQuality = .medium
        context.draw(image, in: imageBounds)
        for entry in history { entry.mark.draw(in: context) }
        draft?.draw(in: context)
        if needsLayer { context.endTransparencyLayer() }
        context.restoreGState()
    }

    override func mouseDown(with event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)
        guard imageRect.contains(viewPoint) else { return }
        let point = imagePoint(from: viewPoint)
        drag = Drag(start: point, end: point, tool: tool, color: color)
    }

    override func mouseDragged(with event: NSEvent) {
        guard drag != nil else { return }
        drag?.end = imagePoint(from: convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil, let image else { return }
        drag?.end = imagePoint(from: convert(event.locationInWindow, from: nil))
        if let annotation = draftAnnotation, let mark = AnnotationRenderer.mark(for: annotation, from: image, in: imageBounds) {
            history.append((annotation, mark))
            onHistoryChanged?(true)
        }
        cancelDrag()
    }

    func cancelDrag() {
        guard drag != nil else { return }
        drag = nil
        needsDisplay = true
    }

    func undo() {
        cancelDrag()
        guard history.popLast() != nil else { return }
        needsDisplay = true
        onHistoryChanged?(!history.isEmpty)
    }

    func renderedImage() -> CGImage? {
        image.map { AnnotationRenderer.apply(annotations: history.map(\.annotation), to: $0) }
    }

    func discard() {
        image = nil
        history.removeAll()
        drag = nil
        onHistoryChanged = nil
    }

    private var draftAnnotation: Annotation? {
        guard let drag else { return nil }
        let dx = drag.end.x - drag.start.x
        let dy = drag.end.y - drag.start.y
        guard hypot(dx, dy) * imageRect.width / imageBounds.width >= 2 else { return nil }
        switch drag.tool {
        case .pixelate:
            guard dx != 0, dy != 0 else { return nil }
            return .pixelate(rect: CGRect(x: min(drag.start.x, drag.end.x), y: min(drag.start.y, drag.end.y),
                                          width: abs(dx), height: abs(dy)))
        case .arrow:
            return .arrow(from: drag.start, to: drag.end, color: drag.color)
        }
    }

    private func imagePoint(from point: CGPoint) -> CGPoint {
        let rect = imageRect
        let x = min(max((point.x - rect.minX) / rect.width, 0), 1) * imageBounds.width
        let y = min(max((point.y - rect.minY) / rect.height, 0), 1) * imageBounds.height
        return CGPoint(x: x, y: y)
    }
}
