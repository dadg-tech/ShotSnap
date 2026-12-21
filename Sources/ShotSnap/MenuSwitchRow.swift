import AppKit

/// The switch handles its own clicks. Clicks elsewhere on the row are
/// forwarded exactly once, without ending the menu's tracking session.
@MainActor
final class MenuSwitchRow: NSView {
    private let control = NSSwitch()
    private let label: NSTextField
    private let binding: CaptureAction
    private let model: SettingsModel

    init(_ action: CaptureAction, model: SettingsModel) {
        binding = action
        self.model = model
        label = NSTextField(labelWithString: action.rawValue)
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        autoresizingMask = [.width]
        label.font = .menuFont(ofSize: 0)
        label.sizeToFit()
        label.frame.origin = NSPoint(x: 37, y: floor((bounds.height - label.frame.height) / 2))
        label.setAccessibilityElement(false)
        addSubview(label)
        control.controlSize = .small
        control.sizeToFit()
        control.frame.origin = NSPoint(x: bounds.width - control.frame.width - 15,
                                       y: floor((bounds.height - control.frame.height) / 2))
        control.autoresizingMask = [.minXMargin]
        control.state = model.config[keyPath: action.setting] ? .on : .off
        control.target = self
        control.action = #selector(changed)
        control.setAccessibilityLabel(action.rawValue)
        addSubview(control)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func changed() {
        model.binding(binding.setting).wrappedValue = control.state == .on
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === label ? self : hit
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { toggle() }
    }

    func toggle() {
        control.state = control.state == .on ? .off : .on
        changed()
    }

    func highlight(_ active: Bool) {
        label.textColor = active ? .selectedMenuItemTextColor : .labelColor
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.backgroundColor = active ? NSColor.selectedContentBackgroundColor.cgColor : nil
    }
}
