import AppKit
import QuartzCore

/// Capture the preview position before dismissing it. The pointer can move to
/// another display while the editor prepares its image.
struct EditorAnchor {
    static let margin: CGFloat = 18
    let compact: NSRect
    let screen: NSScreen

    @MainActor init?(_ window: NSWindow) {
        guard let screen = window.screen else { return nil }
        self.screen = screen
        compact = window.frame
    }

    static func frame(size: NSSize, from compact: NSRect, within bounds: NSRect) -> NSRect {
        let width = min(size.width, bounds.width)
        let height = min(size.height, bounds.height)
        return NSRect(x: max(bounds.minX, min(compact.maxX, bounds.maxX) - width),
                      y: max(bounds.minY, min(compact.minY, bounds.maxY - height)),
                      width: width, height: height)
    }
}

@MainActor
extension NSPanel {
    func expandEditor(from anchor: EditorAnchor?) {
        guard let anchor else { makeKeyAndOrderFront(nil); return }
        let expanded = EditorAnchor.frame(size: frame.size, from: anchor.compact, within: anchor.screen.visibleFrame)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            setFrame(expanded, display: false)
            makeKeyAndOrderFront(nil)
            return
        }
        setFrame(anchor.compact, display: false)
        makeKeyAndOrderFront(nil)
        display()
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.ignoresMouseEvents else { return }
            self.animateEditor(to: expanded, closing: false)
        }
    }

    func collapseEditor(to anchor: EditorAnchor?, completion: @escaping @MainActor () -> Void) {
        guard let anchor, isVisible, screen == anchor.screen,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            completion()
            return
        }
        ignoresMouseEvents = true
        animateEditor(to: anchor.compact, closing: true, completion: completion)
    }

    private func animateEditor(to rect: NSRect, closing: Bool, completion: @escaping @MainActor () -> Void = {}) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = closing ? 0.17 : 0.22
            context.timingFunction = CAMediaTimingFunction(name: closing ? .easeIn : .easeOut)
            animator().setFrame(rect, display: true)
        } completionHandler: {
            MainActor.assumeIsolated { completion() }
        }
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
