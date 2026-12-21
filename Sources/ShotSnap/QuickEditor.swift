import AppKit
import Carbon.HIToolbox
import CoreGraphics

enum AnnotationTool: Sendable {
    case pixelate, arrow, rect, crop

    var usesColor: Bool { self == .arrow || self == .rect }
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
    case pixelate(rect: CGRect, blockSize: Int? = nil)
    case arrow(from: CGPoint, to: CGPoint, color: AnnotationColor)
    case rect(rect: CGRect, color: AnnotationColor)
    case crop(rect: CGRect)

    fileprivate var cropRect: CGRect? {
        if case let .crop(rect) = self { return rect }
        return nil
    }
}

enum AnnotationRenderer {
    static let minPixelBlockSize = 32
    static let maxPixelBlockSize = 72

    static func apply(annotations: [Annotation], to image: CGImage) -> CGImage {
        guard !annotations.isEmpty else { return image }
        let bounds = imageBounds(image)
        let selection = annotations.reversed().lazy.compactMap(\.cropRect).first
        let clipped = selection.map { $0.intersection(bounds).integral } ?? bounds
        let output = clipped.isEmpty ? bounds : clipped
        if annotations.allSatisfy({ $0.cropRect != nil }) {
            if output == bounds { return image }
            if let cropped = image.cropping(to: topLeftRect(output, in: bounds)) { return cropped }
        }
        guard let context = bitmap(width: Int(output.width), height: Int(output.height)) else {
            preconditionFailure("Unable to allocate the annotation bitmap")
        }
        context.translateBy(x: -output.minX, y: -output.minY)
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

    fileprivate static func pixelBlockSize(_ size: Int?, in bounds: CGRect) -> Int {
        let automatic = max(36, Int(min(bounds.width, bounds.height)) / 20)
        return min(max(size ?? automatic, minPixelBlockSize), maxPixelBlockSize)
    }

    // CGImage cropping uses a top-left origin; the editor uses a bottom-left origin.
    private static func topLeftRect(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The canvas caches only these small mosaics and paths, not an edited copy of the screenshot.
    fileprivate enum Mark {
        case mosaic(rect: CGRect, tile: CGImage?)
        case arrow(path: CGPath, transform: CGAffineTransform, color: AnnotationColor, outline: CGFloat)
        case outline(rect: CGRect, color: AnnotationColor, width: CGFloat)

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
            case let .outline(rect, color, width):
                context.setStrokeColor(gray: 0, alpha: 0.78)
                context.stroke(rect, width: width * 2)
                context.setStrokeColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
                context.stroke(rect, width: width)
            }
        }
    }

    fileprivate static func mark(for annotation: Annotation, from image: CGImage, in bounds: CGRect) -> Mark? {
        switch annotation {
        case let .pixelate(selection, blockSize):
            let clipped = selection.intersection(bounds)
            guard !clipped.isEmpty else { return nil }
            let rect = clipped.integral
            let block = pixelBlockSize(blockSize, in: bounds)
            let sample = topLeftRect(rect, in: bounds)
            let tile: CGImage? = if let crop = image.cropping(to: sample),
                                    let context = bitmap(width: max(1, Int(rect.width) / block),
                                                         height: max(1, Int(rect.height) / block)) {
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
        case let .rect(rect, color):
            guard !rect.isEmpty else { return nil }
            return .outline(rect: rect, color: color, width: max(2, min(bounds.width, bounds.height) / 240))
        case .crop:
            return nil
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
        let toolButtons: [(tool: AnnotationTool, button: GlassButton)]
        let swatchButtons: [EditorSwatchView]
        let swatchStack: NSStackView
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
        let maxHeight = floor(bounds.height * 0.80)
        let inset: CGFloat = 14
        let toolbarH: CGFloat = 28
        let headerGap: CGFloat = 12
        let chromeHeight = inset * 2 + toolbarH + headerGap + 1

        func toolbarButton(_ title: String, symbol: String? = nil, width: CGFloat,
                           hint: String, style: GlassButton.Style = .secondary) -> GlassButton {
            let fontSize: CGFloat = if case .primary = style { 13 } else { 11 }
            let text = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)])
            let width = max(width, ceil(text.width) + (symbol == nil ? 12 : 32))
            let button = GlassButton(frame: NSRect(x: 0, y: 0, width: width, height: toolbarH),
                                     title: title, symbolName: symbol, style: style, fontSize: fontSize, symbolSize: 14)
            button.widthAnchor.constraint(equalToConstant: width).isActive = true
            button.heightAnchor.constraint(equalToConstant: toolbarH).isActive = true
            button.toolTip = hint
            button.setAccessibilityRole(.button)
            button.setAccessibilityLabel(title.isEmpty ? hint : title)
            return button
        }

        let toolButtons: [(tool: AnnotationTool, button: GlassButton)] = [
            (.pixelate, toolbarButton(localized("Мозаика", "Pixelate"), symbol: "checkerboard.rectangle", width: 80,
                                      hint: localized("Протяните для пикселизации. Прокрутка меняет размер блока.", "Drag to pixelate; scroll to change block size"), style: .activeTint(.systemTeal))),
            (.arrow, toolbarButton(localized("Стрелка", "Arrow"), symbol: "arrow.up.right", width: 66,
                                   hint: localized("Протяните от начала стрелки к острию", "Drag from tail to tip to draw an arrow"))),
            (.rect, toolbarButton(localized("Рамка", "Rectangle"), symbol: "rectangle", width: 59,
                                  hint: localized("Протяните для создания рамки", "Drag to draw an outline rectangle"))),
            (.crop, toolbarButton(localized("Кадрировать", "Crop"), symbol: "crop", width: 62,
                                  hint: localized("Выберите область, которую хотите оставить", "Drag to select the area to keep when you click Done")))
        ]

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

        let undoButton = toolbarButton("", symbol: "arrow.uturn.backward", width: 32, hint: localized("Отменить (⌘Z)", "Undo (⌘Z)"))
        let redoButton = toolbarButton("", symbol: "arrow.uturn.forward", width: 32, hint: localized("Повторить (⌘⇧Z)", "Redo (⌘⇧Z)"))
        let cancelButton = toolbarButton(localized("Отмена", "Cancel"), width: 58, hint: localized("Отменить правки (Esc)", "Discard edits (Esc)"))
        let doneButton = toolbarButton(localized("Готово", "Done"), symbol: "checkmark", width: 64,
                                       hint: localized("Применить правки (Return)", "Apply edits (Return)"), style: .primary)
        undoButton.isEnabled = false
        redoButton.isEnabled = false

        for (tool, button) in toolButtons {
            button.onClick = { [weak self] in self?.selectTool(tool) }
        }
        undoButton.onClick = { [weak self] in self?.session?.canvas.undo() }
        redoButton.onClick = { [weak self] in self?.session?.canvas.redo() }
        cancelButton.onClick = { [weak self] in self?.cancelEditing() }
        doneButton.onClick = { [weak self] in self?.finishEditing() }

        let actions = [undoButton, redoButton, cancelButton, doneButton]
        let drawingButtons = toolButtons.map { $0.button }
        let buttonsWidth = drawingButtons.reduce(CGFloat.zero) { $0 + $1.frame.width }
            + actions.reduce(CGFloat.zero) { $0 + $1.frame.width }
        let swatchesWidth = CGFloat(swatchButtons.count * 22 + (swatchButtons.count - 1) * 6)
        let toolbarGap: CGFloat = 6
        let minToolbarW = buttonsWidth + swatchesWidth + CGFloat(toolButtons.count + actions.count) * toolbarGap + 2 * inset
        let maxWidth = min(bounds.width, max(minToolbarW, floor(bounds.width * 0.80)))
        let imageWidth = CGFloat(image.width)
        let imageHeight = CGFloat(image.height)
        let preferredScale = max(1 / screen.backingScaleFactor, 200 / max(imageWidth, imageHeight))
        let scale = min(preferredScale, (maxWidth - 2 * inset) / imageWidth, (maxHeight - chromeHeight) / imageHeight)
        let contentSize = CGSize(
            width: min(maxWidth, max(minToolbarW, ceil(imageWidth * scale) + 2 * inset)),
            height: min(maxHeight, max(240, ceil(imageHeight * scale) + chromeHeight))
        )

        let root = NSView(frame: NSRect(origin: .zero, size: contentSize))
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

        let drawingTools = Self.horizontalStack(drawingButtons + [swatchStack], spacing: toolbarGap)
        let actionTools = Self.horizontalStack(actions, spacing: toolbarGap)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let toolbar = Self.horizontalStack([drawingTools, spacer, actionTools], spacing: toolbarGap)
        toolbar.setCustomSpacing(0, after: spacer)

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
        canvas.onHistoryChanged = { [weak undoButton, weak redoButton] canUndo, canRedo in
            undoButton?.isEnabled = canUndo
            redoButton?.isEnabled = canRedo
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
        panel.onUndo = { [weak self] in self?.session?.canvas.undo() }
        panel.onRedo = { [weak self] in self?.session?.canvas.redo() }
        panel.onCancel = { [weak self] in self?.cancelEditing() }
        panel.onDone = { [weak self] in self?.finishEditing() }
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
            toolButtons: toolButtons,
            swatchButtons: swatchButtons,
            swatchStack: swatchStack,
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
        s.canvas.cancelDrag()
        s.canvas.tool = tool
        for (candidate, button) in s.toolButtons {
            button.style = candidate == tool ? .activeTint(.systemTeal) : .secondary
        }
        s.swatchStack.alphaValue = tool.usesColor ? 1.0 : 0.35
    }

    private func selectColor(_ color: AnnotationColor, index: Int) {
        guard let s = session else { return }
        s.canvas.color = color
        for (i, sw) in s.swatchButtons.enumerated() {
            sw.isSelected = (i == index)
        }
        if !s.canvas.tool.usesColor {
            selectTool(.arrow)
        }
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

    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onCancel: (() -> Void)?
    var onDone: (() -> Void)?

    // A nonactivating panel can receive key-down events directly, without
    // AppKit first searching the app menu for a matching key equivalent.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleShortcut(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if !handleShortcut(event) { super.sendEvent(event) }
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, isKeyWindow else { return false }
        if handleCenterShortcut(event) { return true }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control, .function])
        // The Z key produces Я on a Russian keyboard.
        if event.keyCode == kVK_ANSI_Z || event.charactersIgnoringModifiers?.lowercased() == "z" {
            if flags == .command { onUndo?(); return true }
            if flags == [.command, .shift] { onRedo?(); return true }
        }
        guard flags.isEmpty else { return false }
        switch Int(event.keyCode) {
        case kVK_Escape: onCancel?()
        case kVK_Return, kVK_ANSI_KeypadEnter: onDone?()
        default: return false
        }
        return true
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
        let name = ["Red": "Красный", "Amber": "Янтарный", "Cyan": "Голубой", "White": "Белый"][color.name] ?? color.name
        toolTip = localized("Цвет пометок — \(name)", "\(color.name) annotation color")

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

    override var mouseDownCanMoveWindow: Bool { false }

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

    private struct Entry {
        let annotation: Annotation
        let mark: AnnotationRenderer.Mark?
    }

    var tool: AnnotationTool = .pixelate {
        didSet { updateToolTip() }
    }
    var color: AnnotationColor = .red
    var onHistoryChanged: ((Bool, Bool) -> Void)?

    private var image: CGImage?
    private let imageBounds: CGRect
    private let hasAlpha: Bool
    private var drag: Drag?
    private var pixelBlockSize: CGFloat?
    private var history: [Entry] = []
    private var redoStack: [Entry] = []

    init(image: CGImage) {
        self.image = image
        imageBounds = AnnotationRenderer.imageBounds(image)
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: hasAlpha = false
        default: hasAlpha = true
        }
        super.init(frame: .zero)
        setAccessibilityRole(.image)
        setAccessibilityLabel(localized("Полотно снимка", "Screenshot canvas"))
        updateToolTip()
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

    // Keep canvas drags with the tool even though the panel is movable by its background.
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let image else { return }
        let rect = imageRect
        guard !rect.isEmpty else { return }
        let annotation = draftAnnotation
        let draft = annotation.flatMap { AnnotationRenderer.mark(for: $0, from: image, in: imageBounds) }
        let needsLayer = hasAlpha && (draft?.replacesPixels == true || history.contains { $0.mark?.replacesPixels == true })
        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / imageBounds.width, y: rect.height / imageBounds.height)
        // Isolate replacement blending from the window background for transparent captures.
        if needsLayer { context.beginTransparencyLayer(auxiliaryInfo: nil) }
        context.interpolationQuality = .medium
        context.draw(image, in: imageBounds)
        for entry in history { entry.mark?.draw(in: context) }
        draft?.draw(in: context)
        if needsLayer { context.endTransparencyLayer() }

        let crop = annotation?.cropRect ?? history.reversed().lazy.compactMap { $0.annotation.cropRect }.first
        if let crop { drawCrop(crop, in: context, pixelScale: imageBounds.width / rect.width) }
        context.restoreGState()
    }

    private func drawCrop(_ crop: CGRect, in context: CGContext, pixelScale: CGFloat) {
        context.addRect(imageBounds)
        context.addRect(crop)
        context.setFillColor(gray: 0, alpha: 0.55)
        context.drawPath(using: .eoFill)
        context.setStrokeColor(gray: 0, alpha: 0.8)
        context.stroke(crop, width: 2 * pixelScale)
        context.setLineDash(phase: 0, lengths: [4 * pixelScale, 3 * pixelScale])
        context.setStrokeColor(gray: 1, alpha: 1)
        context.stroke(crop, width: pixelScale)
    }

    override func scrollWheel(with event: NSEvent) {
        guard (drag?.tool ?? tool) == .pixelate else {
            super.scrollWheel(with: event)
            return
        }
        guard event.momentumPhase.isEmpty, event.scrollingDeltaY != 0 else { return }
        let previous = pixelBlockSize
        let current = previous ?? CGFloat(AnnotationRenderer.pixelBlockSize(nil, in: imageBounds))
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 0.25 : 2
        let next = min(
            max(current + event.scrollingDeltaY * step, CGFloat(AnnotationRenderer.minPixelBlockSize)),
            CGFloat(AnnotationRenderer.maxPixelBlockSize)
        )
        pixelBlockSize = next
        if previous?.rounded() != next.rounded() { updateToolTip() }
        if drag != nil, current.rounded() != next.rounded() { needsDisplay = true }
    }

    private func updateToolTip() {
        switch tool {
        case .pixelate:
            let automatic = AnnotationRenderer.pixelBlockSize(nil, in: imageBounds)
            let size = pixelBlockSize.map { "\(Int($0.rounded())) px" } ?? "Auto (\(automatic) px)"
            toolTip = localized("Размер блока — \(size). Прокрутите для изменения.", "Pixelation: \(size). Scroll to adjust.")
        case .arrow: toolTip = localized("Протяните от начала стрелки к острию", "Drag from tail to tip to draw an arrow")
        case .rect: toolTip = localized("Протяните для создания рамки", "Drag to draw an outline rectangle")
        case .crop: toolTip = localized("Выберите область для кадрирования", "Drag to select the area to keep")
        }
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
        if let annotation = draftAnnotation {
            let mark = AnnotationRenderer.mark(for: annotation, from: image, in: imageBounds)
            history.append(Entry(annotation: annotation, mark: mark))
            redoStack.removeAll()
            historyChanged()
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
        guard let entry = history.popLast() else { return }
        redoStack.append(entry)
        historyChanged()
    }

    func redo() {
        cancelDrag()
        guard let entry = redoStack.popLast() else { return }
        history.append(entry)
        historyChanged()
    }

    private func historyChanged() {
        needsDisplay = true
        onHistoryChanged?(!history.isEmpty, !redoStack.isEmpty)
    }

    func renderedImage() -> CGImage? {
        image.map { AnnotationRenderer.apply(annotations: history.map(\.annotation), to: $0) }
    }

    func discard() {
        image = nil
        history.removeAll()
        redoStack.removeAll()
        drag = nil
        onHistoryChanged = nil
    }

    private var draftAnnotation: Annotation? {
        guard let drag else { return nil }
        let dx = drag.end.x - drag.start.x
        let dy = drag.end.y - drag.start.y
        guard hypot(dx, dy) * imageRect.width / imageBounds.width >= 2 else { return nil }
        guard drag.tool == .arrow || (dx != 0 && dy != 0) else { return nil }
        let rect = CGRect(x: min(drag.start.x, drag.end.x), y: min(drag.start.y, drag.end.y),
                          width: abs(dx), height: abs(dy))
        switch drag.tool {
        case .pixelate:
            return .pixelate(rect: rect, blockSize: pixelBlockSize.map { Int($0.rounded()) })
        case .rect:
            return .rect(rect: rect, color: drag.color)
        case .crop:
            return .crop(rect: rect.integral)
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
