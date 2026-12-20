import AppKit
import ApplicationServices
import ServiceManagement
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let config = ConfigStore.shared
    private let hotkey = HotkeyMonitor()
    private let overlay = OverlayController()
    private let toast = PreviewToast()
    private let pins = PinnedWindowManager()
    private let editor = QuickEditorController()
    private let previewFiles = TemporaryPreviewFileStore()
    private var isCapturing = false
    private var permissionPollTimer: Timer?
    // Retained ONLY while the interactive preview pill is visible; cleared immediately on dismiss.
    private var lastShot: CapturedShot?
    private var lastStyledPNG: Data?
    private var lastStyledType: UTType = .png
    private var lastStyledSize: (width: Int, height: Int) = (0, 0)
    private var lastSavedURL: URL?
    private var lastCleanEnabled: Bool = true
    private var renderGeneration: Int = 0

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
        pins.closeAll()
        previewFiles.cleanupAll()
    }

    /// Handles `shotsnap://capture` (optional `?theme=clean|ocean|...&ratio=auto|1:1|4:5|16:9&clean=0|1`).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where ShotSnapURLHandler.handle(url: url, config: config) {
            beginCapture()
        }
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
        hotkey.configure(preset: config.hotkeyPreset)

        hotkey.onElementCapture = { [weak self] in
            Task { @MainActor in self?.beginElementCapture() }
        }
        hotkey.onElementStep = { [weak self] step in
            Task { @MainActor in self?.overlay.stepElement(by: step) }
        }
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
                self?.hotkey.setCaptureMode(.standard)
                self?.overlay.toggleWindowMode()
            }
        }

        overlay.onSelect = { [weak self] target in
            guard let self else { return }
            self.endCaptureKeys()
            self.performCapture(target: target)
        }
        overlay.onCancel = { [weak self] in
            self?.endCaptureKeys()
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
            ? "ShotSnap — \(config.hotkeyPreset.shortLabel) active"
            : "ShotSnap — click to finish permissions"
    }

    private func startHotkeyIfPermitted() {
        guard AXIsProcessTrusted() else {
            updateStatusIcon()
            return
        }
        hotkey.configure(preset: config.hotkeyPreset)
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

    @objc private func beginElementCapture() {
        guard AXIsProcessTrusted() else {
            openAccessibilitySettings()
            return
        }
        startCapture(element: true)
    }

    @objc private func beginCapture() {
        startCapture(element: false)
    }

    private func startCapture(element: Bool) {
        renderGeneration += 1
        guard !isCapturing, !overlay.isActive else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            return
        }
        toast.dismiss()
        if config.stripPostUI {
            // Warm Vision lazily while the user drags so post cleaning feels instant with 0 idle RAM.
            Task.detached(priority: .utility) { PostCleaner.warmUp() }
        }
        // Menu-only users still need navigation and Escape during the selection.
        if element && !hotkey.isRunning { hotkey.start() }
        hotkey.setCaptureMode(element ? .element : .standard)
        overlay.begin(element: element)
    }

    private func endCaptureKeys() {
        hotkey.setCaptureMode(.idle)
        if !config.interceptShortcut { hotkey.stop() }
    }

    private func performCapture(target: CaptureTarget) {
        isCapturing = true
        if case let .region(rect, scale) = target.kind {
            config.lastRegionRect = rect
            config.lastRegionScale = scale
        }
        let snapshot = config.snapshot()
        let t0 = DispatchTime.now().uptimeNanoseconds

        if snapshot.playSound {
            SoundEffects.playShutter()
        }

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

                // Offload cleaning + compositing + PNG encoding off main thread.
                let styled = await Task.detached(priority: .userInitiated) {
                    ImageStyler.styleAndEncode(
                        image: shot.image,
                        scaleFactor: shot.scaleFactor,
                        config: snapshot
                    )
                }.value

                guard let styled else { return }
                let savedURL: URL? = snapshot.saveToDisk
                    ? await Task.detached(priority: .userInitiated) {
                        ScreenshotSaver.save(pngData: styled.data, fileExtension: snapshot.exportFormat.fileExtension)
                    }.value
                    : nil
                if let savedURL {
                    await MainActor.run { [weak self] in
                        self?.config.addRecentFilePath(savedURL.path)
                    }
                }
                let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0

                let targetBundleID = snapshot.pasteTargetBundleID
                let targetName = snapshot.pasteTargetName
                let canAutoPaste = snapshot.autoPaste && AXIsProcessTrusted()

                await MainActor.run {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setData(styled.pngData, forType: NSPasteboard.PasteboardType(styled.mimeType.identifier))
                }

                var statusText = savedURL != nil
                    ? String(format: "Saved & Copied • %.0f ms", elapsedMs)
                    : String(format: "Copied • %.0f ms", elapsedMs)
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
                        guard let self else { return }
                        self.lastShot = shot
                        self.lastStyledPNG = styled.pngData
                        self.lastStyledType = styled.mimeType
                        self.lastStyledSize = (styled.pixelWidth, styled.pixelHeight)
                        self.lastSavedURL = savedURL
                        self.lastCleanEnabled = snapshot.stripPostUI
                        self.presentPreviewToast(
                            styled: styled,
                            statusText: statusText,
                            theme: snapshot.theme,
                            cleanEnabled: snapshot.stripPostUI,
                            hasSavedFile: savedURL != nil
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

    private func presentPreviewToast(
        styled: ImageStyler.StyledResult,
        statusText: String,
        theme: BackgroundTheme,
        cleanEnabled: Bool,
        hasSavedFile: Bool
    ) {
        let sendLabel = config.pasteTargetName.isEmpty ? "Paste" : "Send → \(config.pasteTargetName)"
        toast.show(
            pngData: styled.pngData,
            width: styled.pixelWidth,
            height: styled.pixelHeight,
            statusText: statusText,
            currentTheme: theme,
            cleanEnabled: cleanEnabled,
            sendLabel: sendLabel,
            hasSavedFile: hasSavedFile,
            actions: PreviewToast.Actions(
                onSelectTheme: { [weak self] newTheme in
                    guard let self else { return }
                    self.config.theme = newTheme
                    if self.config.playSound { SoundEffects.playTick() }
                    self.rerenderLastShot()
                },
                onToggleClean: { [weak self] in
                    guard let self else { return }
                    self.lastCleanEnabled.toggle()
                    self.config.stripPostUI = self.lastCleanEnabled
                    if self.config.playSound { SoundEffects.playTick() }
                    self.rerenderLastShot()
                },
                onSend: { [weak self] in
                    guard let self, let data = self.lastStyledPNG else { return }
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setData(data, forType: NSPasteboard.PasteboardType(self.lastStyledType.identifier))
                    if self.config.playSound { SoundEffects.playTick() }
                    let targetID = self.config.pasteTargetBundleID
                    Task { @MainActor in
                        if targetID.isEmpty {
                            HotkeyMonitor.postPasteCommand()
                        } else {
                            _ = await Self.activateAndPaste(bundleID: targetID)
                        }
                    }
                },
                onCopy: { [weak self] in
                    guard let self, let data = self.lastStyledPNG else { return }
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setData(data, forType: NSPasteboard.PasteboardType(self.lastStyledType.identifier))
                    if self.config.playSound { SoundEffects.playTick() }
                },
                onRevealInFinder: { [weak self] in
                    guard let url = self?.lastSavedURL else { return }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                },
                onOpenPreview: { [weak self] in
                    guard let self else { return }
                    if self.config.saveToDisk, let saved = self.lastSavedURL {
                        NSWorkspace.shared.open(saved)
                        self.toast.dismiss()
                    } else if let data = self.lastStyledPNG {
                        let ext = self.lastStyledType == .jpeg ? "jpg" : "png"
                        _ = self.previewFiles.openPreview(data: data, fileExtension: ext) { [weak self] opened in
                            if opened {
                                self?.toast.dismiss()
                            }
                        }
                    } else {
                        self.toast.dismiss()
                    }
                },
                onOCR: { [weak self] completion in
                    guard let self, let data = self.lastStyledPNG else {
                        completion(false)
                        return
                    }
                    let gen = self.renderGeneration
                    Task.detached(priority: .userInitiated) {
                        let text = TextOCR.extractText(fromEncodedData: data)
                        await MainActor.run { [weak self] in
                            guard let self, self.renderGeneration == gen, self.lastStyledPNG != nil else {
                                completion(false)
                                return
                            }
                            guard !text.isEmpty else {
                                completion(false)
                                return
                            }
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(text, forType: .string)
                            if self.config.playSound == true { SoundEffects.playTick() }
                            completion(true)
                        }
                    }
                },
                onPin: { [weak self] in
                    guard let self, let data = self.lastStyledPNG else { return }
                    let size = self.lastStyledSize
                    self.pins.pin(pngData: data, pixelWidth: size.width, pixelHeight: size.height)
                    if self.config.playSound { SoundEffects.playTick() }
                    self.toast.dismiss()
                },
                onEdit: { [weak self] in
                    guard let self, let shot = self.lastShot else { return }
                    let savedURL = self.lastSavedURL
                    let cleanState = self.lastCleanEnabled
                    let baseImage: CGImage = cleanState
                        ? PostCleaner.cleanPost(
                            from: ImageStyler.autoTrimUniformMargins(image: shot.image, scaleFactor: shot.scaleFactor),
                            scaleFactor: shot.scaleFactor
                        )
                        : shot.image
                    let scale = shot.scaleFactor
                    self.toast.dismiss()
                    self.editor.open(
                        image: baseImage,
                        onDone: { [weak self] annotatedImage in
                            guard let self else { return }
                            let editedShot = CapturedShot(image: annotatedImage, scaleFactor: scale)
                            self.lastShot = editedShot
                            self.lastSavedURL = savedURL
                            // Edited image is already cleaned/trimmed; avoid re-cropping annotations.
                            self.lastCleanEnabled = false
                            self.rerenderLastShot()
                        },
                        onCancel: { [weak self] in
                            guard let self else { return }
                            self.lastShot = shot
                            self.lastSavedURL = savedURL
                            self.lastCleanEnabled = cleanState
                            self.rerenderLastShot()
                        }
                    )
                },
                onDismiss: { [weak self] in
                    guard let self, self.lastShot != nil || self.lastSavedURL != nil else { return }
                    self.lastShot = nil
                    self.lastStyledPNG = nil
                    self.lastStyledType = .png
                    self.lastStyledSize = (0, 0)
                    self.lastSavedURL = nil
                    self.renderGeneration += 1
                    self.toast.dismiss()
                }
            )
        )
    }

    private func rerenderLastShot() {
        renderGeneration += 1
        guard let shot = lastShot else { return }
        let gen = renderGeneration
        var mutableSnapshot = config.snapshot()
        mutableSnapshot.stripPostUI = lastCleanEnabled
        mutableSnapshot.autoTrimMargins = lastCleanEnabled
        let snapshot = mutableSnapshot
        let t0 = DispatchTime.now().uptimeNanoseconds

        Task { [weak self] in
            let styled = await Task.detached(priority: .userInitiated) {
                ImageStyler.styleAndEncode(
                    image: shot.image,
                    scaleFactor: shot.scaleFactor,
                    config: snapshot
                )
            }.value
            guard let styled else { return }

            // Return to @MainActor and verify this render is still current before writing to disk.
            let preSave = await MainActor.run { [weak self] () -> (existingURL: URL?, save: Bool)? in
                guard let self, self.renderGeneration == gen, self.lastShot != nil else { return nil }
                return (self.lastSavedURL, snapshot.saveToDisk)
            }
            guard let preSave else { return }

            var updatedURL: URL? = preSave.existingURL
            var saveFailed = false
            if preSave.save {
                let saved = await Task.detached(priority: .userInitiated) {
                    ScreenshotSaver.save(
                        pngData: styled.data,
                        overwriting: preSave.existingURL,
                        fileExtension: snapshot.exportFormat.fileExtension
                    )
                }.value
                if let saved {
                    updatedURL = saved
                } else {
                    // Keep pointing at the existing saved file and leave recents untouched.
                    saveFailed = true
                }
            } else {
                // Save to Disk turned off: stop pointing at a stale on-disk file.
                updatedURL = nil
            }
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0

            await MainActor.run { [weak self] in
                guard let self, self.renderGeneration == gen, self.lastShot != nil else { return }
                self.lastStyledPNG = styled.pngData
                self.lastStyledType = styled.mimeType
                self.lastStyledSize = (styled.pixelWidth, styled.pixelHeight)
                if !saveFailed, let updatedURL, updatedURL != preSave.existingURL {
                    self.config.replaceRecentFilePath(preSave.existingURL?.path, with: updatedURL.path)
                }
                self.lastSavedURL = updatedURL
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setData(styled.pngData, forType: NSPasteboard.PasteboardType(styled.mimeType.identifier))
                let label = self.lastCleanEnabled ? "Cleaned & Copied" : "Raw & Copied"
                self.presentPreviewToast(
                    styled: styled,
                    statusText: String(format: "%@ • %.0f ms", label, ms),
                    theme: snapshot.theme,
                    cleanEnabled: self.lastCleanEnabled,
                    hasSavedFile: updatedURL != nil
                )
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
        let shortcutLabel = config.hotkeyPreset.shortLabel
        let statusLine: String
        if !hasScreenNow && !hasAXNow {
            statusLine = "Status: Needs Screen Recording & Accessibility"
        } else if !hasScreenNow {
            statusLine = "Status: Needs Screen Recording"
        } else if !hasAXNow {
            statusLine = "Status: Needs Accessibility (for \(shortcutLabel))"
        } else if config.interceptShortcut && !tapActive {
            statusLine = "Status: \(shortcutLabel) Tap Blocked (check Input Monitoring)"
        } else if config.interceptShortcut {
            statusLine = "Status: Ready — \(shortcutLabel) Active"
        } else {
            statusLine = "Status: Ready (Shortcut Off)"
        }
        let statusItem = NSMenuItem(title: statusLine, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)
        menu.addItem(.separator())

        let captureItem = NSMenuItem(
            title: "Capture Styled Screenshot",
            action: #selector(beginCapture),
            keyEquivalent: config.hotkeyPreset == .cmdShift2 ? "2" : (config.hotkeyPreset == .disabled ? "" : "4")
        )
        switch config.hotkeyPreset {
        case .optShift4: captureItem.keyEquivalentModifierMask = [.option, .shift]
        case .ctrlShift4: captureItem.keyEquivalentModifierMask = [.control, .shift]
        case .cmdShift2, .cmdShift4: captureItem.keyEquivalentModifierMask = [.command, .shift]
        case .disabled, .custom: captureItem.keyEquivalentModifierMask = []
        }
        captureItem.target = self
        menu.addItem(captureItem)
        let elementItem = NSMenuItem(
            title: "Capture Element", action: #selector(beginElementCapture),
            keyEquivalent: config.interceptShortcut ? "2" : ""
        )
        elementItem.keyEquivalentModifierMask = [.command, .option, .shift]
        elementItem.target = self
        menu.addItem(elementItem)

        if config.lastRegionRect != nil {
            let repeatItem = NSMenuItem(
                title: "Capture Last Region",
                action: #selector(captureLastRegion),
                keyEquivalent: ""
            )
            repeatItem.target = self
            menu.addItem(repeatItem)
        }

        // Disk-backed recent captures submenu (0 MB retained PNGs in RAM)
        let recentPaths = config.recentFilePaths.filter { FileManager.default.fileExists(atPath: $0) }
        if !recentPaths.isEmpty {
            let recentMenu = NSMenu()
            for path in recentPaths {
                let url = URL(fileURLWithPath: path)
                let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecentCapture(_:)), keyEquivalent: "")
                item.representedObject = path
                item.target = self
                recentMenu.addItem(item)
            }
            let recentRoot = NSMenuItem(title: "Recent Captures", action: nil, keyEquivalent: "")
            recentRoot.submenu = recentMenu
            menu.addItem(recentRoot)
        }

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

        // Aspect ratio framing submenu
        let ratioMenu = NSMenu()
        for preset in AspectRatioPreset.allCases {
            let item = NSMenuItem(title: preset.title, action: #selector(selectAspectRatio(_:)), keyEquivalent: "")
            item.representedObject = preset.rawValue
            item.state = (config.aspectRatio == preset) ? .on : .off
            item.target = self
            ratioMenu.addItem(item)
        }
        let ratioRoot = NSMenuItem(title: "Framing", action: nil, keyEquivalent: "")
        ratioRoot.submenu = ratioMenu
        menu.addItem(ratioRoot)

        // Export format submenu (PNG lossless vs compact JPEG)
        let formatMenu = NSMenu()
        for fmt in ExportFormat.allCases {
            let item = NSMenuItem(title: fmt.title, action: #selector(selectExportFormat(_:)), keyEquivalent: "")
            item.representedObject = fmt.rawValue
            item.state = (config.exportFormat == fmt) ? .on : .off
            item.target = self
            formatMenu.addItem(item)
        }
        let formatRoot = NSMenuItem(title: "Format: \(config.exportFormat == .png ? "PNG" : "JPEG")", action: nil, keyEquivalent: "")
        formatRoot.submenu = formatMenu
        menu.addItem(formatRoot)

        menu.addItem(.separator())

        let shortcutMenu = NSMenu()
        for preset in HotkeyPreset.allCases {
            let item = NSMenuItem(title: preset.title, action: #selector(selectHotkeyPreset(_:)), keyEquivalent: "")
            item.representedObject = preset.rawValue
            item.state = (config.hotkeyPreset == preset) ? .on : .off
            item.target = self
            shortcutMenu.addItem(item)
        }
        let shortcutRoot = NSMenuItem(title: "Shortcut: \(shortcutLabel)", action: nil, keyEquivalent: "")
        shortcutRoot.submenu = shortcutMenu
        menu.addItem(shortcutRoot)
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
            title: "Save Copy (Same Folder as ⌘⇧4)",
            isOn: config.saveToDisk,
            action: #selector(toggleSaveToDisk)
        ))
        menu.addItem(toggleItem(
            title: "Shutter Sound",
            isOn: config.playSound,
            action: #selector(togglePlaySound)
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

        let openFolderItem = NSMenuItem(
            title: "Open Screenshots Folder…",
            action: #selector(openScreenshotsFolder),
            keyEquivalent: ""
        )
        openFolderItem.target = self
        menu.addItem(openFolderItem)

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
                title: "Grant Accessibility (Hotkey & Paste)…",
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
            let fp = ImageStyler.currentPhysicalFootprintMB()
            let memText = fp > 0
                ? String(format: "Footprint: %.1f MB", fp)
                : String(format: "RSS: %.1f MB", ImageStyler.currentResidentMB())
            let memItem = NSMenuItem(title: memText, action: nil, keyEquivalent: "")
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

    @objc private func selectAspectRatio(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String,
           let preset = AspectRatioPreset(rawValue: raw) {
            config.aspectRatio = preset
        }
    }

    @objc private func selectExportFormat(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String,
           let fmt = ExportFormat(rawValue: raw) {
            config.exportFormat = fmt
        }
    }

    @objc private func captureLastRegion() {
        guard !isCapturing, let rect = config.lastRegionRect else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            return
        }
        let scale = max(1.0, config.lastRegionScale)
        performCapture(target: CaptureTarget(kind: .region(quartzRect: rect, scaleFactor: scale)))
    }

    @objc private func openRecentCapture(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.open(url)
    }

    @objc private func selectHotkeyPreset(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let preset = HotkeyPreset(rawValue: raw) else { return }
        config.hotkeyPreset = preset
        if preset == .custom {
            let code = config.customKeyCode
            hotkey.configure(keyCode: code >= 0 ? code : nil, flags: CGEventFlags(rawValue: config.customModifiers))
        } else {
            hotkey.configure(preset: preset)
        }
        if preset != .disabled {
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

    @objc private func toggleSaveToDisk() {
        config.saveToDisk.toggle()
    }

    @objc private func togglePlaySound() {
        config.playSound.toggle()
    }

    @objc private func openScreenshotsFolder() {
        let dir = ScreenshotSaver.saveDirectory()
        NSWorkspace.shared.open(dir)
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
