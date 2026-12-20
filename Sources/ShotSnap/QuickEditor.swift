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
        let swatches: NSSegmentedControl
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
        let style: NSWindow.StyleMask = [.titled, .closable, .nonactivatingPanel]
        let maxWidth = floor(bounds.width * 0.8)
        let maxHeight = floor(bounds.height * 0.8) - NSWindow.frameRect(forContentRect: .zero, styleMask: style).height
        let inset: CGFloat = 12

        let tools = NSSegmentedControl(labels: ["Pixelate", "Arrow"], trackingMode: .selectOne,
                                       target: self, action: #selector(selectTool(_:)))
        tools.selectedSegment = 0
        tools.setToolTip("Drag over the area to pixelate", forSegment: 0)
        tools.setToolTip("Drag from the tail to the tip of the arrow", forSegment: 1)
        let swatches = NSSegmentedControl(images: AnnotationColor.presets.map { Self.swatchImage(for: $0) },
                                          trackingMode: .selectOne, target: self, action: #selector(selectColor(_:)))
        swatches.selectedSegment = 0
        swatches.isEnabled = false
        swatches.setAccessibilityLabel("Arrow color")
        for (index, color) in AnnotationColor.presets.enumerated() {
            swatches.setToolTip("\(color.name) arrow", forSegment: index)
        }

        let undo = NSButton(title: "Undo", target: self, action: #selector(undoAnnotation))
        undo.keyEquivalent = "z"
        undo.keyEquivalentModifierMask = .command
        undo.toolTip = "Undo the last annotation (⌘Z)"
        undo.isEnabled = false
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelEditing))
        cancel.keyEquivalent = "\u{1b}"
        cancel.keyEquivalentModifierMask = []
        let done = NSButton(title: "Done", target: self, action: #selector(finishEditing))
        done.keyEquivalent = "\r"
        done.keyEquivalentModifierMask = []
        done.bezelColor = .systemBlue

        let drawingTools = Self.horizontalStack([tools, swatches], spacing: 8)
        let actions = Self.horizontalStack([undo, cancel, done], spacing: 6)
        let rowWidth = drawingTools.fittingSize.width + actions.fittingSize.width + 16
        let toolbar: NSStackView
        if rowWidth <= maxWidth - 2 * inset {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            toolbar = Self.horizontalStack([drawingTools, spacer, actions], spacing: 8)
        } else {
            toolbar = NSStackView(views: [drawingTools, actions])
            toolbar.orientation = .vertical
            toolbar.alignment = .leading
            toolbar.spacing = 8
        }
        let toolbarSize = toolbar.fittingSize
        let canvas = QuickEditorCanvas(image: image)
        canvas.onHistoryChanged = { [weak undo] hasAnnotations in undo?.isEnabled = hasAnnotations }
        let separator = NSBox()
        separator.boxType = .separator
        let root = NSView()
        for view in [toolbar, separator, canvas] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor, constant: inset),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            separator.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: inset),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
            canvas.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: inset),
            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            canvas.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -inset)
        ])

        let chromeHeight = ceil(toolbarSize.height) + 4 * inset + 1
        let imageWidth = CGFloat(image.width)
        let imageHeight = CGFloat(image.height)
        let preferredScale = max(1 / screen.backingScaleFactor, 160 / max(imageWidth, imageHeight))
        let scale = min(preferredScale, (maxWidth - 2 * inset) / imageWidth, (maxHeight - chromeHeight) / imageHeight)
        let contentSize = CGSize(width: min(maxWidth, ceil(max(toolbarSize.width, imageWidth * scale)) + 2 * inset),
                                 height: min(maxHeight, ceil(imageHeight * scale) + chromeHeight))
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: contentSize), styleMask: style,
                            backing: .buffered, defer: false)
        panel.title = "Quick Editor"
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = NSColor(srgbRed: 0.12, green: 0.13, blue: 0.15, alpha: 1)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.tabbingMode = .disallowed
        panel.animationBehavior = .none
        panel.contentView = root
        panel.defaultButtonCell = done.cell as? NSButtonCell
        panel.delegate = self
        panel.setFrameOrigin(CGPoint(x: bounds.midX - panel.frame.width / 2, y: bounds.midY - panel.frame.height / 2))
        session = Session(panel: panel, canvas: canvas, swatches: swatches, onDone: onDone, onCancel: onCancel)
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

    @objc private func selectTool(_ sender: NSSegmentedControl) {
        let isArrow = sender.selectedSegment == 1
        session?.canvas.tool = isArrow ? .arrow : .pixelate
        session?.swatches.isEnabled = isArrow
    }

    @objc private func selectColor(_ sender: NSSegmentedControl) {
        let index = sender.selectedSegment
        guard AnnotationColor.presets.indices.contains(index) else { return }
        session?.canvas.color = AnnotationColor.presets[index]
    }

    @objc private func undoAnnotation() {
        session?.canvas.undo()
    }

    @objc private func cancelEditing() {
        let callback = session?.onCancel
        tearDown()
        callback?()
    }

    @objc private func finishEditing() {
        guard let callback = session?.onDone, let result = session?.canvas.renderedImage() else { return }
        tearDown()
        callback(result)
    }

    private func tearDown(closePanel: Bool = true) {
        guard let closing = session else { return }
        session = nil
        closing.canvas.discard()
        closing.panel.delegate = nil
        closing.panel.defaultButtonCell = nil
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

    private static func swatchImage(for color: AnnotationColor) -> NSImage {
        let image = NSImage(size: CGSize(width: 12, height: 12), flipped: false) { @Sendable rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
            context.fillEllipse(in: rect.insetBy(dx: 1, dy: 1))
            return true
        }
        image.accessibilityDescription = color.name
        return image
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
