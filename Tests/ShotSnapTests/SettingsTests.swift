import AppKit
import Carbon.HIToolbox
import XCTest
@testable import ShotSnap

final class SettingsTests: XCTestCase {
    @MainActor
    func testRecordingPanelAndExportSharePreviewStyle() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        let app = NSApplication.shared
        let hud = RecordingHUD()
        defer { hud.dismiss() }
        for format in ClipFormat.allCases {
            hud.show(format: format, targetAppKitRect: nil, onStop: {}, onCancel: {})
            let root = try XCTUnwrap(app.windows.first {
                $0.isVisible && $0.contentView?.bounds.size == RecordingHUD.panelSize
            }?.contentView)
            let row = try XCTUnwrap(root.subviews.last)
            let labels = (row.subviews + row.subviews.flatMap(\.subviews)).compactMap { $0 as? NSTextField }
            let timer = try XCTUnwrap(labels.first { $0.stringValue == "0:00" })
            let badge = try XCTUnwrap(labels.first { $0.stringValue == format.rawValue.uppercased() })
            XCTAssertEqual(timer.font?.pointSize, NSFont.systemFontSize)
            XCTAssertEqual(badge.font?.pointSize, NSFont.systemFontSize)
            XCTAssertEqual(badge.superview?.frame.height, 24)
            XCTAssertEqual(badge.superview?.frame.midY, row.bounds.midY)
            let buttons = row.subviews.compactMap { $0 as? GlassButton }
            XCTAssertEqual(buttons.map(\.symbolName), ["stop.fill", "xmark"])
            XCTAssertEqual(buttons.map(\.cornerRadius), [8, 12])
            XCTAssertTrue(buttons.allSatisfy { $0.bounds.height == 24 && row.bounds.contains($0.frame) })
            let background = Array(root.subviews.dropLast())
            hud.showEncoding(format: format)
            XCTAssertEqual(root.layer?.cornerRadius, 16)
            XCTAssertEqual(Array(root.subviews.dropLast()), background)
            XCTAssertTrue(row.subviews.contains { $0 is NSProgressIndicator })
            XCTAssertFalse(row.subviews.contains { $0 is GlassButton })
            hud.dismiss()
        }
    }

    func testLanguageResolution() {
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["ru-RU", "en"]), .ru)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["fr", "en-GB", "ru"]), .en)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["ja"]), .en)
        XCTAssertEqual(AppLanguage.ru.resolved(preferred: ["en"]), .ru)
        XCTAssertEqual(AppLanguage.en.resolved(preferred: ["ru"]), .en)
    }

    @MainActor
    func testLanguageChoiceUpdatesMenuAndPersists() {
        _ = NSApplication.shared
        let original = AppLanguage.preference
        defer { AppLanguage.preference = original }
        let model = SettingsModel(config: ConfigStore())
        let app = AppDelegate()
        let menu = NSMenu()
        for (language, title) in [(AppLanguage.ru, "Записать клип…"), (.en, "Record Clip…")] {
            model.language = language
            app.populateMenu(menu)
            XCTAssertEqual(menu.items[2].title, title)
            XCTAssertEqual(SettingsModel(config: ConfigStore()).language, language)
        }
    }

    @MainActor
    func testFreshInstallIsTransparentAndExplicitThemeSurvivesReload() throws {
        let suite = "ShotSnapTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = ConfigStore(defaults: defaults)
        XCTAssertEqual(config.snapshot().theme, .clean)
        XCTAssertEqual(config.snapshot(forElement: true).theme, .clean)
        XCTAssertEqual(config.snapshot().padding, .balanced)
        config.theme = .ocean
        XCTAssertEqual(ConfigStore(defaults: defaults).snapshot().theme, .ocean)
    }

    func testRGBPanelStaysOnTheOwnerDisplay() {
        let size = CGSize(width: 312, height: 420)
        for origin in [CGPoint(x: -1440, y: 100), CGPoint(x: 1850, y: -1080), .zero] {
            let display = CGRect(origin: origin, size: CGSize(width: 1440, height: 860))
            for x in [display.minX, display.midX - 450, display.maxX - 900] {
                let window = CGRect(x: x, y: display.minY, width: 900, height: 640)
                let anchor = CGRect(x: window.maxX - 80, y: window.minY + 96, width: 40, height: 20)
                let point = ColorPanelPosition.origin(size: size, owner: window, anchor: anchor, visible: display)
                XCTAssertTrue(display.contains(CGRect(origin: point, size: size)))
            }
        }
    }

    @MainActor
    func testMenuOrderSwitchesAndConditionalRows() throws {
        _ = NSApplication.shared
        let suite = "ShotSnapTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = ConfigStore(defaults: defaults)
        let app = AppDelegate(config: config)
        let menu = NSMenu()
        app.populateMenu(menu)
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), [
            localized("Снять область", "Capture Region"), localized("Снять элемент", "Capture Element"), localized("Записать клип…", "Record Clip…"), localized("После съёмки", "After Capture"),
            localized("Копировать в буфер", "Copy to Clipboard"), localized("Сохранять файл", "Save File"), localized("Показывать превью", "Show Preview"),
            localized("Открыть папку", "Open Folder"), localized("Настройки…", "Settings…"), localized("Выйти", "Quit")
        ])
        XCTAssertEqual(menu.items.filter(\.isSeparatorItem).count, 3)
        XCTAssertEqual(menu.items[0].keyEquivalent, "2")
        XCTAssertEqual(menu.items[0].keyEquivalentModifierMask, [.command, .shift])
        XCTAssertEqual(menu.items[1].keyEquivalentModifierMask, [.command, .option, .shift])
        XCTAssertEqual(menu.items.compactMap { $0.view as? MenuSwitchRow }.count, 3)
        for item in menu.items where item.action != nil && item.view == nil {
            XCTAssertNotNil(item.image, item.title)
        }
        let copy = try XCTUnwrap(menu.item(withTitle: localized("Копировать в буфер", "Copy to Clipboard"))?.view as? MenuSwitchRow)
        let save = try XCTUnwrap(menu.item(withTitle: localized("Сохранять файл", "Save File"))?.view as? MenuSwitchRow)
        let selection = try XCTUnwrap(copy.subviews.compactMap { $0 as? NSVisualEffectView }.first)
        XCTAssertEqual(selection.material, .selection)
        copy.highlight(true)
        XCTAssertFalse(selection.isHidden)
        copy.highlight(false)
        XCTAssertTrue(selection.isHidden)
        copy.toggle()
        save.toggle()
        let reloaded = ConfigStore(defaults: defaults)
        XCTAssertFalse(reloaded.autoCopy)
        XCTAssertFalse(reloaded.saveToDisk)
        XCTAssertTrue(reloaded.showPreview)
        XCTAssertTrue(reloaded.autoPaste)
        config.lastRegionRect = CGRect(x: 22, y: 16, width: 180, height: 112)
        config.recentFilePaths = [#filePath, "/nonexistent/\(UUID().uuidString)"]
        config.hotkeyPreset = .disabled
        app.populateMenu(menu)
        XCTAssertEqual(menu.items[3].title, localized("Повторить захват", "Repeat Capture"))
        XCTAssertEqual(menu.items.compactMap(\.submenu).count, 1)
        XCTAssertEqual(menu.item(withTitle: localized("Недавние", "Recent"))?.submenu?.items.map(\.title), ["SettingsTests.swift"])
        XCTAssertTrue(menu.items.prefix(2).allSatisfy { $0.keyEquivalent.isEmpty })
        config.recentFilePaths = []
        app.populateMenu(menu)
        XCTAssertNil(menu.item(withTitle: localized("Недавние", "Recent")))
    }

    @MainActor
    func testShortcutResetAfterCustomAndDisabledPersistsAndLeavesOtherSettingsAlone() throws {
        let suite = "ShotSnapTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = ConfigStore(defaults: defaults)
        let settings = SettingsModel(config: config)
        config.autoCopy = false
        config.theme = .jade
        for preset in [HotkeyPreset.custom, .disabled, .optShift4] {
            config.customKeyCode = kVK_ANSI_K
            config.customKeyTitle = "k"
            config.customModifiers = CGEventFlags.maskControl.rawValue
            settings.chooseShortcut(preset)
            if preset == .custom {
                XCTAssertEqual(config.captureKey.code, kVK_ANSI_K)
                XCTAssertEqual(config.customShortcutLabel, "⌃K")
            }
            settings.resetShortcuts()
            let restored = ConfigStore(defaults: defaults)
            XCTAssertEqual(restored.hotkeyPreset, .cmdShift2)
            XCTAssertEqual(restored.captureKey.code, kVK_ANSI_2)
            XCTAssertEqual(restored.captureKey.flags, [.maskCommand, .maskShift])
            XCTAssertEqual(restored.customKeyCode, -1)
            XCTAssertEqual(restored.customModifiers, 0)
            XCTAssertEqual(restored.customKeyTitle, "")
            XCTAssertTrue(restored.interceptShortcut)
            XCTAssertFalse(restored.autoCopy)
            XCTAssertEqual(restored.theme, .jade)
        }
    }

    @MainActor
    func testSettingsTemporarilyUsesRegularActivationPolicy() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        let app = NSApplication.shared
        let original = app.activationPolicy()
        defer { app.setActivationPolicy(original) }
        XCTAssertTrue(app.setActivationPolicy(.accessory))
        let window = SettingsWindow(model: SettingsModel(config: ConfigStore()))
        defer { window.close() }
        window.present()
        for _ in 0..<100 where !window.isVisible { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(app.activationPolicy(), .regular)
        window.present()
        try await Task.sleep(for: .milliseconds(100))
        window.performClose(nil)
        XCTAssertEqual(app.activationPolicy(), .accessory)
        window.present()
        window.close()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(app.activationPolicy(), .accessory)
    }

    @MainActor
    func testFocusedWindowShortcuts() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        let app = NSApplication.shared
        let editor = QuickEditorController()
        let image = try XCTUnwrap(AppearanceSource.sample.prepare(ConfigStore().snapshot())).image
        editor.open(image: image, onDone: { _ in }, onCancel: {})
        let panel = try XCTUnwrap(app.windows.first { $0.delegate === editor })
        defer { panel.close() }
        func key(_ window: NSWindow, _ code: Int, _ text: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: UInt16(code)))
        }
        func verifyCenter(_ window: NSWindow) throws {
            let screen = try XCTUnwrap(window.screen)
            let size = window.frame.size
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 8, y: screen.visibleFrame.minY + 8))
            let before = window.frame
            XCTAssertFalse(window.handleCenterShortcut(try key(window, kVK_ANSI_C, "c", .control)))
            XCTAssertEqual(window.frame, before)
            window.sendEvent(try key(window, kVK_ANSI_C, "с", [.control, .function]))
            XCTAssertEqual(window.frame.midX, screen.visibleFrame.midX, accuracy: 1)
            XCTAssertEqual(window.frame.midY, screen.visibleFrame.midY, accuracy: 1)
            XCTAssertEqual(window.frame.size, size)
        }
        for _ in 0..<50 where !panel.isKeyWindow { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(panel.isKeyWindow)
        try verifyCenter(panel)
        let root = try XCTUnwrap(panel.contentView)
        root.layoutSubtreeIfNeeded()
        func find(_ view: NSView, _ symbol: String) -> GlassButton? {
            if let button = view as? GlassButton, button.symbolName == symbol { return button }
            for child in view.subviews {
                if let button = find(child, symbol) { return button }
            }
            return nil
        }
        let undo = try XCTUnwrap(find(root, "arrow.uturn.backward"))
        let redo = try XCTUnwrap(find(root, "arrow.uturn.forward"))
        let start = CGPoint(x: root.bounds.midX - 30, y: root.bounds.midY - 32)
        let end = CGPoint(x: start.x + 60, y: start.y + 45)
        for (type, point) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] {
            panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        XCTAssertTrue(undo.isEnabled)
        for character in ["z", "я"] {
            panel.sendEvent(try key(panel, kVK_ANSI_Z, character, .command))
            XCTAssertFalse(undo.isEnabled)
            XCTAssertTrue(redo.isEnabled)
            XCTAssertTrue(panel.performKeyEquivalent(with: try key(panel, kVK_ANSI_Z, character, [.command, .shift])))
            XCTAssertTrue(undo.isEnabled)
            XCTAssertFalse(redo.isEnabled)
        }
        panel.orderOut(nil)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertFalse(panel.handleCenterShortcut(try key(panel, kVK_ANSI_C, "c", [.control, .function])))
        XCTAssertFalse(panel.performKeyEquivalent(with: try key(panel, kVK_ANSI_Z, "z", .command)))
        XCTAssertTrue(undo.isEnabled)
    }

    @MainActor
    func testSettingsUsesSidebarAndBothEditorsFit() async throws {
        _ = NSApplication.shared
        let suite = "ShotSnapTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = ConfigStore(defaults: defaults)
        let model = SettingsModel(config: config)
        let window = SettingsWindow(model: model)
        defer { window.close() }
        let controller = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        XCTAssertEqual(controller.splitViewItems.count, 2)
        XCTAssertEqual(controller.splitViewItems.first?.behavior, .sidebar)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(controller.splitViewItems[1].viewController.view.bounds.width, 604)
        let request = AppearanceRequest(style: config.snapshot(), source: .sample) { _ in XCTFail() }
        let draft = AppearancePanel(anchor: window, request: request) { _ in }
        defer { draft.close() }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(draft.contentView).bounds.width, 600)
        for section in SettingsSection.allCases {
            model.section = section
            await Task.yield()
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertGreaterThanOrEqual(controller.splitViewItems[1].viewController.view.bounds.width, 604)
        }
    }

    @MainActor
    func testQuickPaletteAndActionLabels() throws {
        _ = NSApplication.shared
        let common: Set<BackgroundTheme> = [.clean, .graphite, .light, .iris, .apricot, .jade,
                                            .blackCherry, .wallpaper, .blurredWallpaper]
        for theme in BackgroundTheme.allCases {
            let palette = BackgroundTheme.quickPalette(current: theme)
            XCTAssertEqual(palette.count, 10)
            XCTAssertEqual(Array(palette.prefix(3)), [.clean, .wallpaper, .blurredWallpaper])
            XCTAssertEqual(Array(palette.prefix(9)), Array(BackgroundTheme.presets.prefix(9)))
            XCTAssertEqual(Set(palette).count, 10)
            XCTAssertTrue(common.isSubset(of: palette))
            XCTAssertTrue(palette.contains(theme))
        }
        for (name, title, width) in [("text.viewfinder", "OCR", 57.6), ("doc.on.clipboard", localized("Вставить", "Paste"), 134.0),
                                     ("slider.horizontal.3", localized("Оформление", "Appearance"), 124.0)] {
            let height = NSButton(title: title, target: nil, action: nil).intrinsicContentSize.height
            let button = GlassButton(frame: CGRect(x: 0, y: 0, width: width, height: height),
                                     title: title, symbolName: name,
                                     fontSize: title == "OCR" ? NSFont.smallSystemFontSize : NSFont.systemFontSize)
            button.layoutSubtreeIfNeeded()
            let icon = try XCTUnwrap(button.subviews.compactMap { $0 as? NSImageView }.first)
            let label = try XCTUnwrap(button.subviews.compactMap { $0 as? NSTextField }.first)
            XCTAssertNotNil(icon.image, name)
            XCTAssertGreaterThanOrEqual(label.frame.width, label.intrinsicContentSize.width, title)
            let text = label.frame.insetBy(dx: 4, dy: 0)
            XCTAssertGreaterThanOrEqual(text.width, label.attributedStringValue.size().width, title)
            XCTAssertEqual(icon.frame.union(text).midX, button.bounds.midX, accuracy: 0.5)
            XCTAssertEqual(icon.frame.midY, label.frame.midY, accuracy: 0.5)
        }
    }

    @MainActor
    func testRapidClipSwatchesPublishOnlyTheLastExport() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        let app = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let spool = RawClipSpool(directory: dir.appendingPathComponent("frames"))
        var frame = Data(repeating: 128, count: 128 * 96 * 4)
        for i in 0..<3 {
            frame[0] = UInt8(i)
            XCTAssertTrue(try frame.withUnsafeBytes {
                try spool.append(bgra: XCTUnwrap($0.baseAddress), bytesPerRow: 512, width: 128, height: 96,
                                 time: Double(i) / 10)
            })
        }
        var style = ConfigStore().snapshot(forElement: true)
        style.autoCopy = false
        style.autoPaste = false
        style.saveToDisk = false
        style.theme = .iris
        style.padding = .compact
        style.clipFormat = .gif
        let session = spool.session(duration: 0.3, scaleFactor: 1, config: style, colorSpaceName: CGColorSpace.sRGB)
        let clip = try await ClipEncoder.encode(session: session, config: style, to: dir.appendingPathComponent("raw.gif"))
        let delegate = AppDelegate()
        let trim = 0.1...0.3
        delegate.showClipPreview(clip, at: clip.url, saved: false, config: style, trim: trim, copied: false)
        let panel = try XCTUnwrap(app.windows.first {
            $0.isVisible && $0.contentView?.subviews.contains { $0 is ThemeSwatchButton } == true
        })
        let content = try XCTUnwrap(panel.contentView)
        func button(_ label: String) -> GlassButton? {
            content.subviews.compactMap { $0 as? GlassButton }.first { $0.toolTip == label }
        }
        defer { _ = button(localized("Закрыть", "Close"))?.accessibilityPerformPress() }
        let initial = content.subviews.compactMap { $0 as? ThemeSwatchButton }
        for theme in [BackgroundTheme.apricot, .jade, .blackCherry] {
            let swatch = try XCTUnwrap(initial.first { $0.theme == theme })
            XCTAssertTrue(swatch.accessibilityPerformPress())
            XCTAssertTrue(swatch.isSelected)
            let copy = try XCTUnwrap(button(localized("Скопировать файл клипа", "Copy Clip File")))
            XCTAssertFalse(copy.isHidden)
            XCTAssertTrue(copy.isEnabled)
        }
        for _ in 0..<200 where initial.first?.superview != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(initial.first?.superview)
        let swatches = content.subviews.compactMap { $0 as? ThemeSwatchButton }
        XCTAssertEqual(swatches.filter(\.isSelected).map(\.theme), [.blackCherry])
        let exports = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("ShotSnap-Clip-") }
        XCTAssertEqual(exports.count, 1)
        style.theme = .blackCherry
        let reference = try await ClipEncoder.encode(session: session, config: style,
                                                    to: dir.appendingPathComponent("expected.gif"), trim: trim)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(exports.first)), try Data(contentsOf: reference.url))
    }

    @MainActor
    func testEraserTogglesOnlyPostCleanupInPhotoAndClipPreviews() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        let app = NSApplication.shared
        for isClip in [false, true] {
            let toast = PreviewToast()
            defer { toast.dismiss() }
            var style = ConfigStore().snapshot()
            style.theme = .iris
            style.stripPostUI = isClip
            style.autoTrimMargins = isClip
            let frame = await PreviewRenderer(source: .sample).render(style)
            let data = try XCTUnwrap(NSBitmapImageRep(cgImage: XCTUnwrap(frame)).representation(using: .png, properties: [:]))
            var edits: [StyleConfig] = []
            let request = AppearanceRequest(style: style, source: .sample) { [weak toast] edit in
                edits.append(edit)
                if isClip { toast?.setClipEncoding(.mp4) } else { toast?.setPhotoRendering(true) }
            }
            let actions = PreviewToast.Actions(appearance: request, onSend: {}, onCopy: {},
                onRevealInFinder: {}, onOpenPreview: {}, onToggleClipFormat: {}, onDismiss: {})
            toast.show(displayID: nil, pngData: data, width: 300, height: 200, statusText: "Test",
                       currentTheme: style.theme, cleanEnabled: style.stripPostUI, sendLabel: "Paste",
                       clipURL: isClip ? URL(fileURLWithPath: "/tmp/preview-test.mp4") : nil,
                       clipFormat: .mp4, persistent: true, actions: actions)
            let content = try XCTUnwrap(app.windows.compactMap(\.contentView).first {
                $0.subviews.contains { $0 is ThemeSwatchButton } && $0.window?.isVisible == true
            })
            let eraser = try XCTUnwrap(content.subviews.compactMap { $0 as? GlassButton }.first {
                $0.symbolName == (isClip ? "eraser.fill" : "eraser")
            })
            for name in ["eraser", "eraser.fill"] {
                XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil))
            }
            XCTAssertTrue(eraser.accessibilityPerformPress())
            XCTAssertEqual(eraser.symbolName, isClip ? "eraser" : "eraser.fill")
            XCTAssertTrue(content.window?.isVisible == true)
            XCTAssertFalse(app.windows.contains { $0 is AppearancePanel && $0.isVisible })
            let swatch = try XCTUnwrap(content.subviews.compactMap { $0 as? ThemeSwatchButton }.first { $0.theme == .jade })
            XCTAssertTrue(swatch.accessibilityPerformPress())
            XCTAssertTrue(eraser.accessibilityPerformPress())
            XCTAssertEqual(edits.map(\.theme), [.iris, .jade, .jade])
            XCTAssertEqual(edits.map(\.stripPostUI), [!isClip, !isClip, isClip])
            XCTAssertTrue(edits.allSatisfy { $0.autoTrimMargins == style.autoTrimMargins })
            XCTAssertTrue(eraser.accessibilityPerformPress())
            if isClip { toast.setClipEncoding(nil, error: true) } else { toast.setPhotoRendering(false) }
            XCTAssertEqual(eraser.symbolName, isClip ? "eraser.fill" : "eraser")
            XCTAssertFalse(swatch.isSelected)
        }
    }

    /// Opt in on a Mac with a window server. This opens the real, non-activating
    /// toast over the desktop using a synthetic image and no screen capture.
    @MainActor
    func testFloatingPreviewAndDraftSurviveCancelledCapture() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        let app = NSApplication.shared
        let toast = PreviewToast()
        defer { toast.dismiss() }
        var style = ConfigStore().snapshot()
        style.theme = .iris
        style.autoTrimMargins = false
        style.stripPostUI = false
        let rendered = await PreviewRenderer(source: .sample).render(style)
        let image = try XCTUnwrap(rendered)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        var dismissed = 0
        var applied: [BackgroundTheme] = []
        var copied: [BackgroundTheme] = []
        func show(_ theme: BackgroundTheme = .iris) {
            var next = style
            next.theme = theme
            let request = AppearanceRequest(style: next, source: .sample) { [weak toast] style in
                applied.append(style.theme)
                toast?.setPhotoRendering(true)
            }
            let actions = PreviewToast.Actions(appearance: request, onSend: {}, onCopy: { copied.append(theme) },
                                               onRevealInFinder: {}, onOpenPreview: {}, onLive: {},
                                               onDismiss: { dismissed += 1 })
            toast.show(displayID: nil, pngData: data, width: image.width, height: image.height,
                       statusText: "Проверка превью", currentTheme: theme, cleanEnabled: false,
                       sendLabel: localized("Вставить в Telegram", "Paste into Telegram"), persistent: true, actions: actions)
        }
        show()
        let panel = try XCTUnwrap(app.windows.first { window in
            window.contentView?.subviews.contains(where: { ($0 as? GlassButton)?.title == localized("Оформление", "Appearance") }) == true
        })
        let button = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? GlassButton }
            .first { $0.title == localized("Оформление", "Appearance") })
        toast.hideForCapture()
        XCTAssertFalse(panel.isVisible)
        show()
        XCTAssertFalse(panel.isVisible)
        toast.restoreAfterCancellation()
        try await Task.sleep(for: .milliseconds(5250))
        XCTAssertTrue(panel.isVisible)
        let content = try XCTUnwrap(panel.contentView)
        func swatch(_ theme: BackgroundTheme) throws -> ThemeSwatchButton {
            try XCTUnwrap(content.subviews.compactMap { $0 as? ThemeSwatchButton }.first { $0.theme == theme })
        }
        func action(_ title: String) throws -> GlassButton {
            try XCTUnwrap(content.subviews.compactMap { $0 as? GlassButton }.first { $0.title == title && !$0.isHidden })
        }
        let nativeHeight = NSButton(title: localized("Копировать", "Copy"), target: nil, action: nil).intrinsicContentSize.height
        for name in [localized("Копировать", "Copy"), localized("Вставить", "Paste"), "OCR", localized("Оформление", "Appearance")] {
            XCTAssertEqual(try action(name).frame.height, nativeHeight, accuracy: 0.5)
        }
        XCTAssertTrue(try swatch(.apricot).accessibilityPerformPress())
        XCTAssertTrue(try swatch(.jade).accessibilityPerformPress())
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(app.windows.contains { $0 is AppearancePanel && $0.isVisible })
        XCTAssertTrue(try swatch(.jade).isSelected)
        XCTAssertEqual(applied, [.apricot, .jade])
        XCTAssertTrue(try action(localized("Копировать", "Copy")).accessibilityPerformPress())
        XCTAssertTrue(try action(localized("Вставить", "Paste")).isEnabled)
        XCTAssertEqual(try action(localized("Вставить", "Paste")).accessibilityLabel(),
                       localized("Вставить в Telegram", "Paste into Telegram"))
        XCTAssertTrue(try action("OCR").isEnabled)
        XCTAssertNil(content.subviews.first { ($0 as? GlassButton)?.title == localized("Готово", "Done") })
        XCTAssertTrue(copied.isEmpty)
        show(.apricot) // A stale save completion must not release a queued action.
        XCTAssertTrue(try swatch(.jade).isSelected)
        XCTAssertTrue(copied.isEmpty)
        show(.jade)
        for _ in 0..<50 where copied.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(copied, [.jade])
        XCTAssertTrue(try swatch(.blackCherry).accessibilityPerformPress())
        XCTAssertEqual(applied, [.apricot, .jade, .blackCherry])
        XCTAssertTrue(try action(localized("Вставить", "Paste")).isEnabled)
        XCTAssertTrue(try swatch(.blackCherry).isSelected)
        toast.setPhotoRendering(false) // A failed export restores the old image and actions.
        XCTAssertTrue(try swatch(.jade).isSelected)
        XCTAssertTrue(button.accessibilityPerformPress())
        let editor = try XCTUnwrap(app.windows.compactMap { $0 as? AppearancePanel }.first(where: \.isVisible))
        XCTAssertFalse(panel.isVisible)
        toast.hideForCapture()
        XCTAssertFalse(editor.isVisible)
        toast.restoreAfterCancellation()
        XCTAssertTrue(editor.isVisible)
        XCTAssertEqual(dismissed, 0)
        toast.dismiss()
        XCTAssertFalse(editor.isVisible)
        XCTAssertEqual(dismissed, 1)
    }
}
