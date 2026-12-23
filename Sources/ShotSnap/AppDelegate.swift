import AppKit
import ApplicationServices
import ServiceManagement
import UniformTypeIdentifiers
import os

struct CaptureClipboard {
    var generation = 0
    var changeCount: Int?

    func owns(_ render: Int, currentCount: Int) -> Bool {
        generation == render && changeCount == currentCount
    }

    static func allowsAutoPaste(enabled: Bool, cleanupPending: Bool) -> Bool {
        enabled && !cleanupPending
    }
}

@MainActor
private final class CaptureSaveSession {
    let captureID: Int
    var autoCopy = true
    var persistent = false
    var latestSaveGen = 0
    // The clipboard outlives the toast. Only a newer render or copy invalidates ownership.
    var clipboard = CaptureClipboard()
    var savedURL: URL?
    var savedRenderGen: Int?
    var lastTask: Task<URL?, Never>?

    var cleanupEnabled: Bool

    init(captureID: Int, cleanupEnabled: Bool) {
        self.cleanupEnabled = cleanupEnabled
        self.captureID = captureID
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private let deliveryService = CaptureDelivery(
        board: .general, permitted: { AXIsProcessTrusted() },
        prepare: { await AppDelegate.activateTarget($0) },
        send: { HotkeyMonitor.postPasteCommand(to: $0) }
    )

    private var statusItem: NSStatusItem?
    private let config: ConfigStore
    private let updater: AppUpdater
    private lazy var settings = SettingsModel(config: config, app: self, updater: updater)
    private var settingsWindow: SettingsWindow?
    private weak var mainUpdateMenuItem: NSMenuItem?

    init(config: ConfigStore = .shared) {
        self.config = config
        self.updater = AppUpdater(config: config)
        super.init()
    }

    private let hotkey = HotkeyMonitor()
    private let overlay = OverlayController()
    private let toast = PreviewToast()
    private let recordingHUD = RecordingHUD()
    private var recorder: ClipRecorder?
    private var recordingConfig: StyleConfig?
    private var recordingStartup: Task<Void, Never>?
    private var recordingTimeout: Task<Void, Never>?
    private var recordingOnlyTap = false
    private var lastCaptureTarget: CaptureTarget?
    private var lastStyleConfig: StyleConfig?
    private var temporaryClipExports = TemporaryClipFiles()
    private var clipExportID: UUID?
    private var clipExportTask: Task<Void, Never>?
    private var activeClipExportCount = 0
    private var pendingPhotoSaveCount = 0
    private var photoRenderTask: Task<ImageStyler.StyledResult?, Never>?
    private let pins = PinnedWindowManager()
    private let previewFiles = TemporaryPreviewFileStore()
    private var isCapturing = false
    private var isEncodingClip = false
    private var permissionPollTimer: Timer?
    // Preview state is released on dismissal. Pending cleanup owns its own snapshot.
    private var lastShot: CapturedShot?
    private var lastStyledPNG: Data?
    private var lastStyledType: UTType = .png
    private var lastStyledSize: (width: Int, height: Int) = (0, 0)
    private struct PendingVisionRerender {
        let captureID: Int
        let generation: Int
        let shot: CapturedShot
        let snapshot: StyleConfig
        let session: CaptureSaveSession
        let saveGen: Int?
    }

    private var lastCleanEnabled: Bool = true
    private var lastCaptureTrimEnabled: Bool = true
    private var lastCaptureStatusText = ""
    private var renderGeneration: Int = 0
    private var publishedRenderGeneration: Int?
    private var captureID: Int = 0
    private var saveSession: CaptureSaveSession?
    private var isOCRActive = false
    private var activeTargetedPasteCount = 0
    private var pendingVisionRerender: PendingVisionRerender?

    private var shouldDeferAutomaticRerender: Bool {
        isOCRActive || activeTargetedPasteCount > 0
    }

    private var currentSavedURL: URL? {
        guard let saveSession, saveSession.captureID == captureID,
              saveSession.savedRenderGen == renderGeneration else { return nil }
        return saveSession.savedURL
    }

    nonisolated private static let captureLog = Logger(subsystem: "tech.dadg.ShotSnap", category: "capture")

    static let knownChatApps: [(name: String, bundleID: String)] = [
        ("Telegram", "ru.keepcoder.Telegram"),
        ("Telegram Desktop", "com.tdesktop.Telegram"),
        ("Slack", "com.tinyspeck.slackmacgap"),
        ("Discord", "com.hnc.Discord"),
        ("Messages", "com.apple.MobileSMS"),
        ("WhatsApp", "net.whatsapp.WhatsApp"),
        ("Signal", "org.whispersystems.signal-desktop")
    ]

    func applicationDidFinishLaunching(_ notification: Notification) {
        ClipRecorder.pruneTemporaryClips()
        installMainMenu()
        setupStatusItem()
        setupCallbacks()
        setupUpdater()

        if config.interceptShortcut {
            startHotkeyIfPermitted()
            if !hotkey.isRunning {
                startPermissionPolling()
            }
        }
        updateStatusIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        updater.stop()
        deliveryService.finish()
        stopPermissionPolling()
        hotkey.stop()
        toast.dismiss()
        recordingHUD.dismiss()
        recordingStartup?.cancel()
        recordingTimeout?.cancel()
        ClipRecorder.cleanTemporaryClips()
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
        configureHotkey()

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
        hotkey.onStopRecording = { [weak self] cancelled in
            Task { @MainActor [weak self] in self?.stopRecording(cancelled: cancelled) }
        }
        hotkey.onToggleWindowMode = { [weak self] in
            Task { @MainActor [weak self] in
                self?.hotkey.setCaptureMode(.standard)
                self?.overlay.toggleWindowMode()
            }
        }

        hotkey.onEnterClipMode = { [weak self] in
            Task { @MainActor [weak self] in
                self?.overlay.enterClipMode()
            }
        }

        overlay.onClipFormatChanged = { [weak self] format in
            self?.setClipFormat(format)
        }
        overlay.onSelect = { [weak self] target, isClip in
            guard let self else { return }
            self.hotkey.setCaptureMode(.idle)
            if isClip {
                self.beginClipRecording(target: target, config: self.config.snapshot())
            } else {
                self.finishRecordingTap()
                self.performCapture(target: target)
            }
        }
        overlay.onCancel = { [weak self] in
            guard let self else { return }
            self.hotkey.setCaptureMode(.idle)
            self.finishRecordingTap()
            self.toast.restoreAfterCancellation()
        }
    }

    // AppKit supplies the window management commands, including Fn-Control-C.
    func installMainMenu() {
        let bar = NSMenu()
        let app = NSMenu(title: "ShotSnap")
        bar.addItem(withTitle: app.title, action: nil, keyEquivalent: "").submenu = app
        app.addItem(withTitle: localized("Настройки…", "Settings…"),
                    action: #selector(openSettings), keyEquivalent: ",").target = self
        let updateItem = app.addItem(withTitle: updateMenuTitle,
                                     action: #selector(checkForUpdatesFromMenu), keyEquivalent: "")
        updateItem.target = self
        updateItem.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        mainUpdateMenuItem = updateItem
        app.addItem(.separator())
        app.addItem(withTitle: localized("Завершить ShotSnap", "Quit ShotSnap"),
                    action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let window = NSMenu(title: localized("Окно", "Window"))
        bar.addItem(withTitle: window.title, action: nil, keyEquivalent: "").submenu = window
        window.addItem(withTitle: localized("Свернуть", "Minimize"),
                       action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: localized("Масштаб", "Zoom"),
                       action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: localized("Все окна на передний план", "Bring All to Front"),
                       action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.mainMenu = bar
        NSApp.windowsMenu = window
        DispatchQueue.main.async { [weak window] in
            guard let window, NSApp.windowsMenu === window else { return }
            window.prepareWindowCommands()
        }
    }

    func languageDidChange() {
        installMainMenu()
        settingsWindow?.title = localized("Настройки ShotSnap", "ShotSnap Settings")
        updateStatusIcon()
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let ready = CGPreflightScreenCaptureAccess() && (!config.interceptShortcut || hotkey.isRunning)
        let symbol = ready ? "camera.viewfinder" : "exclamationmark.triangle"
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: ready ? localized("Приложение ShotSnap готово", "ShotSnap Ready") : localized("ShotSnap требуются разрешения", "ShotSnap Needs Permissions"))
        icon?.isTemplate = true
        button.image = icon
        button.toolTip = ready ? "ShotSnap" : localized("ShotSnap — проверьте разрешения в настройках", "ShotSnap — check permissions in Settings")
        if settingsWindow?.isVisible == true { settings.objectWillChange.send() }
    }

    private func startHotkeyIfPermitted() {
        guard AXIsProcessTrusted() else {
            updateStatusIcon()
            return
        }
        configureHotkey()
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
        beginSelection(forClip: false, element: true)
    }

    @objc private func beginCapture() { beginSelection(forClip: false) }

    @objc private func beginClipSelection() { beginSelection(forClip: true) }

    private func beginSelection(forClip: Bool, element: Bool = false) {
        guard !isCapturing, !overlay.isActive else { return }
        guard CGPreflightScreenCaptureAccess() else {
            openScreenRecordingSettings()
            return
        }
        toast.hideForCapture()
        if !element && config.stripPostUI {
            // Warm Vision lazily while the user drags so post cleaning feels instant with 0 idle RAM.
            PostCleaner.warmUp()
        }
        startRecordingTapIfNeeded()
        hotkey.setCaptureMode(element ? .element : .standard)
        overlay.begin(forClip: forClip, clipFormat: config.clipFormat, element: element)
    }

    private func beginClipRecording(target: CaptureTarget, config snapshot: StyleConfig) {
        guard !isCapturing else { return }
        toast.hideForCapture()
        isCapturing = true
        let recorder = ClipRecorder(target: target, config: snapshot)
        self.recorder = recorder
        recordingConfig = snapshot
        startRecordingTapIfNeeded()
        hotkey.setRecording(true)
        let rectProvider: (() -> CGRect?)?
        if case .window = target.kind {
            rectProvider = { [weak self] in self?.recordingRect(for: target) }
        } else {
            rectProvider = nil
        }
        recordingHUD.show(
            format: snapshot.clipFormat,
            targetAppKitRect: recordingRect(for: target),
            targetRectProvider: rectProvider,
            onStop: { [weak self] in self?.stopRecording(cancelled: false) },
            onCancel: { [weak self] in self?.stopRecording(cancelled: true) }
        )

        recordingTimeout = Task { [weak self, weak recorder] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard let self, let recorder, self.recorder === recorder else { return }
            NSSound.beep()
            self.stopRecording(cancelled: true)
        }
        recordingStartup = Task { [weak self, recorder] in
            do {
                try await recorder.start(onStorageLimit: { [weak self, weak recorder] in
                    Task { @MainActor [weak self, weak recorder] in
                        guard let self, let recorder, self.recorder === recorder else { return }
                        self.stopRecording(cancelled: false, storageLimited: true)
                    }
                }, onFailure: { [weak self, weak recorder] _ in
                    Task { @MainActor [weak self, weak recorder] in
                        guard let self, let recorder, self.recorder === recorder else { return }
                        NSSound.beep()
                        self.stopRecording(cancelled: true)
                    }
                })
                guard let self, self.recorder === recorder else { return }
                recordingStartup = nil
                recordingTimeout?.cancel()
                recordingTimeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(ClipRecorder.limit)) } catch { return }
                    self?.stopRecording(cancelled: false)
                }
            } catch {
                guard let self, self.recorder === recorder else { return }
                NSSound.beep()
                self.resetRecording()
            }
        }
    }

    private func recordingRect(for target: CaptureTarget) -> CGRect? {
        switch target.kind {
        case let .region(quartzRect, _), let .element(quartzRect, _):
            return CaptureEngine.quartzToAppKit(quartzRect)
        case let .window(windowID, _):
            guard let windows = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
                  let bounds = windows.first?[kCGWindowBounds as String] as? NSDictionary,
                  let quartzRect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return CaptureEngine.quartzToAppKit(quartzRect)
        }
    }

    private func stopRecording(cancelled: Bool, storageLimited: Bool = false) {
        guard let recorder, let snapshot = recordingConfig else { return }
        if recordingStartup != nil && !storageLimited {
            resetRecording()
            return
        }
        recordingStartup = nil
        if cancelled { recordingHUD.dismiss() }
        else { recordingHUD.showEncoding(format: snapshot.clipFormat) }
        hotkey.setRecording(false)
        self.recorder = nil
        recordingTimeout?.cancel()
        if !cancelled { isEncodingClip = true }
        Task { [weak self] in
            guard let self else { return }
            defer {
                if !cancelled { self.isEncodingClip = false }
                self.resetRecording()
            }
            do {
                if let clip = try await recorder.stop(cancelled: cancelled) {
                    await presentRecordedClip(clip, config: snapshot, storageLimited: storageLimited)
                }
            } catch {
                NSSound.beep()
            }
        }
    }

    private func startRecordingTapIfNeeded() {
        if !hotkey.isRunning && AXIsProcessTrusted() {
            recordingOnlyTap = hotkey.start()
        }
    }

    private func finishRecordingTap() {
        if recordingOnlyTap && !config.interceptShortcut { hotkey.stop() }
        recordingOnlyTap = false
    }

    private func resetRecording() {
        recordingHUD.dismiss()
        hotkey.setRecording(false)
        finishRecordingTap()
        recordingTimeout?.cancel()
        recordingTimeout = nil
        recordingConfig = nil
        recorder = nil
        recordingStartup?.cancel()
        recordingStartup = nil
        isCapturing = false
        toast.restoreAfterCancellation()
    }

    private func presentRecordedClip(_ clip: RecordedClip, config snapshot: StyleConfig, storageLimited: Bool) async {
        toast.dismiss()
        captureID += 1
        renderGeneration += 1
        saveSession = nil
        let savedURL = snapshot.saveToDisk ? await Task.detached(priority: .userInitiated) {
            ScreenshotSaver.saveClip(from: clip.url)
        }.value : nil
        let url = savedURL ?? clip.url
        if savedURL != nil {
            try? FileManager.default.removeItem(at: clip.url)
            config.addRecentFilePath(url.path)
        }
        let delivery = await deliveryService.deliver(.clip(url), using: snapshot)
        if savedURL == nil {
            temporaryClipExports.track(url, preserving: deliveryService.clips.lastCopiedURL)
        }
        recordingHUD.dismiss()
        let failed = delivery.failed || (snapshot.saveToDisk && savedURL == nil)
        guard snapshot.showPreview || snapshot.needsPersistentPreview || failed else { return }
        showClipPreview(clip, at: url, saved: savedURL != nil, config: clip.session?.baseConfig ?? snapshot, trim: nil,
                        storageLimited: storageLimited, copied: delivery.count != nil,
                        notice: snapshot.saveToDisk && savedURL == nil ? localized("Не удалось сохранить", "Could not save") : delivery.notice, persistent: failed)
    }

    func showClipPreview(_ clip: RecordedClip, at url: URL, saved: Bool, config snapshot: StyleConfig,
                                 trim: ClosedRange<TimeInterval>?, storageLimited: Bool = false, copied: Bool,
                                 notice: String? = nil, persistent: Bool = false) {
        let session = clip.session
        let label = notice ?? (storageLimited ? localized("Лимит записи", "Recording limit reached") :
            (copied ? (saved ? localized("Сохранено и скопировано", "Saved and copied") : localized("Скопировано", "Copied")) : (saved ? localized("Сохранено", "Saved") : localized("Клип готов", "Clip ready"))))
        let status = String(format: localized("%@ • %.1f с (%@)", "%@ • %.1f s (%@)"), label, clip.duration, clip.format.rawValue.uppercased())
        toast.show(
            displayID: session?.displayID,
            pngData: clip.pngData, width: clip.pixelWidth, height: clip.pixelHeight,
            statusText: status, currentTheme: snapshot.theme, cleanEnabled: snapshot.stripPostUI,
            sendLabel: config.pasteTargetName.isEmpty ? localized("Вставить", "Paste") : localized("Вставить в \(config.pasteTargetName)", "Paste into \(config.pasteTargetName)"),
            hasSavedFile: true, clipURL: url, clipFormat: clip.format, fileSizeBytes: clip.fileSizeBytes,
            clipTrim: session.map { PreviewToast.Trim(session: $0, style: snapshot, range: trim ?? 0...$0.duration) },
            persistent: persistent || snapshot.needsPersistentPreview,
            actions: PreviewToast.Actions(
                appearance: session.map { session in
                    AppearanceRequest(style: snapshot, source: .clip(session, trim?.lowerBound ?? 0)) { [weak self] next in
                        self?.reexportClip(session, replacing: url, config: next, trim: trim, persistent: persistent)
                    }
                },
                ownsClipboard: { [weak self] in self?.deliveryService.clips.beginReplacement(of: url) != nil },
                onSend: { [weak self] in
                    guard let self, let expectedChangeCount = self.deliveryService.clips.copy(url) else { return }
                    let targetID = self.config.pasteTargetBundleID
                    Task {
                        if targetID.isEmpty {
                            HotkeyMonitor.postPasteCommand()
                        } else {
                            _ = await Self.activateAndPaste(bundleID: targetID, expectedChangeCount: expectedChangeCount)
                        }
                    }
                },
                onCopy: { [weak self] in self?.deliveryService.clips.copy(url) },
                onRevealInFinder: { NSWorkspace.shared.activateFileViewerSelecting([url]) },
                onOpenPreview: { [weak self] in
                    if NSWorkspace.shared.open(url) { self?.toast.dismiss() }
                },
                onToggleClipFormat: session.map { session in
                    { [weak self] in
                        var next = snapshot
                        next.clipFormat = snapshot.clipFormat.toggled
                        self?.reexportClip(session, replacing: url, config: next, trim: trim, persistent: persistent)
                    }
                },
                onTrim: { [weak self] range in
                    guard let session else { return }
                    self?.reexportClip(session, replacing: url, config: snapshot, trim: range, persistent: persistent)
                },
                onDismiss: { [weak self] in
                    // Closing the toast detaches it from an already accepted export.
                    self?.clipExportID = nil
                    self?.clipExportTask = nil
                }
            )
        )
    }

    private func reexportClip(_ session: ClipSession, replacing previousURL: URL, config snapshot: StyleConfig,
                              trim: ClosedRange<TimeInterval>?, persistent: Bool) {
        // New swatches supersede in-flight exports of the same preview.
        // Dismissing the preview detaches its accepted export instead.
        let priorExport = clipExportTask
        priorExport?.cancel()
        let exportID = UUID()
        let originalCapture = captureID
        clipExportID = exportID
        let outputURL = session.exportURL(format: snapshot.clipFormat)
        let clipboardGeneration = snapshot.autoCopy ? deliveryService.clips.beginReplacement(of: previousURL) : nil
        toast.setClipEncoding(snapshot.clipFormat)
        activeClipExportCount += 1
        clipExportTask = Task(priority: .userInitiated) { [weak self] in
            await priorExport?.value
            var savedURL: URL?
            var published = false
            defer {
                if !published || savedURL != nil { try? FileManager.default.removeItem(at: outputURL) }
                if !published, let savedURL { try? FileManager.default.removeItem(at: savedURL) }
                if self?.clipExportID == exportID {
                    self?.clipExportID = nil
                    self?.clipExportTask = nil
                }
                if let self { self.activeClipExportCount = max(0, self.activeClipExportCount - 1) }
            }
            do {
                let clip = try await ClipEncoder.encode(session: session, config: snapshot, to: outputURL, trim: trim)
                try Task.checkCancellation()
                if snapshot.saveToDisk {
                    savedURL = await Task.detached(priority: .userInitiated) {
                        ScreenshotSaver.saveClip(from: outputURL)
                    }.value
                    guard savedURL != nil else { throw ClipError.encodingFailed }
                }
                try Task.checkCancellation()
                guard let self else { return }
                if let savedURL {
                    self.config.addRecentFilePath(savedURL.path)
                }
                let url = savedURL ?? outputURL
                let copied = self.captureID == originalCapture &&
                    self.deliveryService.clips.copyReplacement(url, ifUnchangedSince: clipboardGeneration)
                if savedURL == nil {
                    self.temporaryClipExports.track(url, preserving: self.deliveryService.clips.lastCopiedURL)
                }
                published = true
                guard self.clipExportID == exportID else { return }
                self.showClipPreview(clip, at: url, saved: savedURL != nil, config: snapshot, trim: trim, copied: copied,
                                     persistent: persistent && !copied && savedURL == nil)
            } catch {
                if self?.clipExportID == exportID { self?.toast.setClipEncoding(nil, error: true) }
            }
        }
    }

    private func performCapture(target: CaptureTarget) {
        toast.hideForCapture()
        isCapturing = true
        let captureConfig = config.snapshot(forElement: target.isElement)
        let t0 = DispatchTime.now().uptimeNanoseconds

        if captureConfig.playSound {
            SoundEffects.playShutter()
        }

        Task { [weak self] in
            guard let self else { return }
            defer {
                self.isCapturing = false
                self.toast.restoreAfterCancellation()
            }
            do {
                let captureStart = DispatchTime.now().uptimeNanoseconds
                let shot = try await CaptureEngine.capture(
                    target: target,
                    includeCursor: captureConfig.includeCursor
                )
                let snapshot = shot.resolveWallpaper(in: captureConfig)
                Self.captureLog.debug("captureMs=\(Self.elapsedMilliseconds(since: captureStart), privacy: .public)")

                // Never auto-paste the provisional, uncleaned image. If a paste
                // was requested, wait for Vision before preparing a single result.
                if snapshot.stripPostUI && snapshot.autoPaste && !PostCleaner.isWarm {
                    _ = await withCheckedContinuation { continuation in
                        PostCleaner.warmUp { continuation.resume(returning: $0) }
                    }
                }
                let visionWarm = PostCleaner.isWarm
                let canCleanNow = snapshot.stripPostUI && visionWarm
                let waiting = snapshot.stripPostUI && !visionWarm
                var effectiveConfig = snapshot
                effectiveConfig.stripPostUI = canCleanNow
                let styleConfig = effectiveConfig
                let styleStart = DispatchTime.now().uptimeNanoseconds
                let styled = await Task.detached(priority: .userInitiated) {
                    ImageStyler.styleAndEncode(
                        image: shot.image,
                        scaleFactor: shot.scaleFactor,
                        config: styleConfig
                    )
                }.value
                Self.captureLog.debug("styleMs=\(Self.elapsedMilliseconds(since: styleStart), privacy: .public) visionWarm=\(visionWarm ? 1 : 0, privacy: .public)")
                guard let styled else { return }

                self.toast.dismiss()
                captureID += 1
                renderGeneration += 1
                let myCaptureID = captureID
                let gen = renderGeneration
                let session = CaptureSaveSession(captureID: myCaptureID, cleanupEnabled: snapshot.stripPostUI)
                saveSession = session
                publishedRenderGeneration = nil
                session.clipboard.generation = gen
                isOCRActive = false
                pendingVisionRerender = nil
                switch target.kind {
                case let .region(rect, scale), let .element(rect, scale):
                    config.lastRegionIsElement = target.isElement
                    config.lastRegionRect = rect
                    config.lastRegionScale = scale
                case .window: break
                }

                let delivery = await self.deliveryService.deliver(.image(styled), using: snapshot, cleanupPending: waiting)
                session.clipboard.changeCount = delivery.count
                session.autoCopy = snapshot.autoCopy
                let elapsedMs = Self.elapsedMilliseconds(since: t0)
                let label = delivery.notice ?? (delivery.count != nil ? localized("Скопировано", "Copied") : localized("Снимок готов", "Screenshot ready"))
                let statusText = String(format: localized("%@ • %.0f мс", "%@ • %.0f ms"), label, elapsedMs)
                session.persistent = snapshot.needsPersistentPreview || delivery.failed

                // A successful copy or paste does not imply the file was saved.
                // Confirm disk delivery before discarding a hidden capture.
                let confirmSave = snapshot.saveToDisk && !snapshot.showPreview && !session.persistent
                if confirmSave {
                    if let url = await Self.saveStyledImage(styled, format: snapshot.exportFormat) {
                        self.config.addRecentFilePath(url.path)
                        session.savedURL = url
                        session.savedRenderGen = gen
                        session.latestSaveGen = 1
                    } else {
                        session.persistent = true
                    }
                }
                if snapshot.showPreview || session.persistent {
                    self.lastShot = shot
                    self.lastCaptureTarget = target
                    self.lastStyleConfig = snapshot
                    self.lastStyledPNG = styled.pngData
                    self.lastStyledType = styled.mimeType
                    self.lastStyledSize = (styled.pixelWidth, styled.pixelHeight)
                    self.lastCleanEnabled = snapshot.stripPostUI
                    self.lastCaptureTrimEnabled = snapshot.autoTrimMargins
                    self.lastCaptureStatusText = confirmSave ? localized("Не удалось сохранить", "Could not save") : statusText
                    self.publishedRenderGeneration = gen
                    self.presentPreviewToast(
                        styled: styled,
                        statusText: self.lastCaptureStatusText,
                        theme: snapshot.theme,
                        cleanEnabled: canCleanNow,
                        hasSavedFile: false
                    )
                }

                var initialSaveGen: Int? = session.savedURL == nil ? nil : 1
                if snapshot.saveToDisk && !confirmSave {
                    let mySaveGen = 1
                    initialSaveGen = mySaveGen
                    session.latestSaveGen = mySaveGen
                    session.lastTask = Task { @MainActor [weak self] in
                        let savedURL = await Self.saveStyledImage(styled, format: snapshot.exportFormat)
                        if let savedURL {
                            self?.config.addRecentFilePath(savedURL.path)
                            if session.latestSaveGen == mySaveGen {
                                session.savedURL = savedURL
                                session.savedRenderGen = gen
                            }
                        }
                        if let self, self.lastShot != nil, self.captureID == session.captureID,
                           self.renderGeneration == gen, self.publishedRenderGeneration == gen {
                            if savedURL == nil { session.persistent = true }
                            self.presentPreviewToast(
                                styled: styled,
                                statusText: savedURL == nil ? localized("Не удалось сохранить", "Could not save") : localized("Сохранено • \(self.lastCaptureStatusText)", "Saved • \(self.lastCaptureStatusText)"),
                                theme: snapshot.theme,
                                cleanEnabled: canCleanNow,
                                hasSavedFile: savedURL != nil
                            )
                        }
                        return savedURL
                    }
                }

                if waiting {
                    self.cleanWhenVisionIsReady(
                        shot: shot,
                        snapshot: snapshot,
                        session: session,
                        generation: gen,
                        saveGen: initialSaveGen
                    )
                }

            } catch {
                NSSound.beep()
            }
        }
    }

    private func flushPendingVisionRerenderIfReady() {
        guard !shouldDeferAutomaticRerender, let pending = pendingVisionRerender else { return }
        pendingVisionRerender = nil
        if pending.captureID == captureID, pending.generation == renderGeneration,
           lastShot != nil, lastCleanEnabled, pending.session.cleanupEnabled {
            rerenderLastShot(isAutomatic: true, overrideSnapshot: pending.snapshot)
        } else {
            finishDismissedCleanup(pending)
        }
    }

    private func finishDismissedCleanup(_ pending: PendingVisionRerender) {
        guard pending.session.cleanupEnabled else { return }
        let needsSave = pending.snapshot.saveToDisk && pending.saveGen == pending.session.latestSaveGen
        guard needsSave || canUpdateClipboard(pending.session, generation: pending.generation) else { return }
        var cleanConfig = pending.snapshot
        cleanConfig.stripPostUI = true
        let styleConfig = cleanConfig
        let styleTask = Task.detached(priority: .userInitiated) {
            let styleStart = DispatchTime.now().uptimeNanoseconds
            let styled = ImageStyler.styleAndEncode(
                image: pending.shot.image,
                scaleFactor: pending.shot.scaleFactor,
                config: styleConfig
            )
            Self.captureLog.debug("styleMs=\(Self.elapsedMilliseconds(since: styleStart), privacy: .public) visionWarm=1")
            return styled
        }
        if needsSave {
            _ = enqueueSessionSave(
                session: pending.session, generation: nil, styleTask: styleTask,
                snapshot: cleanConfig, cleanEnabled: true
            )
        }
        Task { [weak self] in
            guard let styled = await styleTask.value else { return }
            self?.replaceDismissedClipboard(styled, session: pending.session, generation: pending.generation)
        }
    }

    private func canUpdateClipboard(_ session: CaptureSaveSession, generation: Int, automatic: Bool = true) -> Bool {
        session === saveSession && session.autoCopy &&
            (!automatic || (!shouldDeferAutomaticRerender && session.cleanupEnabled)) &&
            session.clipboard.owns(generation, currentCount: NSPasteboard.general.changeCount)
    }

    private func replaceDismissedClipboard(
        _ styled: ImageStyler.StyledResult, session: CaptureSaveSession, generation: Int, automatic: Bool = true
    ) {
        guard canUpdateClipboard(session, generation: generation, automatic: automatic) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(styled.pngData, forType: NSPasteboard.PasteboardType(styled.mimeType.identifier))
        session.clipboard.changeCount = pb.changeCount
    }

    private func enqueueSessionSave(
        session: CaptureSaveSession,
        generation: Int?,
        styleTask: Task<ImageStyler.StyledResult?, Never>,
        snapshot: StyleConfig,
        cleanEnabled: Bool
    ) -> Int {
        let priorTask = session.lastTask
        session.latestSaveGen += 1
        let mySaveGen = session.latestSaveGen
        pendingPhotoSaveCount += 1
        session.lastTask = Task { @MainActor [weak self] in
            defer {
                if let self { self.pendingPhotoSaveCount = max(0, self.pendingPhotoSaveCount - 1) }
            }
            let styled = await styleTask.value
            let priorURL = await priorTask?.value
            let existingURL = priorURL ?? session.savedURL
            guard let styled, session.latestSaveGen == mySaveGen else { return existingURL }

            let savedURL = await Self.saveStyledImage(
                styled,
                format: snapshot.exportFormat,
                overwriting: existingURL
            )
            let updatedURL = savedURL ?? existingURL
            if let savedURL, savedURL != existingURL {
                self?.config.replaceRecentFilePath(existingURL?.path, with: savedURL.path)
            }
            if session.latestSaveGen == mySaveGen {
                session.savedURL = updatedURL
                if let generation, savedURL != nil {
                    session.savedRenderGen = generation
                }
            }
            if let self, let generation, self.captureID == session.captureID,
               self.renderGeneration == generation, self.publishedRenderGeneration == generation,
               self.lastShot != nil, self.currentSavedURL != nil {
                self.presentPreviewToast(
                    styled: styled,
                    statusText: self.lastCaptureStatusText,
                    theme: snapshot.theme,
                    cleanEnabled: cleanEnabled,
                    hasSavedFile: true
                )
            }
            return updatedURL
        }
        return mySaveGen
    }

    private func cleanWhenVisionIsReady(
        shot: CapturedShot,
        snapshot: StyleConfig,
        session: CaptureSaveSession,
        generation: Int,
        saveGen: Int?
    ) {
        let pending = PendingVisionRerender(
            captureID: session.captureID,
            generation: generation,
            shot: shot,
            snapshot: snapshot,
            session: session,
            saveGen: saveGen
        )
        PostCleaner.warmUp { [weak self] success in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard success else {
                    if self.saveSession === session, self.renderGeneration == generation,
                       self.lastShot != nil {
                        self.lastCaptureStatusText = localized("Не удалось очистить снимок", "Could not clean up screenshot")
                        self.toast.showCleanupFailure()
                    }
                    return
                }
                if self.captureID == pending.captureID, self.renderGeneration == pending.generation,
                   self.lastShot != nil, self.lastCleanEnabled, session.cleanupEnabled {
                    if self.shouldDeferAutomaticRerender {
                        self.pendingVisionRerender = pending
                    } else {
                        self.rerenderLastShot(isAutomatic: true, overrideSnapshot: pending.snapshot)
                    }
                    return
                }
                self.finishDismissedCleanup(pending)
            }
        }
    }

    nonisolated private static func elapsedMilliseconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private static func saveStyledImage(
        _ styled: ImageStyler.StyledResult,
        format: ExportFormat,
        overwriting existingURL: URL? = nil
    ) async -> URL? {
        await Task.detached(priority: .userInitiated) {
            let start = DispatchTime.now().uptimeNanoseconds
            let url = ScreenshotSaver.save(
                pngData: styled.data,
                overwriting: existingURL,
                fileExtension: format.fileExtension
            )
            captureLog.debug("saveMs=\(elapsedMilliseconds(since: start), privacy: .public)")
            return url
        }.value
    }

    private func presentPreviewToast(
        styled: ImageStyler.StyledResult,
        statusText: String,
        theme: BackgroundTheme,
        cleanEnabled: Bool,
        hasSavedFile: Bool
    ) {
        let sendLabel = config.pasteTargetName.isEmpty ? localized("Вставить", "Paste") : localized("Вставить в \(config.pasteTargetName)", "Paste into \(config.pasteTargetName)")
        toast.show(
            displayID: lastShot?.displayID,
            pngData: styled.pngData,
            width: styled.pixelWidth,
            height: styled.pixelHeight,
            statusText: statusText,
            currentTheme: theme,
            cleanEnabled: cleanEnabled,
            sendLabel: sendLabel,
            hasSavedFile: hasSavedFile,
            clipFormat: config.clipFormat,
            fileSizeBytes: hasSavedFile ? Int64(styled.data.count) : nil,
            persistent: saveSession?.persistent ?? false,
            actions: PreviewToast.Actions(
                appearance: lastShot.map { shot in
                    var style = lastStyleConfig ?? config.snapshot()
                    style.stripPostUI = lastCleanEnabled
                    style.autoTrimMargins = lastCaptureTrimEnabled
                    return AppearanceRequest(style: style, source: .shot(shot, prepared: styled.prepared)) { [weak self] next in
                        guard let self else { return }
                        self.lastCleanEnabled = next.stripPostUI
                        self.lastCaptureTrimEnabled = next.autoTrimMargins
                        self.saveSession?.cleanupEnabled = next.stripPostUI
                        self.toast.setPhotoRendering(true)
                        self.rerenderLastShot(overrideSnapshot: next)
                    }
                },
                ownsClipboard: { [weak self] in
                    self?.saveSession?.clipboard.changeCount == NSPasteboard.general.changeCount
                },
                onSend: { [weak self] in
                    guard let self, let data = self.lastStyledPNG else { return }
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setData(data, forType: NSPasteboard.PasteboardType(self.lastStyledType.identifier))
                    let expectedChangeCount = pb.changeCount
                    self.saveSession?.clipboard.changeCount = expectedChangeCount
                    let targetID = self.config.pasteTargetBundleID
                    if targetID.isEmpty {
                        HotkeyMonitor.postPasteCommand()
                        return
                    }
                    self.activeTargetedPasteCount += 1
                    Task { @MainActor in
                        defer {
                            self.activeTargetedPasteCount = max(0, self.activeTargetedPasteCount - 1)
                            self.flushPendingVisionRerenderIfReady()
                        }
                        _ = await Self.activateAndPaste(
                            bundleID: targetID,
                            expectedChangeCount: expectedChangeCount
                        )
                    }
                },
                onCopy: { [weak self] in
                    guard let self, let data = self.lastStyledPNG else { return }
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setData(data, forType: NSPasteboard.PasteboardType(self.lastStyledType.identifier))
                    self.saveSession?.clipboard.changeCount = pb.changeCount
                },
                onRevealInFinder: { [weak self] in
                    guard let self, let url = self.currentSavedURL else { return }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                },
                onOpenPreview: { [weak self] in
                    guard let self else { return }
                    if let saved = self.currentSavedURL {
                        NSWorkspace.shared.open(saved)
                        self.toast.dismiss()
                    } else if let data = self.lastStyledPNG {
                        let ext = self.lastStyledType == .jpeg ? "jpg" : "png"
                        let captureID = self.captureID
                        let generation = self.renderGeneration
                        _ = self.previewFiles.openPreview(data: data, fileExtension: ext) { [weak self] opened in
                            if opened, let self, self.captureID == captureID,
                               self.renderGeneration == generation, self.lastShot != nil {
                                self.toast.dismiss()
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
                    let myCaptureID = self.captureID
                    let gen = self.renderGeneration
                    self.isOCRActive = true
                    Task.detached(priority: .userInitiated) {
                        let text = TextOCR.extractText(fromEncodedData: data)
                        await MainActor.run { [weak self] in
                            guard let self, self.captureID == myCaptureID,
                                  self.renderGeneration == gen, self.lastShot != nil else {
                                completion(false)
                                return
                            }
                            self.isOCRActive = false
                            if !text.isEmpty {
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.setString(text, forType: .string)
                            }
                            completion(!text.isEmpty)
                            self.flushPendingVisionRerenderIfReady()
                        }
                    }
                },
                onPin: { [weak self] in
                    guard let self, let data = self.lastStyledPNG else { return }
                    let size = self.lastStyledSize
                    self.pins.pin(pngData: data, pixelWidth: size.width, pixelHeight: size.height)
                    self.toast.dismiss()
                },
                onEdit: { [weak self, prepared = styled.prepared] in
                    guard let self, let shot = self.lastShot, let editorSession = self.saveSession else { return }
                    let editorCaptureID = self.captureID
                    let cleanState = self.lastCleanEnabled
                    let target = self.lastCaptureTarget
                    let trimState = self.lastCaptureTrimEnabled
                    let originalStyle = self.lastStyleConfig ?? shot.resolveWallpaper(in: self.config.snapshot())
                    var mutableEditConfig = originalStyle
                    mutableEditConfig.stripPostUI = false
                    mutableEditConfig.autoTrimMargins = false
                    let editConfig = mutableEditConfig
                    var markupConfig = originalStyle
                    markupConfig.stripPostUI = cleanState && PostCleaner.isWarm
                    markupConfig.autoTrimMargins = trimState
                    let baseImage = prepared?.matching(shot, trim: trimState, clean: markupConfig.stripPostUI)
                        ?? ImageStyler.prepare(image: shot.image, scale: shot.scaleFactor, config: markupConfig)
                    let scale = shot.scaleFactor
                    let displayID = shot.displayID
                    let anchor = self.toast.markupAnchor(style: editConfig, scale: scale)
                    self.toast.dismiss()
                    self.toast.markup.open(
                        image: baseImage, anchor: anchor,
                        onDone: { [weak self] annotatedImage in
                            guard let self else { return }
                            let editedShot = CapturedShot(image: annotatedImage, scaleFactor: scale, displayID: displayID)
                            guard self.captureID == editorCaptureID else {
                                // A newer capture replaced the UI, but the user committed this redaction/edit
                                // for the prior capture: overwrite if saving is still enabled or A already has a file/save.
                                guard editConfig.saveToDisk || editorSession.latestSaveGen > 0 else { return }
                                var commitConfig = editConfig
                                commitConfig.saveToDisk = true
                                let styleConfig = commitConfig
                                let styleTask = Task.detached(priority: .userInitiated) {
                                    ImageStyler.styleAndEncode(
                                        image: editedShot.image,
                                        scaleFactor: editedShot.scaleFactor,
                                        config: styleConfig
                                    )
                                }
                                _ = self.enqueueSessionSave(
                                    session: editorSession,
                                    generation: nil,
                                    styleTask: styleTask,
                                    snapshot: styleConfig,
                                    cleanEnabled: false
                                )
                                return
                            }
                            self.lastShot = editedShot
                            self.lastCaptureTarget = target
                            // Edited image is already cleaned/trimmed; avoid re-cropping annotations.
                            self.lastCleanEnabled = false
                            self.lastCaptureTrimEnabled = false
                            self.rerenderLastShot(overrideSnapshot: editConfig)
                        },
                        onCancel: { [weak self] in
                            guard let self, self.captureID == editorCaptureID else { return }
                            self.lastShot = shot
                            self.lastCaptureTarget = target
                            self.lastCleanEnabled = cleanState
                            self.lastCaptureTrimEnabled = trimState
                            self.rerenderLastShot(overrideSnapshot: originalStyle)
                        }
                    )
                },
                onLive: lastCaptureTarget == nil ? nil : { [weak self] in
                    guard let self, let target = self.lastCaptureTarget,
                          let photoStyle = self.lastStyleConfig else { return }
                    self.beginClipRecording(target: target, config: self.config.snapshot().withAppearance(of: photoStyle))
                },
                onDismiss: { [weak self] in
                    guard let self, self.lastShot != nil else { return }
                    let pending = self.pendingVisionRerender
                    self.photoRenderTask = nil
                    self.lastCaptureTarget = nil
                    self.lastStyleConfig = nil
                    self.lastShot = nil
                    self.lastStyledPNG = nil
                    self.lastStyledType = .png
                    self.lastStyledSize = (0, 0)
                    self.lastCaptureStatusText = ""
                    self.publishedRenderGeneration = nil
                    self.isOCRActive = false
                    self.pendingVisionRerender = nil
                    self.renderGeneration += 1
                    if let pending {
                        self.finishDismissedCleanup(pending)
                    }
                }
            )
        )
    }

    private func rerenderLastShot(isAutomatic: Bool = false, overrideSnapshot: StyleConfig? = nil) {
        guard let shot = lastShot, let session = saveSession, session.captureID == captureID else { return }
        let baseSnapshot = overrideSnapshot ?? lastStyleConfig ?? shot.resolveWallpaper(in: config.snapshot())
        let cleanEnabled = lastCleanEnabled
        let visionWarm = PostCleaner.isWarm
        var mutableSnapshot = baseSnapshot
        // A confirmed edit must use the full draft, including cleanup, on the
        // first render. Only the initial capture may use a provisional image.
        mutableSnapshot.stripPostUI = cleanEnabled
        mutableSnapshot.autoTrimMargins = isAutomatic ? baseSnapshot.autoTrimMargins : lastCaptureTrimEnabled
        let snapshot = mutableSnapshot

        if isAutomatic && shouldDeferAutomaticRerender {
            pendingVisionRerender = PendingVisionRerender(
                captureID: captureID,
                generation: renderGeneration,
                shot: shot,
                snapshot: snapshot,
                session: session,
                saveGen: session.latestSaveGen > 0 ? session.latestSaveGen : nil
            )
            return
        }
        if !isAutomatic {
            isOCRActive = false
            pendingVisionRerender = nil
        }
        renderGeneration += 1
        let myCaptureID = captureID
        let gen = renderGeneration
        session.clipboard.generation = gen
        let t0 = DispatchTime.now().uptimeNanoseconds

        // At most one active full-size render and one latest choice. A running
        // CoreGraphics pass may finish, but a superseded choice never publishes.
        let priorRender = photoRenderTask
        priorRender?.cancel()
        let styleTask = Task.detached(priority: .userInitiated) { () -> ImageStyler.StyledResult? in
            _ = await priorRender?.value
            guard !Task.isCancelled else { return nil }
            return ImageStyler.styleAndEncode(image: shot.image, scaleFactor: shot.scaleFactor, config: snapshot)
        }
        photoRenderTask = styleTask

        // Register accepted saves synchronously so a dismissal or new capture during encoding
        // cannot drop a committed redaction/edit before it queues behind the prior save.
        let saveGen: Int? = snapshot.saveToDisk
            ? enqueueSessionSave(
                session: session,
                generation: gen,
                styleTask: styleTask,
                snapshot: snapshot,
                cleanEnabled: snapshot.stripPostUI
            )
            : nil

        Task { [weak self] in
            let styled = await styleTask.value
            let ms = Self.elapsedMilliseconds(since: t0)
            Self.captureLog.debug("styleMs=\(ms, privacy: .public) visionWarm=\(visionWarm ? 1 : 0, privacy: .public)")
            guard let self else { return }
            if self.captureID == myCaptureID, self.renderGeneration == gen { self.photoRenderTask = nil }
            guard let styled else {
                if !isAutomatic, self.captureID == myCaptureID, self.renderGeneration == gen {
                    self.toast.setPhotoRendering(false)
                }
                return
            }
            guard self.captureID == myCaptureID, self.renderGeneration == gen, self.lastShot != nil else {
                self.replaceDismissedClipboard(styled, session: session, generation: gen, automatic: isAutomatic)
                return
            }
            if isAutomatic && self.shouldDeferAutomaticRerender {
                self.pendingVisionRerender = PendingVisionRerender(
                    captureID: myCaptureID,
                    generation: gen,
                    shot: shot,
                    snapshot: snapshot,
                    session: session,
                    saveGen: saveGen
                )
                return
            }

            self.lastStyledPNG = styled.pngData
            self.lastStyledType = styled.mimeType
            self.lastStyledSize = (styled.pixelWidth, styled.pixelHeight)

            self.lastStyleConfig = snapshot
            let pb = NSPasteboard.general
            let shouldCopy = self.canUpdateClipboard(session, generation: gen, automatic: isAutomatic)
            if shouldCopy {
                pb.clearContents()
                pb.setData(styled.pngData, forType: NSPasteboard.PasteboardType(styled.mimeType.identifier))
                self.saveSession?.clipboard.changeCount = pb.changeCount
            }
            let label = shouldCopy ? localized("Скопировано", "Copied") : localized("Снимок готов", "Screenshot ready")
            let statusText = String(format: localized("%@ • %.0f мс", "%@ • %.0f ms"), label, ms)
            self.lastCaptureStatusText = statusText
            self.publishedRenderGeneration = gen
            self.presentPreviewToast(
                styled: styled,
                statusText: statusText,
                theme: snapshot.theme,
                cleanEnabled: snapshot.stripPostUI,
                hasSavedFile: self.currentSavedURL != nil
            )
        }
    }

    /// Brings a target chat app (e.g. Telegram) to front, waits for real activation,
    /// and posts ⌘V so the styled screenshot lands straight in the open chat box.
    @MainActor
    private static func activateTarget(_ bundleID: String) async -> pid_t? {
        if bundleID.isEmpty {
            guard let active = NSWorkspace.shared.frontmostApplication else { return nil }
            return active.processIdentifier != ProcessInfo.processInfo.processIdentifier ? active.processIdentifier : nil
        }
        let app: NSRunningApplication
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            app = running
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let openConfig = NSWorkspace.OpenConfiguration()
            openConfig.activates = true
            do {
                app = try await NSWorkspace.shared.openApplication(at: url, configuration: openConfig)
            } catch {
                return nil
            }
        } else {
            return nil
        }

        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier != bundleID {
            let activated = await waitForActivation(app: app, timeoutSeconds: 1.5)
            guard activated else { return nil }
            // Give the chat app's composer a moment to accept keyboard paste.
            try? await Task.sleep(for: .milliseconds(120))
        }

        guard let active = NSWorkspace.shared.frontmostApplication, active.bundleIdentifier == bundleID else { return nil }
        return active.processIdentifier
    }

    private static func activateAndPaste(bundleID: String, expectedChangeCount: Int) async -> Bool {
        guard let pid = await activateTarget(bundleID), NSPasteboard.general.changeCount == expectedChangeCount else {
            return false
        }
        return HotkeyMonitor.postPasteCommand(to: pid)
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
        // The After Capture submenu shares our highlight delegate.
        guard menu.supermenu == nil else { return }
        if config.interceptShortcut && !hotkey.isRunning { startHotkeyIfPermitted() }
        populateMenu(menu)
    }

    func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        @discardableResult
        func command(_ title: String, _ symbol: String, _ selector: Selector?,
                     _ key: String = "", _ flags: NSEvent.ModifierFlags = .command,
                     in destination: NSMenu = menu) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            item.target = self
            item.keyEquivalentModifierMask = flags
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.image?.isTemplate = true
            destination.addItem(item)
            return item
        }

        let shortcut = config.captureKey
        command(localized("Снять область", "Capture Area"), "viewfinder", #selector(beginCapture), shortcut.character,
                NSEvent.ModifierFlags(rawValue: UInt(shortcut.flags.rawValue)))
        command(localized("Снять элемент", "Capture Element"), "cursorarrow.rays", #selector(beginElementCapture),
                config.interceptShortcut ? "2" : "", [.command, .option, .shift])
        command(localized("Записать клип…", "Record Clip…"), "record.circle", #selector(beginClipSelection))
        if config.lastRegionRect != nil {
            command(localized("Повторить захват", "Repeat Capture"), "arrow.clockwise", #selector(captureLastRegion))
        }
        menu.addItem(.separator())
        let paths = config.recentFilePaths.filter { FileManager.default.fileExists(atPath: $0) }
        if !paths.isEmpty {
            let recent = NSMenu()
            for path in paths {
                let item = NSMenuItem(title: URL(fileURLWithPath: path).lastPathComponent,
                                      action: #selector(openRecentCapture(_:)), keyEquivalent: "")
                item.representedObject = path
                item.target = self
                recent.addItem(item)
            }
            command(localized("Недавние снимки и клипы", "Recent Captures"), "clock", nil).submenu = recent
        }
        command(localized("Открыть папку снимков", "Open Captures Folder"), "folder", #selector(openScreenshotsFolder))
        menu.addItem(.separator())
        let afterCapture = NSMenu(title: SettingsSection.delivery.title)
        afterCapture.autoenablesItems = false
        command(afterCapture.title, "checklist", nil).submenu = afterCapture
        afterCapture.delegate = self
        for action in CaptureAction.allCases {
            let item = afterCapture.addItem(withTitle: action.title, action: #selector(toggleFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.view = MenuSwitchRow(action, model: settings)
        }
        afterCapture.addItem(.separator())
        command(localized("Настройки после съёмки…", "After Capture Settings…"), "gearshape",
                #selector(openAfterCaptureSettings), in: afterCapture)
        let updateItem = command(updateMenuTitle, "arrow.triangle.2.circlepath", #selector(checkForUpdatesFromMenu))
        updateItem.isEnabled = !updater.isBusy
        command(localized("Настройки…", "Settings…"), "gearshape", #selector(openSettings), ",")
        command(localized("Завершить ShotSnap", "Quit ShotSnap"), "power", #selector(quit), "q")
    }

    // MARK: - Updates

    private var isCaptureWorkflowActive: Bool {
        isCapturing || isOCRActive || overlay.isActive || recorder != nil || recordingStartup != nil ||
            isEncodingClip || activeClipExportCount > 0 || photoRenderTask != nil || pendingPhotoSaveCount > 0
    }

    private var updateMenuTitle: String {
        switch updater.state {
        case let .available(release):
            return localized("Доступно обновление: v\(release.version)…", "Update Available: v\(release.version)…")
        case let .downloading(release):
            return localized("Загрузка обновления v\(release.version)…", "Downloading Update v\(release.version)…")
        case let .installing(release):
            return localized("Установка обновления v\(release.version)…", "Installing Update v\(release.version)…")
        case .checking:
            return localized("Проверка обновлений…", "Checking for Updates…")
        default:
            return localized("Проверить обновления…", "Check for Updates…")
        }
    }

    private func setupUpdater() {
        updater.onUpdateAvailable = { [weak self] release in
            self?.presentUpdateAvailableAlert(for: release)
        }
        updater.onInstallError = { [weak self] release, message in
            self?.presentUpdateInstallError(for: release, message: message)
        }
        updater.canPresentUpdate = { [weak self] in
            guard let self else { return false }
            return !self.isCaptureWorkflowActive
        }
        updater.isWorkflowBusy = { [weak self] in
            self?.isCaptureWorkflowActive ?? false
        }
        updater.onStateChange = { [weak self] in
            guard let self else { return }
            self.mainUpdateMenuItem?.title = self.updateMenuTitle
            self.mainUpdateMenuItem?.isEnabled = !self.updater.isBusy
        }
        updater.startAutomaticChecks()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(checkForUpdatesFromMenu) {
            return !updater.isBusy
        }
        return true
    }

    @objc private func checkForUpdatesFromMenu() {
        switch updater.state {
        case let .available(release):
            presentUpdateAvailableAlert(for: release)
        case .checking, .downloading, .installing:
            break
        default:
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.updater.checkForUpdates()
                self.presentManualUpdateResult()
            }
        }
    }

    func presentManualUpdateResult() {
        guard !isCaptureWorkflowActive else { return }
        switch updater.state {
        case let .available(release):
            presentUpdateAvailableAlert(for: release)
        case let .upToDate(version, _):
            let alert = NSAlert()
            alert.messageText = localized("У вас последняя версия ShotSnap", "ShotSnap Is Up to Date")
            alert.informativeText = String(format: localized("Установлена версия %@.", "You’re running version %@."), "v\(version)")
            alert.addButton(withTitle: localized("ОК", "OK"))
            present(alert)
        case let .error(message):
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = localized("Не удалось проверить обновления", "Could Not Check for Updates")
            alert.informativeText = message
            alert.addButton(withTitle: localized("ОК", "OK"))
            present(alert)
        default:
            break
        }
    }

    private func presentUpdateInstallError(for release: ReleaseInfo, message: String) {
        guard settingsWindow?.isVisible != true else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = localized("Не удалось установить обновление", "Could Not Install Update")
        alert.informativeText = message
        alert.addButton(withTitle: localized("ОК", "OK"))
        alert.addButton(withTitle: localized("Открыть релиз", "Open Release"))
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn {
            NSWorkspace.shared.open(release.htmlURL)
        }
    }

    private func presentUpdateAvailableAlert(for release: ReleaseInfo) {
        guard !isCaptureWorkflowActive else { return }
        let alert = NSAlert()
        alert.messageText = String(format: localized("Доступно обновление ShotSnap %@", "ShotSnap %@ Is Available"), "v\(release.version)")
        let canInstall = UpdateInstaller.canInstallInPlace(bundleURL: updater.bundleURL)
        let eligibility = canInstall
            ? localized("ShotSnap загрузит обновление, проверит SHA-256 и установит его на месте, после чего перезапустится.", "ShotSnap will download the update, verify its SHA-256 checksum, install it in place, and relaunch.")
            : localized("Автоматическая установка недоступна для этой копии приложения. Откроется страница релиза на GitHub.", "Automatic installation is unavailable for this copy of the app. The GitHub release page will open instead.")
        let notes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        alert.informativeText = notes.isEmpty ? eligibility : "\(eligibility)\n\n\(notes)"
        alert.addButton(withTitle: canInstall ? localized("Установить обновление", "Install Update") : localized("Открыть релиз", "Open Release"))
        alert.addButton(withTitle: localized("Пропустить версию", "Skip This Version"))
        alert.addButton(withTitle: localized("Позже", "Later"))
        NSApp.activate()
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            updater.install(release)
        case .alertSecondButtonReturn:
            updater.skip(release)
        default:
            break
        }
    }

    private func present(_ alert: NSAlert) {
        NSApp.activate()
        alert.runModal()
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for row in menu.items {
            (row.view as? MenuSwitchRow)?.highlight(row === item)
        }
    }

    @objc private func toggleFromMenu(_ item: NSMenuItem) {
        (item.view as? MenuSwitchRow)?.toggle()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let settingsWindow, settingsWindow.isMiniaturized else { return true }
        settingsWindow.present()
        return false
    }

    @objc private func openAfterCaptureSettings() {
        settings.section = .delivery
        openSettings()
    }

    @objc private func openSettings() {
        if settingsWindow == nil { settingsWindow = SettingsWindow(model: settings) }
        settings.objectWillChange.send()
        settingsWindow?.present()
    }

    func setClipFormat(_ format: ClipFormat) {
        if config.clipFormat != format {
            settings.objectWillChange.send()
            config.clipFormat = format
            if overlay.isActive { overlay.setClipFormat(format) }
        }
        toast.setClipFormat(format)
    }

    @objc private func captureLastRegion() {
        guard !isCapturing, !overlay.isActive, let rect = config.lastRegionRect else { return }
        guard CGPreflightScreenCaptureAccess() else {
            openScreenRecordingSettings()
            return
        }
        if !config.lastRegionIsElement && config.stripPostUI {
            PostCleaner.warmUp()
        }
        let scale = max(1.0, config.lastRegionScale)
        let kind: CaptureTarget.Kind = config.lastRegionIsElement
            ? .element(quartzRect: rect, scaleFactor: scale)
            : .region(quartzRect: rect, scaleFactor: scale)
        performCapture(target: CaptureTarget(kind: kind))
    }

    @objc private func openRecentCapture(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.open(url)
    }

    var shortcutsActive: Bool { hotkey.isRunning && hotkey.isEnabled }

    private func configureHotkey() {
        let key = config.captureKey
        hotkey.configure(keyCode: key.code, flags: key.flags)
    }

    func pauseHotkeys() { hotkey.isEnabled = false }

    func applyHotkeys() {
        configureHotkey()
        if config.interceptShortcut {
            startHotkeyIfPermitted()
            if !hotkey.isRunning { startPermissionPolling() }
        } else {
            stopPermissionPolling()
            hotkey.stop()
        }
        updateStatusIcon()
    }

    func chooseCustomTargetApp() {
        let panel = NSOpenPanel()
        panel.title = localized("Выберите приложение для вставки", "Choose an App to Paste Into")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        NSApp.activate()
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

    @objc private func openScreenshotsFolder() {
        let dir = ScreenshotSaver.saveDirectory()
        NSWorkspace.shared.open(dir)
    }

    func toggleLaunchAtLogin() {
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

    func openScreenRecordingSettings() {
        CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func openAccessibilitySettings() {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        AXIsProcessTrustedWithOptions(opts)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func openInputMonitoringSettings() {
        CGRequestListenEventAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
