import AppKit
import UniformTypeIdentifiers

/// Common clipboard policy for region, element and clip captures.
/// Manual copy, send and OCR remain explicit actions in the preview.
@MainActor
final class CaptureDelivery {
    enum Payload {
        case image(ImageStyler.StyledResult)
        case clip(URL)
    }

    struct Result {
        var count: Int?
        var notice: String?
        var failed = false
    }

    private let board: NSPasteboard
    private let permitted: () -> Bool
    private let prepare: (String) async -> pid_t?
    private let send: (pid_t) -> Bool
    private let temporaryPaste: TemporaryPaste
    var clips: ClipClipboard

    init(board: NSPasteboard, permitted: @escaping () -> Bool,
         prepare: @escaping (String) async -> pid_t?, send: @escaping (pid_t) -> Bool) {
        self.board = board
        self.permitted = permitted
        self.prepare = prepare
        self.send = send
        temporaryPaste = TemporaryPaste(board: board)
        clips = ClipClipboard(pasteboard: board)
    }

    func finish() { temporaryPaste.finish() }

    func deliver(_ payload: Payload, using config: StyleConfig, cleanupPending: Bool = false) async -> Result {
        guard config.autoCopy || config.autoPaste else { return Result() }
        let item: NSPasteboardWriting
        switch payload {
        case .image(let styled):
            let image = NSPasteboardItem()
            guard image.setData(styled.data, forType: .init(styled.mimeType.identifier)) else {
                return Result(notice: localized("Ошибка копирования", "Copy failed"), failed: true)
            }
            item = image
        case .clip(let url): item = url as NSURL
        }
        var result = Result()
        if config.autoCopy {
            switch payload {
            case .clip(let url):
                result.count = clips.copy(url)
            case .image:
                board.clearContents()
                if board.writeObjects([item]) { result.count = board.changeCount }
            }
            if result.count == nil { return Result(notice: localized("Ошибка копирования", "Copy failed"), failed: true) }
        }
        guard config.autoPaste else { return result }
        guard permitted() else {
            return Result(count: result.count, notice: localized("Нет доступа для вставки", "No permission to paste"), failed: true)
        }
        guard CaptureClipboard.allowsAutoPaste(enabled: config.autoPaste, cleanupPending: cleanupPending) else {
            return Result(count: result.count, notice: localized("Вставка отменена при очистке", "Paste cancelled during cleanup"), failed: true)
        }

        var target: pid_t?
        let sent: Bool
        if let count = result.count {
            target = await prepare(config.pasteTargetBundleID)
            sent = board.changeCount == count && target.map(send) == true
        } else {
            // Snapshotting promised data can switch focus. Preserve the prepared
            // PID so a rejected send rolls back the temporary clipboard.
            sent = await temporaryPaste.paste(item, prepare: {
                target = await prepare(config.pasteTargetBundleID)
                return target != nil
            }, send: { target.map(send) == true })
        }
        result.notice = sent ? localized("Вставка запрошена", "Paste requested") :
            (target != nil ? localized("Буфер недоступен или изменён", "Clipboard unavailable or changed") : localized("Цель вставки недоступна", "Paste target unavailable"))
        result.failed = !sent
        return result
    }
}
