import AppKit
import Carbon.HIToolbox
import XCTest
@testable import ShotSnap

final class SettingsTests: XCTestCase {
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
            "Снять область", "Снять элемент", "Записать клип…", "После съёмки",
            "Копировать в буфер", "Сохранять файл", "Показывать превью",
            "Открыть папку", "Настройки…", "Выйти"
        ])
        XCTAssertEqual(menu.items.filter(\.isSeparatorItem).count, 3)
        XCTAssertEqual(menu.items[0].keyEquivalent, "2")
        XCTAssertEqual(menu.items[0].keyEquivalentModifierMask, [.command, .shift])
        XCTAssertEqual(menu.items[1].keyEquivalentModifierMask, [.command, .option, .shift])
        XCTAssertEqual(menu.items.compactMap { $0.view as? MenuSwitchRow }.count, 3)
        for item in menu.items where item.action != nil && item.view == nil {
            XCTAssertNotNil(item.image, item.title)
        }
        let copy = try XCTUnwrap(menu.item(withTitle: "Копировать в буфер")?.view as? MenuSwitchRow)
        let save = try XCTUnwrap(menu.item(withTitle: "Сохранять файл")?.view as? MenuSwitchRow)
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
        XCTAssertEqual(menu.items[3].title, "Повторить захват")
        XCTAssertEqual(menu.items.compactMap(\.submenu).count, 1)
        XCTAssertEqual(menu.item(withTitle: "Недавние")?.submenu?.items.map(\.title), ["SettingsTests.swift"])
        XCTAssertTrue(menu.items.prefix(2).allSatisfy { $0.keyEquivalent.isEmpty })
        config.recentFilePaths = []
        app.populateMenu(menu)
        XCTAssertNil(menu.item(withTitle: "Недавние"))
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
        for (name, title, width) in [("text.viewfinder", "OCR", 57.6), ("doc.on.clipboard", "Вставить", 134.0),
                                     ("slider.horizontal.3", "Оформление", 124.0)] {
            let button = GlassButton(frame: CGRect(x: 0, y: 0, width: width, height: 26),
                                     title: title, symbolName: name, fontSize: 11)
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
        let request = AppearanceRequest(style: style, source: .sample) { applied.append($0.theme) }
        let actions = PreviewToast.Actions(appearance: request, onSend: {}, onCopy: {}, onRevealInFinder: {},
                                           onOpenPreview: {}, onLive: {}, onDismiss: { dismissed += 1 })
        func show() {
            toast.show(displayID: nil, pngData: data, width: image.width, height: image.height,
                       statusText: "Проверка превью", currentTheme: style.theme, cleanEnabled: false,
                       sendLabel: "Вставить", persistent: true, actions: actions)
        }
        show()
        let panel = try XCTUnwrap(app.windows.first { window in
            window.contentView?.subviews.contains(where: { ($0 as? GlassButton)?.title == "Оформление" }) == true
        })
        let button = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? GlassButton }
            .first { $0.title == "Оформление" })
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
        XCTAssertTrue(try swatch(.apricot).accessibilityPerformPress())
        XCTAssertTrue(try swatch(.jade).accessibilityPerformPress())
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(app.windows.contains { $0 is AppearancePanel && $0.isVisible })
        XCTAssertTrue(try swatch(.jade).isSelected)
        XCTAssertTrue(applied.isEmpty)
        show() // A save completion cannot reset the draft.
        XCTAssertTrue(try swatch(.jade).isSelected)
        XCTAssertTrue(try action("Отмена").accessibilityPerformPress())
        XCTAssertTrue(try swatch(.iris).isSelected)
        XCTAssertTrue(applied.isEmpty)
        XCTAssertTrue(try swatch(.blackCherry).accessibilityPerformPress())
        let done = try action("Готово")
        for _ in 0..<100 where !done.isEnabled { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done.accessibilityPerformPress())
        XCTAssertEqual(applied, [.blackCherry])
        toast.setPhotoRendering(true)
        XCTAssertFalse(try action("Копировать").isEnabled)
        XCTAssertFalse(try action("Вставить").isEnabled)
        XCTAssertTrue(try swatch(.blackCherry).isSelected)
        toast.setPhotoRendering(false) // A failed export restores the old image and actions.
        XCTAssertTrue(try swatch(.iris).isSelected)
        XCTAssertTrue(try action("Копировать").isEnabled)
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
