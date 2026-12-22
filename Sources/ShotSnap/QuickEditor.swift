import AppKit
import Carbon.HIToolbox
import CoreGraphics

enum AnnotationTool: Int, CaseIterable, Sendable {
    case pixelate, arrow, rect, crop

    var label: String {
        switch self {
        case .pixelate: localized("Мозаика", "Pixelate")
        case .arrow: localized("Стрелка", "Arrow")
        case .rect: localized("Рамка", "Rectangle")
        case .crop: localized("Кадрировать", "Crop")
        }
    }

    var symbol: String {
        switch self {
        case .pixelate: "checkerboard.rectangle"
        case .arrow: "arrow.up.right"
        case .rect: "rectangle"
        case .crop: "crop"
        }
    }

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

private extension AnnotationColor {
    var label: String {
        let russian = ["Red": "Красный", "Amber": "Янтарный", "Cyan": "Голубой", "White": "Белый"]
        return localized(russian[name] ?? name, name)
    }

    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }

    @MainActor var icon: NSImage {
        let color = nsColor
        // A thin rim keeps white visible on a light toolbar.
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { bounds in
            let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
            color.setFill()
            dot.fill()
            NSColor.black.withAlphaComponent(0.25).setStroke()
            dot.lineWidth = 0.5
            dot.stroke()
            return true
        }
        image.accessibilityDescription = label
        return image
    }
}

/// Keep the system color popover and its standard "Show Colors" command.
/// The last dot only shows a color when it isn't already one of the presets.
private final class MarkupColorWell: WindowRGBWell {
    var custom = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let rect = NSRect(x: bounds.midX - 10, y: bounds.midY - 10, width: 20, height: 20)
        Self.wheel.draw(in: rect)
        if custom {
            color.setFill()
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
            dot.fill()
            NSColor.white.setStroke()
            dot.lineWidth = 1
            dot.stroke()
        }
    }

    private static let wheel = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { rect in
        let center = NSPoint(x: rect.midX, y: rect.midY)
        NSBezierPath(ovalIn: rect).addClip()
        for angle in stride(from: 0, to: 360, by: 3) {
            let wedge = NSBezierPath()
            wedge.move(to: center)
            wedge.appendArc(withCenter: center, radius: 10, startAngle: CGFloat(angle), endAngle: CGFloat(angle + 5))
            NSColor(hue: CGFloat(angle) / 360, saturation: 0.9, brightness: 1, alpha: 1).setFill()
            wedge.fill()
        }
        NSGradient(starting: .white, ending: .white.withAlphaComponent(0))?.draw(in: rect, relativeCenterPosition: .zero)
        return true
    }
}

extension NSToolbarItem.Identifier {
    static let markupTools = Self("Markup.Tools")
    static let markupColors = Self("Markup.Colors")
    static let markupUndo = Self("Markup.Undo")
    static let markupRedo = Self("Markup.Redo")
    static let markupCancel = Self("Markup.Cancel")
    static let markupDone = Self("Markup.Done")
}

@MainActor
final class QuickEditorController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private struct Controls {
        let language = AppLanguage.preference.resolved()
        let panel: EditorKeyPanel
        let tools: NSToolbarItemGroup
        let colors: NSSegmentedControl
        let colorWell: MarkupColorWell
        let undo: NSToolbarItem
        let redo: NSToolbarItem
    }

    private struct Session {
        let anchor: EditorAnchor?
        let canvas: QuickEditorCanvas
        let onDone: (CGImage) -> Void
        let onCancel: () -> Void
    }

    private let toolbarWidth: CGFloat = 720
    private var controls: Controls?
    private var session: Session?
    var isCollapsing: Bool { controls?.panel.isCollapsing == true }

    func orderReturningPreview(_ preview: NSPanel, thumbnail: NSView) {
        controls?.panel.orderReturningPreview(preview, thumbnail: thumbnail)
    }

    func prepare() {
        guard session == nil, controls?.language != AppLanguage.preference.resolved() else { return }
        let panel = EditorKeyPanel(contentRect: NSRect(x: 0, y: 0, width: toolbarWidth, height: 240),
                                   styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = localized("Пометки", "Markup")
        panel.titleVisibility = .hidden
        panel.toolbarStyle = .unified
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.tabbingMode = .disallowed
        panel.delegate = self
        panel.onUndo = { [weak self] in self?.undoEdit() }
        panel.onRedo = { [weak self] in self?.redoEdit() }
        panel.onCancel = { [weak self] in self?.cancelEditing() }
        panel.onDone = { [weak self] in self?.finishEditing() }

        let tools = group(.markupTools, title: localized("Инструменты", "Tools"),
                          labels: AnnotationTool.allCases.map(\.label),
                          images: AnnotationTool.allCases.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.label)! },
                          action: #selector(chooseTool))
        let colors = NSSegmentedControl(images: AnnotationColor.presets.map(\.icon), trackingMode: .selectOne,
                                        target: self, action: #selector(chooseColor))
        colors.segmentStyle = .texturedRounded
        colors.selectedSegment = 0
        for (index, color) in AnnotationColor.presets.enumerated() {
            colors.setWidth(32, forSegment: index)
            colors.setToolTip(color.label, forSegment: index)
        }
        let colorWell = MarkupColorWell()
        colorWell.colorWellStyle = .minimal
        colorWell.widthAnchor.constraint(equalToConstant: 30).isActive = true
        colorWell.heightAnchor.constraint(equalToConstant: 30).isActive = true
        colorWell.supportsAlpha = false
        colorWell.color = AnnotationColor.red.nsColor
        colorWell.target = self
        colorWell.action = #selector(chooseCustomColor)
        colorWell.toolTip = localized("Свой цвет пометок", "Custom annotation color")
        colorWell.setAccessibilityLabel(colorWell.toolTip)
        let undo = item(.markupUndo, localized("Отменить", "Undo"), symbol: "arrow.uturn.backward", action: #selector(undoEdit))
        let redo = item(.markupRedo, localized("Повторить", "Redo"), symbol: "arrow.uturn.forward", action: #selector(redoEdit))
        undo.toolTip = undo.label + " (⌘Z)"
        redo.toolTip = redo.label + " (⇧⌘Z)"
        undo.isEnabled = false
        redo.isEnabled = false

        controls = Controls(panel: panel, tools: tools, colors: colors, colorWell: colorWell, undo: undo, redo: redo)
        let toolbar = NSToolbar(identifier: "ShotSnap.Markup")
        toolbar.displayMode = .iconOnly
        toolbar.delegate = self
        panel.toolbar = toolbar
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    private static let canvasInset: CGFloat = 16

    // Warm only geometry and chrome. The actual shot belongs to the editing session.
    func prepareLayout(image: CGImage, from preview: NSWindow) {
        guard session == nil, let screen = preview.screen else { return }
        prepare()
        guard let panel = controls?.panel, !panel.isVisible else { return }
        sizePanel(panel, image: image, screen: screen)
        panel.prepareLayout(from: preview)
    }

    private func sizePanel(_ panel: EditorKeyPanel, image: CGImage, screen: NSScreen) {
        let bounds = screen.visibleFrame
        // Measure the actual title bar, which varies with the system toolbar style.
        let inset = Self.canvasInset
        let chrome = panel.frame.height - panel.contentLayoutRect.height
        let maxWidth = min(bounds.width, max(toolbarWidth, floor(bounds.width * 0.80)))
        let maxHeight = floor(bounds.height * 0.80) - chrome
        let imageWidth = CGFloat(image.width)
        let imageHeight = CGFloat(image.height)
        let preferredScale = max(1 / screen.backingScaleFactor, 200 / max(imageWidth, imageHeight))
        let scale = min(preferredScale, (maxWidth - 2 * inset) / imageWidth, (maxHeight - 2 * inset) / imageHeight)
        let contentSize = CGSize(
            width: min(maxWidth, max(toolbarWidth, ceil(imageWidth * scale) + 2 * inset)),
            height: min(maxHeight, max(180, ceil(imageHeight * scale) + 2 * inset))
        )
        if panel.contentView?.bounds.size != contentSize {
            panel.setContentSize(contentSize)
        }
    }

    func open(image: CGImage, anchor: EditorAnchor? = nil, onDone: @escaping (CGImage) -> Void, onCancel: @escaping () -> Void) {
        controls?.panel.stopTransition()
        let previousCancel = session?.onCancel
        tearDown()
        let pointer = NSEvent.mouseLocation
        guard let screen = anchor?.screen ?? NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else {
            previousCancel?()
            onCancel()
            return
        }

        let bounds = screen.visibleFrame
        prepare()
        guard let controls else { onCancel(); return }
        let panel = controls.panel
        let canvas = QuickEditorCanvas(image: image)
        canvas.onHistoryChanged = { [weak panel, weak undo = controls.undo, weak redo = controls.redo] canUndo, canRedo in
            undo?.isEnabled = canUndo
            redo?.isEnabled = canRedo
            panel?.controlsChanged()
        }
        // Never retain the pre-redaction thumbnail for the return transition.
        var returnAnchor = anchor
        returnAnchor?.openingThumbnail = nil
        session = Session(anchor: returnAnchor, canvas: canvas, onDone: onDone, onCancel: onCancel)

        sizePanel(panel, image: image, screen: screen)
        guard let root = panel.contentView else { cancelEditing(); return }
        let inset = Self.canvasInset
        canvas.frame = root.bounds.insetBy(dx: inset, dy: inset)
        canvas.autoresizingMask = [.width, .height]
        root.addSubview(canvas)
        if anchor == nil {
            let corner = NSRect(x: bounds.maxX - EditorAnchor.margin, y: bounds.minY + EditorAnchor.margin,
                                width: 0, height: 0)
            panel.setFrame(EditorAnchor.frame(size: panel.frame.size, from: corner, within: bounds), display: false)
        }
        panel.expandEditor(from: anchor, image: image, imageRect: canvas.frame)
        previousCancel?()
    }

    private func group(_ id: NSToolbarItem.Identifier, title: String, labels: [String],
                       images: [NSImage], action: Selector) -> NSToolbarItemGroup {
        let group = NSToolbarItemGroup(itemIdentifier: id, images: images, selectionMode: .selectOne,
                                       labels: labels, target: self, action: action)
        group.label = title
        group.controlRepresentation = .expanded
        group.selectedIndex = 0
        for (item, label) in zip(group.subitems, labels) { item.toolTip = label }
        return group
    }

    private func item(_ id: NSToolbarItem.Identifier, _ label: String, symbol: String,
                      action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.toolTip = label
        item.target = self
        item.action = action
        item.autovalidates = false
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        return item
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.markupTools, .markupColors, .flexibleSpace,
         .markupUndo, .markupRedo, .space, .markupCancel, .markupDone]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .markupTools: return controls?.tools
        case .markupColors:
            guard let controls else { return nil }
            let palette = NSToolbarItem(itemIdentifier: id)
            let stack = NSStackView(views: [controls.colors, controls.colorWell])
            stack.spacing = 4
            stack.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
            stack.alignment = .centerY
            palette.label = localized("Цвет", "Color")
            palette.view = stack
            palette.autovalidates = false
            return palette
        case .markupUndo: return controls?.undo
        case .markupRedo: return controls?.redo
        case .markupCancel: return .editorAction(id, done: false, target: self, action: #selector(cancelEditing))
        case .markupDone: return .editorAction(id, done: true, target: self, action: #selector(finishEditing))
        default: return nil
        }
    }

    @objc private func chooseTool(_ group: NSToolbarItemGroup) {
        guard let s = session, AnnotationTool.allCases.indices.contains(group.selectedIndex) else { return }
        s.canvas.cancelDrag()
        s.canvas.tool = AnnotationTool.allCases[group.selectedIndex]
        controls?.panel.controlsChanged()
    }

    @objc private func chooseColor(_ control: NSSegmentedControl) {
        guard let s = session, let controls, AnnotationColor.presets.indices.contains(control.selectedSegment) else { return }
        let color = AnnotationColor.presets[control.selectedSegment]
        controls.colorWell.disconnect()
        controls.colorWell.color = color.nsColor
        controls.colorWell.custom = false
        applyColor(color, in: s)
    }

    @objc private func chooseCustomColor(_ well: NSColorWell) {
        guard let s = session, let controls, controls.colorWell === well, let rgb = well.color.usingColorSpace(.sRGB) else { return }
        let match = AnnotationColor.presets.firstIndex {
            abs($0.r - rgb.redComponent) < 0.002 && abs($0.g - rgb.greenComponent) < 0.002 && abs($0.b - rgb.blueComponent) < 0.002
        }
        controls.colors.selectedSegment = match ?? -1
        controls.colorWell.custom = match == nil
        applyColor(AnnotationColor(name: "Custom", r: rgb.redComponent, g: rgb.greenComponent, b: rgb.blueComponent), in: s)
    }

    private func applyColor(_ color: AnnotationColor, in s: Session) {
        s.canvas.color = color
        controls?.panel.controlsChanged()
        if !s.canvas.tool.usesColor, let controls {
            controls.tools.selectedIndex = AnnotationTool.arrow.rawValue
            chooseTool(controls.tools)
        }
    }

    @objc private func undoEdit() { session?.canvas.undo() }
    @objc private func redoEdit() { session?.canvas.redo() }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel, session != nil, panel === controls?.panel else { return }
        let callback = session?.onCancel
        tearDown()
        callback?()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel, session != nil, panel === controls?.panel else { return }
        session?.canvas.cancelDrag()
    }

    @objc private func cancelEditing() {
        let callback = session?.onCancel
        tearDown(animate: true)
        callback?()
    }

    @objc private func finishEditing() {
        guard let callback = session?.onDone, let result = session?.canvas.renderedImage() else { return }
        tearDown(animate: true, result: result)
        callback(result)
    }

    private func tearDown(animate: Bool = false, result: CGImage? = nil) {
        guard let closing = session, let controls else { return }
        session = nil
        controls.colorWell.disconnect()
        controls.panel.collapseEditor(to: animate ? closing.anchor : nil, image: result ?? closing.canvas.image,
                                      imageRect: closing.canvas.frame) { [weak self] in
            closing.canvas.discard()
            guard self?.session == nil else { return }
            controls.panel.orderOut(nil)
            closing.canvas.removeFromSuperview()
            controls.tools.selectedIndex = 0
            controls.colors.selectedSegment = 0
            controls.colorWell.custom = false
            controls.colorWell.color = AnnotationColor.red.nsColor
            controls.undo.isEnabled = false
            controls.redo.isEnabled = false
            controls.panel.ignoresMouseEvents = false
        }
    }
}

private final class EditorKeyPanel: EditorPanel {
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
        if !handleCenterShortcut(event) && !handleShortcut(event) { super.sendEvent(event) }
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, isKeyWindow else { return false }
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

    fileprivate private(set) var image: CGImage?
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
