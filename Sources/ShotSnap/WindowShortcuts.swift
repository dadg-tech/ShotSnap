import AppKit
import Carbon.HIToolbox

extension NSWindow {
    /// Fn-Control-C also works for nonactivating panels without a system Window menu.
    func handleCenterShortcut(_ event: NSEvent) -> Bool {
        guard isKeyWindow, event.type == .keyDown, event.keyCode == kVK_ANSI_C,
              event.modifierFlags.intersection([.command, .option, .shift, .control, .function]) == [.control, .function],
              !styleMask.contains(.fullScreen), let visible = screen?.visibleFrame else { return false }
        setFrameOrigin(NSPoint(x: floor(visible.midX - frame.width / 2),
                               y: floor(visible.midY - frame.height / 2)))
        return true
    }
}
