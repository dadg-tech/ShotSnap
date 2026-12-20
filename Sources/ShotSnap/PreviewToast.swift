import AppKit
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Transient bottom-right confirmation pill.
/// Allocates on demand and releases its panel + PNG data completely after auto-dismiss.
@MainActor
final class PreviewToast {
    private var panel: NSPanel?
    private var dismissWork: DispatchWorkItem?

    func show(pngData: Data, width: Int, height: Int, pasted: Bool, elapsedMs: Double) {
        dismiss()

        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let thumbMax: CGFloat = 112
        let aspect = height > 0 ? CGFloat(width) / CGFloat(height) : 1.5
        let imgW = aspect >= 1 ? thumbMax : thumbMax * aspect
        let imgH = aspect >= 1 ? thumbMax / aspect : thumbMax

        let panelW = max(172, imgW + 24)
        let panelH = imgH + 42
        let margin: CGFloat = 18
        let frame = NSRect(
            x: screen.visibleFrame.maxX - panelW - margin,
            y: screen.visibleFrame.minY + margin,
            width: panelW,
            height: panelH
        )

        let p = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let root = ToastContentView(
            frame: NSRect(origin: .zero, size: frame.size),
            pngData: pngData,
            thumbSize: NSSize(width: imgW, height: imgH),
            caption: pasted
                ? String(format: "Pasted • %.0f ms", elapsedMs)
                : String(format: "Copied • %.0f ms", elapsedMs)
        ) { [weak self] in
            self?.dismiss()
        }

        p.contentView = root
        p.alphaValue = 0.0
        p.orderFrontRegardless()
        panel = p

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            p.animator().alphaValue = 1.0
        }

        let work = DispatchWorkItem { [weak self] in
            self?.dismiss()
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }

    func dismiss() {
        dismissWork?.cancel()
        dismissWork = nil
        if let p = panel {
            p.orderOut(nil)
            p.contentView = nil
            panel = nil
        }
    }
}

private final class ToastContentView: NSView, NSDraggingSource {
    private let pngData: Data
    private let onDismiss: () -> Void
    private let previewImage: NSImage?
    private let thumbSize: NSSize
    private let caption: String

    init(
        frame: NSRect,
        pngData: Data,
        thumbSize: NSSize,
        caption: String,
        onDismiss: @escaping () -> Void
    ) {
        self.pngData = pngData
        self.thumbSize = thumbSize
        self.caption = caption
        self.onDismiss = onDismiss
        self.previewImage = NSImage(data: pngData)
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let bgPath = CGPath(roundedRect: bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.addPath(bgPath)
        ctx.setFillColor(NSColor(calibratedWhite: 0.10, alpha: 0.90).cgColor)
        ctx.fillPath()

        ctx.addPath(CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 11.5, cornerHeight: 11.5, transform: nil))
        ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.16).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        if let img = previewImage {
            let x = (bounds.width - thumbSize.width) * 0.5
            let y = bounds.height - thumbSize.height - 10
            let dest = NSRect(x: x, y: y, width: thumbSize.width, height: thumbSize.height)
            let clip = CGPath(roundedRect: dest, cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.saveGState()
            ctx.addPath(clip)
            ctx.clip()
            img.draw(in: dest)
            ctx.restoreGState()
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor(calibratedWhite: 0.94, alpha: 0.92)
        ]
        let str = NSAttributedString(string: caption, attributes: attrs)
        let sz = str.size()
        str.draw(at: NSPoint(x: (bounds.width - sz.width) * 0.5, y: 10))
    }

    override func mouseDown(with event: NSEvent) {
        // Click dismisses; drag exports the PNG straight into any chat app.
        let pbItem = NSPasteboardItem()
        pbItem.setData(pngData, forType: .png)
        let draggingItem = NSDraggingItem(pasteboardWriter: pbItem)
        draggingItem.setDraggingFrame(bounds, contents: previewImage)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        onDismiss()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDismiss()
    }
}
