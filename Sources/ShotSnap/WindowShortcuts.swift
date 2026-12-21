import AppKit
import Carbon.HIToolbox
import QuartzCore

extension NSWindow {
    /// Fn-Control-C also works for nonactivating panels without a system Window menu.
    func handleCenterShortcut(_ event: NSEvent) -> Bool {
        guard isKeyWindow, event.type == .keyDown, event.keyCode == kVK_ANSI_C,
              event.modifierFlags.intersection([.command, .option, .shift, .control, .function]) == [.control, .function],
              !styleMask.contains(.fullScreen), let visible = screen?.visibleFrame else { return false }
        var destination = frame
        destination.origin = NSPoint(x: floor(visible.midX - frame.width / 2),
                                     y: floor(visible.midY - frame.height / 2))
        guard !event.isARepeat, destination != frame else { return true }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            setFrameOrigin(destination.origin)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animator().setFrame(destination, display: true)
            }
        }
        return true
    }
}
