import AppKit
import Carbon.HIToolbox
import XCTest
@testable import ShotSnap

extension NSView {
    @MainActor var previewButtons: [PreviewButton] {
        subviews.compactMap { $0 as? PreviewButton } + subviews.flatMap(\.previewButtons)
    }
}

final class SettingsTests: XCTestCase {
    func testEditorFramesKeepPreviewCornerOnSecondaryDisplay() {
        let screen = NSRect(x: -1440, y: 130, width: 1440, height: 860)
        let preview = NSRect(x: -362, y: 148, width: 344, height: 302)
        for size in [NSSize(width: 724, height: 640), NSSize(width: 1000, height: 520)] {
            let frame = EditorAnchor.frame(size: size, from: preview, within: screen)
            XCTAssertEqual(frame.maxX, preview.maxX)
            XCTAssertEqual(frame.minY, preview.minY)
            XCTAssertEqual(frame.size, size)
        }
        XCTAssertEqual(EditorAnchor.frame(size: NSSize(width: 2000, height: 1100),
                                          from: preview, within: screen), screen)
    }

    func testReturnMarginRevealsOnlyTheRoundedPreviewAtTheLowerRight() {
        let preview = CGSize(width: 344, height: 308)
        for size in [CGSize(width: 600, height: 446), CGSize(width: 724, height: 640),
                     CGSize(width: 980, height: 220), preview] {
            let extent = CGRect(origin: .zero, size: size).union(CGRect(origin: .zero, size: preview))
            let path = EditorAnchor.returnMargin(in: extent, preview: preview)
            func covered(_ x: CGFloat, _ y: CGFloat) -> Bool {
                path.contains(CGPoint(x: extent.maxX - x, y: y), using: .evenOdd)
            }
            XCTAssertFalse(covered(preview.width / 2, preview.height / 2))
            XCTAssertFalse(covered(preview.width - 1, preview.height / 2))
            XCTAssertTrue(covered(preview.width - 1, preview.height - 1))
            if extent.width > preview.width { XCTAssertTrue(covered(preview.width + 1, 40)) }
            if extent.height > preview.height { XCTAssertTrue(covered(40, preview.height + 1)) }
        }
    }

    @MainActor
    func testTransitionSeparatesControlsAndFitsOneImage() throws {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 60))
        let layer = CALayer()
        layer.frame = view.bounds
        layer.backgroundColor = NSColor.red.cgColor
        view.layer = layer
        view.wantsLayer = true
        let hole = CGRect(x: 15, y: 12, width: 32, height: 12)
        let controls = try XCTUnwrap(view.transitionControls(excluding: hole))
        let pixels = NSBitmapImageRep(cgImage: controls)
        XCTAssertEqual(pixels.colorAt(x: 23, y: 60 - 18)?.alphaComponent, 0)
        XCTAssertEqual(pixels.colorAt(x: 23, y: 18)?.alphaComponent, 1)
        XCTAssertEqual(pixels.colorAt(x: 80, y: 60 - 18)?.alphaComponent, 1)
        let backed = try XCTUnwrap(view.transitionControls(excluding: hole, backing: .black))
        let well = NSBitmapImageRep(cgImage: backed)
        XCTAssertEqual(well.colorAt(x: 23, y: 60 - 18)?.redComponent, 0)
        XCTAssertEqual(well.colorAt(x: 23, y: 60 - 18)?.alphaComponent, 1)
        XCTAssertEqual(well.colorAt(x: 80, y: 60 - 18)?.redComponent, 1)
        let wide = CGRect(x: 10, y: 10, width: 300, height: 100)
        let tall = CGRect(x: 20, y: 20, width: 200, height: 400)
        XCTAssertEqual(EditorAnchor.fittedImage(controls, in: wide), CGRect(x: 60, y: 10, width: 200, height: 100))
        XCTAssertEqual(EditorAnchor.fittedImage(controls, in: tall), CGRect(x: 20, y: 170, width: 200, height: 100))
    }

    @MainActor
    func testEditorTransitionUsesWindowAppearanceEvenFromOppositeDrawingContext() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let app = NSApplication.shared
        let panel = EditorPanel(contentRect: CGRect(x: 40, y: 50, width: 480, height: 380),
                                styleMask: [.titled], backing: .buffered, defer: false)
        defer { panel.stopTransition(); panel.orderOut(nil) }
        let anchor = try XCTUnwrap(EditorAnchor(panel))
        for dark in [true, false] {
            panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let other = try XCTUnwrap(NSAppearance(named: dark ? .aqua : .darkAqua))
            other.performAsCurrentDrawingAppearance {
                panel.expandEditor(from: anchor, image: nil, imageRect: panel.contentLayoutRect)
            }
            let animation = try XCTUnwrap(app.windows.filter(\.isVisible).compactMap {
                $0.contentView?.subviews.last?.layer?.sublayers?.first?.animation(forKey: "material") as? CAKeyframeAnimation
            }.first)
            let colors = try XCTUnwrap(animation.values as? [CGColor])
            XCTAssertFalse(colors.isEmpty)
            // The old intermediate tint was still classified as dark, but
            // flashed noticeably brighter than the actual editor surface.
            let surface = try XCTUnwrap(colors.first)
            for color in colors {
                let rgb = try XCTUnwrap(NSColor(cgColor: color)?.usingColorSpace(.sRGB))
                XCTAssertEqual(rgb.redComponent < 0.5, dark)
                XCTAssertEqual(color, surface)
            }
            panel.stopTransition()
        }
    }

    @MainActor
    func testMarkupReturnsInsideStyledThumbnailAfterCrop() throws {
        var style = ConfigStore().snapshot()
        style.padding = .compact
        style.aspectRatio = .square
        style.cornerRadius = 12
        style.shadowPercent = 0
        style.exportFormat = .png
        let well = CGRect(x: 10, y: 20, width: 300, height: 100)
        // A 304 × 104 crop with 48 pixels of padding becomes a 400 × 400 canvas.
        func layout() -> EditorAnchor.MarkupLayout {
            EditorAnchor.MarkupLayout(imageSize: CGSize(width: 304, height: 104),
                                      scale: 2, style: style, well: well)
        }
        style.alignment = .topRight
        let top = layout()
        XCTAssertEqual(top.canvas, CGRect(x: 110, y: 20, width: 100, height: 100))
        XCTAssertEqual(top.content, CGRect(x: 134, y: 94, width: 76, height: 26))
        XCTAssertEqual(top.radius, 6)
        style.alignment = .bottomLeft
        XCTAssertEqual(layout().content.origin, top.canvas.origin)
        style.alignment = .center
        let centered = layout()
        XCTAssertEqual(centered.content, CGRect(x: 122, y: 57, width: 76, height: 26))
        for theme in [BackgroundTheme.clean, .iris] {
            style.theme = theme
            let image = try XCTUnwrap(ImageStyler.previewBackdrop(
                canvas: centered.canvas, content: centered.content, radius: centered.radius,
                scale: centered.scale, density: 2, config: style))
            XCTAssertEqual(image.width, 200)
            let pixels = NSBitmapImageRep(cgImage: image)
            XCTAssertEqual(pixels.colorAt(x: 5, y: 5)?.alphaComponent, theme == .clean ? 0 : 1)
        }
    }

    @MainActor
    func testPreviewSnapshotDoesNotFlattenTheMaterial() throws {
        let preview = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 120, height: 60))
        preview.configurePreviewMaterial()
        XCTAssertEqual(preview.material, .popover)
        XCTAssertEqual(preview.blendingMode, .behindWindow)
        preview.layer?.backgroundColor = NSColor.gray.cgColor
        let button = NSView(frame: NSRect(x: 10, y: 10, width: 20, height: 10))
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.red.cgColor
        preview.addSubview(button)
        let well = CGRect(x: 10, y: 30, width: 80, height: 20)
        let controls = try XCTUnwrap(preview.transitionControls(excluding: well))
        let pixels = NSBitmapImageRep(cgImage: controls)
        XCTAssertEqual(pixels.colorAt(x: 16, y: 60 - 14)?.alphaComponent, 1)
        XCTAssertEqual(pixels.colorAt(x: 80, y: 60 - 14)?.alphaComponent, 0)
        XCTAssertEqual(pixels.colorAt(x: 16, y: 60 - 38)?.alphaComponent, 0)
    }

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
            let afterCapture = menu.item(withTitle: language == .ru ? "После съёмки" : "After Capture")?.submenu
            XCTAssertEqual(afterCapture?.items.last?.title, language == .ru ? "Настройки после съёмки…" : "After Capture Settings…")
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
        XCTAssertEqual(menu.items.map { $0.isSeparatorItem ? "-" : $0.title }, [
            localized("Снять область", "Capture Area"), localized("Снять элемент", "Capture Element"),
            localized("Записать клип…", "Record Clip…"), "-",
            localized("Открыть папку снимков", "Open Captures Folder"), "-",
            localized("После съёмки", "After Capture"), localized("Проверить обновления…", "Check for Updates…"),
            localized("Настройки…", "Settings…"),
            localized("Завершить ShotSnap", "Quit ShotSnap")
        ])
        XCTAssertEqual(menu.items[0].keyEquivalent, "2")
        XCTAssertEqual(menu.items[0].keyEquivalentModifierMask, [.command, .shift])
        XCTAssertEqual(menu.items[1].keyEquivalentModifierMask, [.command, .option, .shift])
        XCTAssertTrue(menu.items.allSatisfy { $0.view == nil })
        for item in menu.items where !item.isSeparatorItem {
            XCTAssertNotNil(item.image, item.title)
        }
        let afterCapture = try XCTUnwrap(menu.item(withTitle: SettingsSection.delivery.title)?.submenu)
        XCTAssertTrue(afterCapture.delegate === app)
        afterCapture.update()
        XCTAssertEqual(afterCapture.items.map { $0.isSeparatorItem ? "-" : $0.title }, [
            localized("Копировать в буфер", "Copy to Clipboard"), localized("Сохранять файл", "Save File"),
            localized("Показывать превью", "Show Preview"), "-", localized("Настройки после съёмки…", "After Capture Settings…")
        ])
        let rows = afterCapture.items.compactMap { $0.view as? MenuSwitchRow }
        XCTAssertEqual(rows.count, 3)
        for row in rows {
            let icon = try XCTUnwrap(row.subviews.compactMap { $0 as? NSImageView }.first)
            XCTAssertNotNil(icon.image)
            XCTAssertTrue(row.hitTest(NSPoint(x: icon.frame.midX, y: icon.frame.midY)) === row)
        }
        let copy = try XCTUnwrap(rows.first)
        let selection = try XCTUnwrap(copy.subviews.compactMap { $0 as? NSVisualEffectView }.first)
        XCTAssertEqual(selection.material, .selection)
        app.menu(afterCapture, willHighlight: afterCapture.items.first)
        XCTAssertFalse(selection.isHidden)
        app.menu(afterCapture, willHighlight: nil)
        XCTAssertTrue(selection.isHidden)
        copy.toggle()
        afterCapture.performActionForItem(at: 1)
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
        let recentTitle = localized("Недавние снимки и клипы", "Recent Captures")
        XCTAssertEqual(menu.items.compactMap(\.submenu).count, 2)
        XCTAssertEqual(menu.items[5].title, recentTitle)
        XCTAssertEqual(menu.item(withTitle: recentTitle)?.submenu?.items.map(\.title), ["SettingsTests.swift"])
        XCTAssertTrue(menu.items.prefix(2).allSatisfy { $0.keyEquivalent.isEmpty })
        config.recentFilePaths = []
        app.populateMenu(menu)
        XCTAssertNil(menu.item(withTitle: recentTitle))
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
        let delegate = AppDelegate(config: ConfigStore())
        let menu = NSMenu()
        delegate.populateMenu(menu)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.keyEquivalent == "," })
        let existing = Set(app.windows)
        menu.performActionForItem(at: index)
        let window = try XCTUnwrap(app.windows.compactMap { $0 as? SettingsWindow }.first { !existing.contains($0) })
        defer { window.close() }
        // The command-line XCTest runner has no application bundle to activate.
        let hosted = Bundle.main.bundleURL.pathExtension == "app"
        for _ in 0..<150 where !window.isVisible || (hosted && !window.isKeyWindow) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(app.activationPolicy(), .regular)
        if hosted { XCTAssertTrue(app.isActive && app.keyWindow === window) }
        let afterCapture = try XCTUnwrap(menu.item(withTitle: SettingsSection.delivery.title)?.submenu)
        afterCapture.performActionForItem(at: afterCapture.numberOfItems - 1)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(app.windows.filter { $0 is SettingsWindow && $0.isVisible }, [window])
        if hosted { XCTAssertTrue(app.isActive && app.keyWindow === window) }
        window.performClose(nil)
        XCTAssertEqual(app.activationPolicy(), .accessory)
        window.present()
        window.close()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(app.activationPolicy(), .accessory)
    }

    @MainActor
    func testCaptureInterruptsPendingDoneWithoutConsumingDraftCompletion() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        let app = NSApplication.shared
        let toast = PreviewToast()
        defer { toast.dismiss() }
        var style = ConfigStore().snapshot()
        style.theme = .iris
        let rendered = await PreviewRenderer(source: .sample).render(style)
        let image = try XCTUnwrap(rendered)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        var commits = 0
        let request = AppearanceRequest(style: style, source: .sample) { _ in commits += 1 }
        let actions = PreviewToast.Actions(appearance: request, onSend: {}, onCopy: {}, onRevealInFinder: {},
                                           onOpenPreview: {}, onLive: {}, onDismiss: {})
        let existing = Set(app.windows)
        toast.show(displayID: nil, pngData: data, width: image.width, height: image.height,
                   statusText: "Test", currentTheme: style.theme, cleanEnabled: false,
                   sendLabel: "Paste", persistent: true, actions: actions)
        let button = try XCTUnwrap(app.windows.filter { !existing.contains($0) }
            .flatMap { $0.contentView?.previewButtons ?? [] }
            .first { $0.title == localized("Оформление", "Appearance") })
        button.onClick?()
        let draft = try XCTUnwrap(app.windows.compactMap { $0 as? AppearancePanel }.first { !existing.contains($0) })
        let done = try XCTUnwrap(draft.toolbar?.items.first { $0.itemIdentifier == .markupDone })
        XCTAssertNil(draft.renderedPreview)
        XCTAssertTrue(app.sendAction(try XCTUnwrap(done.action), to: done.target, from: done))
        toast.hideForCapture()
        for _ in 0..<200 where draft.renderedPreview == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(draft.renderedPreview)
        XCTAssertFalse(draft.isVisible)
        toast.restoreAfterCancellation()
        XCTAssertTrue(draft.isVisible)
        XCTAssertEqual(commits, 0)
        XCTAssertTrue(app.sendAction(try XCTUnwrap(done.action), to: done.target, from: done))
        for _ in 0..<150 where commits == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(commits, 1)
        XCTAssertFalse(draft.isVisible)
    }

    @MainActor
    func testImmediateAppearanceDoneWaitsForFrameAndCanBeCancelled() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        let app = NSApplication.shared
        let owner = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 344, height: 308),
                            styleMask: .borderless, backing: .buffered, defer: false)
        let request = AppearanceRequest(style: ConfigStore().snapshot(), source: .sample) { _ in XCTFail() }
        for cancel in [true, false] {
            var results: [Bool] = []
            let panel = AppearancePanel(anchor: owner, request: request) { results.append($0 != nil) }
            defer { panel.resetDraft() }
            func press(_ id: NSToolbarItem.Identifier) throws {
                let item = try XCTUnwrap(panel.toolbar?.items.first { $0.itemIdentifier == id })
                XCTAssertTrue(app.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            }
            try press(.markupDone)
            XCTAssertTrue(results.isEmpty)
            if cancel { try press(.markupCancel) }
            for _ in 0..<200 where panel.renderedPreview == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNotNil(panel.renderedPreview)
            XCTAssertEqual(results, [!cancel])
        }
    }

    @MainActor
    func testPreparedMarkupReusesOnlyMatchingToolbarAndNeverWarmsTheCanvas() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let app = NSApplication.shared
        let preview = NSPanel(contentRect: CGRect(x: 50, y: 40, width: 344, height: 308),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let anchor = try XCTUnwrap(EditorAnchor(preview))
        let shot = try XCTUnwrap(AppearanceSource.sample.prepare(ConfigStore().snapshot())).image
        let editor = QuickEditorController()
        editor.prepareLayout(image: shot, from: preview)
        let panel = try XCTUnwrap(app.windows.first { $0.delegate === editor } as? EditorPanel)
        defer { panel.stopTransition(); panel.orderOut(nil) }
        let root = try XCTUnwrap(panel.contentView)
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(root.subviews.isEmpty)
        for change in 0...2 {
            panel.prepareLayout(from: preview)
            if change == 1 {
                panel.appearance = NSAppearance(named: panel.effectiveAppearance.name == .aqua ? .darkAqua : .aqua)
            } else if change == 2 {
                panel.setContentSize(CGSize(width: root.bounds.width, height: root.bounds.height + 20))
            }
            panel.expandEditor(from: anchor, image: shot, imageRect: panel.contentLayoutRect)
            let card = try XCTUnwrap(app.windows.filter(\.isVisible).compactMap {
                $0.contentView?.subviews.last?.layer?.sublayers?.first
            }.first { $0.animation(forKey: "material") != nil })
            let clip = try XCTUnwrap(card.sublayers?.first)
            let toolbar = try XCTUnwrap(clip.sublayers?.dropFirst().first)
            XCTAssertEqual(toolbar.contents != nil, change == 0)
            panel.stopTransition()
        }
    }

    @MainActor
    func testRapidMarkupReopenKeepsNewCanvasAndCallbacks() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        let app = NSApplication.shared
        let image = try XCTUnwrap(AppearanceSource.sample.prepare(ConfigStore().snapshot())).image
        let editor = QuickEditorController()
        editor.prepare()
        let window = try XCTUnwrap(app.windows.first { $0.delegate === editor })
        defer { window.close() }
        XCTAssertFalse(window.isVisible)
        let anchor = try XCTUnwrap(EditorAnchor(window))
        var cancellations = 0
        editor.open(image: image, anchor: anchor, onDone: { _ in XCTFail() }, onCancel: { cancellations += 1 })
        for _ in 0..<100 where !window.isVisible { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(window.isVisible)
        window.setFrameOrigin(CGPoint(x: anchor.compact.maxX - window.frame.width - 80,
                                      y: anchor.compact.minY + 40))
        let cancel = try XCTUnwrap(window.toolbar?.items.first { $0.itemIdentifier == .markupCancel })
        XCTAssertTrue(app.sendAction(try XCTUnwrap(cancel.action), to: cancel.target, from: cancel))
        XCTAssertEqual(cancellations, 1)
        let preview = NSPanel(contentRect: anchor.compact, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        defer { preview.orderOut(nil) }
        let thumbnail = NSImageView()
        preview.contentView?.addSubview(thumbnail)
        editor.orderReturningPreview(preview, thumbnail: thumbnail)
        if editor.isCollapsing {
            XCTAssertTrue(preview.isVisible)
            XCTAssertEqual(preview.alphaValue, 0, accuracy: 0.01)
            XCTAssertTrue(preview.ignoresMouseEvents)
            XCTAssertTrue(thumbnail.isHidden)
        }
        editor.open(image: image, anchor: anchor, onDone: { _ in XCTFail() }, onCancel: { cancellations += 1 })
        XCTAssertFalse(preview.ignoresMouseEvents)
        XCTAssertFalse(thumbnail.isHidden)
        XCTAssertEqual(preview.alphaValue, 1, accuracy: 0.01)
        let canvas = try XCTUnwrap(window.contentView?.subviews.first)
        for _ in 0..<100 where window.ignoresMouseEvents {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(window.contentView?.subviews.count, 1)
        XCTAssertTrue(window.contentView?.subviews.first === canvas)
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(window.ignoresMouseEvents)
        XCTAssertEqual(window.alphaValue, 1, accuracy: 0.01)
        XCTAssertEqual(cancellations, 1)
    }

    @MainActor
    func testMarkupTransitionKeepsTheSystemAccentInTheToolbar() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Liquid Glass toolbar") }
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHOTSNAP_TEST_PANELS"] == "1")
        let app = NSApplication.shared
        let editor = QuickEditorController()
        let image = try XCTUnwrap(AppearanceSource.sample.prepare(ConfigStore().snapshot())).image
        editor.open(image: image, onDone: { _ in }, onCancel: {})
        let window = try XCTUnwrap(app.windows.first { $0.delegate === editor })
        defer { window.close() }
        for _ in 0..<100 where window.contentView?.superview?.layer == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        let frame = try XCTUnwrap(window.contentView?.superview)
        frame.layoutSubtreeIfNeeded()
        let snapshot = try XCTUnwrap(frame.transitionControls(excluding: window.contentLayoutRect))
        let pixels = NSBitmapImageRep(cgImage: snapshot)
        let accent = try XCTUnwrap(NSColor.controlAccentColor.usingColorSpace(.sRGB))
        let y = Int((frame.bounds.height - window.contentLayoutRect.maxY) / 2)
        let matches = (max(0, snapshot.width - 120)..<snapshot.width).filter { x in
            guard let c = pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return abs(c.redComponent - accent.redComponent) < 0.05 &&
                abs(c.greenComponent - accent.greenComponent) < 0.05 &&
                abs(c.blueComponent - accent.blueComponent) < 0.05
        }
        XCTAssertGreaterThan(matches.count, 8)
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
        func verifyCenter(_ window: NSWindow) async throws {
            let screen = try XCTUnwrap(window.screen)
            let size = window.frame.size
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 8, y: screen.visibleFrame.minY + 8))
            let before = window.frame
            XCTAssertFalse(window.handleCenterShortcut(try key(window, kVK_ANSI_C, "c", .control)))
            XCTAssertEqual(window.frame, before)
            window.sendEvent(try key(window, kVK_ANSI_C, "с", [.control, .function]))
            let target = NSPoint(x: floor(screen.visibleFrame.midX - size.width / 2),
                                 y: floor(screen.visibleFrame.midY - size.height / 2))
            let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if animated && before.origin != target {
                XCTAssertNotEqual(window.frame.origin, target)
                for _ in 0..<100 where window.frame.origin != target {
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
            XCTAssertEqual(window.frame.midX, screen.visibleFrame.midX, accuracy: 1)
            XCTAssertEqual(window.frame.midY, screen.visibleFrame.midY, accuracy: 1)
            XCTAssertEqual(window.frame.size, size)
        }
        for _ in 0..<50 where !panel.isKeyWindow { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(panel.isKeyWindow)
        if #available(macOS 15, *) {
            let oldBar = app.mainMenu
            let oldWindowMenu = app.windowsMenu
            defer {
                app.mainMenu = oldBar
                app.windowsMenu = oldWindowMenu
            }
            app.windowsMenu = nil
            let shortcut = try key(panel, kVK_ANSI_C, "c", [.control, .function])
            let before = panel.frame
            XCTAssertFalse(panel.handleCenterShortcut(shortcut))
            XCTAssertEqual(panel.frame, before)
            let delegate = AppDelegate(config: ConfigStore())
            delegate.installMainMenu()
            let menu = try XCTUnwrap(app.windowsMenu)
            for _ in 0..<50 where !menu.items.contains(where: { $0.keyEquivalent == "c" }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            menu.update()
            XCTAssertTrue(menu.items.contains {
                $0.isEnabled && $0.keyEquivalent == "c" && $0.keyEquivalentModifierMask == [.control, .function]
            })
            try await verifyCenter(panel)
        } else {
            try await verifyCenter(panel)
        }
        let root = try XCTUnwrap(panel.contentView)
        let previousCanvas = try XCTUnwrap(root.subviews.first)
        root.layoutSubtreeIfNeeded()
        let undo = try XCTUnwrap(panel.toolbar?.items.first { $0.itemIdentifier == .markupUndo })
        let redo = try XCTUnwrap(panel.toolbar?.items.first { $0.itemIdentifier == .markupRedo })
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

        editor.open(image: image, onDone: { _ in }, onCancel: {})
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.contentView === root)
        XCTAssertNil(previousCanvas.superview)
        XCTAssertEqual(root.subviews.count, 1)
        XCTAssertFalse(root.subviews.first === previousCanvas)
        XCTAssertFalse(undo.isEnabled)
        XCTAssertFalse(redo.isEnabled)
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
        for (symbol, title, width) in [("text.viewfinder", "OCR", 60.0), ("record.circle", "MP4", 60.0),
                                       ("doc.on.clipboard", "Вставить", 134.0), ("doc.on.doc", "Копировать", 134.0),
                                       ("scissors", "Обрезать", 102.0), ("arrow.triangle.2.circlepath", "To MP4", 102.0)] {
            let button = PreviewButton(symbol, title: title, style: width < 134 ? .tool : .action)
            XCTAssertNotNil(button.image)
            XCTAssertTrue(button.imageHugsTitle)
            XCTAssertLessThanOrEqual(button.intrinsicContentSize.width, width, title)
        }
    }

    @MainActor
    func testToolHoverKeepsBoundsAndRestoresIdleAndSelectedStates() throws {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 134, height: 24),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { panel.close() }
        let button = PreviewButton("eraser", style: .tool)
        panel.contentView?.addSubview(button)
        let frame = CGRect(x: 0, y: 0, width: 60, height: 24)
        button.frame = frame
        button.layoutSubtreeIfNeeded()
        let layer = try XCTUnwrap(button.layer)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, trackingNumber: 0, userData: nil))
        }
        let enter = try event(.mouseEntered)
        let exit = try event(.mouseExited)
        XCTAssertTrue(button.trackingAreas.contains {
            $0.options.isSuperset(of: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited])
        })
        for selected in [false, true] {
            button.isActiveTool = selected
            let fill = try XCTUnwrap(layer.backgroundColor)
            let stroke = try XCTUnwrap(layer.borderColor)
            XCTAssertGreaterThan(fill.alpha, 0)
            XCTAssertGreaterThan(layer.borderWidth, 0)
            button.mouseEntered(with: enter)
            XCTAssertGreaterThan(try XCTUnwrap(layer.backgroundColor).alpha, fill.alpha)
            XCTAssertNotEqual(layer.borderColor, stroke)
            XCTAssertEqual(button.frame, frame)
            button.mouseExited(with: exit)
            XCTAssertEqual(layer.backgroundColor, fill)
            XCTAssertEqual(layer.borderColor, stroke)
            XCTAssertEqual(button.isActiveTool, selected)
        }
        button.isEnabled = false
        let disabled = layer.backgroundColor
        button.mouseEntered(with: enter)
        XCTAssertEqual(layer.backgroundColor, disabled)
        XCTAssertFalse(panel.isKeyWindow)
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
        func button(_ label: String) -> PreviewButton? {
            content.previewButtons.first { $0.toolTip == label }
        }
        defer { button(localized("Закрыть", "Close"))?.performClick(nil) }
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
            content.layoutSubtreeIfNeeded()
            let eraser = try XCTUnwrap(content.previewButtons.first {
                $0.symbolName == (isClip ? "eraser.fill" : "eraser")
            })
            let height = try XCTUnwrap(content.previewButtons.first { $0.symbolName == "doc.on.doc" }).intrinsicContentSize.height
            let visible = content.previewButtons.filter { !$0.isHiddenOrHasHiddenAncestor }
            for button in visible {
                XCTAssertEqual(button.bounds.height, height, accuracy: 0.5, button.symbolName)
            }
            let row = visible.filter { $0.superview === eraser.superview }
            XCTAssertEqual(row.count, isClip ? 2 : 4)
            for button in row {
                XCTAssertEqual(button.bounds.width, eraser.bounds.width, accuracy: 0.5)
                XCTAssertEqual(button.frame.midY, eraser.frame.midY, accuracy: 0.5)
                XCTAssertGreaterThan(try XCTUnwrap(button.layer).borderWidth, 0, button.symbolName)
            }
            for name in ["eraser", "eraser.fill"] {
                XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil))
            }
            eraser.performClick(nil)
            XCTAssertEqual(eraser.isActiveTool, !isClip)
            XCTAssertEqual(eraser.symbolName, isClip ? "eraser" : "eraser.fill")
            XCTAssertTrue(content.window?.isVisible == true)
            XCTAssertFalse(app.windows.contains { $0 is AppearancePanel && $0.isVisible })
            let swatch = try XCTUnwrap(content.subviews.compactMap { $0 as? ThemeSwatchButton }.first { $0.theme == .jade })
            XCTAssertTrue(swatch.accessibilityPerformPress())
            eraser.performClick(nil)
            XCTAssertEqual(edits.map(\.theme), [.iris, .jade, .jade])
            XCTAssertEqual(edits.map(\.stripPostUI), [!isClip, !isClip, isClip])
            XCTAssertTrue(edits.allSatisfy { $0.autoTrimMargins == style.autoTrimMargins })
            eraser.performClick(nil)
            if isClip { toast.setClipEncoding(nil, error: true) } else { toast.setPhotoRendering(false) }
            XCTAssertEqual(eraser.isActiveTool, isClip)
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
            window.contentView?.previewButtons.contains(where: { $0.title == localized("Оформление", "Appearance") }) == true
        })
        let button = try XCTUnwrap(panel.contentView?.previewButtons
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
        func action(_ title: String) throws -> PreviewButton {
            try XCTUnwrap(content.previewButtons.first { $0.title == title && !$0.isHidden })
        }
        content.layoutSubtreeIfNeeded()
        let nativeHeight = try action(localized("Копировать", "Copy")).intrinsicContentSize.height
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        for control in content.previewButtons where !control.isHiddenOrHasHiddenAncestor {
            XCTAssertTrue(content.bounds.contains(control.convert(control.bounds, to: content)))
            XCTAssertNotNil(control.image)
            XCTAssertEqual(control.bounds.height, nativeHeight, accuracy: 0.5, control.symbolName)
            XCTAssertFalse(control.mouseDownCanMoveWindow)
        }
        let row = try XCTUnwrap(try action("OCR").superview)
        let tools = row.previewButtons.filter { !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertEqual(tools.count, 5)
        for button in tools {
            XCTAssertEqual(button.bounds.width, 60, accuracy: 0.5)
            XCTAssertGreaterThan(try XCTUnwrap(button.layer).borderWidth, 0, button.symbolName)
        }
        XCTAssertTrue(try swatch(.apricot).accessibilityPerformPress())
        XCTAssertTrue(try swatch(.jade).accessibilityPerformPress())
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(app.windows.contains { $0 is AppearancePanel && $0.isVisible })
        XCTAssertTrue(try swatch(.jade).isSelected)
        XCTAssertEqual(applied, [.apricot, .jade])
        try action(localized("Копировать", "Copy")).performClick(nil)
        XCTAssertTrue(try action(localized("Вставить", "Paste")).isEnabled)
        XCTAssertEqual(try action(localized("Вставить", "Paste")).accessibilityLabel(),
                       localized("Вставить в Telegram", "Paste into Telegram"))
        XCTAssertTrue(try action("OCR").isEnabled)
        XCTAssertNil(content.previewButtons.first { $0.title == localized("Готово", "Done") })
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
        func openDraft() async throws -> AppearancePanel {
            button.performClick(nil)
            let draft = try XCTUnwrap(app.windows.compactMap { $0 as? AppearancePanel }.first { $0.contentView != nil })
            for _ in 0..<100 where !draft.isVisible { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(draft.isVisible)
            return draft
        }
        let editor = try await openDraft()
        XCTAssertFalse(panel.isVisible)
        toast.hideForCapture()
        XCTAssertFalse(editor.isVisible)
        toast.restoreAfterCancellation()
        XCTAssertTrue(editor.isVisible)
        XCTAssertEqual(dismissed, 0)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(editor.frame.maxX, panel.frame.maxX, accuracy: 1)
        XCTAssertEqual(editor.frame.minY, panel.frame.minY, accuracy: 1)
        XCTAssertEqual(editor.toolbarStyle, .unified)
        let count = applied.count
        func press(_ id: NSToolbarItem.Identifier, in draft: AppearancePanel) throws {
            let coversPreview = draft.frame.contains(panel.frame)
            let item = try XCTUnwrap(draft.toolbar?.items.first { $0.itemIdentifier == id })
            XCTAssertTrue(app.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            if draft.isCollapsing {
                XCTAssertTrue(panel.isVisible)
                XCTAssertTrue(panel.ignoresMouseEvents)
                XCTAssertEqual(panel.alphaValue, coversPreview ? 1 : 0, accuracy: 0.01)
            }
        }
        try press(.markupCancel, in: editor)
        for _ in 0..<100 where !panel.isVisible || panel.ignoresMouseEvents {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertFalse(editor.isVisible)
        XCTAssertEqual(applied.count, count)
        let next = try await openDraft()
        XCTAssertTrue(next === editor)
        let finalFrame = next.frame
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(next.frame, finalFrame)
        next.setFrameOrigin(CGPoint(x: finalFrame.minX - 120, y: finalFrame.minY + 60))
        XCTAssertFalse(next.frame.contains(panel.frame))
        try press(.markupDone, in: next)
        for _ in 0..<100 where !panel.isVisible || panel.ignoresMouseEvents {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertEqual(panel.alphaValue, 1, accuracy: 0.01)
        XCTAssertEqual(applied.last, .jade)
        XCTAssertEqual(applied.count, count + 1)
        toast.dismiss()
        XCTAssertFalse(editor.isVisible)
        XCTAssertEqual(dismissed, 1)
    }
}
