import AppKit

/// Temporary writes are serialized. Keep the original data in memory only, until
/// the receiving app has had time to handle ⌘V, or until another copy wins.
@MainActor
final class TemporaryPaste {
    private let board: NSPasteboard
    private let delay: Duration
    private var pending: Task<Void, Never>?
    private var backup: (items: [NSPasteboardItem], generation: Int)?

    init(board: NSPasteboard, delay: Duration = .milliseconds(650)) {
        self.board = board
        self.delay = delay
    }

    private func snapshot() -> [NSPasteboardItem]? {
        guard let items = board.pasteboardItems else { return nil }
        var result: [NSPasteboardItem] = []
        for item in items {
            guard !item.types.isEmpty else { return nil }
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else { return nil }
            }
            result.append(copy)
        }
        return result
    }

    func finish() {
        pending?.cancel()
        pending = nil
        guard let original = backup else { return }
        backup = nil
        guard board.changeCount == original.generation else { return }
        board.clearContents()
        if !original.items.isEmpty && !board.writeObjects(original.items) { NSSound.beep() }
    }

    func paste(_ object: NSPasteboardWriting,
               prepare: () async -> Bool, send: () -> Bool) async -> Bool {
        // Captures are serialized by AppDelegate, but the last keystroke can
        // still be in flight when the next selection completes.
        while let pending { await pending.value }
        let before = board.changeCount
        guard await prepare(), !Task.isCancelled, board.changeCount == before,
              let items = snapshot(), board.changeCount == before else { return false }

        let cleared = board.clearContents()
        backup = (items, cleared)
        guard board.writeObjects([object]) else { finish(); return false }
        let generation = board.changeCount
        backup = (items, generation)
        guard board.changeCount == generation, send() else { finish(); return false }
        pending = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.finish()
        }
        return true
    }
}
