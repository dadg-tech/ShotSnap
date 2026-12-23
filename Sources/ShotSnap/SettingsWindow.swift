import SwiftUI
import ServiceManagement
import Carbon.HIToolbox

enum SettingsSection: CaseIterable {
    case general, delivery, appearance, clips, shortcuts

    var title: String {
        switch self {
        case .general: localized("Основные", "General")
        case .delivery: localized("После съёмки", "After Capture")
        case .appearance: localized("Оформление", "Appearance")
        case .clips: localized("Клипы", "Clips")
        case .shortcuts: localized("Сочетания клавиш", "Keyboard Shortcuts")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .delivery: "square.and.arrow.up"
        case .appearance: "paintpalette"
        case .clips: "film"
        case .shortcuts: "keyboard"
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

@MainActor
final class SettingsModel: ObservableObject {
    @Published var section = SettingsSection.general
    @Published var language = AppLanguage.preference {
        didSet {
            AppLanguage.preference = language
            app?.languageDidChange()
        }
    }
    let config: ConfigStore
    weak var app: AppDelegate?
    let updater: AppUpdater?

    init(config: ConfigStore, app: AppDelegate? = nil, updater: AppUpdater? = nil) {
        self.config = config
        self.app = app
        self.updater = updater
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
    init(model: SettingsModel) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 924, height: 600),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = localized("Настройки ShotSnap", "ShotSnap Settings")
        let split = NSSplitViewController()
        let navigation = NSHostingController(rootView: SettingsSidebar(model: model))
        let detail = NSHostingController(rootView: SettingsDetail(model: model))
        navigation.sizingOptions = []
        detail.sizingOptions = []
        let sidebar = NSSplitViewItem(sidebarWithViewController: navigation)
        sidebar.minimumThickness = 195
        sidebar.maximumThickness = 260
        sidebar.canCollapse = false
        sidebar.preferredThicknessFraction = 0.23
        let content = NSSplitViewItem(viewController: detail)
        content.minimumThickness = 604
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(content)
        split.splitView.isVertical = true
        contentViewController = split
        contentMinSize = NSSize(width: 808, height: 460)
        setContentSize(NSSize(width: 924, height: 600))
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

private struct SettingsSidebar: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        List(SettingsSection.allCases, id: \.self, selection: $model.section) { section in
            Label(section.title, systemImage: section.symbol)
        }
        .listStyle(.sidebar)
        .id(model.language)
        .safeAreaInset(edge: .bottom, alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("ShotSnap").fontWeight(.medium)
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text(localized("Версия \(version)", "Version \(version)")).font(.caption)
                }
            }
            .foregroundStyle(.secondary)
            .padding()
            .accessibilityElement(children: .combine)
        }
    }
}

private struct DefaultAppearance: View {
    @StateObject private var appearance: AppearanceModel

    init(config: ConfigStore) {
        _appearance = StateObject(wrappedValue: AppearanceModel(style: config.snapshot(), source: .sample) { style, old in
            config.applyAppearance(style, replacing: old)
            if old.autoTrimMargins != style.autoTrimMargins { config.autoTrimMargins = style.autoTrimMargins }
            if old.stripPostUI != style.stripPostUI { config.stripPostUI = style.stripPostUI }
        })
    }

    var body: some View { AppearanceEditor(model: appearance) }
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

private struct UpdatesSettingsContent: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var updater: AppUpdater

    private var status: (text: String, isError: Bool) {
        switch updater.state {
        case .idle:
            if let last = model.config.lastUpdateCheckDate {
                return (String(format: localized("Последняя проверка: %@", "Last checked: %@"), last.formatted(date: .abbreviated, time: .shortened)), false)
            }
            return (localized("Проверка ещё не выполнялась", "Not checked yet"), false)
        case .checking:
            return (localized("Проверка обновлений…", "Checking for updates…"), false)
        case let .upToDate(_, date):
            return (String(format: localized("Установлена последняя версия (проверено %@)", "Up to date (checked %@)"), date.formatted(date: .abbreviated, time: .shortened)), false)
        case let .available(release):
            return (String(format: localized("Доступно обновление v%@", "Update v%@ is available"), release.version.description), false)
        case let .downloading(release):
            return (String(format: localized("Загрузка v%@…", "Downloading v%@…"), release.version.description), false)
        case let .installing(release):
            return (String(format: localized("Установка v%@…", "Installing v%@…"), release.version.description), false)
        case let .error(message):
            return (message, true)
        }
    }

    var body: some View {
        Toggle(
            localized("Проверять обновления автоматически", "Check for Updates Automatically"),
            isOn: Binding(
                get: { model.config.automaticallyChecksForUpdates },
                set: { model.setAutomaticallyChecksForUpdates($0) }
            )
        )
        LabeledContent(localized("Текущая версия", "Current Version"), value: "v\(updater.currentVersion)")
        LabeledContent(localized("Статус", "Status")) {
            Text(status.text)
                .foregroundStyle(status.isError ? Color.red : Color.secondary)
                .multilineTextAlignment(.trailing)
        }
        HStack(spacing: 8) {
            Button(localized("Проверить обновления…", "Check for Updates…")) {
                model.checkForUpdates()
            }
            .disabled(updater.isBusy)
            if let release = updater.availableRelease {
                let canInstall = UpdateInstaller.canInstallInPlace(bundleURL: updater.bundleURL)
                Button(canInstall
                    ? localized("Установить обновление", "Install Update")
                    : localized("Открыть релиз v\(release.version)", "Open Release v\(release.version)")) {
                    model.installUpdate(release)
                }
                Button(localized("Пропустить версию", "Skip This Version")) {
                    model.skipUpdate(release)
                }
            }
            Button(localized("Открыть релиз", "Open Release")) {
                model.openReleasePage()
            }
        }
        if let release = updater.availableRelease {
            let canInstall = UpdateInstaller.canInstallInPlace(bundleURL: updater.bundleURL)
            Text(canInstall
                ? String(format: localized("Доступна версия v%@. Обновление скачается, проверится по SHA-256 и установится на месте.", "Version v%@ is available. It will be downloaded, verified with SHA-256, and installed in place."), release.version.description)
                : String(format: localized("Доступна версия v%@. Автоматическая установка недоступна — откроется страница релиза на GitHub.", "Version v%@ is available. Automatic installation is unavailable; the GitHub release page will open."), release.version.description))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SettingsDetail: View {
    @ObservedObject var model: SettingsModel
    private var config: ConfigStore { model.config }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.section.title).font(.title2.bold()).padding(.horizontal, 20).padding(.top, 18)
            if model.section == .appearance {
                DefaultAppearance(config: config)
            } else {
                Form {
                    switch model.section {
                    case .general: general
                    case .delivery: delivery
                    case .clips: clips
                    case .shortcuts: shortcuts
                    case .appearance: EmptyView()
                    }
                }.formStyle(.grouped).toggleStyle(SettingsSwitchStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.objectWillChange.send()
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
                SMAppService.mainApp.status == .enabled
            }, set: { _ in
                model.app?.toggleLaunchAtLogin()
                model.objectWillChange.send()
            }))
            if SMAppService.mainApp.status == .requiresApproval {
                Button(localized("Разрешить запуск при входе…", "Allow Opening at Login…")) { SMAppService.openSystemSettingsLoginItems() }
            }
            Toggle(localized("Звук затвора", "Shutter Sound"), isOn: model.binding(\.playSound))
            Toggle(localized("Показывать курсор на снимке", "Show Pointer in Captures"), isOn: model.binding(\.includeCursor))
        }
        Section(localized("Разрешения macOS", "macOS Permissions")) {
            permission(localized("Запись экрана", "Screen Recording"), localized("Для снимков и записи клипов", "For screenshots and clips"), granted: CGPreflightScreenCaptureAccess()) {
                model.app?.openScreenRecordingSettings()
            }
            permission(localized("Универсальный доступ", "Accessibility"), localized("Для съёмки элементов, сочетаний клавиш и вставки", "For element capture, shortcuts and pasting"),
                       granted: AXIsProcessTrusted()) { model.app?.openAccessibilitySettings() }
            permission(localized("Мониторинг ввода", "Input Monitoring"), localized("Если сочетания клавиш не срабатывают", "If keyboard shortcuts don’t work"),
                       granted: CGPreflightListenEventAccess()) { model.app?.openInputMonitoringSettings() }
        }
        Section(localized("Диагностика", "Diagnostics")) {
            let active = model.app?.shortcutsActive ?? false
            LabeledContent(localized("Сочетания клавиш", "Keyboard Shortcuts"), value: !config.interceptShortcut ? localized("Выключены", "Off") :
                           (active ? localized("Работают", "Active") : localized("Проверьте разрешения", "Check permissions")))
            let memory = ImageStyler.currentPhysicalFootprintMB()
            LabeledContent(localized("Занято памяти", "Memory Usage"), value: String(format: localized("%.1f МБ", "%.1f MB"), memory > 0 ? memory : ImageStyler.currentResidentMB()))
        }
        Section(localized("Обновления", "Updates")) {
            if let updater = model.updater {
                UpdatesSettingsContent(model: model, updater: updater)
            } else {
                Text(localized("Проверка обновлений недоступна.", "Update checks are unavailable."))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func permission(_ title: String, _ note: String, granted: Bool, open: @escaping () -> Void) -> some View {
        LabeledContent {
            if granted { Label(localized("Разрешено", "Allowed"), systemImage: "checkmark.circle").foregroundStyle(.secondary) }
            else { Button(localized("Открыть настройки…", "Open Settings…"), action: open) }
        } label: {
            Text(title)
            Text(note)
        }
    }

    private var targets: [(name: String, bundleID: String)] {
        var apps = AppDelegate.knownChatApps.filter {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil
        }
        if !config.pasteTargetBundleID.isEmpty && !apps.contains(where: { $0.bundleID == config.pasteTargetBundleID }) {
            apps.append((config.pasteTargetName.isEmpty ? config.pasteTargetBundleID : config.pasteTargetName,
                         config.pasteTargetBundleID))
        }
        return apps
    }

    @ViewBuilder private var delivery: some View {
        Section {
            ForEach(CaptureAction.allCases, id: \.self) { item in
                Toggle(item.title, isOn: model.binding(item.setting))
            }
            if config.snapshot().needsPersistentPreview {
                Text(localized("Все действия выключены. Превью останется на экране до закрытия или нового захвата.", "All actions are off. The preview stays open until you close it or take another capture."))
                    .foregroundStyle(.secondary)
            }
        }
        Section {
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
            Picker(localized("Формат экспорта", "Export Format"), selection: Binding(get: { config.clipFormat }, set: { format in
                model.app?.setClipFormat(format)
            })) {
                Text("GIF").tag(ClipFormat.gif)
                Text("MP4").tag(ClipFormat.mp4)
            }.pickerStyle(.segmented)
            Text(localized("Клипы используют общие параметры оформления и действия после съёмки. При отключённом сохранении для клипа создаётся временный файл.", "Clips share appearance and post-capture settings. If saving is off, ShotSnap creates a temporary file."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var shortcuts: some View {
        Section {
            Picker(localized("Снять область", "Capture Area"), selection: Binding(get: { config.hotkeyPreset }, set: { model.chooseShortcut($0) })) {
                ForEach(HotkeyPreset.allCases.filter { $0 != .custom }, id: \.self) { preset in
                    Text(preset == .disabled ? localized("Выключить сочетания", "Disable Shortcuts") : preset.shortLabel).tag(preset)
                }
                if config.customKeyCode >= 0 { Text(config.customShortcutLabel).tag(HotkeyPreset.custom) }
            }
            Button(localized("Задать своё сочетание…", "Record Shortcut…")) { model.recordShortcut() }
            LabeledContent(localized("Снять элемент", "Capture Element"), value: config.interceptShortcut ? "⌘⌥⇧2" : localized("Выключено", "Off"))
            if config.hotkeyPreset == .cmdShift4 {
                Text(localized("Это сочетание используется для системных снимков macOS.", "macOS uses this shortcut for screenshots.")).foregroundStyle(.secondary)
            }
        }
        Section(localized("Окна", "Windows")) {
            LabeledContent(localized("По центру экрана", "Center Window"), value: "fn ⌃C")
            LabeledContent(localized("Отменить в редакторе", "Undo in Editor"), value: "⌘Z")
            LabeledContent(localized("Повторить в редакторе", "Redo in Editor"), value: "⇧⌘Z")
        }
        Section {
            Button(localized("Восстановить по умолчанию", "Restore Defaults")) { model.resetShortcuts() }
            Text(localized("Снять область ⌘⇧2  ·  Снять элемент ⌘⌥⇧2", "Capture Area ⌘⇧2  ·  Capture Element ⌘⌥⇧2")).foregroundStyle(.secondary)
        }
    }
}
