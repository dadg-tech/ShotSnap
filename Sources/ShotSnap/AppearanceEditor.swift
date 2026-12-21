import SwiftUI

/// Both editors render the same source as export. A clip needs only its first
/// frame for crop detection and the frame visible at the selected start time.
enum AppearanceSource: Sendable {
    case sample
    case shot(CapturedShot)
    case clip(ClipSession, TimeInterval)

    var displayID: CGDirectDisplayID? {
        switch self {
        case .sample: nil
        case .shot(let shot): shot.displayID
        case .clip(let session, _): session.displayID
        }
    }

    func render(_ style: StyleConfig) -> CGImage? {
        switch self {
        case .shot(let shot):
            return ImageStyler.render(image: shot.image, scaleFactor: shot.scaleFactor, config: style)
        case .clip(let session, let time):
            guard let index = session.frameTimes.lastIndex(where: { $0 <= time }),
                  let first = try? session.frame(at: 0),
                  let frame = index == 0 ? first : try? session.frame(at: index) else { return nil }
            return ClipFrameCompositor(firstFrame: first, scaleFactor: session.scaleFactor, config: style)?
                .renderFrame(frame)
        case .sample:
            guard let image = Self.sampleWindow else { return nil }
            var preview = style
            preview.stripPostUI = false
            preview.autoTrimMargins = false
            return ImageStyler.render(image: image, scaleFactor: 2, config: preview)
        }
    }

    private static let sampleWindow: CGImage? = {
        guard let ctx = CGContext(data: nil, width: 720, height: 460, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        func block(_ hex: Int, _ x: Int, _ y: Int, _ w: Int, _ h: Int, _ r: CGFloat = 0) {
            let c = RGB(hex).components
            ctx.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
            ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                               cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.fillPath()
        }
        block(0xFFFFFF, 0, 0, 720, 460)
        block(0xF2F3F7, 0, 0, 192, 460)
        for (i, hex) in [0xFF6058, 0xFFBF43, 0x2BCB56].enumerated() {
            block(hex, 24 + i * 32, 413, 20, 20, 10)
        }
        block(0xDFE4F7, 12, 314, 168, 44, 12)
        for i in 0..<5 {
            block(i == 0 ? 0x626EE6 : 0xC8CEDB, 28, 326 - 54 * i, 20, 20, 5)
            block(0xB3BACE, 62, 330 - 54 * i, 84, 12, 6)
        }
        block(0x242C45, 231, 378, 218, 32, 8)
        block(0xDADFEA, 231, 329, 328, 14, 7)
        block(0xF1F3FE, 231, 108, 448, 182, 18)
        for (i, height) in [46, 76, 62, 96, 126, 96, 140].enumerated() {
            block(0x7982ED, 260 + 57 * i, 124, 41, height, 7)
        }
        block(0xDADFEA, 231, 54, 244, 14, 7)
        return ctx.makeImage()
    }()
}

private actor PreviewRenderer {
    func render(_ source: AppearanceSource, _ style: StyleConfig) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return source.render(style)
    }
}

@MainActor
final class AppearanceModel: ObservableObject {
    let source: AppearanceSource
    private let renderer = PreviewRenderer()
    private var task: Task<Void, Never>?
    private let onChange: ((StyleConfig) -> Void)?
    @Published private(set) var image: NSImage?
    @Published private(set) var failed = false
    @Published var style: StyleConfig {
        didSet {
            onChange?(style)
            refresh()
        }
    }

    init(style: StyleConfig, source: AppearanceSource, onChange: ((StyleConfig) -> Void)? = nil) {
        self.style = style
        self.source = source
        self.onChange = onChange
        refresh()
    }

    var resolved: StyleConfig {
        var result = style
        result.wallpaper = style.theme.usesWallpaper ? .current(displayID: source.displayID) : nil
        return result
    }

    private func refresh() {
        task?.cancel()
        task = Task { [weak self, source, renderer] in
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            guard let config = self?.resolved else { return }
            let result = await renderer.render(source, config)
            guard !Task.isCancelled else { return }
            self?.image = result.map { NSImage(cgImage: $0, size: .zero) }
            self?.failed = result == nil
        }
    }
}

private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            for row in 0..<Int(ceil(size.height / 8)) {
                for col in stride(from: row % 2, to: Int(ceil(size.width / 8)), by: 2) {
                    context.fill(Path(CGRect(x: col * 8, y: row * 8, width: 8, height: 8)),
                                 with: .color(.secondary.opacity(0.14)))
                }
            }
        }
        .background(Color.secondary.opacity(0.06))
    }
}

private struct AlignmentPicker: View {
    @Binding var selection: ShotAlignment
    private let positions: [Alignment] = [
        .topLeading, .top, .topTrailing, .leading, .center, .trailing, .bottomLeading, .bottom, .bottomTrailing
    ]
    private let names = [
        "Слева вверху", "Вверху", "Справа вверху", "Слева", "По центру", "Справа",
        "Слева внизу", "Внизу", "Справа внизу"
    ]

    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 5) {
            ForEach(0..<3) { row in
                GridRow {
                    ForEach(0..<3) { col in
                        let i = row * 3 + col
                        let position = ShotAlignment.allCases[i]
                        let selected = selection == position
                        Button { selection = position } label: {
                            RoundedRectangle(cornerRadius: 2)
                                .frame(width: 13, height: 9)
                                .frame(width: 28, height: 20, alignment: positions[i])
                                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(lineWidth: 1.5))
                                .foregroundStyle(Color.primary.opacity(selected ? 1 : 0.32))
                                .padding(2).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help(names[i]).accessibilityLabel(names[i])
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }
}

enum ColorPanelPosition {
    static func origin(size: CGSize, owner: CGRect, anchor: CGRect, visible: CGRect) -> CGPoint {
        let bounds = visible.insetBy(dx: 8, dy: 8)
        let right = owner.maxX + 10
        let left = owner.minX - size.width - 10
        let desiredX = right + size.width <= bounds.maxX ? right :
            (left >= bounds.minX ? left : anchor.minX - size.width - 10)
        return CGPoint(x: max(bounds.minX, min(desiredX, bounds.maxX - size.width)),
                       y: max(bounds.minY, min(anchor.maxY - size.height, bounds.maxY - size.height)))
    }
}

private struct RGBWell: NSViewRepresentable {
    var model: AppearanceModel

    final class Well: NSColorWell {
        weak var model: AppearanceModel?

        override func activate(_ exclusive: Bool) {
            NSColorPanel.shared.showsAlpha = false
            NSColorPanel.shared.mode = .RGB
            super.activate(true)
            model?.style.theme = .custom
            positionPanel()
            // On its first presentation the shared panel can restore its saved
            // frame after activation and the RGB mode can change its size.
            DispatchQueue.main.async { [weak self] in self?.positionPanel() }
        }

        private func positionPanel() {
            guard isActive, let window, let screen = window.screen else { return }
            let panel = NSColorPanel.shared
            let anchor = window.convertToScreen(convert(bounds, to: nil))
            let point = ColorPanelPosition.origin(size: panel.frame.size, owner: window.frame,
                                                  anchor: anchor, visible: screen.visibleFrame)
            panel.setFrameOrigin(point)
            panel.orderFrontRegardless()
        }

        @objc func changed() {
            guard var next = model?.style, let c = color.usingColorSpace(.sRGB) else { return }
            func byte(_ channel: CGFloat) -> Int { min(255, max(0, Int((channel * 255).rounded()))) }
            next.customColor = RGB(byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent))
            next.theme = .custom
            model?.style = next
        }

        func disconnect() {
            guard isActive else { return }
            deactivate()
            NSColorPanel.shared.orderOut(nil)
        }
    }

    func makeNSView(context: Context) -> Well {
        let well = Well()
        well.target = well
        well.action = #selector(Well.changed)
        well.setAccessibilityLabel("Свой цвет RGB")
        return well
    }

    func updateNSView(_ well: Well, context: Context) {
        well.model = model
        if model.style.theme != .custom { well.disconnect() }
        if !well.isActive {
            let rgb = model.style.customColor.components
            well.color = NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        }
    }

    static func dismantleNSView(_ well: Well, coordinator: ()) {
        well.disconnect()
        well.model = nil
    }
}

struct AppearanceEditor: View {
    @ObservedObject var model: AppearanceModel

    private func color(_ rgb: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(.sRGB, red: rgb.0, green: rgb.1, blue: rgb.2)
    }

    private func swatch(_ theme: BackgroundTheme) -> some View {
        let selected = model.style.theme == theme
        return Button { model.style.theme = theme } label: {
            ZStack {
                if theme.isTransparent {
                    Checkerboard()
                } else if theme.usesWallpaper {
                    Color.secondary.opacity(0.18)
                    Image(systemName: theme == .wallpaper ? "photo" : "aqi.medium")
                } else {
                    let pair = theme.gradientColors
                    LinearGradient(colors: [color(pair.start), color(pair.end)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .frame(height: 28)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.1)))
            .padding(3)
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(theme.title).help(theme.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Фон").fontWeight(.medium)
                Spacer()
                Text(model.style.theme.title).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 6), spacing: 3) {
                ForEach(BackgroundTheme.presets, id: \.self) { swatch($0) }
            }
            HStack {
                Button("Свой цвет RGB") { model.style.theme = .custom }.buttonStyle(.plain)
                Spacer()
                Text(String(format: "#%06X", model.style.customColor.hex)).monospaced().foregroundStyle(.secondary)
                RGBWell(model: model).frame(width: 44, height: 24)
            }
            Divider()
            Picker("Отступ", selection: $model.style.padding) {
                ForEach(PaddingPreset.allCases, id: \.self) { Text("\($0.rawValue) пт").tag($0) }
            }.pickerStyle(.segmented)
            Picker("Пропорции", selection: $model.style.aspectRatio) {
                Text("Авто").tag(AspectRatioPreset.auto)
                Text("1:1").tag(AspectRatioPreset.square)
                Text("4:5").tag(AspectRatioPreset.portrait4x5)
                Text("16:9").tag(AspectRatioPreset.landscape16x9)
            }.pickerStyle(.segmented)
            HStack {
                Text("Выравнивание")
                Spacer()
                AlignmentPicker(selection: $model.style.alignment)
            }
            Divider()
            HStack {
                Text("Скругление снимка")
                Spacer()
                Text("\(Int(model.style.cornerRadius)) пт").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { model.style.cornerRadius },
                                  set: { model.style.cornerRadius = $0.rounded() }), in: 0...64)
                .accessibilityLabel("Скругление снимка")
            HStack {
                Text("Интенсивность тени")
                Spacer()
                Text("\(Int((model.style.shadowOpacity * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { model.style.shadowOpacity * 100 },
                                  set: { model.style.shadowPercent = Int($0.rounded()) }), in: 0...100)
                .accessibilityLabel("Интенсивность тени")
        }
        .padding(16).background(.background, in: RoundedRectangle(cornerRadius: 12))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 14) {
                ZStack {
                    if let image = model.image {
                        Image(nsImage: image).resizable().scaledToFit().background(Checkerboard()).padding(14)
                    } else if model.failed {
                        Text("Превью недоступно")
                    } else { ProgressView().controlSize(.small) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                Toggle("Обрезать пустые поля", isOn: $model.style.autoTrimMargins).toggleStyle(.checkbox)
                Toggle("Скрывать интерфейс постов", isOn: $model.style.stripPostUI).toggleStyle(.checkbox)
                if case .sample = model.source {
                    Text("Эти две опции отключены при съёмке элемента.").font(.caption).foregroundStyle(.secondary)
                }
                if model.style.theme == .clean {
                    Text("Прозрачность сохраняется в PNG. В JPEG, GIF и MP4 поля будут белыми.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 212)
            ScrollView { controls }.frame(width: 324)
        }
        .controlSize(.regular)
        .padding(18)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

@MainActor
struct AppearanceRequest {
    let style: StyleConfig
    let source: AppearanceSource
    let apply: (StyleConfig) -> Void
}

private struct DraftEditor: View {
    @ObservedObject var model: AppearanceModel
    let finish: (StyleConfig?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            AppearanceEditor(model: model)
            Divider()
            HStack {
                Text("Только для этого захвата").foregroundStyle(.secondary)
                Spacer()
                Button("Отмена") { finish(nil) }.keyboardShortcut(.cancelAction)
                Button("Готово") { finish(model.resolved) }.keyboardShortcut(.defaultAction)
                    .disabled(model.failed)
            }.padding(14)
        }
    }
}

@MainActor
final class AppearancePanel: NSPanel {
    override var canBecomeKey: Bool { true }

    init(anchor: NSWindow, request: AppearanceRequest, finish: @escaping (StyleConfig?) -> Void) {
        let bounds = anchor.screen?.visibleFrame ?? anchor.frame
        let width = min(724, bounds.width - 32)
        let height = min(588, bounds.height - 72)
        let rect = NSRect(x: anchor.frame.maxX - width, y: anchor.frame.minY, width: width, height: height)
        super.init(contentRect: rect, styleMask: [.titled, .nonactivatingPanel, .resizable],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        title = "Оформление"
        contentMinSize = NSSize(width: 608, height: 420)
        let model = AppearanceModel(style: request.style, source: request.source)
        let view = NSHostingView(rootView: DraftEditor(model: model, finish: finish))
        view.sizingOptions = []
        contentView = view
        setFrame(constrainFrameRect(frameRect(forContentRect: rect), to: anchor.screen), display: false)
    }
}
