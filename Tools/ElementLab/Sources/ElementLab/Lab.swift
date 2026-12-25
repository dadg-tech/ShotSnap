import AppKit
import ElementDetection
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class Lab {
    private(set) var urls = [URL]()
    private(set) var index = 0
    private(set) var image: CGImage?
    private(set) var detection: Detection?
    private(set) var path = [Candidate]()
    private(set) var level = 0
    var message = ""
    var elapsed = 0
    private var analysis: Task<Void, Never>?

    var selected: Candidate? { path.indices.contains(level) ? path[level] : nil }
    var crop: CGImage? { selected.flatMap { image?.cropping(to: $0.rect) } }
    var name: String { urls.indices.contains(index) ? urls[index].lastPathComponent : "" }

    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { open(panel.urls) }
    }

    func open(_ files: [URL]) {
        guard !files.isEmpty else { return }
        urls = files
        load(0)
    }

    func load(_ i: Int) {
        guard urls.indices.contains(i) else { return }
        index = i
        analysis?.cancel()
        image = nil
        detection = nil
        path = []
        level = 0
        message = "Анализ…"
        // Shortcuts may discard a temporary file as soon as the open event
        // returns. Retain its data before starting background work.
        let data: Data
        do { data = try Data(contentsOf: urls[i]) }
        catch { message = error.localizedDescription; return }
        analysis = Task {
            do {
                let (original, result, ms) = try await Task.detached(priority: .userInitiated) {
                    let original = try ImageFiles.decode(data)
                    let start = Date()
                    let result = Detection(image: original)
                    return (original, result, Int(-start.timeIntervalSinceNow * 1_000))
                }.value
                guard !Task.isCancelled else { return }
                image = original
                detection = result
                elapsed = ms
                select(result.preferredPoint())
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    func select(_ point: CGPoint) {
        guard let detection else { return }
        path = detection.selection(at: point)
        setLevel(Detection.preferredIndex(in: path))
    }

    func draw(_ rect: CGRect) {
        guard let detection else { return }
        let clipped = rect.integral.intersection(detection.bounds)
        guard clipped.width >= 3, clipped.height >= 3 else { return }
        path = [Candidate(.screenshot, detection.bounds), Candidate(.manual, clipped)]
        setLevel(1)
    }

    func setLevel(_ i: Int) {
        guard path.indices.contains(i) else { return }
        level = i
        message = ""
    }

    func copy() {
        guard let crop else { return }
        do {
            let data = try ImageFiles.png(crop)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            message = pasteboard.setData(data, forType: .png) ? "Скопировано" : "Ошибка копирования"
        } catch { message = error.localizedDescription }
    }

    func save() {
        guard let crop else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = (name as NSString).deletingPathExtension + "-crop.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ImageFiles.png(crop).write(to: url, options: .atomic)
            message = "Сохранено"
        } catch { message = error.localizedDescription }
    }
}
