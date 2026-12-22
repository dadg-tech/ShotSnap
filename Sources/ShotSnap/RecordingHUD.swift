import AppKit
import QuartzCore

@MainActor
final class RecordingHUD {
    nonisolated static let panelSize = CGSize(width: 240, height: 44)
    private var panel: NSPanel?
    private weak var controls: NSView?
    private var framePanel: NSPanel?
    private var timer: Timer?
    private var targetRectProvider: (() -> CGRect?)?
    private var lastTrackedRect: CGRect?

    nonisolated static func dockedFrame(hudSize: CGSize, targetRect: CGRect?, visibleFrame: CGRect) -> CGRect {
        let gap: CGFloat = 12
        let safe = visibleFrame.insetBy(dx: gap, dy: gap)
        let width = min(hudSize.width, safe.width)
        let height = min(hudSize.height, safe.height)
        var centerX = safe.midX
        var y = safe.minY

        if let targetRect {
            let below = targetRect.minY - gap - height
            let above = targetRect.maxY + gap
            if below >= safe.minY {
                centerX = targetRect.midX
                y = below
            } else if above + height <= safe.maxY {
                centerX = targetRect.midX
                y = above
            }
        }

        return CGRect(x: min(max(centerX - width / 2, safe.minX), safe.maxX - width),
                      y: min(max(y, safe.minY), safe.maxY - height), width: width, height: height)
    }

    func show(
        format: ClipFormat,
        targetAppKitRect: CGRect?,
        targetRectProvider: (() -> CGRect?)? = nil,
        onStop: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        dismiss()
        guard let screen = bestScreen(for: targetAppKitRect) else { return }
        if let targetAppKitRect {
            showFrame(around: targetAppKitRect)
        }
        let hudSize = Self.panelSize
        let frame = Self.dockedFrame(hudSize: hudSize,
                                     targetRect: targetAppKitRect, visibleFrame: screen.visibleFrame)
        let size = frame.size
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let root = NSView(frame: CGRect(origin: .zero, size: size))
        FloatingPanelStyle.apply(to: root)
        let row = NSView(frame: root.bounds)
        root.addSubview(row)
        controls = row

        let dot = NSView(frame: CGRect(x: 14, y: 18, width: 8, height: 8))
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        dot.layer?.cornerRadius = 4
        row.addSubview(dot)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.38
            pulse.duration = 0.65
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            dot.layer?.add(pulse, forKey: "recordingPulse")
        }

        let elapsed = NSTextField(labelWithString: "0:00")
        elapsed.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        elapsed.setAccessibilityLabel(localized("Время записи", "Recording time"))
        elapsed.sizeToFit()
        elapsed.setFrameOrigin(NSPoint(x: 28, y: floor(row.bounds.midY - elapsed.frame.height / 2)))
        row.addSubview(elapsed)
        let badge = NSTextField(labelWithString: format.rawValue.uppercased())
        badge.alignment = .center
        badge.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let badgeBackground = NSView(frame: CGRect(x: 68, y: 10, width: 45, height: 24))
        badgeBackground.wantsLayer = true
        badgeBackground.layer?.cornerRadius = 8
        badgeBackground.layer?.cornerCurve = .continuous
        badgeBackground.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        badge.sizeToFit()
        badge.frame = CGRect(x: 0, y: floor(badgeBackground.bounds.midY - badge.frame.height / 2),
                             width: badgeBackground.bounds.width, height: badge.frame.height)
        badgeBackground.addSubview(badge)
        row.addSubview(badgeBackground)

        let stop = GlassButton(frame: CGRect(x: 120, y: 10, width: 75, height: 24),
                               title: localized("Стоп", "Stop"), symbolName: "stop.fill", style: .activeTint(.systemRed), fontSize: NSFont.systemFontSize)
        stop.onClick = onStop
        stop.toolTip = localized("Остановить запись (Пробел или Return)", "Stop recording (Space or Return)")
        row.addSubview(stop)
        let cancel = FloatingPanelStyle.closeButton(at: NSPoint(x: 202, y: 10))
        cancel.onClick = onCancel
        cancel.toolTip = localized("Отменить запись (Esc)", "Cancel recording (Esc)")
        row.addSubview(cancel)

        panel.contentView = root
        panel.orderFrontRegardless()
        self.panel = panel
        self.targetRectProvider = targetRectProvider
        self.lastTrackedRect = targetAppKitRect
        let start = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self, weak elapsed] _ in
            MainActor.assumeIsolated {
                let seconds = Int(ProcessInfo.processInfo.systemUptime - start)
                elapsed?.stringValue = String(format: "%d:%02d", seconds / 60, seconds % 60)
                guard let self, let provider = self.targetRectProvider,
                      let updated = provider(), updated != self.lastTrackedRect else { return }
                self.lastTrackedRect = updated
                self.updateTrackedRect(updated, hudSize: hudSize)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func bestScreen(for target: CGRect?) -> NSScreen? {
        let targetScreen = target.flatMap { target in
            NSScreen.screens.max { lhs, rhs in
                let left = lhs.frame.intersection(target)
                let right = rhs.frame.intersection(target)
                let leftArea = left.isEmpty ? 0 : left.width * left.height
                let rightArea = right.isEmpty ? 0 : right.width * right.height
                return leftArea < rightArea
            }.flatMap { $0.frame.intersects(target) ? $0 : nil }
        }
        return targetScreen ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func clampedFrameRect(around target: CGRect) -> CGRect {
        let outset = target.insetBy(dx: -3, dy: -3)
        let intersectingScreens = NSScreen.screens.filter { $0.frame.intersects(outset) }
        guard let first = intersectingScreens.first else { return outset }
        let desktopBounds = intersectingScreens.dropFirst().reduce(first.frame) { $0.union($1.frame) }
        return outset.intersection(desktopBounds)
    }

    private func updateTrackedRect(_ target: CGRect, hudSize: CGSize) {
        if let screen = bestScreen(for: target), let panel {
            let newHUDFrame = Self.dockedFrame(hudSize: hudSize, targetRect: target, visibleFrame: screen.visibleFrame)
            panel.setFrame(newHUDFrame, display: true)
        }
        let rect = clampedFrameRect(around: target)
        guard !rect.isEmpty else { return }
        if let framePanel {
            framePanel.setFrame(rect, display: true)
            framePanel.contentView?.frame = CGRect(origin: .zero, size: rect.size)
        } else {
            showFrame(around: target)
        }
    }

    private func showFrame(around target: CGRect) {
        let rect = clampedFrameRect(around: target)
        guard !rect.isEmpty else { return }

        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let border = NSView(frame: CGRect(origin: .zero, size: rect.size))
        border.wantsLayer = true
        border.layer?.borderWidth = 2
        border.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.85).cgColor
        border.layer?.cornerRadius = 6
        panel.contentView = border
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.62
            pulse.duration = 0.9
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            border.layer?.add(pulse, forKey: "recordingPulse")
        }
        panel.orderFrontRegardless()
        framePanel = panel
    }

    func showEncoding(format: ClipFormat) {
        timer?.invalidate()
        timer = nil
        framePanel?.orderOut(nil)
        framePanel?.contentView = nil
        framePanel = nil
        guard let row = controls else { return }
        row.subviews.forEach { $0.removeFromSuperview() }

        let spinner = NSProgressIndicator(frame: CGRect(x: 0, y: 14, width: 16, height: 16))
        spinner.style = .spinning
        spinner.controlSize = .small
        row.addSubview(spinner)
        spinner.startAnimation(nil)

        let label = NSTextField(labelWithString: localized("Экспорт \(format.rawValue.uppercased())…", "Encoding \(format.rawValue.uppercased())…"))
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.sizeToFit()
        let groupWidth = spinner.frame.width + 8 + label.frame.width
        spinner.setFrameOrigin(NSPoint(x: floor((row.bounds.width - groupWidth) / 2), y: 14))
        label.setFrameOrigin(NSPoint(x: spinner.frame.maxX + 8, y: floor(row.bounds.midY - label.frame.height / 2)))
        row.addSubview(label)
    }

    func dismiss() {
        timer?.invalidate()
        timer = nil
        targetRectProvider = nil
        lastTrackedRect = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        framePanel?.contentView?.layer?.removeAllAnimations()
        framePanel?.orderOut(nil)
        framePanel?.contentView = nil
        framePanel = nil
    }
}
