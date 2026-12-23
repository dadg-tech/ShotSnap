import SwiftUI
import ServiceManagement
import Carbon.HIToolbox

enum SettingsSection: CaseIterable {
    case general, delivery, appearance, clips, shortcuts, updates

    var title: String {
        switch self {
        case .general: localized("Основные", "General")
        case .delivery: localized("После съёмки", "After Capture")
        case .appearance: localized("Оформление", "Appearance")
        case .clips: localized("Клипы", "Clips")
        case .shortcuts: localized("Сочетания клавиш", "Keyboard Shortcuts")
        case .updates: localized("Обновления", "Updates")
        }
    }

    var subtitle: String {
        switch self {
        case .general: localized("Язык, автозапуск, разрешения macOS и диагностика", "Language, login item, macOS permissions, and diagnostics")
        case .delivery: localized("Куда попадают снимки и клипы сразу после захвата", "Choose what happens right after every screenshot or clip")
        case .appearance: localized("Фон, скругление, тени и выравнивание по умолчанию", "Default canvas background, rounding, shadows, and alignment")
        case .clips: localized("Формат записи коротких видео и GIF-клипов", "Default export format for screen clips")
        case .shortcuts: localized("Глобальные клавиши захвата и управление окнами", "Global capture hotkeys and window shortcuts")
        case .updates: localized("Автоматические проверки и установка релизов с GitHub", "Automatic GitHub Release checks and in-place updates")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .delivery: "square.and.arrow.up.fill"
        case .appearance: "paintpalette.fill"
        case .clips: "film.fill"
        case .shortcuts: "command"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }

    var badgeColors: (Color, Color) {
        switch self {
        case .general: (Color(red: 0.34, green: 0.56, blue: 0.96), Color(red: 0.18, green: 0.36, blue: 0.78))
        case .delivery: (Color(red: 0.22, green: 0.74, blue: 0.97), Color(red: 0.04, green: 0.45, blue: 0.80))
        case .appearance: (Color(red: 0.64, green: 0.46, blue: 0.98), Color(red: 0.42, green: 0.24, blue: 0.82))
        case .clips: (Color(red: 0.96, green: 0.44, blue: 0.48), Color(red: 0.78, green: 0.20, blue: 0.34))
        case .shortcuts: (Color(red: 0.96, green: 0.65, blue: 0.22), Color(red: 0.82, green: 0.40, blue: 0.08))
        case .updates: (Color(red: 0.18, green: 0.80, blue: 0.62), Color(red: 0.07, green: 0.55, blue: 0.44))
        }
    }
}

enum CaptureAction: CaseIterable {
    case copy, save, preview

    var title: String {
        switch self {
        case .copy: localized("Копировать в буфер", "Copy to Clipboard")
        case .save: localized("Сохранять файл", "Save File")
        case .preview: localized("Показывать превью", "Show Preview")
        }
    }

    var note: String {
        switch self {
        case .copy: localized("Оставляет снимок или ссылку на клип в буфере обмена", "Leaves the image or clip file URL on the clipboard")
        case .save: localized("Сохраняет файл в системную папку снимков macOS", "Saves a permanent file in the macOS screenshots folder")
        case .preview: localized("Показывает плавающую панель на 5 секунд после захвата", "Shows a floating preview pill for 5 seconds after capture")
        }
    }

    var symbol: String {
        switch self {
        case .copy: "doc.on.doc"
        case .save: "square.and.arrow.down"
        case .preview: "eye"
        }
    }

    @MainActor var setting: ReferenceWritableKeyPath<ConfigStore, Bool> {
        switch self {
        case .copy: \.autoCopy
        case .save: \.saveToDisk
        case .preview: \.showPreview
        }
    }
}

struct SettingsSystemSnapshot: Sendable {
    var loginStatus: SMAppService.Status = .notRegistered
    var screenRecordingGranted = false
    var accessibilityGranted = false
    var inputMonitoringGranted = false
    var memoryMB: Double = 0
    var installedChatApps: [(name: String, bundleID: String)] = []

    var allCorePermissionsGranted: Bool {
        screenRecordingGranted && accessibilityGranted
    }
}

@MainActor
final class SettingsModel: ObservableObject {
    @Published var section = SettingsSection.general
    @Published var hoveredSection: SettingsSection?
    @Published var language = AppLanguage.preference {
        didSet {
            AppLanguage.preference = language
            app?.languageDidChange()
        }
    }
    @Published private(set) var system = SettingsSystemSnapshot()

    let config: ConfigStore
    weak var app: AppDelegate?
    let updater: AppUpdater?

    private var refreshTask: Task<Void, Never>?
    private var cachedAppearance: AppearanceModel?

    var appearanceModel: AppearanceModel {
        let latest = config.snapshot()
        if let cachedAppearance, Self.matchesAppearance(cachedAppearance.style, latest) {
            return cachedAppearance
        }
        let config = self.config
        let model = AppearanceModel(
            style: latest,
            source: .sample,
            wallpapers: cachedAppearance?.wallpapers
        ) { style, old in
            config.applyAppearance(style, replacing: old)
            if old.autoTrimMargins != style.autoTrimMargins { config.autoTrimMargins = style.autoTrimMargins }
            if old.stripPostUI != style.stripPostUI { config.stripPostUI = style.stripPostUI }
        }
        cachedAppearance = model
        return model
    }

    private static func matchesAppearance(_ lhs: StyleConfig, _ rhs: StyleConfig) -> Bool {
        lhs.theme == rhs.theme
            && lhs.padding == rhs.padding
            && lhs.aspectRatio == rhs.aspectRatio
            && lhs.cornerRadius == rhs.cornerRadius
            && lhs.alignment == rhs.alignment
            && lhs.customColor == rhs.customColor
            && lhs.shadowPercent == rhs.shadowPercent
            && lhs.autoTrimMargins == rhs.autoTrimMargins
            && lhs.stripPostUI == rhs.stripPostUI
            && lhs.exportFormat == rhs.exportFormat
    }

    init(config: ConfigStore, app: AppDelegate? = nil, updater: AppUpdater? = nil) {
        self.config = config
        self.app = app
        self.updater = updater
    }

    /// Refreshes XPC/TCC/LaunchServices state off the main thread so tab switches stay 120fps.
    func refreshSystemState() {
        refreshTask?.cancel()
        let knownApps = AppDelegate.knownChatApps
        refreshTask = Task.detached(priority: .userInitiated) {
            let loginStatus = SMAppService.mainApp.status
            let screenRecording = CGPreflightScreenCaptureAccess()
            let accessibility = AXIsProcessTrusted()
            let inputMonitoring = CGPreflightListenEventAccess()
            let physical = ImageStyler.currentPhysicalFootprintMB()
            let memoryMB = physical > 0 ? physical : ImageStyler.currentResidentMB()
            let installed = knownApps.filter {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil
            }
            let snapshot = SettingsSystemSnapshot(
                loginStatus: loginStatus,
                screenRecordingGranted: screenRecording,
                accessibilityGranted: accessibility,
                inputMonitoringGranted: inputMonitoring,
                memoryMB: memoryMB,
                installedChatApps: installed
            )
            await MainActor.run { [weak self] in
                guard !Task.isCancelled else { return }
                self?.system = snapshot
            }
        }
    }

    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        objectWillChange.send()
        config.automaticallyChecksForUpdates = enabled
        updater?.automaticChecksPreferenceDidChange()
    }

    func checkForUpdates() {
        guard let updater else { return }
        objectWillChange.send()
        Task { @MainActor [weak self] in
            await updater.checkForUpdates()
            self?.app?.presentManualUpdateResult()
        }
    }

    func installUpdate(_ release: ReleaseInfo) {
        updater?.install(release)
    }

    func skipUpdate(_ release: ReleaseInfo) {
        updater?.skip(release)
    }

    func openReleasePage() {
        updater?.openReleasePage()
    }

    func binding<T>(_ key: ReferenceWritableKeyPath<ConfigStore, T>) -> Binding<T> {
        Binding(get: { self.config[keyPath: key] }, set: { newValue in
            self.objectWillChange.send()
            self.config[keyPath: key] = newValue
        })
    }

    func chooseShortcut(_ preset: HotkeyPreset) {
        objectWillChange.send()
        config.hotkeyPreset = preset
        app?.applyHotkeys()
    }

    func resetShortcuts() {
        objectWillChange.send()
        config.resetShortcuts()
        app?.applyHotkeys()
    }

    func recordShortcut() {
        let dialog = NSAlert()
        dialog.messageText = localized("Нажмите сочетание клавиш", "Press a keyboard shortcut")
        dialog.informativeText = localized("Используйте букву или цифру вместе с ⌘, ⌥ или ⌃. Esc отменяет запись.", "Use a letter or number with ⌘, ⌥ or ⌃. Press Esc to cancel.")
        dialog.addButton(withTitle: localized("Отмена", "Cancel"))
        app?.pauseHotkeys()
        defer { app?.applyHotkeys() }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == kVK_Escape {
                NSApp.stopModal()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
            guard !flags.intersection([.command, .option, .control]).isEmpty,
                  let key = event.characters(byApplyingModifiers: [])?.lowercased(), key.count == 1,
                  key.first?.isLetter == true || key.first?.isNumber == true,
                  !(event.keyCode == kVK_ANSI_2 && flags == [.command, .shift, .option]),
                  !(flags == [.command] && [kVK_ANSI_V, kVK_ANSI_Q].contains(Int(event.keyCode))) else {
                NSSound.beep()
                dialog.informativeText = localized("Сочетание недоступно. Попробуйте другую букву или цифру с ⌘, ⌥ или ⌃.", "Shortcut unavailable. Try another letter or number with ⌘, ⌥ or ⌃.")
                return nil
            }
            self.objectWillChange.send()
            self.config.customKeyTitle = key
            self.config.customKeyCode = Int(event.keyCode)
            self.config.customModifiers = UInt64(flags.rawValue)
            self.config.hotkeyPreset = .custom
            NSApp.stopModal()
            return nil
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        dialog.runModal()
    }
}

@MainActor
final class SettingsWindow: NSWindow {
    private let model: SettingsModel

    init(model: SettingsModel) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: 940, height: 620),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = localized("Настройки ShotSnap", "ShotSnap Settings")
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isMovableByWindowBackground = true

        let split = NSSplitViewController()
        let navigation = NSHostingController(rootView: SettingsSidebar(model: model))
        let detail = NSHostingController(rootView: SettingsDetail(model: model))
        navigation.sizingOptions = []
        detail.sizingOptions = []
        let sidebar = NSSplitViewItem(sidebarWithViewController: navigation)
        sidebar.minimumThickness = 216
        sidebar.maximumThickness = 260
        sidebar.canCollapse = false
        sidebar.preferredThicknessFraction = 0.24
        let content = NSSplitViewItem(viewController: detail)
        content.minimumThickness = 604
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(content)
        split.splitView.isVertical = true
        contentViewController = split
        contentMinSize = NSSize(width: 828, height: 480)
        setContentSize(NSSize(width: 940, height: 620))
        center()
        setFrameAutosaveName("ShotSnapSettings")
    }

    override func sendEvent(_ event: NSEvent) {
        if !handleCenterShortcut(event) { super.sendEvent(event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            switch event.keyCode {
            case UInt16(kVK_ANSI_W): performClose(nil); return true
            case UInt16(kVK_ANSI_Q): NSApp.terminate(nil); return true
            case UInt16(kVK_ANSI_Comma): present(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    private var presentation: Task<Void, Never>?
    private var restoreAccessory = false

    func present() {
        model.refreshSystemState()
        presentation?.cancel()
        let previousApp = NSWorkspace.shared.frontmostApplication
        // Let status-menu tracking finish before activating an accessory app.
        presentation = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            if NSApp.activationPolicy() == .accessory {
                self.restoreAccessory = NSApp.setActivationPolicy(.regular)
            }
            if self.isMiniaturized { self.deminiaturize(nil) }
            self.makeKeyAndOrderFront(nil)
            guard !NSApp.isActive else { return }
            NSApp.activate()

            // Cooperative activation can be declined after a status-menu action.
            // Only follow up while the original app still owns the focus.
            await Task.yield()
            guard !Task.isCancelled, self.isVisible, !self.isMiniaturized else { return }
            if !NSApp.isActive {
                guard NSWorkspace.shared.frontmostApplication == previousApp else { return }
                NSApp.activate(ignoringOtherApps: true)
            }
            if !self.isKeyWindow { self.makeKeyAndOrderFront(nil) }
        }
    }

    override func close() {
        presentation?.cancel()
        presentation = nil
        super.close()
        if restoreAccessory {
            restoreAccessory = false
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

// MARK: - Shared Design Primitives

@MainActor
private var looseInkAccent: Color { Color(nsColor: LooseInk.action) }

private struct SectionIconBadge: View {
    let symbol: String
    let colors: (Color, Color)
    var size: CGFloat = 24
    var iconSize: CGFloat = 12

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: [colors.0, colors.1], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
                )
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

private struct KeycapView: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .frame(minWidth: 22, minHeight: 22)
                    .padding(.horizontal, key.count > 1 ? 6 : 2)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(.quaternary.opacity(0.65))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(.primary.opacity(0.14), lineWidth: 0.75)
                    )
                    .shadow(color: .black.opacity(0.12), radius: 0.5, y: 1)
            }
        }
    }
}

private struct SidebarRow: View {
    let section: SettingsSection
    let isSelected: Bool
    let isHovered: Bool
    let hasBadge: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                SectionIconBadge(symbol: section.symbol, colors: section.badgeColors, size: 24, iconSize: 11.5)
                Text(section.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.86))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if hasBadge {
                    Circle()
                        .fill(looseInkAccent)
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(backgroundFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isSelected ? looseInkAccent.opacity(0.42) : .clear, lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
    }

    private var backgroundFill: Color {
        if isSelected { return looseInkAccent.opacity(0.18) }
        if isHovered { return Color.primary.opacity(0.06) }
        return .clear
    }
}

// MARK: - Sidebar

private struct SettingsSidebar: View {
    @ObservedObject var model: SettingsModel

    private var versionString: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? model.updater?.currentVersion.description
            ?? "1.3.0"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand header below macOS traffic lights
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text("ShotSnap")
                        .font(.system(size: 14, weight: .bold))
                    Text("v\(versionString)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 16)

            // Navigation items
            VStack(spacing: 3) {
                ForEach(SettingsSection.allCases, id: \.self) { section in
                    SidebarRow(
                        section: section,
                        isSelected: model.section == section,
                        isHovered: model.hoveredSection == section,
                        hasBadge: section == .updates && model.updater?.availableRelease != nil,
                        onHover: { hovering in
                            if hovering {
                                model.hoveredSection = section
                            } else if model.hoveredSection == section {
                                model.hoveredSection = nil
                            }
                        }
                    ) {
                        model.section = section
                    }
                }
            }
            .padding(.horizontal, 10)
            .id(model.language)

            Spacer()

            // Live readiness status footer
            HStack(spacing: 7) {
                Circle()
                    .fill(model.system.allCorePermissionsGranted ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(model.system.allCorePermissionsGranted
                     ? localized("Готов к съёмке", "Ready to Capture")
                     : localized("Нужны разрешения", "Needs Permissions"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.quaternary.opacity(0.45))
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tint(looseInkAccent)
    }
}

/// Match the compact switch in System Settings without shrinking the
/// surrounding form, labels, segmented pickers or appearance sliders.
private struct SettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration)
            .toggleStyle(.switch)
            .controlSize(.mini)
            .font(.body)
    }
}

// MARK: - Updates Detail View

private struct UpdatesSettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var updater: AppUpdater

    private var status: (text: String, symbol: String, color: Color, isBusy: Bool) {
        switch updater.state {
        case .idle:
            if let last = model.config.lastUpdateCheckDate {
                return (
                    String(format: localized("Последняя проверка: %@", "Last checked: %@"), last.formatted(date: .abbreviated, time: .shortened)),
                    "clock",
                    .secondary,
                    false
                )
            }
            return (localized("Проверка ещё не выполнялась", "Not checked yet"), "sparkles", .secondary, false)
        case .checking:
            return (localized("Проверка обновлений…", "Checking for updates…"), "arrow.triangle.2.circlepath", looseInkAccent, true)
        case let .upToDate(_, date):
            return (
                String(format: localized("Установлена последняя версия · %@", "Up to date · %@"), date.formatted(date: .abbreviated, time: .shortened)),
                "checkmark.circle.fill",
                .green,
                false
            )
        case let .available(release):
            return (
                String(format: localized("Доступна версия v%@", "Version v%@ is available"), release.version.description),
                "arrow.down.circle.fill",
                looseInkAccent,
                false
            )
        case let .downloading(release):
            return (
                String(format: localized("Загрузка v%@…", "Downloading v%@…"), release.version.description),
                "arrow.down.circle",
                looseInkAccent,
                true
            )
        case let .installing(release):
            return (
                String(format: localized("Установка v%@…", "Installing v%@…"), release.version.description),
                "shippingbox",
                looseInkAccent,
                true
            )
        case let .error(message):
            return (message, "exclamationmark.triangle.fill", .red, false)
        }
    }

    var body: some View {
        Section {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .shadow(color: .black.opacity(0.22), radius: 4, y: 2)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("ShotSnap")
                            .font(.headline)
                        Text("v\(updater.currentVersion.description)")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(looseInkAccent.opacity(0.16)))
                            .foregroundStyle(looseInkAccent)
                    }
                    HStack(spacing: 6) {
                        if status.isBusy {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: status.symbol)
                                .foregroundStyle(status.color)
                        }
                        Text(status.text)
                            .font(.subheadline)
                            .foregroundStyle(status.color == .red ? .red : .secondary)
                    }
                }

                Spacer()

                Button {
                    if let release = updater.availableRelease {
                        model.installUpdate(release)
                    } else {
                        model.checkForUpdates()
                    }
                } label: {
                    if let release = updater.availableRelease {
                        let canInstall = UpdateInstaller.canInstallInPlace(bundleURL: updater.bundleURL)
                        Text(canInstall
                             ? localized("Установить v\(release.version)", "Install v\(release.version)")
                             : localized("Открыть релиз v\(release.version)", "Open Release v\(release.version)"))
                    } else {
                        Text(localized("Проверить сейчас", "Check Now"))
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(updater.isBusy)
            }
            .padding(.vertical, 4)

            if let release = updater.availableRelease {
                let canInstall = UpdateInstaller.canInstallInPlace(bundleURL: updater.bundleURL)
                VStack(alignment: .leading, spacing: 8) {
                    Text(canInstall
                         ? String(format: localized("Обновление v%@ скачается с GitHub Releases, проверится по SHA-256 и установится на месте с перезапуском.", "Update v%@ downloads from GitHub Releases, verifies SHA-256, and installs in place with automatic relaunch."), release.version.description)
                         : String(format: localized("Автоматическая установка недоступна для этой копии приложения — откроется страница релиза v%@ на GitHub.", "In-place installation is unavailable for this copy — the GitHub Release page for v%@ will open."), release.version.description))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        Button(localized("Пропустить версию", "Skip This Version")) {
                            model.skipUpdate(release)
                        }
                        Button(localized("Страница релиза…", "Release Notes…")) {
                            model.openReleasePage()
                        }
                        .buttonStyle(.link)
                    }
                }
            }
        }

        Section(localized("Параметры", "Preferences")) {
            Toggle(
                localized("Проверять обновления автоматически", "Check for Updates Automatically"),
                isOn: Binding(
                    get: { model.config.automaticallyChecksForUpdates },
                    set: { model.setAutomaticallyChecksForUpdates($0) }
                )
            )
            LabeledContent(localized("Источник релизов", "Release Channel")) {
                Button("GitHub · dadg-tech/ShotSnap") {
                    model.openReleasePage()
                }
                .buttonStyle(.link)
            }
        }
    }
}

// MARK: - Detail Container

private struct SettingsDetail: View {
    @ObservedObject var model: SettingsModel
    private var config: ConfigStore { model.config }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Section header
            HStack(spacing: 12) {
                SectionIconBadge(symbol: model.section.symbol, colors: model.section.badgeColors, size: 32, iconSize: 15)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.section.title)
                        .font(.system(size: 20, weight: .bold))
                    Text(model.section.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 10)

            Divider().opacity(0.45)

            if model.section == .appearance {
                AppearanceEditor(model: model.appearanceModel)
            } else {
                Form {
                    switch model.section {
                    case .general: general
                    case .delivery: delivery
                    case .clips: clips
                    case .shortcuts: shortcuts
                    case .updates: updates
                    case .appearance: EmptyView()
                    }
                }
                .formStyle(.grouped)
                .toggleStyle(SettingsSwitchStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tint(looseInkAccent)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshSystemState()
        }
    }

    @ViewBuilder private var general: some View {
        Section {
            Picker(localized("Язык", "Language"), selection: $model.language) {
                Text(localized("Системный", "System Default")).tag(AppLanguage.system)
                Text("Русский").tag(AppLanguage.ru)
                Text("English").tag(AppLanguage.en)
            }
            Toggle(localized("Запускать при входе", "Open at Login"), isOn: Binding(get: {
                model.system.loginStatus == .enabled
            }, set: { _ in
                model.app?.toggleLaunchAtLogin()
                model.refreshSystemState()
            }))
            if model.system.loginStatus == .requiresApproval {
                Button(localized("Разрешить запуск при входе…", "Allow Opening at Login…")) {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            Toggle(localized("Звук затвора", "Shutter Sound"), isOn: model.binding(\.playSound))
            Toggle(localized("Показывать курсор на снимке", "Show Pointer in Captures"), isOn: model.binding(\.includeCursor))
        }

        Section(localized("Разрешения macOS", "macOS Permissions")) {
            permission(
                localized("Запись экрана", "Screen Recording"),
                localized("Для снимков и записи клипов", "For screenshots and clips"),
                granted: model.system.screenRecordingGranted
            ) { model.app?.openScreenRecordingSettings() }

            permission(
                localized("Универсальный доступ", "Accessibility"),
                localized("Для съёмки элементов, сочетаний клавиш и вставки", "For element capture, shortcuts and pasting"),
                granted: model.system.accessibilityGranted
            ) { model.app?.openAccessibilitySettings() }

            permission(
                localized("Мониторинг ввода", "Input Monitoring"),
                localized("Если сочетания клавиш не срабатывают", "If keyboard shortcuts don’t work"),
                granted: model.system.inputMonitoringGranted
            ) { model.app?.openInputMonitoringSettings() }
        }

        Section(localized("Диагностика", "Diagnostics")) {
            let active = model.app?.shortcutsActive ?? false
            LabeledContent(localized("Сочетания клавиш", "Keyboard Shortcuts")) {
                statusPill(
                    text: !config.interceptShortcut
                        ? localized("Выключены", "Off")
                        : (active ? localized("Работают", "Active") : localized("Проверьте разрешения", "Check permissions")),
                    color: !config.interceptShortcut ? .secondary : (active ? .green : .orange)
                )
            }
            LabeledContent(
                localized("Занято памяти", "Memory Usage"),
                value: String(format: localized("%.1f МБ", "%.1f MB"), model.system.memoryMB)
            )
        }
    }

    @ViewBuilder private var updates: some View {
        if let updater = model.updater {
            UpdatesSettingsView(model: model, updater: updater)
        } else {
            Section {
                Text(localized("Проверка обновлений недоступна.", "Update checks are unavailable."))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func statusPill(text: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(color == .secondary ? .secondary : color)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.14)))
    }

    private func permission(_ title: String, _ note: String, granted: Bool, open: @escaping () -> Void) -> some View {
        LabeledContent {
            if granted {
                statusPill(text: localized("Разрешено", "Allowed"), color: .green)
            } else {
                Button(localized("Открыть…", "Open…"), action: open)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        } label: {
            Text(title)
            Text(note)
        }
    }

    private var targets: [(name: String, bundleID: String)] {
        var apps = model.system.installedChatApps
        if !config.pasteTargetBundleID.isEmpty && !apps.contains(where: { $0.bundleID == config.pasteTargetBundleID }) {
            apps.append((config.pasteTargetName.isEmpty ? config.pasteTargetBundleID : config.pasteTargetName,
                         config.pasteTargetBundleID))
        }
        return apps
    }

    @ViewBuilder private var delivery: some View {
        Section {
            ForEach(CaptureAction.allCases, id: \.self) { item in
                Toggle(isOn: model.binding(item.setting)) {
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(looseInkAccent)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                            Text(item.note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if config.snapshot().needsPersistentPreview {
                Text(localized("Все действия выключены. Превью останется на экране до закрытия или нового захвата.", "All actions are off. The preview stays open until you close it or take another capture."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        Section(localized("Автовставка", "Auto-Paste")) {
            Toggle(localized("Вставлять автоматически", "Paste Automatically"), isOn: model.binding(\.autoPaste))
            let apps = targets
            Picker(localized("Куда вставлять", "Paste Into"), selection: Binding(get: { config.pasteTargetBundleID }, set: { value in
                config.pasteTargetName = apps.first(where: { $0.bundleID == value })?.name ?? ""
                config.pasteTargetBundleID = value
                model.objectWillChange.send()
            })) {
                Text(localized("Активное приложение", "Active App")).tag("")
                ForEach(apps, id: \.bundleID) { app in Text(app.name).tag(app.bundleID) }
            }
            Button(localized("Выбрать приложение…", "Choose App…")) {
                model.app?.chooseCustomTargetApp()
                model.objectWillChange.send()
            }
            if !config.autoCopy && config.autoPaste {
                Text(localized("Для вставки ShotSnap временно меняет буфер и пытается вернуть его содержимое. Медленное приложение может получить прежние данные. Менеджеры буфера могут сохранить снимок в истории.", "ShotSnap temporarily replaces the clipboard and tries to restore it after pasting. A slow app may receive the previous content. Clipboard managers may keep the capture in their history."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        Section(localized("Файлы", "Files")) {
            Picker(localized("Формат снимка", "Screenshot Format"), selection: model.binding(\.exportFormat)) {
                Text("PNG").tag(ExportFormat.png)
                Text("JPEG").tag(ExportFormat.jpeg)
            }.pickerStyle(.segmented)
            LabeledContent(localized("Папка снимков", "Capture Folder")) {
                let directory = ScreenshotSaver.saveDirectory()
                Button(directory.path) { NSWorkspace.shared.open(directory) }
                    .buttonStyle(.link).lineLimit(1).truncationMode(.middle).help(directory.path)
            }
        }
    }

    private var clips: some View {
        Section {
            HStack(spacing: 12) {
                clipFormatCard(
                    format: .gif,
                    title: "GIF",
                    badge: "18 fps",
                    description: localized("Универсальный формат с автоповтором для любых чатов и документации", "Universal auto-looping format for chats, docs, and PRs")
                )
                clipFormatCard(
                    format: .mp4,
                    title: "MP4",
                    badge: "24 fps",
                    description: localized("Чёткое и компактное видео с плавной анимацией для Telegram и Slack", "Crisp, compact 24 fps video for Telegram, Slack, and web")
                )
            }
            .padding(.vertical, 4)

            Text(localized("Клипы используют общие параметры оформления и действия после съёмки. При отключённом сохранении создаётся временный файл.", "Clips share appearance and post-capture settings. If saving is off, ShotSnap creates a temporary file."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func clipFormatCard(format: ClipFormat, title: String, badge: String, description: String) -> some View {
        let selected = config.clipFormat == format
        return Button {
            model.app?.setClipFormat(format)
            model.objectWillChange.send()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title)
                        .font(.system(size: 15, weight: .bold))
                    Text(badge)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(selected ? looseInkAccent.opacity(0.22) : Color.primary.opacity(0.08)))
                        .foregroundStyle(selected ? looseInkAccent : .secondary)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? looseInkAccent : .secondary.opacity(0.5))
                }
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(selected ? looseInkAccent.opacity(0.11) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(selected ? looseInkAccent.opacity(0.65) : Color.primary.opacity(0.10), lineWidth: selected ? 1.25 : 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var shortcuts: some View {
        Section(localized("Захват", "Capture")) {
            Picker(localized("Снять область", "Capture Area"), selection: Binding(get: { config.hotkeyPreset }, set: { model.chooseShortcut($0) })) {
                ForEach(HotkeyPreset.allCases.filter { $0 != .custom }, id: \.self) { preset in
                    Text(preset == .disabled ? localized("Выключить сочетания", "Disable Shortcuts") : preset.shortLabel).tag(preset)
                }
                if config.customKeyCode >= 0 { Text(config.customShortcutLabel).tag(HotkeyPreset.custom) }
            }
            Button(localized("Задать своё сочетание…", "Record Shortcut…")) { model.recordShortcut() }
            LabeledContent(localized("Снять элемент", "Capture Element")) {
                if config.interceptShortcut {
                    KeycapView(keys: ["⌘", "⌥", "⇧", "2"])
                } else {
                    Text(localized("Выключено", "Off")).foregroundStyle(.secondary)
                }
            }
            if config.hotkeyPreset == .cmdShift4 {
                Text(localized("Это сочетание используется для системных снимков macOS.", "macOS uses this shortcut for screenshots.")).foregroundStyle(.secondary)
            }
        }
        Section(localized("Окна и редактор", "Windows & Editor")) {
            LabeledContent(localized("По центру экрана", "Center Window")) {
                KeycapView(keys: ["fn", "⌃", "C"])
            }
            LabeledContent(localized("Отменить в редакторе", "Undo in Editor")) {
                KeycapView(keys: ["⌘", "Z"])
            }
            LabeledContent(localized("Повторить в редакторе", "Redo in Editor")) {
                KeycapView(keys: ["⇧", "⌘", "Z"])
            }
        }
        Section {
            HStack {
                Button(localized("Восстановить по умолчанию", "Restore Defaults")) { model.resetShortcuts() }
                Spacer()
                HStack(spacing: 10) {
                    KeycapView(keys: ["⌘", "⇧", "2"])
                    KeycapView(keys: ["⌘", "⌥", "⇧", "2"])
                }
            }
        }
    }
}
