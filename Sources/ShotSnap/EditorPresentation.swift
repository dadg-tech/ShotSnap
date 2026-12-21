import AppKit
import QuartzCore

/// Capture the preview position before dismissing it. The pointer can move to
/// another display while the editor prepares its image.
struct EditorAnchor {
    static let margin: CGFloat = 18
    let compact: NSRect
    let screen: NSScreen
    let thumbnail: NSRect

    @MainActor init?(_ window: NSWindow, thumbnail: NSRect? = nil) {
        guard let screen = window.screen else { return nil }
        self.screen = screen
        compact = window.frame
        self.thumbnail = thumbnail.map { window.convertToScreen($0) } ?? window.frame
    }

    static func frame(size: NSSize, from compact: NSRect, within bounds: NSRect) -> NSRect {
        let width = min(size.width, bounds.width)
        let height = min(size.height, bounds.height)
        return NSRect(x: max(bounds.minX, min(compact.maxX, bounds.maxX) - width),
                      y: max(bounds.minY, min(compact.minY, bounds.maxY - height)),
                      width: width, height: height)
    }
}

/// The real toolbar and content stay at their final size throughout the transition.
/// Only two layers move, with a separate fade for the image so it never snaps off.
class EditorPanel: NSPanel {
    private let overlay = EditorOverlay()
    private var transitionID = 0
    private var onCollapse: (() -> Void)?
    var isCollapsing: Bool { onCollapse != nil }

    func expandEditor(from anchor: EditorAnchor?, image: CGImage?, imageRect: NSRect) {
        stopTransition()
        animationBehavior = .none
        if let anchor {
            let expanded = EditorAnchor.frame(size: frame.size, from: anchor.compact, within: anchor.screen.visibleFrame)
            if expanded != frame { setFrame(expanded, display: false) }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                animate(anchor, image: image, imageRect: imageRect, closing: false)
                return
            }
        }
        makeKeyAndOrderFront(nil)
    }

    func collapseEditor(to anchor: EditorAnchor?, image: CGImage?, imageRect: NSRect,
                        completion: @escaping @MainActor () -> Void) {
        stopTransition()
        guard let anchor, isVisible, screen == anchor.screen,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            completion()
            return
        }
        ignoresMouseEvents = true
        onCollapse = completion
        animate(anchor, image: image, imageRect: imageRect, closing: true)
    }

    func stopTransition() {
        transitionID += 1
        overlay.clear()
        let completion = onCollapse
        onCollapse = nil
        if completion != nil { orderOut(nil) }
        alphaValue = 1
        ignoresMouseEvents = false
        completion?()
    }

    private func animate(_ anchor: EditorAnchor, image: CGImage?, imageRect: NSRect, closing: Bool) {
        let duration = closing ? 0.17 : 0.19
        let id = transitionID
        overlay.play(anchor: anchor, expanded: frame, image: image, imageRect: convertToScreen(imageRect),
                     closing: closing, duration: duration)
        if closing {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.075
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = 0
            }
        } else {
            // Give the compositor a frame before AppKit displays the toolbar.
            // The transition can be interrupted by another capture in this gap.
            let delay = 1 / Double(max(60, anchor.screen.maximumFramesPerSecond))
            let deadline = CACurrentMediaTime() + duration
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.transitionID == id else { return }
                self.alphaValue = 0
                self.makeKeyAndOrderFront(nil)
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = max(0, deadline - CACurrentMediaTime())
                    context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    self.animator().alphaValue = 1
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.transitionID == id else { return }
            self.stopTransition()
        }
    }
}

private final class EditorOverlay: NSPanel {
    private let card = CALayer()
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
        let root = CALayer()
        contentView?.layer = root
        contentView?.wantsLayer = true
        card.cornerRadius = 16
        card.cornerCurve = .continuous
        picture.contentsGravity = .resizeAspect
        root.addSublayer(card)
        root.addSublayer(picture)
    }

    func play(anchor: EditorAnchor, expanded: NSRect, image: CGImage?, imageRect: NSRect,
              closing: Bool, duration: TimeInterval) {
        let area = expanded.union(anchor.compact)
        setFrame(area, display: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.backgroundColor = NSColor.windowBackgroundColor.cgColor
        picture.contents = image
        func move(_ layer: CALayer, from compact: NSRect, to full: NSRect) {
            let start = closing ? full : compact
            let end = closing ? compact : full
            layer.frame = end.offsetBy(dx: -area.minX, dy: -area.minY)
            layer.opacity = 0
            let position = CABasicAnimation(keyPath: "position")
            position.fromValue = CGPoint(x: start.midX - area.minX, y: start.midY - area.minY)
            position.toValue = layer.position
            let bounds = CABasicAnimation(keyPath: "bounds")
            bounds.fromValue = CGRect(origin: .zero, size: start.size)
            bounds.toValue = layer.bounds
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = closing ? [1, 0.58, 0] : [1, 1, 0]
            fade.keyTimes = closing ? [0, 0.45, 1] : [0, 0.57, 1]
            let group = CAAnimationGroup()
            group.animations = [position, bounds, fade]
            group.duration = duration
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(group, forKey: "editor")
        }
        move(card, from: anchor.compact, to: expanded)
        move(picture, from: anchor.thumbnail, to: imageRect)
        orderFrontRegardless()
        CATransaction.commit()
        CATransaction.flush()
    }

    func clear() {
        if isVisible { orderOut(nil) }
        card.removeAllAnimations()
        picture.removeAllAnimations()
        picture.contents = nil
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
