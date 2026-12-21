import AppKit
import AVKit

/// AVKit changes only the playback limits. Keep the original frames for both export formats.
@MainActor
final class ClipTrimEditor: NSView {
    private let playerView = AVPlayerView()
    private let cancelButton = NSButton(title: localized("Отмена", "Cancel"), target: nil, action: nil)
    private let progress = NSProgressIndicator()
    private var preparation: Task<Void, Never>?
    private var movieURL: URL?
    private var onFinish: ((ClosedRange<Double>?, Bool) -> Void)?
    let compactFrame: CGRect

    static func expandedFrame(from frame: CGRect, within screen: CGRect) -> CGRect {
        let inset = screen.insetBy(dx: 12, dy: 12)
        let w = min(600, inset.width)
        let h = min(394, inset.height)
        return CGRect(x: max(inset.minX, min(frame.maxX, inset.maxX) - w),
                      y: max(inset.minY, min(frame.minY, inset.maxY - h)), width: w, height: h)
    }

    init(compactFrame: CGRect, size: CGSize) {
        self.compactFrame = compactFrame
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(white: 0.13, alpha: 1).cgColor
        playerView.frame = bounds
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = false
        playerView.isHidden = true
        addSubview(playerView)
        progress.style = .spinning
        progress.frame = NSRect(x: bounds.midX - 12, y: bounds.midY + 6, width: 24, height: 24)
        progress.setAccessibilityLabel(localized("Подготовка клипа", "Preparing clip"))
        addSubview(progress)
        progress.startAnimation(nil)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPreparation)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.sizeToFit()
        cancelButton.setFrameOrigin(NSPoint(x: bounds.midX - cancelButton.frame.width / 2, y: bounds.midY - 36))
        addSubview(cancelButton)
    }

    required init?(coder: NSCoder) { nil }

    func start(_ trim: PreviewToast.Trim, finish: @escaping (ClosedRange<Double>?, Bool) -> Void) {
        onFinish = finish
        let url = trim.session.exportURL(format: .mp4)
        preparation = Task { [weak self] in
            do {
                var style = trim.style
                style.clipFormat = .mp4
                _ = try await ClipEncoder.encode(session: trim.session, config: style, to: url)
                guard let self, !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                self.movieURL = url
                let item = AVPlayerItem(url: url)
                let player = AVPlayer(playerItem: item)
                self.playerView.player = player
                let deadline = ContinuousClock.now + .seconds(10)
                while item.status != .readyToPlay || !self.playerView.canBeginTrimming {
                    guard item.status != .failed, ContinuousClock.now < deadline else { throw ClipError.encodingFailed }
                    try await Task.sleep(for: .milliseconds(40))
                }
                try Task.checkCancellation()
                item.reversePlaybackEndTime = CMTime(seconds: trim.range.lowerBound, preferredTimescale: 60_000)
                item.forwardPlaybackEndTime = CMTime(seconds: trim.range.upperBound, preferredTimescale: 60_000)
                self.progress.stopAnimation(nil)
                self.progress.isHidden = true
                self.cancelButton.isHidden = true
                self.playerView.isHidden = false
                self.presentTimeline(item: item, trim: trim)
            } catch {
                try? FileManager.default.removeItem(at: url)
                if !Task.isCancelled { self?.onFinish?(nil, true) }
            }
        }
    }

    private func presentTimeline(item: AVPlayerItem, trim: PreviewToast.Trim) {
        // Keep the callback weak so replacing the toast can tear down a pending trim.
        playerView.beginTrimming { [weak self, weak item] result in
            Task { @MainActor in
                guard let self, let item, result == .okButton else {
                    self?.onFinish?(nil, false)
                    return
                }
                let range = trim.selection(start: item.reversePlaybackEndTime.seconds,
                                           end: item.forwardPlaybackEndTime.seconds)
                self.onFinish?(range, range == nil)
            }
        }
    }

    @objc private func cancelPreparation() { onFinish?(nil, false) }

    func pause() { playerView.player?.pause() }

    func close() {
        onFinish = nil
        preparation?.cancel()
        preparation = nil
        pause()
        playerView.player = nil
        if let movieURL { try? FileManager.default.removeItem(at: movieURL) }
        movieURL = nil
    }
}
