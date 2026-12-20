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
    private var permissionPollTimer: Timer?

    private static let knownChatApps: [(name: String, bundleID: String)] = [
        ("Telegram", "ru.keepcoder.Telegram"),
        ("Telegram Desktop", "com.tdesktop.Telegram"),
        ("Slack", "com.tinyspeck.slackmacgap"),
        ("Discord", "com.hnc.Discord"),
        ("Messages", "com.apple.MobileSMS"),
        ("WhatsApp", "net.whatsapp.WhatsApp"),
        ("Signal", "org.whispersystems.signal-desktop")
    ]

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        setupCallbacks()

        if config.interceptShortcut {
            startHotkeyIfPermitted()
            if !hotkey.isRunning {
                startPermissionPolling()
            }
        }
        updateStatusIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopPermissionPolling()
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

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let ready = CGPreflightScreenCaptureAccess() && (!config.interceptShortcut || hotkey.isRunning)
        let symbol = ready ? "camera.viewfinder" : "exclamationmark.triangle"
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: ready ? "ShotSnap Ready" : "ShotSnap Needs Permissions")
        icon?.isTemplate = true
        button.image = icon
        button.toolTip = ready
            ? "ShotSnap — ⌘⇧4 active"
            : "ShotSnap — click to finish permissions"
    }

    private func startHotkeyIfPermitted() {
        guard AXIsProcessTrusted() else {
            updateStatusIcon()
            return
        }
        hotkey.isEnabled = config.interceptShortcut
        if hotkey.start() {
            stopPermissionPolling()
        }
        updateStatusIcon()
    }

    /// Polls every 1.5s ONLY while permissions/event tap are missing, then stops completely (0% idle CPU).
    private func startPermissionPolling() {
        guard permissionPollTimer == nil else { return }
        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.config.interceptShortcut && !self.hotkey.isRunning {
                    self.startHotkeyIfPermitted()
                } else {
                    self.stopPermissionPolling()
                    self.updateStatusIcon()
                }
            }
        }
    }

    private func stopPermissionPolling() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = nil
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

                let targetBundleID = snapshot.pasteTargetBundleID
                let targetName = snapshot.pasteTargetName
                let canAutoPaste = snapshot.autoPaste && AXIsProcessTrusted()

                await MainActor.run {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setData(styled.pngData, forType: .png)
                }

                var statusText = String(format: "Copied • %.0f ms", elapsedMs)
                if canAutoPaste {
                    if targetBundleID.isEmpty {
                        await MainActor.run { HotkeyMonitor.postPasteCommand() }
                        statusText = String(format: "Pasted • %.0f ms", elapsedMs)
                    } else {
                        let activated = await Self.activateAndPaste(bundleID: targetBundleID)
                        if activated {
                            let label = targetName.isEmpty ? "app" : targetName
                            statusText = String(format: "Sent to %@ • %.0f ms", label, elapsedMs)
                        } else {
                            statusText = String(format: "Copied (open %@) • %.0f ms", targetName.isEmpty ? "app" : targetName, elapsedMs)
                        }
                    }
                }

                if snapshot.showPreview {
                    await MainActor.run { [weak self] in
                        self?.toast.show(
                            pngData: styled.pngData,
                            width: styled.pixelWidth,
                            height: styled.pixelHeight,
                            statusText: statusText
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

    /// Brings a target chat app (e.g. Telegram) to front, waits for real activation,
    /// and posts ⌘V so the styled screenshot lands straight in the open chat box.
    @MainActor
    private static func activateAndPaste(bundleID: String) async -> Bool {
        let app: NSRunningApplication
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            app = running
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let openConfig = NSWorkspace.OpenConfiguration()
            openConfig.activates = true
            do {
                app = try await NSWorkspace.shared.openApplication(at: url, configuration: openConfig)
            } catch {
                return false
            }
        } else {
            return false
        }

        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier != bundleID {
            let activated = await waitForActivation(app: app, timeoutSeconds: 1.5)
            guard activated else { return false }
            // Give the chat app's composer a moment to accept keyboard paste.
            try? await Task.sleep(for: .milliseconds(120))
        }

        HotkeyMonitor.postPasteCommand()
        return true
    }

    @MainActor
    private static func waitForActivation(app: NSRunningApplication, timeoutSeconds: Double) async -> Bool {
        let targetPID = app.processIdentifier
        app.activate()
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID {
            return true
        }

        return await withCheckedContinuation { continuation in
            final class WaitState: @unchecked Sendable {
                var resumed = false
                var observer: NSObjectProtocol?
            }
            let state = WaitState()

            let finish: @MainActor @Sendable (Bool) -> Void = { success in
                guard !state.resumed else { return }
                state.resumed = true
                if let observer = state.observer {
                    NSWorkspace.shared.notificationCenter.removeObserver(observer)
                    state.observer = nil
                }
                continuation.resume(returning: success)
            }

            state.observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { note in
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                if pid == targetPID {
                    MainActor.assumeIsolated { finish(true) }
                }
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds) {
                MainActor.assumeIsolated {
                    finish(NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID)
                }
            }
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if config.interceptShortcut && !hotkey.isRunning {
            startHotkeyIfPermitted()
        }

        let hasScreenNow = CGPreflightScreenCaptureAccess()
        let hasAXNow = AXIsProcessTrusted()
        let tapActive = hotkey.isRunning
        let statusLine: String
        if !hasScreenNow && !hasAXNow {
            statusLine = "Status: Needs Screen Recording & Accessibility"
        } else if !hasScreenNow {
            statusLine = "Status: Needs Screen Recording"
        } else if !hasAXNow {
            statusLine = "Status: Needs Accessibility (for ⌘⇧4)"
        } else if config.interceptShortcut && !tapActive {
            statusLine = "Status: ⌘⇧4 Tap Blocked (check Input Monitoring)"
        } else if config.interceptShortcut {
            statusLine = "Status: Ready — ⌘⇧4 Active"
        } else {
            statusLine = "Status: Ready (⌘⇧4 Intercept Off)"
        }
        let statusItem = NSMenuItem(title: statusLine, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)
        menu.addItem(.separator())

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
        // Destination app submenu ("Send To")
        let destMenu = NSMenu()
        let activeItem = NSMenuItem(
            title: "Active App (Current Focus)",
            action: #selector(selectPasteTarget(_:)),
            keyEquivalent: ""
        )
        activeItem.representedObject = ["", ""]
        activeItem.state = config.pasteTargetBundleID.isEmpty ? .on : .off
        activeItem.target = self
        destMenu.addItem(activeItem)

        var listedIDs = Set<String>()
        let installed = Self.knownChatApps.filter {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil
        }
        if !installed.isEmpty {
            destMenu.addItem(.separator())
            for app in installed {
                listedIDs.insert(app.bundleID)
                let item = NSMenuItem(title: app.name, action: #selector(selectPasteTarget(_:)), keyEquivalent: "")
                item.representedObject = [app.bundleID, app.name]
                item.state = (config.pasteTargetBundleID == app.bundleID) ? .on : .off
                item.target = self
                destMenu.addItem(item)
            }
        }
        if !config.pasteTargetBundleID.isEmpty && !listedIDs.contains(config.pasteTargetBundleID) {
            destMenu.addItem(.separator())
            let customName = config.pasteTargetName.isEmpty ? config.pasteTargetBundleID : config.pasteTargetName
            let item = NSMenuItem(title: customName, action: #selector(selectPasteTarget(_:)), keyEquivalent: "")
            item.representedObject = [config.pasteTargetBundleID, customName]
            item.state = .on
            item.target = self
            destMenu.addItem(item)
        }
        destMenu.addItem(.separator())
        let chooseItem = NSMenuItem(title: "Choose App…", action: #selector(chooseCustomTargetApp), keyEquivalent: "")
        chooseItem.target = self
        destMenu.addItem(chooseItem)

        let destTitle = config.pasteTargetBundleID.isEmpty
            ? "Paste Into: Active App"
            : "Paste Into: \(config.pasteTargetName.isEmpty ? config.pasteTargetBundleID : config.pasteTargetName)"
        let destRoot = NSMenuItem(title: destTitle, action: nil, keyEquivalent: "")
        destRoot.submenu = destMenu
        menu.addItem(destRoot)

        menu.addItem(toggleItem(
            title: "Auto-Trim Extra Margins",
            isOn: config.autoTrimMargins,
            action: #selector(toggleAutoTrim)
        ))
        menu.addItem(toggleItem(
            title: "Strip Post UI (Likes/RT)",
            isOn: config.stripPostUI,
            action: #selector(toggleStripPostUI)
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
        let hasScreen = hasScreenNow
        let hasAX = hasAXNow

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
        if hasAX && config.interceptShortcut && !tapActive {
            let item = NSMenuItem(
                title: "Grant Input Monitoring…",
                action: #selector(openInputMonitoringSettings),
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
            if !hotkey.isRunning { startPermissionPolling() }
        } else {
            stopPermissionPolling()
            hotkey.stop()
        }
        updateStatusIcon()
    }

    @objc private func selectPasteTarget(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        config.pasteTargetBundleID = pair[0]
        config.pasteTargetName = pair[1]
    }

    @objc private func chooseCustomTargetApp() {
        let panel = NSOpenPanel()
        panel.title = "Choose Target Chat App"
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundle = Bundle(url: url),
              let bundleID = bundle.bundleIdentifier else {
            return
        }
        let name = url.deletingPathExtension().lastPathComponent
        config.pasteTargetBundleID = bundleID
        config.pasteTargetName = name
    }

    @objc private func toggleAutoTrim() {
        config.autoTrimMargins.toggle()
    }

    @objc private func toggleStripPostUI() {
        config.stripPostUI.toggle()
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

    @objc private func openInputMonitoringSettings() {
        CGRequestListenEventAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
