import AppKit
import QuartzCore

/// Capture the preview position before dismissing it. The pointer can move to
/// another display while the editor prepares its image.
struct EditorAnchor {
    static let margin: CGFloat = 18
    static let previewRadius: CGFloat = 16

    /// The moving surface and the live preview share their lower-right corner.
    /// Only the area outside the rounded preview needs to cover the desktop.
    static func returnMargin(in extent: CGRect, preview: CGSize) -> CGPath {
        let path = CGMutablePath()
        path.addRect(extent)
        let hole = CGRect(x: extent.maxX - preview.width, y: extent.minY,
                          width: preview.width, height: preview.height)
        path.addRoundedRect(in: hole, cornerWidth: previewRadius, cornerHeight: previewRadius)
        return path
    }

    let compact: NSRect
    let screen: NSScreen
    let thumbnail: NSRect
    let controls: CGImage?
    var markup: (style: StyleConfig, scale: CGFloat)?
    var openingThumbnail: CGImage?

    @MainActor init?(_ window: NSWindow, thumbnail: NSRect? = nil, controls: CGImage? = nil) {
        guard let screen = window.screen else { return nil }
        self.screen = screen
        self.controls = controls
        compact = window.frame
        self.thumbnail = thumbnail.map { window.convertToScreen($0) } ?? window.frame
    }

    /// Interpolate between two aspect-fitted rectangles. Animating the wells
    /// instead would abruptly change speed when the limiting axis switches.
    static func fittedImage(_ image: CGImage?, in well: CGRect) -> CGRect {
        guard let image, !well.isEmpty else { return well }
        let scale = min(well.width / CGFloat(image.width), well.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        return CGRect(x: well.midX - size.width / 2, y: well.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// Markup contains only the screenshot. Its destination is the inner
    /// rectangle of the styled thumbnail, including any crop made in Markup.
    struct MarkupLayout: Sendable {
        let canvas: CGRect
        let content: CGRect
        let radius: CGFloat
        let scale: CGFloat

        init(imageSize: CGSize, scale: CGFloat, style: StyleConfig, well: CGRect) {
            let size = ImageStyler.framing(imageWidth: imageSize.width, imageHeight: imageSize.height,
                                           scale: scale, config: style)
            let fit = min(well.width / size.width, well.height / size.height)
            let origin = style.alignment.origin(freeWidth: size.width - imageSize.width,
                                                freeHeight: size.height - imageSize.height)
            canvas = CGRect(x: well.midX - size.width * fit / 2, y: well.midY - size.height * fit / 2,
                            width: size.width * fit, height: size.height * fit)
            content = CGRect(x: canvas.minX + origin.x * fit, y: canvas.minY + origin.y * fit,
                             width: imageSize.width * fit, height: imageSize.height * fit)
            self.scale = scale * fit
            radius = min(style.cornerRadius * self.scale, min(content.width, content.height) * 0.25)
        }
    }

    static func frame(size: NSSize, from compact: NSRect, within bounds: NSRect) -> NSRect {
        let width = min(size.width, bounds.width)
        let height = min(size.height, bounds.height)
        return NSRect(x: max(bounds.minX, min(compact.maxX, bounds.maxX) - width),
                      y: max(bounds.minY, min(compact.minY, bounds.maxY - height)),
                      width: width, height: height)
    }
}

/// One point per pixel: the chrome is shown at its native size during motion
/// only. The moving image is never baked into either set of controls.
@MainActor
extension NSView {
    func transitionControls(excluding imageRect: CGRect, backing: NSColor? = nil) -> CGImage? {
        guard let layer, !bounds.isEmpty, !imageRect.isEmpty,
              let context = CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let hole = imageRect.integral.intersection(bounds)
        guard !hole.isNull else { return nil }
        // The moving image may be narrower than its well. Preserve the well
        // without including any part of the old screenshot in the snapshot.
        if let backing {
            context.setFillColor(backing.cgColor)
            context.fill(hole)
        }
        context.addRect(bounds)
        context.addRect(hole)
        context.clip(using: .evenOdd)
        if self is NSVisualEffectView {
            // Rendering the whole effect view flattens its backdrop to opaque
            // grey. Keep only its controls and let AppKit composite the glass.
            for view in subviews where !view.isHidden && view.alphaValue > 0 {
                guard let child = view.layer else { continue }
                context.saveGState()
                context.translateBy(x: view.frame.minX, y: view.frame.minY)
                if view.isFlipped {
                    context.translateBy(x: 0, y: view.bounds.height)
                    context.scaleBy(x: 1, y: -1)
                }
                child.render(in: context)
                context.restoreGState()
            }
        } else {
            layer.render(in: context)
            drawTransitionToolbar(in: context)
        }
        return context.makeImage()
    }

    /// Restore toolbar contrast in the cached transition image. The window
    /// server normally composites the glass after CALayer rendering.
    private func drawTransitionToolbar(in context: CGContext) {
        guard #available(macOS 26, *), let window, let toolbar = window.toolbar,
              self === window.contentView?.superview, toolbar.isVisible else { return }
        let top = window.contentLayoutRect.maxY
        let band = CGRect(x: 0, y: top, width: bounds.width, height: bounds.height - top)
        guard !band.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: band)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let ink = dark ? NSColor.white : NSColor.black
        let wash = ink.withAlphaComponent(dark ? 0.035 : 0.015)
        wash.setFill()
        band.fill()

        func group(_ rect: CGRect) {
            guard !rect.isNull else { return }
            let radius = rect.height / 2
            let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            ink.withAlphaComponent(dark ? 0.14 : 0.065).setFill()
            path.fill()
            ink.withAlphaComponent(0.16).setStroke()
            path.lineWidth = 0.5
            path.stroke()
        }

        var history = CGRect.null
        var actionsHeight: CGFloat = 0
        var segments = [NSView]()
        let palette = toolbar.items.first { $0.itemIdentifier == .markupColors }?.view
        func visit(_ view: NSView) {
            guard !view.isHidden else { return }
            let rect = view.convert(view.bounds, to: self)
            guard rect.intersects(band) else { return }
            if view === palette || view is NSSegmentedControl {
                segments.append(view)
                return
            }
            if let button = view as? NSButton, let action = button.action,
               let item = toolbar.items.first(where: { $0.action == action }) {
                switch item.itemIdentifier {
                case .markupUndo, .markupRedo:
                    history = history.union(rect)
                    guard let symbol = item.image?.withSymbolConfiguration(
                        NSImage.SymbolConfiguration(paletteColors: [ink])) else { return }
                    NSColor.windowBackgroundColor.setFill()
                    rect.fill()
                    wash.setFill()
                    rect.fill()
                    let size = symbol.size
                    let icon = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                      width: size.width, height: size.height)
                    symbol.draw(in: icon, from: .zero, operation: .sourceOver, fraction: item.isEnabled ? 1 : 0.35)
                case .markupCancel, .markupDone:
                    actionsHeight = rect.height
                    let primary = item.itemIdentifier == .markupDone
                    let radius = rect.height / 2
                    let shape = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                    NSColor.windowBackgroundColor.setFill()
                    shape.fill()
                    if primary {
                        NSColor.controlAccentColor.withAlphaComponent(item.isEnabled ? 1 : 0.55).setFill()
                        shape.fill()
                    } else {
                        group(rect)
                    }
                    let title = NSAttributedString(string: item.title, attributes: [
                        .font: button.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize),
                        .foregroundColor: (primary ? NSColor.white : ink).withAlphaComponent(item.isEnabled ? 1 : 0.35)
                    ])
                    let size = title.size()
                    title.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
                default: break
                }
                return
            }
            view.subviews.forEach { visit($0) }
        }
        for child in subviews where child !== window.contentView { visit(child) }
        group(history)
        // Only the segment selections need AppKit's offscreen drawing.
        // Redrawing the entire title bar here costs an extra frame.
        for view in segments {
            let rect = view.convert(view.bounds, to: self)
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let image = rep.cgImage else { continue }
            NSColor.windowBackgroundColor.setFill()
            rect.fill()
            wash.setFill()
            rect.fill()
            context.draw(image, in: rect)
            group(rect.insetBy(dx: 0, dy: min(0, (rect.height - actionsHeight) / 2)))
        }
    }
}

class EditorPanel: NSPanel {
    private let overlay = EditorOverlay()
    private var transitionID = 0
    private var controls: CGImage?
    private var refresh: Task<Void, Never>?
    private var windowSize: CGSize = .zero
    private var preparedAppearance: NSAppearance.Name?
    private weak var returningPreview: NSPanel?
    private weak var returningThumbnail: NSView?
    private var onCollapse: (() -> Void)?
    var isCollapsing: Bool { onCollapse != nil }

    /// Keep the real material, buttons and selection ring underneath the
    /// shrinking surface. Only the shared image belongs to the overlay.
    func orderReturningPreview(_ preview: NSPanel, thumbnail: NSView) {
        guard isCollapsing else { return }
        returningPreview = preview
        returningThumbnail = thumbnail
        thumbnail.isHidden = true
        preview.ignoresMouseEvents = true
        overlay.revealPreview(preview)
    }

    /// Reuse the image-free controls for the return trip. Refresh after
    /// editing pauses, never during a slider drag or on the Done click.
    func controlsChanged() {
        refresh?.cancel()
        guard controls != nil, !isCollapsing else { return }
        refresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, isVisible, !isCollapsing else { return }
            captureControls()
        }
    }

    var transitionImageRect: CGRect { contentLayoutRect }
    var transitionBacking: NSColor? { nil }

    private func captureControls() {
        windowSize = frame.size
        effectiveAppearance.performAsCurrentDrawingAppearance {
            controls = contentView?.superview?.transitionControls(excluding: transitionImageRect, backing: transitionBacking)
        }
    }

    func discardControls() {
        refresh?.cancel()
        refresh = nil
        controls = nil
        preparedAppearance = nil
    }

    var isExpanding: Bool { overlay.isVisible && !isCollapsing }

    func prepareLayout(from preview: NSWindow) {
        guard !isVisible, let screen = preview.screen else { return }
        let target = EditorAnchor.frame(size: frame.size, from: preview.frame, within: screen.visibleFrame)
        if frame != target { setFrame(target, display: false) }
        layoutIfNeeded()
        displayIfNeeded()
        // Only Markup and Trim have a fixed toolbar and an empty image well here.
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        captureControls()
        preparedAppearance = effectiveAppearance.name
    }

    func expandEditor(from anchor: EditorAnchor?, image: CGImage?, imageRect: NSRect) {
        stopTransition()
        animationBehavior = .none
        if let anchor {
            let expanded = EditorAnchor.frame(size: frame.size, from: anchor.compact, within: anchor.screen.visibleFrame)
            if expanded != frame { setFrame(expanded, display: false) }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                if preparedAppearance != effectiveAppearance.name || windowSize != frame.size {
                    discardControls()
                }
                preparedAppearance = nil
                animate(anchor, image: image, imageRect: imageRect, closing: false)
                return
            }
        }
        discardControls()
        makeKeyAndOrderFront(nil)
    }

    func collapseEditor(to anchor: EditorAnchor?, image: CGImage?, imageRect: NSRect,
                        completion: @escaping @MainActor () -> Void) {
        stopTransition()
        defer { discardControls() }
        guard let anchor, isVisible, screen == anchor.screen,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            completion()
            return
        }
        onCollapse = completion
        animate(anchor, image: image, imageRect: imageRect, closing: true)
    }

    func stopTransition() {
        transitionID += 1
        let completion = onCollapse
        onCollapse = nil
        if completion != nil { orderOut(nil) }
        alphaValue = 1
        ignoresMouseEvents = false
        returningThumbnail?.isHidden = false
        returningThumbnail = nil
        returningPreview?.ignoresMouseEvents = false
        returningPreview?.alphaValue = 1
        returningPreview = nil
        overlay.clear()
        completion?()
    }

    private func animate(_ anchor: EditorAnchor, image: CGImage?, imageRect: NSRect, closing: Bool) {
        let duration = closing ? 0.25 : 0.23
        let id = transitionID
        ignoresMouseEvents = true
        if frame.size == windowSize { overlay.setControls(controls) }
        // Async completions and menu actions can have a different drawing
        // appearance than the window whose colors we are about to freeze.
        overlay.appearance = effectiveAppearance
        effectiveAppearance.performAsCurrentDrawingAppearance {
            overlay.play(anchor: anchor, expanded: frame, image: image, imageRect: convertToScreen(imageRect),
                         closing: closing, duration: duration) { [weak self] in
                guard let self, self.transitionID == id else { return }
                if closing {
                    self.stopTransition()
                } else {
                    // Reveal the live controls only once both images have the
                    // same geometry, including when the first commit was slow.
                    self.order(.below, relativeTo: self.overlay.windowNumber)
                    self.alphaValue = 1
                    self.overlay.dissolve(duration: duration * 0.26) { [weak self] in
                        guard let self, self.transitionID == id else { return }
                        self.stopTransition()
                    }
                }
            }
        }
        alphaValue = 0
        if !closing {
            // The first frame uses the prewarmed preview. Prepare the destination
            // before it is revealed, without blocking the initial motion.
            let delay = 2 / Double(max(60, anchor.screen.maximumFramesPerSecond))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.transitionID == id else { return }
                self.makeKeyAndOrderFront(nil)
                guard self.controls == nil else { return }
                self.captureControls()
                self.overlay.setControls(self.controls)
            }
        }
    }
}

/// Only the window outline and the shared image change size. Fixed-scale
/// controls are revealed by the moving edges of the window in both directions.
private final class EditorOverlay: NSPanel {
    private let glass = NSVisualEffectView()
    private var revealTask: Task<Void, Never>?
    private weak var pendingPreview: NSPanel?
    private let card = CALayer()
    private let clip = CALayer()
    private let rim = CAShapeLayer()
    private let header = CALayer()
    private let footer = CALayer()
    private let editor = CALayer()
    private let backdrop = CALayer()
    private var backdropTask: Task<Void, Never>?
    private let picture = CALayer()

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        glass.configurePreviewMaterial()
        contentView?.addSubview(glass)
        let surface = NSView(frame: .zero)
        surface.autoresizingMask = [.width, .height]
        let root = CALayer()
        surface.layer = root
        surface.wantsLayer = true
        contentView?.addSubview(surface)
        card.shadowOpacity = 0.32
        card.shadowRadius = 12
        card.shadowOffset = CGSize(width: 0, height: -4)
        for layer in [card, clip] {
            layer.cornerRadius = EditorAnchor.previewRadius
            layer.cornerCurve = .continuous
        }
        clip.masksToBounds = true
        picture.contentsGravity = .resizeAspect
        root.addSublayer(card)
        card.addSublayer(clip)
        for layer in [rim, editor, header, footer, backdrop, picture] { clip.addSublayer(layer) }
    }

    func revealPreview(_ preview: NSPanel) {
        glass.isHidden = true
        preview.alphaValue = revealTask == nil ? 1 : 0
        preview.order(.below, relativeTo: windowNumber)
        if revealTask != nil { pendingPreview = preview }
    }

    /// A moved editor leaves the destination exposed. Keep both the fallback
    /// glass and the real panel hidden until the moving card covers that corner.
    private func deferReveal(until target: CGRect, duration: TimeInterval) {
        revealTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration * 0.44))
            guard let self, !Task.isCancelled else { return }
            while let frame = card.presentation()?.frame,
                  abs(frame.maxX - target.maxX) > 0.01 || abs(frame.minY - target.minY) > 0.01 {
                try? await Task.sleep(for: .milliseconds(4))
                if Task.isCancelled { return }
            }
            revealTask = nil
            if let preview = pendingPreview {
                preview.alphaValue = 1
                pendingPreview = nil
            } else {
                // Markup can still be exporting the styled image.
                glass.isHidden = false
            }
        }
    }

    func setControls(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        editor.contents = image
        CATransaction.commit()
    }

    func dissolve(duration: TimeInterval, completion: @escaping @MainActor @Sendable () -> Void) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { Task { @MainActor in completion() } }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = duration
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        card.add(fade, forKey: "handoff")
        CATransaction.commit()
    }

    func play(anchor: EditorAnchor, expanded: NSRect, image: CGImage?, imageRect: NSRect,
              closing: Bool, duration: TimeInterval,
              completion: @escaping @MainActor @Sendable () -> Void) {
        let compact = anchor.compact
        let area = expanded.union(compact).insetBy(dx: -24, dy: -24)
        setFrame(area, display: false)
        // The fixed-size material is a fallback for a late returning preview.
        // During expansion its stationary edges would show through the card.
        glass.frame = compact.offsetBy(dx: -area.minX, dy: -area.minY)
        let returningFromMove = closing && !expanded.contains(compact)
        glass.isHidden = !closing || returningFromMove
        if returningFromMove {
            deferReveal(until: glass.frame, duration: duration)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Fade directly from the editor into the live popover. A fixed
        // intermediate tint flashes against dark wallpaper and active glass.
        let solid = NSColor.windowBackgroundColor.cgColor
        let clear = solid.copy(alpha: 0) ?? NSColor.clear.cgColor
        card.backgroundColor = closing ? clear : solid
        let fill = CAKeyframeAnimation(keyPath: "backgroundColor")
        let reveal: NSNumber = returningFromMove ? 0.50 : 0.34
        let fadeEnd: NSNumber = 0.86
        fill.values = closing ? [solid, solid, clear, clear] : [solid, solid]
        fill.keyTimes = closing ? [0, reveal, fadeEnd, 1] : [0, 1]
        fill.duration = duration
        CATransaction.setCompletionBlock { Task { @MainActor in completion() } }
        card.add(fill, forKey: "material")
        // Once the live window provides its own shadow, the overlay must
        // not cast another one around the image and transparent controls.
        if closing {
            let shadow = CAKeyframeAnimation(keyPath: "shadowOpacity")
            shadow.values = [card.shadowOpacity, card.shadowOpacity, 0, 0]
            shadow.keyTimes = [0, reveal, fadeEnd, 1]
            shadow.duration = duration
            shadow.fillMode = .forwards
            shadow.isRemovedOnCompletion = false
            card.add(shadow, forKey: "shadow")
        }
        picture.contents = image

        func move(_ layer: CALayer, _ small: CGRect, _ large: CGRect, fade: (Float, Float)? = nil) {
            let start = closing ? large : small
            let end = closing ? small : large
            layer.frame = end
            let position = CABasicAnimation(keyPath: "position")
            position.fromValue = CGPoint(x: start.midX, y: start.midY)
            position.toValue = layer.position
            let bounds = CABasicAnimation(keyPath: "bounds")
            bounds.fromValue = CGRect(origin: .zero, size: start.size)
            bounds.toValue = layer.bounds
            let group = CAAnimationGroup()
            group.animations = [position, bounds]
            if layer === card, returningFromMove {
                // Finish translation before fading out the solid surface.
                // Resizing and the picture keep the usual full-duration curve.
                let offset = CGPoint(x: start.maxX - end.maxX, y: start.minY - end.minY)
                position.fromValue = CGPoint(x: start.midX - offset.x, y: start.midY - offset.y)
                let travel = CABasicAnimation(keyPath: "transform")
                travel.fromValue = CATransform3DMakeTranslation(offset.x, offset.y, 0)
                travel.toValue = CATransform3DIdentity
                travel.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.3, 0.65, 1)
                travel.duration = duration * 0.70
                group.animations?.append(travel)
            }
            if let fade {
                let opacity = CAKeyframeAnimation(keyPath: "opacity")
                let isEditor = layer === editor
                let visibleAtEnd = isEditor != closing
                layer.opacity = visibleAtEnd ? 1 : 0
                opacity.values = visibleAtEnd ? [0, 0, 1, 1] : [1, 1, 0, 0]
                let times = closing ? [0, 1 - fade.1, 1 - fade.0, 1] : [0, fade.0, fade.1, 1]
                opacity.keyTimes = times.map { NSNumber(value: $0) }
                group.animations?.append(opacity)
            }
            group.duration = duration
            group.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.16, 0.25, 1)
            layer.add(group, forKey: "editor")
        }

        let small = CGRect(origin: .zero, size: compact.size)
        let large = CGRect(origin: .zero, size: expanded.size)
        move(card, compact.offsetBy(dx: -area.minX, dy: -area.minY),
             expanded.offsetBy(dx: -area.minX, dy: -area.minY))
        move(clip, small, large)
        // Keep the cutout pinned to the bottom right as the clip shrinks.
        rim.isHidden = !closing
        if closing {
            let extent = large.union(small)
            rim.path = EditorAnchor.returnMargin(in: extent, preview: small.size)
            rim.fillRule = .evenOdd
            rim.fillColor = solid
            move(rim, extent.offsetBy(dx: small.width - extent.width, dy: 0),
                 extent.offsetBy(dx: large.width - extent.width, dy: 0))
            let edge = CAKeyframeAnimation(keyPath: "opacity")
            edge.values = [0, 0, 1, 0]
            edge.keyTimes = [0, 0.22, reveal, 1]
            edge.duration = duration
            rim.opacity = 0
            rim.add(edge, forKey: "margin")
        }
        let well = anchor.thumbnail.offsetBy(dx: -compact.minX, dy: -compact.minY)
        let destination = imageRect.offsetBy(dx: -expanded.minX, dy: -expanded.minY)
        if !closing, let controls = anchor.controls {
            // Keep the title against the top edge and the actions against the
            // bottom. Neither strip includes any pixels from the screenshot.
            let top = CGRect(x: 0, y: 0, width: small.width, height: small.height - well.maxY)
            let bottom = CGRect(x: 0, y: small.height - well.minY, width: small.width, height: well.minY)
            header.contents = controls.cropping(to: top)
            footer.contents = controls.cropping(to: bottom)
            let dx = (large.width - small.width) / 2
            move(header, top.offsetBy(dx: 0, dy: well.maxY),
                 top.offsetBy(dx: dx, dy: large.height - top.height), fade: (0.05, 0.45))
            let actions = CGRect(origin: .zero, size: bottom.size)
            move(footer, actions, actions.offsetBy(dx: dx, dy: 0), fade: (0.01, 0.17))
        }
        // Reveal the inspector on the right as space becomes available.
        move(editor, large.offsetBy(dx: 0, dy: small.height - large.height), large, fade: (0.21, 0.90))
        let source = EditorAnchor.fittedImage(image, in: destination)
        picture.cornerRadius = 0
        picture.masksToBounds = false
        if let markup = anchor.markup, let image, !well.isEmpty {
            let layout = EditorAnchor.MarkupLayout(imageSize: CGSize(width: image.width, height: image.height),
                                                  scale: max(1, markup.scale), style: markup.style, well: well)
            // The styled margin and corners shrink away on entry and grow
            // back on exit, even when the user has cropped the screenshot.
            move(backdrop, layout.canvas, source, fade: (0.07, 0.65))
            move(picture, layout.content, source)
            if layout.radius > 0 {
                picture.masksToBounds = true
                picture.cornerRadius = closing ? layout.radius : 0
                let rounding = CABasicAnimation(keyPath: "cornerRadius")
                rounding.fromValue = closing ? 0 : layout.radius
                rounding.duration = duration * 0.7
                picture.add(rounding, forKey: "rounding")
            }
            if !closing, let thumbnail = anchor.openingThumbnail {
                // The growing screenshot covers the thumbnail's inner image.
                // Its styled margins are ready even on the very first frame.
                backdrop.contents = thumbnail
            } else {
                prepareBackdrop(layout, style: markup.style, density: anchor.screen.backingScaleFactor)
            }
        } else {
            move(picture, EditorAnchor.fittedImage(image, in: well), source)
        }
        orderFrontRegardless()
        CATransaction.commit()
    }

    private func prepareBackdrop(_ layout: EditorAnchor.MarkupLayout, style: StyleConfig, density: CGFloat) {
        // Never reuse the previous thumbnail here. It may contain pixels
        // that were just cropped or redacted. Render only the small backdrop.
        backdropTask = Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) {
                ImageStyler.previewBackdrop(canvas: layout.canvas, content: layout.content,
                                            radius: layout.radius, scale: layout.scale, density: density, config: style)
            }.value
            guard !Task.isCancelled, let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            backdrop.contents = image
            CATransaction.commit()
        }
    }

    func clear() {
        revealTask?.cancel()
        revealTask = nil
        pendingPreview = nil
        backdropTask?.cancel()
        backdropTask = nil
        guard isVisible else { return }
        orderOut(nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [card, clip, rim, header, footer, editor, backdrop, picture] {
            layer.removeAllAnimations()
            layer.contents = nil
        }
        CATransaction.commit()
    }
}

extension NSToolbarItem {
    @MainActor static func editorAction(_ id: Identifier, done: Bool, target: AnyObject, action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.title = done ? localized("Готово", "Done") : localized("Отмена", "Cancel")
        item.label = item.title
        item.toolTip = done ? localized("Применить правки (Return)", "Apply edits (Return)")
                            : localized("Отменить правки (Esc)", "Discard edits (Esc)")
        item.target = target
        item.action = action
        item.autovalidates = false
        item.visibilityPriority = .high
        if #available(macOS 26, *), done { item.style = .prominent }
        return item
    }
}
