import Carbon.HIToolbox
import SwiftUI

/// Both editors render the same source as export. A clip needs only its first
/// frame for crop detection and the frame visible at the selected start time.
enum AppearanceSource: Sendable {
    case sample
    case shot(CapturedShot, prepared: ImageStyler.Prepared? = nil)
    case clip(ClipSession, TimeInterval)

    var displayID: CGDirectDisplayID? {
        switch self {
        case .sample: nil
        case .shot(let shot, _): shot.displayID
        case .clip(let session, _): session.displayID
        }
    }

    func prepare(_ style: StyleConfig) -> (image: CGImage, scale: CGFloat)? {
        switch self {
        case .shot(let shot, let prepared):
            let scale = max(1, shot.scaleFactor)
            if let image = prepared?.matching(shot, trim: style.autoTrimMargins, clean: style.stripPostUI) {
                return (image, scale)
            }
            return (ImageStyler.prepare(image: shot.image, scale: scale, config: style), scale)
        case .clip(let session, let time):
            guard let index = session.frameTimes.lastIndex(where: { $0 <= time }),
                  let first = try? session.frame(at: 0),
                  let frame = index == 0 ? first : try? session.frame(at: index),
                  let crop = ClipFrameCompositor.crop(firstFrame: first, scaleFactor: session.scaleFactor, config: style),
                  let image = frame.cropping(to: crop) else { return nil }
            return (image, max(1, session.scaleFactor))
        case .sample:
            return Self.sampleWindow.map { ($0, 2) }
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

struct WallpaperPreviews: Sendable {
    let source: DesktopWallpaper
    let plain: CGImage?
    let blurred: CGImage?

    init(source: DesktopWallpaper) {
        self.source = source
        plain = source.image(.thumbnail(896), preview: true) ?? source.image(.thumbnail(896))
        blurred = plain.flatMap { ImageStyler.blurWallpaper($0) }
    }

    subscript(theme: BackgroundTheme) -> CGImage? {
        switch theme {
        case .wallpaper: plain
        case .blurredWallpaper: blurred
        default: nil
        }
    }
}

/// Keep only one prepared frame per editor. Re-read clip frames and re-run
/// margin detection / Vision only when the user changes the crop options.
actor PreviewRenderer {
    private let source: AppearanceSource
    private var cached: (trim: Bool, strip: Bool, image: CGImage, scale: CGFloat)?

    private var detail: (source: DesktopWallpaper, canvas: CGSize, image: CGImage?)?

    init(source: AppearanceSource) { self.source = source }

    func render(_ style: StyleConfig, wallpaper: CGImage? = nil) -> CGImage? {
        autoreleasepool {
            guard !Task.isCancelled else { return nil }
            if cached?.trim != style.autoTrimMargins || cached?.strip != style.stripPostUI {
                guard let (image, scale) = source.prepare(style) else { return nil }
                let fit = min(1, 720 / CGFloat(max(image.width, image.height)))
                guard let reduced = Self.resized(image, by: fit) else { return nil }
                cached = (style.autoTrimMargins, style.stripPostUI, reduced, scale * fit)
            }
            guard let cached else { return nil }
            // A swatch can be too small for a portrait or panoramic preview.
            // Resolve the detail image only when the canvas or wallpaper changes.
            var background = wallpaper
            if style.theme == .wallpaper, let source = style.wallpaper {
                let canvas = ImageStyler.framing(imageWidth: CGFloat(cached.image.width),
                                                 imageHeight: CGFloat(cached.image.height),
                                                 scale: cached.scale, config: style)
                if detail?.source != source || detail?.canvas != canvas {
                    detail = (source, canvas, source.image(.filling(canvas)))
                }
                background = detail?.image ?? wallpaper
            }
            var preview = style
            preview.wallpaper = nil
            if case .clip = source { preview.exportFormat = .jpeg } // Opaque white for transparent fields.
            return ImageStyler.renderPrepared(cached.image, scale: cached.scale, config: preview,
                                              wallpaperImage: background)
        }
    }

    private static func resized(_ image: CGImage, by fit: CGFloat) -> CGImage? {
        guard fit < 1 else { return image }
        let width = max(1, Int((CGFloat(image.width) * fit).rounded()))
        let height = max(1, Int((CGFloat(image.height) * fit).rounded()))
        let space = image.colorSpace?.isWideGamutRGB == true ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: space)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

@MainActor
final class PreviewOutput: ObservableObject {
    @Published var image: CGImage?
    @Published var failed = false
}

@MainActor
final class AppearanceModel: ObservableObject {
    let source: AppearanceSource
    let output = PreviewOutput()
    weak var previewView: NSView?
    private let renderer: PreviewRenderer
    private let wallpaper: DesktopWallpaper
    @Published private(set) var wallpapers: WallpaperPreviews?
    private var rendering = false
    private var pending = false
    private(set) var frameIsCurrent = false
    private let onChange: ((StyleConfig, StyleConfig) -> Void)?
    var onFrame: ((CGImage?) -> Void)?
    @Published var style: StyleConfig {
        didSet {
            onChange?(style, oldValue)
            refresh()
        }
    }

    init(style: StyleConfig, source: AppearanceSource, wallpapers: WallpaperPreviews? = nil,
         onChange: ((StyleConfig, StyleConfig) -> Void)? = nil) {
        self.style = style
        self.source = source
        self.renderer = PreviewRenderer(source: source)
        self.onChange = onChange
        self.wallpaper = wallpapers?.source ?? style.wallpaper ?? .current(displayID: source.displayID)
        self.wallpapers = wallpapers
        if wallpapers == nil {
            Task { [weak self, wallpaper] in
                let images = await Task.detached(priority: .utility) { WallpaperPreviews(source: wallpaper) }.value
                self?.wallpapers = images
                if self?.style.theme.usesWallpaper == true { self?.refresh() }
            }
        }
        refresh()
    }

    var resolved: StyleConfig {
        var result = style
        result.wallpaper = style.theme.usesWallpaper ? wallpaper : nil
        return result
    }

    /// Render continuously during a drag. While one frame is in flight, later
    /// inputs replace the pending value instead of cancelling or queueing frames.
    private func refresh() {
        frameIsCurrent = false
        pending = true
        guard !rendering else { return }
        rendering = true
        Task { [weak self, renderer] in
            while let self, self.pending {
                self.pending = false
                let config = self.resolved
                if config.theme.usesWallpaper && self.wallpapers == nil { break }
                let result = await renderer.render(config, wallpaper: self.wallpapers?[config.theme])
                if self.style.theme != config.theme || self.style.stripPostUI != config.stripPostUI { continue }
                // Keep intermediate frames visible while dragging, but only allow
                // the newest result to accompany a committed style.
                self.frameIsCurrent = !self.pending
                self.output.image = result
                if self.output.failed != (result == nil) { self.output.failed = result == nil }
                self.onFrame?(result)
            }
            self?.rendering = false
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
        localized("Слева вверху", "Top left"), localized("Вверху", "Top"), localized("Справа вверху", "Top right"), localized("Слева", "Left"), localized("По центру", "Center"), localized("Справа", "Right"),
        localized("Слева внизу", "Bottom left"), localized("Внизу", "Bottom"), localized("Справа внизу", "Bottom right")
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

/// Anchor the system picker to the owning window, including on secondary displays.
class WindowRGBWell: NSColorWell {
    override var mouseDownCanMoveWindow: Bool { false }

    override func activate(_ exclusive: Bool) {
        NSColorPanel.shared.showsAlpha = false
        NSColorPanel.shared.mode = .RGB
        super.activate(true)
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
        // The compact well also activates for the swatch popover. Only AppKit
        // should present the RGB panel when the user requests more colors.
        if colorWellStyle != .minimal { panel.orderFrontRegardless() }
    }

    func disconnect() {
        guard isActive else { return }
        deactivate()
        NSColorPanel.shared.orderOut(nil)
    }
}

private struct RGBWell: NSViewRepresentable {
    var model: AppearanceModel

    final class Well: WindowRGBWell {
        weak var model: AppearanceModel?

        override func activate(_ exclusive: Bool) {
            super.activate(exclusive)
            model?.style.theme = .custom
        }

        @objc func changed() {
            guard var next = model?.style, let c = color.usingColorSpace(.sRGB) else { return }
            func byte(_ channel: CGFloat) -> Int { min(255, max(0, Int((channel * 255).rounded()))) }
            next.customColor = RGB(byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent))
            next.theme = .custom
            model?.style = next
        }
    }

    func makeNSView(context: Context) -> Well {
        let well = Well()
        well.target = well
        well.action = #selector(Well.changed)
        well.setAccessibilityLabel(localized("Свой цвет RGB", "Custom RGB Color"))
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

/// Read the actual preview well after layout, including localized captions.
private struct PreviewBounds: NSViewRepresentable {
    let model: AppearanceModel

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ nsView: NSView, context: Context) { model.previewView = nsView }
}

private struct PreviewImage: View {
    @ObservedObject var output: PreviewOutput
    let transparent: Bool

    var body: some View {
        ZStack {
            if let image = output.image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
                    .background { if transparent { Checkerboard() } }.padding(14)
            } else if output.failed {
                Text(localized("Превью недоступно", "Preview unavailable"))
            } else { ProgressView().controlSize(.small) }
        }
    }
}

private var previewWellTint: NSColor {
    NSColor.labelColor.withAlphaComponent(0.045)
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
                    if let image = model.wallpapers?[theme] {
                        GeometryReader { proxy in
                            Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill()
                                .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                        }
                    } else {
                        Color.secondary.opacity(0.18)
                        Image(systemName: theme == .wallpaper ? "photo" : "aqi.medium")
                    }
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
                Text(localized("Фон", "Background")).fontWeight(.medium)
                Spacer()
                Text(model.style.theme.title).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 6), spacing: 3) {
                ForEach(BackgroundTheme.presets, id: \.self) { swatch($0) }
            }
            HStack {
                Button(localized("Свой цвет RGB", "Custom RGB Color")) { model.style.theme = .custom }
                Spacer()
                Text(String(format: "#%06X", model.style.customColor.hex)).monospaced().foregroundStyle(.secondary)
                RGBWell(model: model).fixedSize()
            }
            Divider()
            Picker(localized("Отступ", "Padding"), selection: $model.style.padding) {
                ForEach(PaddingPreset.allCases, id: \.self) { Text(localized("\($0.rawValue) пт", "\($0.rawValue) pt")).tag($0) }
            }.pickerStyle(.segmented)
            Picker(localized("Пропорции", "Aspect Ratio"), selection: $model.style.aspectRatio) {
                Text(localized("Авто", "Auto")).tag(AspectRatioPreset.auto)
                Text("1:1").tag(AspectRatioPreset.square)
                Text("4:5").tag(AspectRatioPreset.portrait4x5)
                Text("16:9").tag(AspectRatioPreset.landscape16x9)
            }.pickerStyle(.segmented)
            HStack {
                Text(localized("Выравнивание", "Alignment"))
                Spacer()
                AlignmentPicker(selection: $model.style.alignment)
            }
            Divider()
            HStack {
                Text(localized("Скругление снимка", "Corner Radius"))
                Spacer()
                Text(localized("\(Int(model.style.cornerRadius)) пт", "\(Int(model.style.cornerRadius)) pt")).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { model.style.cornerRadius },
                                  set: { if model.style.cornerRadius != $0.rounded() {
                                      model.style.cornerRadius = $0.rounded()
                                  } }), in: 0...64)
                .accessibilityLabel(localized("Скругление снимка", "Corner Radius"))
            HStack {
                Text(localized("Интенсивность тени", "Shadow Intensity"))
                Spacer()
                Text("\(Int((model.style.shadowOpacity * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { model.style.shadowOpacity * 100 },
                                  set: { if model.style.shadowPercent != Int($0.rounded()) {
                                      model.style.shadowPercent = Int($0.rounded())
                                  } }), in: 0...100)
                .accessibilityLabel(localized("Интенсивность тени", "Shadow Intensity"))
        }
        .padding(16).background(.background, in: RoundedRectangle(cornerRadius: 12))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 14) {
                PreviewImage(output: model.output, transparent: model.style.theme.isTransparent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PreviewBounds(model: model).allowsHitTesting(false))
                .background(Color(nsColor: previewWellTint), in: RoundedRectangle(cornerRadius: 12))
                Toggle(localized("Обрезать пустые поля", "Trim Empty Margins"), isOn: $model.style.autoTrimMargins).toggleStyle(.checkbox)
                Toggle(localized("Скрывать интерфейс постов", "Hide Post Controls"), isOn: $model.style.stripPostUI).toggleStyle(.checkbox)
                if case .sample = model.source {
                    Text(localized("Эти две опции отключены при съёмке элемента.", "These options are disabled for element captures.")).font(.caption).foregroundStyle(.secondary)
                }
                if model.style.theme == .clean {
                    Text(localized("Прозрачность сохраняется в PNG. В JPEG, GIF и MP4 поля будут белыми.", "PNG preserves transparency. JPEG, GIF and MP4 use white margins."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 212)
            ScrollView { controls }.frame(width: 324)
        }
        .padding(18)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

@MainActor
struct AppearanceRequest {
    let style: StyleConfig
    let source: AppearanceSource
    var wallpapers: WallpaperPreviews?
    let apply: (StyleConfig) -> Void
}

private extension NSToolbarItem.Identifier {
    static let appearanceHeading = Self("Appearance.Heading")
}

@MainActor
final class AppearancePanel: EditorPanel, NSToolbarDelegate {
    override var canBecomeKey: Bool { true }
    let language = AppLanguage.preference.resolved()
    private var model: AppearanceModel?
    override var transitionBacking: NSColor? { previewWellTint }
    override var transitionImageRect: NSRect {
        guard let view = model?.previewView else { return contentLayoutRect }
        return view.convert(view.bounds.insetBy(dx: 14, dy: 14), to: nil)
    }
    private var finish: ((StyleConfig?) -> Void)?
    private var applyWhenReady = false
    private lazy var done = NSToolbarItem.editorAction(.markupDone, done: true, target: self, action: #selector(apply))

    convenience init(anchor: NSWindow, request: AppearanceRequest, finish: @escaping (StyleConfig?) -> Void) {
        self.init(anchor: anchor)
        prepare(anchor: anchor, request: request)
        self.finish = finish
    }

    private static func size(for anchor: NSWindow) -> NSSize {
        let bounds = anchor.screen?.visibleFrame ?? anchor.frame
        return NSSize(width: min(724, bounds.width - 32), height: min(588, bounds.height - 72))
    }

    init(anchor: NSWindow) {
        let size = Self.size(for: anchor)
        super.init(contentRect: NSRect(origin: anchor.frame.origin, size: size),
                   styleMask: [.titled, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        title = localized("Оформление", "Appearance")
        toolbarStyle = .unified
        let bar = NSToolbar(identifier: "ShotSnap.Appearance")
        bar.displayMode = .iconOnly
        bar.delegate = self
        toolbar = bar
        titleVisibility = .hidden
        contentMinSize = NSSize(width: 608, height: 420)
    }

    func prepare(anchor: NSWindow, request: AppearanceRequest) {
        guard model == nil else { return }
        let size = Self.size(for: anchor)
        let bounds = anchor.screen?.visibleFrame ?? anchor.frame
        let model = AppearanceModel(style: request.style, source: request.source, wallpapers: request.wallpapers)
        self.model = model
        done.isEnabled = true
        let view = NSHostingView(rootView: AppearanceEditor(model: model))
        view.sizingOptions = []
        contentView = view
        setContentSize(size)
        setFrame(EditorAnchor.frame(size: frame.size, from: anchor.frame, within: bounds), display: false)
        model.onFrame = { [weak self] image in
            guard let self else { return }
            self.done.isEnabled = image != nil
            if self.applyWhenReady, self.model?.frameIsCurrent == true {
                self.applyWhenReady = false
                if image != nil { self.apply(); return }
            }
            if self.isVisible {
                self.controlsChanged()
            } else {
                self.contentView?.layoutSubtreeIfNeeded()
            }
        }
    }

    var renderedPreview: CGImage? { model?.output.image }

    func present(from anchor: EditorAnchor?, fallback: @autoclosure () -> CGImage?, finish: @escaping (StyleConfig?) -> Void) {
        self.finish = finish
        if renderedPreview == nil { contentView?.layoutSubtreeIfNeeded() }
        expandEditor(from: anchor, image: renderedPreview ?? fallback(), imageRect: transitionImageRect)
    }

    func collapse(to anchor: EditorAnchor?, completion: @escaping @MainActor () -> Void) {
        collapseEditor(to: anchor, image: model?.output.image, imageRect: transitionImageRect, completion: completion)
    }

    // A cancelled capture restores this draft. A render finishing while the
    // window is hidden must not consume its one-shot completion handler.
    func cancelPendingApply() {
        applyWhenReady = false
    }

    func resetDraft() {
        discardControls()
        finish = nil
        applyWhenReady = false
        model?.onFrame = nil
        model = nil
        contentView = nil
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.appearanceHeading, .flexibleSpace, .markupCancel, .markupDone]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .appearanceHeading:
            // NSPanel ignores NSWindow.subtitle. Keep the scope visible in both languages.
            let heading = NSTextField(labelWithString: title)
            heading.font = .preferredFont(forTextStyle: .headline)
            let scope = NSTextField(labelWithString: localized("Только для этого захвата", "Only for this capture"))
            scope.font = .preferredFont(forTextStyle: .caption1)
            scope.textColor = .secondaryLabelColor
            let stack = NSStackView(views: [heading, scope])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 0
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = title
            item.view = stack
            item.autovalidates = false
            if #available(macOS 26, *) { item.isBordered = false }
            return item
        case .markupCancel: return .editorAction(id, done: false, target: self, action: #selector(discard))
        case .markupDone: return done
        default: return nil
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if handleCenterShortcut(event) { return }
        if event.type == .keyDown, isKeyWindow,
           event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty {
            switch Int(event.keyCode) {
            case kVK_Escape: discard(); return
            case kVK_Return, kVK_ANSI_KeypadEnter: apply(); return
            default: break
            }
        }
        super.sendEvent(event)
    }

    @objc private func discard() { complete(nil) }

    @objc private func apply() {
        guard let model, finish != nil else { return }
        guard model.frameIsCurrent else {
            applyWhenReady = true
            return
        }
        guard model.output.image != nil else { return }
        complete(model.resolved)
    }

    private func complete(_ result: StyleConfig?) {
        applyWhenReady = false
        let callback = finish
        finish = nil
        callback?(result)
    }
}
