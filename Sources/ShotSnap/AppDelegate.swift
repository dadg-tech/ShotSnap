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
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let temporaryPaste = TemporaryPaste(board: .general)

    private var statusItem: NSStatusItem?
    private let config = ConfigStore.shared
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
    private var clipClipboard = ClipClipboard(pasteboard: .general)
    private var temporaryClipExports: [URL] = []
    private var clipExport: Task<Void, Never>?
    private let pins = PinnedWindowManager()
    private let editor = QuickEditorController()
    private let previewFiles = TemporaryPreviewFileStore()
    private var isCapturing = false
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
        ClipRecorder.pruneTemporaryClips()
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
        temporaryPaste.finish()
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
        hotkey.onStopRecording = { [weak self] cancelled in
            Task { @MainActor [weak self] in self?.stopRecording(cancelled: cancelled) }
        }
        hotkey.onToggleWindowMode = { [weak self] in
            Task { @MainActor [weak self] in
                self?.hotkey.setCaptureMode(.standard)
                self?.overlay.toggleWindowMode()
            }
        }

        hotkey.onToggleClipMode = { [weak self] in
            Task { @MainActor [weak self] in
                self?.overlay.toggleClipMode()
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
        beginSelection(forClip: false, element: true)
    }

    @objc private func beginCapture() { beginSelection(forClip: false) }

    @objc private func beginClipSelection() { beginSelection(forClip: true) }

    private func beginSelection(forClip: Bool, element: Bool = false) {
        guard !isCapturing, !overlay.isActive else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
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
        Task { [weak self] in
            guard let self else { return }
            defer { resetRecording() }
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
        let delivery = await deliver(.clip(url), using: snapshot)
        for oldURL in temporaryClipExports { try? FileManager.default.removeItem(at: oldURL) }
        temporaryClipExports = savedURL == nil ? [url] : []
        recordingHUD.dismiss()
        let failed = delivery.failed || (snapshot.saveToDisk && savedURL == nil)
        guard snapshot.showPreview || snapshot.needsPersistentPreview || failed else { return }
        showClipPreview(clip, at: url, saved: savedURL != nil, config: snapshot, trim: nil,
                        storageLimited: storageLimited, copied: delivery.count != nil,
                        notice: delivery.notice ?? (failed ? "Не удалось сохранить" : nil), persistent: failed)
    }

    private func showClipPreview(_ clip: RecordedClip, at url: URL, saved: Bool, config snapshot: StyleConfig,
                                 trim: ClosedRange<TimeInterval>?, storageLimited: Bool = false, copied: Bool,
                                 notice: String? = nil, persistent: Bool = false) {
        let session = clip.session
        let label = notice ?? (storageLimited ? "Лимит записи" :
            (copied ? (saved ? "Сохранено и скопировано" : "Скопировано") : (saved ? "Сохранено" : "Клип готов")))
        let status = String(format: "%@ • %.1f s (%@)", label, clip.duration, clip.format.rawValue.uppercased())
        toast.show(
            displayID: session?.displayID,
            pngData: clip.pngData, width: clip.pixelWidth, height: clip.pixelHeight,
            statusText: status, currentTheme: snapshot.theme, cleanEnabled: snapshot.stripPostUI,
            sendLabel: config.pasteTargetName.isEmpty ? "Paste" : "Send → \(config.pasteTargetName)",
            hasSavedFile: true, clipURL: url, clipFormat: clip.format, fileSizeBytes: clip.fileSizeBytes,
            clipTrim: session.map { PreviewToast.Trim(sourceDuration: $0.duration, range: trim ?? 0...$0.duration) },
            persistent: persistent || snapshot.needsPersistentPreview,
            actions: PreviewToast.Actions(
                onSelectTheme: { [weak self] theme in
                    guard let session, theme != snapshot.theme else { return }
                    var next = snapshot
                    next.theme = theme
                    next.wallpaper = theme.usesWallpaper ? .current(displayID: session.displayID) : nil
                    self?.reexportClip(session, replacing: url, config: next, trim: trim)
                },
                onToggleClean: { [weak self] in
                    guard let session else { return }
                    var next = snapshot
                    next.stripPostUI.toggle()
                    next.autoTrimMargins = next.stripPostUI
                    self?.reexportClip(session, replacing: url, config: next, trim: trim)
                },
                onSend: { [weak self] in
                    guard let self else { return }
                    guard let expectedChangeCount = self.clipClipboard.copy(url) else { return }
                    let targetID = self.config.pasteTargetBundleID
                    Task {
                        if targetID.isEmpty {
                            HotkeyMonitor.postPasteCommand()
                        } else {
                            _ = await Self.activateAndPaste(bundleID: targetID, expectedChangeCount: expectedChangeCount)
                        }
                    }
                },
                onCopy: { [weak self] in self?.clipClipboard.copy(url) },
                onRevealInFinder: { NSWorkspace.shared.activateFileViewerSelecting([url]) },
                onOpenPreview: { [weak self] in
                    if NSWorkspace.shared.open(url) { self?.toast.dismiss() }
                },
                onToggleClipFormat: session.map { session in
                    { [weak self] in
                        var next = snapshot
                        next.clipFormat = snapshot.clipFormat.toggled
                        self?.reexportClip(session, replacing: url, config: next, trim: trim)
                    }
                },
                onTrim: { [weak self] range in
                    guard let session else { return }
                    self?.reexportClip(session, replacing: url, config: snapshot, trim: range)
                },
                onDismiss: { [weak self] in
                    self?.clipExport?.cancel()
                    self?.clipExport = nil
                }
            )
        )
    }

    private func reexportClip(_ session: ClipSession, replacing previousURL: URL, config snapshot: StyleConfig,
                              trim: ClosedRange<TimeInterval>?) {
        guard clipExport == nil else { return }
        let outputURL = session.exportURL(format: snapshot.clipFormat)
        let clipboardGeneration = snapshot.autoCopy ? clipClipboard.beginReplacement(of: previousURL) : nil
        toast.setClipEncoding(snapshot.clipFormat)
        clipExport = Task(priority: .userInitiated) { [weak self] in
            var savedURL: URL?
            var published = false
            defer {
                if !published || savedURL != nil { try? FileManager.default.removeItem(at: outputURL) }
                if !published, let savedURL { try? FileManager.default.removeItem(at: savedURL) }
                if !Task.isCancelled { self?.clipExport = nil }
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
                } else {
                    self.temporaryClipExports.append(outputURL)
                    // Leave the prior export available to recipients that are still reading it.
                    if self.temporaryClipExports.count > 2 {
                        try? FileManager.default.removeItem(at: self.temporaryClipExports.removeFirst())
                    }
                }
                let url = savedURL ?? outputURL
                let copied = self.clipClipboard.copyReplacement(url, ifUnchangedSince: clipboardGeneration)
                published = true
                self.showClipPreview(clip, at: url, saved: savedURL != nil, config: snapshot, trim: trim, copied: copied)
            } catch {
                if !Task.isCancelled { self?.toast.setClipEncoding(nil, error: true) }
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

                let delivery = await self.deliver(.image(styled), using: snapshot, cleanupPending: waiting)
                session.clipboard.changeCount = delivery.count
                session.autoCopy = snapshot.autoCopy
                let elapsedMs = Self.elapsedMilliseconds(since: t0)
                let label = delivery.notice ?? (delivery.count != nil ? "Скопировано" : "Снимок готов")
                let statusText = String(format: "%@ • %.0f мс", label, elapsedMs)
                session.persistent = snapshot.needsPersistentPreview || delivery.failed

                // With no other destination, confirm the save before dropping the
                // only in-memory result. A failed write leaves a usable preview.
                let saveOnly = snapshot.saveToDisk && !snapshot.showPreview && !snapshot.autoCopy && !snapshot.autoPaste
                if saveOnly {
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
                    self.lastCaptureStatusText = saveOnly ? "Не удалось сохранить" : statusText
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
                if snapshot.saveToDisk && !saveOnly {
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
                        if let self, self.lastShot != nil,
                           self.currentSavedURL != nil, self.captureID == session.captureID,
                           self.renderGeneration == gen, self.publishedRenderGeneration == gen {
                            self.presentPreviewToast(
                                styled: styled,
                                statusText: "Сохранено • \(self.lastCaptureStatusText)",
                                theme: snapshot.theme,
                                cleanEnabled: canCleanNow,
                                hasSavedFile: true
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

    private func canUpdateClipboard(_ session: CaptureSaveSession, generation: Int) -> Bool {
        session === saveSession && session.autoCopy && !shouldDeferAutomaticRerender && (session.cleanupEnabled) &&
            session.clipboard.owns(generation, currentCount: NSPasteboard.general.changeCount)
    }

    private func replaceDismissedClipboard(
        _ styled: ImageStyler.StyledResult, session: CaptureSaveSession, generation: Int
    ) {
        guard canUpdateClipboard(session, generation: generation) else { return }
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
        session.lastTask = Task { @MainActor [weak self] in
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
                        self.lastCaptureStatusText = "Cleanup failed • Raw"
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
        let sendLabel = config.pasteTargetName.isEmpty ? "Paste" : "Send → \(config.pasteTargetName)"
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
                onSelectTheme: { [weak self] newTheme in
                    guard let self else { return }
                    guard var style = self.lastStyleConfig, let shot = self.lastShot else { return }
                    style.theme = newTheme
                    if self.config.playSound { SoundEffects.playTick() }
                    self.rerenderLastShot(overrideSnapshot: shot.resolveWallpaper(in: style))
                },
                onToggleClean: { [weak self] in
                    guard let self else { return }
                    self.lastCleanEnabled.toggle()
                    self.lastCaptureTrimEnabled = self.lastCleanEnabled
                    self.saveSession?.cleanupEnabled = self.lastCleanEnabled
                    if self.config.playSound { SoundEffects.playTick() }
                    self.rerenderLastShot()
                },
                onSend: { [weak self] in
                    guard let self, let data = self.lastStyledPNG else { return }
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setData(data, forType: NSPasteboard.PasteboardType(self.lastStyledType.identifier))
                    let expectedChangeCount = pb.changeCount
                    self.saveSession?.clipboard.changeCount = expectedChangeCount
                    if self.config.playSound { SoundEffects.playTick() }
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
                    if self.config.playSound { SoundEffects.playTick() }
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
                                if self.config.playSound { SoundEffects.playTick() }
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
                    if self.config.playSound { SoundEffects.playTick() }
                    self.toast.dismiss()
                },
                onEdit: { [weak self] in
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
                    let trimmedImage = trimState
                        ? ImageStyler.autoTrimUniformMargins(image: shot.image, scaleFactor: shot.scaleFactor)
                        : shot.image
                    let baseImage = cleanState && PostCleaner.isWarm
                        ? PostCleaner.cleanPost(from: trimmedImage, scaleFactor: shot.scaleFactor)
                        : trimmedImage
                    let scale = shot.scaleFactor
                    let displayID = shot.displayID
                    self.toast.dismiss()
                    self.editor.open(
                        image: baseImage,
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
        mutableSnapshot.stripPostUI = cleanEnabled && visionWarm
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

        let styleTask = Task.detached(priority: .userInitiated) {
            ImageStyler.styleAndEncode(
                image: shot.image,
                scaleFactor: shot.scaleFactor,
                config: snapshot
            )
        }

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
            guard let self, let styled else { return }
            // Register only after the provisional render finishes, so even an immediate
            // callback cannot overtake its clipboard write.
            if cleanEnabled && !visionWarm {
                self.cleanWhenVisionIsReady(
                    shot: shot, snapshot: snapshot, session: session, generation: gen, saveGen: saveGen
                )
            }
            guard self.captureID == myCaptureID, self.renderGeneration == gen, self.lastShot != nil else {
                if isAutomatic {
                    self.replaceDismissedClipboard(styled, session: session, generation: gen)
                }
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
            let shouldCopy = snapshot.autoCopy && session.clipboard.owns(gen, currentCount: pb.changeCount)
                && (!isAutomatic || self.canUpdateClipboard(session, generation: gen))
            if shouldCopy {
                pb.clearContents()
                pb.setData(styled.pngData, forType: NSPasteboard.PasteboardType(styled.mimeType.identifier))
                self.saveSession?.clipboard.changeCount = pb.changeCount
            }
            let label = shouldCopy ? "Скопировано" : "Снимок готов"
            let statusText = String(format: "%@ • %.0f ms", label, ms)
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
    private static func activateTarget(_ bundleID: String) async -> Bool {
        if bundleID.isEmpty { return true }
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

        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID
    }

    private static func activateAndPaste(bundleID: String, expectedChangeCount: Int) async -> Bool {
        guard await activateTarget(bundleID), NSPasteboard.general.changeCount == expectedChangeCount else {
            return false
        }
        return HotkeyMonitor.postPasteCommand()
    }

    private enum Payload {
        case image(ImageStyler.StyledResult)
        case clip(URL)
    }

    private struct Delivery {
        var count: Int?
        var notice: String?
        var failed = false
    }

    private func deliver(_ payload: Payload, using config: StyleConfig, cleanupPending: Bool = false) async -> Delivery {
        guard config.autoCopy || config.autoPaste else { return Delivery() }
        let board = NSPasteboard.general
        let item: NSPasteboardWriting
        switch payload {
        case .image(let styled):
            let image = NSPasteboardItem()
            guard image.setData(styled.data, forType: .init(styled.mimeType.identifier)) else {
                return Delivery(notice: "Ошибка копирования", failed: true)
            }
            item = image
        case .clip(let url): item = url as NSURL
        }
        var result = Delivery()
        if config.autoCopy {
            switch payload {
            case .clip(let url):
                result.count = clipClipboard.copy(url)
            case .image:
                board.clearContents()
                if board.writeObjects([item]) { result.count = board.changeCount }
            }
            if result.count == nil { return Delivery(notice: "Ошибка копирования", failed: true) }
        }
        guard config.autoPaste else { return result }
        let target = config.pasteTargetBundleID
        let sent: Bool
        if !AXIsProcessTrusted() || !CaptureClipboard.allowsAutoPaste(enabled: config.autoPaste, cleanupPending: cleanupPending) {
            sent = false
        } else if let count = result.count {
            sent = await Self.activateAndPaste(bundleID: target, expectedChangeCount: count)
        } else {
            sent = await temporaryPaste.paste(item, prepare: { await Self.activateTarget(target) },
                                              send: { HotkeyMonitor.postPasteCommand() })
        }
        if sent { result.notice = "Вставка запрошена" }
        else if !AXIsProcessTrusted() { result.notice = "Нет доступа для вставки" }
        else if cleanupPending { result.notice = "Вставка отменена при очистке" }
        else if !target.isEmpty && NSWorkspace.shared.frontmostApplication?.bundleIdentifier != target {
            result.notice = "Цель вставки недоступна"
        } else { result.notice = "Буфер недоступен или изменён" }
        result.failed = !sent
        return result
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

        let recordItem = NSMenuItem(title: "Record Styled Clip…", action: #selector(beginClipSelection), keyEquivalent: "")
        recordItem.target = self
        menu.addItem(recordItem)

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

        let clipFormatMenu = NSMenu()
        for format in ClipFormat.allCases {
            let item = NSMenuItem(title: format.title, action: #selector(selectClipFormat(_:)), keyEquivalent: "")
            item.representedObject = format.rawValue
            item.state = config.clipFormat == format ? .on : .off
            item.target = self
            clipFormatMenu.addItem(item)
        }
        let clipFormatRoot = NSMenuItem(title: "Clip Format", action: nil, keyEquivalent: "")
        clipFormatRoot.submenu = clipFormatMenu
        menu.addItem(clipFormatRoot)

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

    @objc private func selectClipFormat(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let format = ClipFormat(rawValue: raw) else { return }
        if overlay.isActive {
            overlay.setClipFormat(format)
        } else {
            setClipFormat(format)
        }
    }

    private func setClipFormat(_ format: ClipFormat) {
        if config.clipFormat != format { config.clipFormat = format }
        toast.setClipFormat(format)
    }

    @objc private func captureLastRegion() {
        guard !isCapturing, !overlay.isActive, let rect = config.lastRegionRect else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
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
