import AppKit
import ApplicationServices
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let config = ConfigStore.shared
    private let hotkey = HotkeyMonitor()
    private let overlay = OverlayController()
    private let toast = PreviewToast()
    private var isCapturing = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        setupCallbacks()

        if config.interceptShortcut {
            startHotkeyIfPermitted()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkey.stop()
        toast.dismiss()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let icon = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "ShotSnap")
            icon?.isTemplate = true
            button.image = icon
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    private func setupCallbacks() {
        hotkey.isEnabled = config.interceptShortcut

        hotkey.onTriggerCapture = { [weak self] in
            Task { @MainActor [weak self] in
                self?.beginCapture()
            }
        }
        hotkey.onCancelCapture = { [weak self] in
            Task { @MainActor [weak self] in
                self?.overlay.cancel()
            }
        }
        hotkey.onToggleWindowMode = { [weak self] in
            Task { @MainActor [weak self] in
                self?.overlay.toggleWindowMode()
            }
        }

        overlay.onSelect = { [weak self] target in
            guard let self else { return }
            self.hotkey.isCaptureActive = false
            self.performCapture(target: target)
        }
        overlay.onCancel = { [weak self] in
            self?.hotkey.isCaptureActive = false
        }
    }

    private func startHotkeyIfPermitted() {
        guard AXIsProcessTrusted() else { return }
        hotkey.isEnabled = config.interceptShortcut
        _ = hotkey.start()
    }

    @objc private func beginCapture() {
        guard !isCapturing, !overlay.isActive else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            return
        }
        toast.dismiss()
        hotkey.isCaptureActive = true
        overlay.begin()
    }

    private func performCapture(target: CaptureTarget) {
        isCapturing = true
        let snapshot = config.snapshot()
        let t0 = DispatchTime.now().uptimeNanoseconds

        Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.isCapturing = false
                }
            }
            do {
                let shot = try await CaptureEngine.capture(
                    target: target,
                    includeCursor: snapshot.includeCursor
                )

                // Offload compositing + PNG encoding off main thread.
                let styled = await Task.detached(priority: .userInitiated) {
                    ImageStyler.styleAndEncode(
                        image: shot.image,
                        scaleFactor: shot.scaleFactor,
                        config: snapshot
                    )
                }.value

                guard let styled else { return }
                let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0

                await MainActor.run { [weak self] in
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setData(styled.pngData, forType: .png)

                    let didPaste = snapshot.autoPaste && AXIsProcessTrusted()
                    if didPaste {
                        HotkeyMonitor.postPasteCommand()
                    }
                    if snapshot.showPreview {
                        self?.toast.show(
                            pngData: styled.pngData,
                            width: styled.pixelWidth,
                            height: styled.pixelHeight,
                            pasted: didPaste,
                            elapsedMs: elapsedMs
                        )
                    }
                }
            } catch {
                await MainActor.run {
                    NSSound.beep()
                }
            }
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let captureItem = NSMenuItem(
            title: "Capture Styled Screenshot",
            action: #selector(beginCapture),
            keyEquivalent: "4"
        )
        captureItem.keyEquivalentModifierMask = [.command, .shift]
        captureItem.target = self
        menu.addItem(captureItem)

        menu.addItem(.separator())

        // Theme submenu
        let themeMenu = NSMenu()
        for theme in BackgroundTheme.allCases {
            let item = NSMenuItem(title: theme.title, action: #selector(selectTheme(_:)), keyEquivalent: "")
            item.representedObject = theme.rawValue
            item.state = (config.theme == theme) ? .on : .off
            item.target = self
            themeMenu.addItem(item)
        }
        let themeRoot = NSMenuItem(title: "Background", action: nil, keyEquivalent: "")
        themeRoot.submenu = themeMenu
        menu.addItem(themeRoot)

        // Padding submenu
        let padMenu = NSMenu()
        for preset in PaddingPreset.allCases {
            let item = NSMenuItem(title: preset.title, action: #selector(selectPadding(_:)), keyEquivalent: "")
            item.tag = preset.rawValue
            item.state = (config.padding == preset) ? .on : .off
            item.target = self
            padMenu.addItem(item)
        }
        let padRoot = NSMenuItem(title: "Padding", action: nil, keyEquivalent: "")
        padRoot.submenu = padMenu
        menu.addItem(padRoot)

        menu.addItem(.separator())

        menu.addItem(toggleItem(
            title: "Intercept ⌘⇧4",
            isOn: config.interceptShortcut,
            action: #selector(toggleIntercept)
        ))
        menu.addItem(toggleItem(
            title: "Auto-Paste (⌘V)",
            isOn: config.autoPaste,
            action: #selector(toggleAutoPaste)
        ))
        menu.addItem(toggleItem(
            title: "Show Preview Pill",
            isOn: config.showPreview,
            action: #selector(togglePreview)
        ))
        menu.addItem(toggleItem(
            title: "Include Cursor",
            isOn: config.includeCursor,
            action: #selector(toggleCursor)
        ))

        let loginEnabled = (SMAppService.mainApp.status == .enabled)
        menu.addItem(toggleItem(
            title: "Launch at Login",
            isOn: loginEnabled,
            action: #selector(toggleLaunchAtLogin)
        ))

        menu.addItem(.separator())

        // Permissions status
        let hasScreen = CGPreflightScreenCaptureAccess()
        let hasAX = AXIsProcessTrusted()

        if !hasScreen {
            let item = NSMenuItem(
                title: "Grant Screen Recording…",
                action: #selector(openScreenRecordingSettings),
                keyEquivalent: ""
            )
            item.target = self
            menu.addItem(item)
        }
        if !hasAX {
            let item = NSMenuItem(
                title: "Grant Accessibility (⌘⇧4 & Paste)…",
                action: #selector(openAccessibilitySettings),
                keyEquivalent: ""
            )
            item.target = self
            menu.addItem(item)
        }
        if hasScreen && hasAX {
            let rss = String(format: "Memory: %.1f MB", ImageStyler.currentResidentMB())
            let memItem = NSMenuItem(title: rss, action: nil, keyEquivalent: "")
            memItem.isEnabled = false
            menu.addItem(memItem)
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit ShotSnap", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func toggleItem(title: String, isOn: Bool, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.state = isOn ? .on : .off
        item.target = self
        return item
    }

    @objc private func selectTheme(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let theme = BackgroundTheme(rawValue: raw) {
            config.theme = theme
        }
    }

    @objc private func selectPadding(_ sender: NSMenuItem) {
        if let preset = PaddingPreset(rawValue: sender.tag) {
            config.padding = preset
        }
    }

    @objc private func toggleIntercept() {
        config.interceptShortcut.toggle()
        hotkey.isEnabled = config.interceptShortcut
        if config.interceptShortcut {
            startHotkeyIfPermitted()
        } else {
            hotkey.stop()
        }
    }

    @objc private func toggleAutoPaste() {
        config.autoPaste.toggle()
    }

    @objc private func togglePreview() {
        config.showPreview.toggle()
    }

    @objc private func toggleCursor() {
        config.includeCursor.toggle()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSSound.beep()
        }
    }

    @objc private func openScreenRecordingSettings() {
        CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openAccessibilitySettings() {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        AXIsProcessTrustedWithOptions(opts)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
