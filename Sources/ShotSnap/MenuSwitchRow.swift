import SwiftUI

/// The menu window never becomes key. Give its native switches the same
/// active appearance on the first draw and after a click, without activating
/// ShotSnap or taking focus away from the intended paste target.
private struct MenuSwitch: View {
    let action: CaptureAction
    @ObservedObject var model: SettingsModel

    var body: some View {
        let enabled = model.binding(action.setting)
        Toggle(action.title, isOn: enabled)
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.mini)
            .tint(Color(nsColor: .controlAccentColor))
            .environment(\.appearsActive, true)
            .fixedSize()
            .background {
                // In non-key menu windows AppKit can desaturate even an
                // active SwiftUI switch. Keep the native thumb and tracking.
                if enabled.wrappedValue {
                    Capsule().fill(Color(nsColor: .controlAccentColor)).padding(0.5)
                }
            }
            .accessibilityLabel(action.title)
    }
}

@MainActor
final class MenuSwitchRow: NSView {
    private let icon = NSImageView()
    private let label: NSTextField
    private let binding: CaptureAction
    private let model: SettingsModel
    private let selection = NSVisualEffectView()

    init(_ action: CaptureAction, model: SettingsModel) {
        binding = action
        self.model = model
        label = NSTextField(labelWithString: action.title)
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 25))
        autoresizingMask = [.width]
        selection.frame = bounds.insetBy(dx: 6, dy: 1)
        selection.autoresizingMask = [.width, .height]
        selection.material = .selection
        selection.blendingMode = .withinWindow
        selection.state = .active
        selection.isEmphasized = true
        selection.wantsLayer = true
        selection.layer?.cornerRadius = 6
        selection.layer?.masksToBounds = true
        selection.isHidden = true
        selection.setAccessibilityElement(false)
        addSubview(selection)
        icon.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
        icon.frame = NSRect(x: 16, y: 4, width: 17, height: 17)
        icon.contentTintColor = .labelColor
        icon.setAccessibilityElement(false)
        addSubview(icon)
        label.font = .menuFont(ofSize: 0)
        label.sizeToFit()
        label.frame.origin = NSPoint(x: 37, y: floor((bounds.height - label.frame.height) / 2))
        label.setAccessibilityElement(false)
        addSubview(label)
        let control = NSHostingView(rootView: MenuSwitch(action: action, model: model))
        control.sizingOptions = []
        control.frame = NSRect(x: bounds.width - 55, y: 0, width: 40, height: bounds.height)
        control.autoresizingMask = [.minXMargin, .height]
        addSubview(control)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === icon || hit === label || hit === selection ? self : hit
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { toggle() }
    }

    func toggle() {
        model.binding(binding.setting).wrappedValue.toggle()
    }

    func highlight(_ active: Bool) {
        selection.isHidden = !active
        label.textColor = active ? .selectedMenuItemTextColor : .labelColor
        icon.contentTintColor = label.textColor
    }
}
