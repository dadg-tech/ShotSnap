import SwiftUI
import ServiceManagement
import Carbon.HIToolbox

enum SettingsSection: String, CaseIterable {
    case general = "Основные"
    case delivery = "После съёмки"
    case appearance = "Оформление"
    case clips = "Клипы"
    case shortcuts = "Сочетания клавиш"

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

enum CaptureAction: String, CaseIterable {
    case copy = "Копировать в буфер"
    case save = "Сохранять файл"
    case preview = "Показывать превью"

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
    let config: ConfigStore
    weak var app: AppDelegate?

    init(config: ConfigStore, app: AppDelegate? = nil) {
        self.config = config
        self.app = app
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
        dialog.messageText = "Нажмите сочетание клавиш"
        dialog.informativeText = "Используйте букву или цифру вместе с ⌘, ⌥ или ⌃. Esc отменяет запись."
        dialog.addButton(withTitle: "Отмена")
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
                dialog.informativeText = "Сочетание недоступно. Попробуйте другую букву или цифру с ⌘, ⌥ или ⌃."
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
        title = "Настройки ShotSnap"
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

    private var wantsPresentation = false
    private var restoreAccessory = false

    func present() {
        wantsPresentation = true
        // Let status-menu tracking finish before activating an accessory app.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.wantsPresentation else { return }
            if NSApp.activationPolicy() == .accessory {
                self.restoreAccessory = NSApp.setActivationPolicy(.regular)
            }
            if self.isMiniaturized { self.deminiaturize(nil) }
            NSApp.activate()
            self.makeKeyAndOrderFront(nil)
            if !NSApp.isActive { self.orderFrontRegardless() }
        }
    }

    override func close() {
        wantsPresentation = false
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
            Label(section.rawValue, systemImage: section.symbol)
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("ShotSnap").fontWeight(.medium)
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text("Версия \(version)").font(.caption)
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

private struct SettingsDetail: View {
    @ObservedObject var model: SettingsModel
    private var config: ConfigStore { model.config }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.section.rawValue).font(.title2.bold()).padding(.horizontal, 20).padding(.top, 18)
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
            Toggle("Запускать при входе", isOn: Binding(get: {
                SMAppService.mainApp.status == .enabled
            }, set: { _ in
                model.app?.toggleLaunchAtLogin()
                model.objectWillChange.send()
            }))
            if SMAppService.mainApp.status == .requiresApproval {
                Button("Разрешить запуск при входе…") { SMAppService.openSystemSettingsLoginItems() }
            }
            Toggle("Звук затвора", isOn: model.binding(\.playSound))
            Toggle("Показывать курсор на снимке", isOn: model.binding(\.includeCursor))
        }
        Section("Разрешения macOS") {
            permission("Запись экрана", "Для снимков и записи клипов", granted: CGPreflightScreenCaptureAccess()) {
                model.app?.openScreenRecordingSettings()
            }
            permission("Универсальный доступ", "Для съёмки элементов, сочетаний клавиш и вставки",
                       granted: AXIsProcessTrusted()) { model.app?.openAccessibilitySettings() }
            permission("Мониторинг ввода", "Если сочетания клавиш не срабатывают",
                       granted: CGPreflightListenEventAccess()) { model.app?.openInputMonitoringSettings() }
        }
        Section("Диагностика") {
            let active = model.app?.shortcutsActive ?? false
            LabeledContent("Сочетания клавиш", value: !config.interceptShortcut ? "Выключены" :
                           (active ? "Работают" : "Проверьте разрешения"))
            let memory = ImageStyler.currentPhysicalFootprintMB()
            LabeledContent("Занято памяти", value: String(format: "%.1f МБ", memory > 0 ? memory : ImageStyler.currentResidentMB()))
        }
    }

    private func permission(_ title: String, _ note: String, granted: Bool, open: @escaping () -> Void) -> some View {
        LabeledContent {
            if granted { Label("Разрешено", systemImage: "checkmark.circle").foregroundStyle(.secondary) }
            else { Button("Открыть настройки…", action: open) }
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
                Toggle(item.rawValue, isOn: model.binding(item.setting))
            }
            if config.snapshot().needsPersistentPreview {
                Text("Все действия выключены. Превью останется на экране до закрытия или нового захвата.")
                    .foregroundStyle(.secondary)
            }
        }
        Section {
            Toggle("Вставлять автоматически", isOn: model.binding(\.autoPaste))
            let apps = targets
            Picker("Куда вставлять", selection: Binding(get: { config.pasteTargetBundleID }, set: { value in
                config.pasteTargetName = apps.first(where: { $0.bundleID == value })?.name ?? ""
                config.pasteTargetBundleID = value
                model.objectWillChange.send()
            })) {
                Text("Активное приложение").tag("")
                ForEach(apps, id: \.bundleID) { app in Text(app.name).tag(app.bundleID) }
            }
            Button("Выбрать приложение…") {
                model.app?.chooseCustomTargetApp()
                model.objectWillChange.send()
            }
            if !config.autoCopy && config.autoPaste {
                Text("Для вставки ShotSnap временно меняет буфер и пытается вернуть его содержимое. Медленное приложение может получить прежние данные. Менеджеры буфера могут сохранить снимок в истории.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        Section("Файлы") {
            Picker("Формат снимка", selection: model.binding(\.exportFormat)) {
                Text("PNG").tag(ExportFormat.png)
                Text("JPEG").tag(ExportFormat.jpeg)
            }.pickerStyle(.segmented)
            LabeledContent("Папка снимков") {
                let directory = ScreenshotSaver.saveDirectory()
                Button(directory.path) { NSWorkspace.shared.open(directory) }
                    .buttonStyle(.link).lineLimit(1).truncationMode(.middle).help(directory.path)
            }
        }
    }

    private var clips: some View {
        Section {
            Picker("Формат записи", selection: Binding(get: { config.clipFormat }, set: { format in
                model.app?.setClipFormat(format)
            })) {
                Text("GIF").tag(ClipFormat.gif)
                Text("MP4").tag(ClipFormat.mp4)
            }.pickerStyle(.segmented)
            Text("Клипы используют общие параметры оформления и действия после съёмки. При отключённом сохранении для клипа создаётся временный файл.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var shortcuts: some View {
        Section {
            Picker("Снять область", selection: Binding(get: { config.hotkeyPreset }, set: model.chooseShortcut)) {
                ForEach(HotkeyPreset.allCases.filter { $0 != .custom }, id: \.self) { preset in
                    Text(preset == .disabled ? "Выключить сочетания" : preset.shortLabel).tag(preset)
                }
                if config.customKeyCode >= 0 { Text(config.customShortcutLabel).tag(HotkeyPreset.custom) }
            }
            Button("Задать своё сочетание…") { model.recordShortcut() }
            LabeledContent("Снять элемент", value: config.interceptShortcut ? "⌘⌥⇧2" : "Выключено")
            if config.hotkeyPreset == .cmdShift4 {
                Text("Это сочетание используется для системных снимков macOS.").foregroundStyle(.secondary)
            }
        }
        Section {
            Button("Восстановить по умолчанию") { model.resetShortcuts() }
            Text("Снять область ⌘⇧2  ·  Снять элемент ⌘⌥⇧2").foregroundStyle(.secondary)
        }
    }
}
