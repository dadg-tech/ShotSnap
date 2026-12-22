import AppKit
import Carbon.HIToolbox

// AppKit adds the window management commands lazily. A menu bar app
// may never show its Window menu, particularly with a nonactivating panel.
// Cancel before presentation so AppKit builds the commands without a menu click.
@MainActor
private final class WindowMenuPreparation: NSObject, NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        menu.cancelTrackingWithoutAnimation()
    }
}

extension NSMenu {
    @MainActor func prepareWindowCommands() {
        guard #available(macOS 15, *), delegate == nil else { return }
        let preparation = WindowMenuPreparation()
        withExtendedLifetime(preparation) {
            delegate = preparation
            defer { delegate = nil }
            popUp(positioning: nil, at: .zero, in: nil)
        }
    }
}

extension NSWindow {
    /// Fn-Control-C also works for nonactivating panels without a system Window menu.
    func handleCenterShortcut(_ event: NSEvent) -> Bool {
        guard isKeyWindow, event.type == .keyDown, event.keyCode == kVK_ANSI_C,
              event.modifierFlags.intersection([.command, .option, .shift, .control, .function]) == [.control, .function],
              !styleMask.contains(.fullScreen) else { return false }
        // A panel may receive key-down events directly, bypassing the main menu.
        if #available(macOS 15, *) {
            guard let menu = NSApp.windowsMenu else { return false }
            // Match the system command independently of the keyboard layout (C / С).
            menu.update()
            guard let index = menu.items.firstIndex(where: {
                $0.isEnabled && $0.keyEquivalent == "c" && $0.keyEquivalentModifierMask == [.function, .control]
            }) else { return false }
            if !event.isARepeat { menu.performActionForItem(at: index) }
            return true
        }

        // macOS 14 has no system Center command.
        guard let visible = screen?.visibleFrame else { return false }
        var destination = frame
        destination.origin = NSPoint(x: floor(visible.midX - frame.width / 2),
                                     y: floor(visible.midY - frame.height / 2))
        guard !event.isARepeat, destination != frame else { return true }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            setFrameOrigin(destination.origin)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = animationResizeTime(destination)
                animator().setFrame(destination, display: true)
            }
        }
        return true
    }
}
