import AppKit
import AVKit
import Carbon.HIToolbox

/// AVKit changes only the playback limits. Keep the original frames for both export formats.
@MainActor
final class ClipTrimEditor: EditorPanel, NSToolbarDelegate {
    override var canBecomeKey: Bool { true }

    private let playerView = AVPlayerView()
    private let poster = NSImageView()
    private let progress = NSProgressIndicator()
    private(set) var posterImage: CGImage?
    private var preparation: Task<Void, Never>?
    private var movieURL: URL?
    private var onFinish: ((ClosedRange<Double>?, Bool) -> Void)?
    private lazy var done = NSToolbarItem.editorAction(.markupDone, done: true, target: self, action: #selector(apply))
    private weak var trimButton: NSButton?
    private var trimObservation: NSKeyValueObservation?

    override var transitionBacking: NSColor? { .black }
    override var transitionImageRect: CGRect {
        guard poster.isHidden else { return poster.convert(poster.bounds, to: nil) }
        let video = playerView.videoBounds
        let rect = video.isEmpty ? playerView.bounds : video
        return playerView.convert(rect, to: nil)
    }

    // Warm the window and playback controls without retaining a clip or encoding a movie.
    init(anchor: NSWindow) {
        let bounds = anchor.screen?.visibleFrame ?? anchor.frame
        let size = CGSize(width: min(600, bounds.width - 24), height: min(394, bounds.height - 84))
        super.init(contentRect: CGRect(origin: anchor.frame.origin, size: size),
                   styleMask: [.titled, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        title = localized("Обрезка", "Trim")
        toolbarStyle = .unified
        let bar = NSToolbar(identifier: "ShotSnap.Trim")
        bar.displayMode = .iconOnly
        bar.delegate = self
        done.isEnabled = false
        toolbar = bar
        contentMinSize = CGSize(width: min(size.width, 500), height: min(size.height, 270))
        setContentSize(size)

        let root = NSView(frame: CGRect(origin: .zero, size: size))
        playerView.autoresizingMask = [.width, .height]
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = false

        // Keep a real frame over AVKit while the temporary movie is encoded and decoded.
        poster.frame = root.bounds
        poster.autoresizingMask = [.width, .height]
        poster.imageScaling = .scaleProportionallyUpOrDown
        poster.wantsLayer = true
        poster.layer?.backgroundColor = NSColor.black.cgColor
        root.addSubview(poster)
        progress.style = .spinning
        progress.frame = CGRect(x: root.bounds.midX - 12, y: root.bounds.midY - 12, width: 24, height: 24)
        progress.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        progress.setAccessibilityLabel(localized("Подготовка клипа", "Preparing clip"))
        root.addSubview(progress)
        contentView = root
    }

    func start(_ trim: PreviewToast.Trim, from anchor: EditorAnchor, image: CGImage?,
               finish: @escaping (ClosedRange<Double>?, Bool) -> Void) {
        posterImage = image
        if let image { poster.image = NSImage(cgImage: image, size: .zero) }
        onFinish = finish
        expandEditor(from: anchor, image: image, imageRect: transitionImageRect)
        progress.startAnimation(nil)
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
                movieURL = url
                // Encode in parallel, but keep AVKit layout out of the transition.
                while self.isExpanding { try await Task.sleep(for: .milliseconds(16)) }
                try Task.checkCancellation()
                // Even an empty AVPlayerView triggers layout when the window first appears.
                playerView.frame = poster.frame
                contentView?.addSubview(playerView, positioned: .below, relativeTo: poster)
                let item = AVPlayerItem(url: url)
                let player = AVPlayer(playerItem: item)
                playerView.player = player
                let deadline = ContinuousClock.now + .seconds(10)
                while item.status != .readyToPlay || !playerView.canBeginTrimming || !playerView.isReadyForDisplay {
                    guard item.status != .failed, ContinuousClock.now < deadline else { throw ClipError.encodingFailed }
                    try await Task.sleep(for: .milliseconds(30))
                }
                let start = CMTime(seconds: trim.range.lowerBound, preferredTimescale: 60_000)
                item.reversePlaybackEndTime = start
                item.forwardPlaybackEndTime = CMTime(seconds: trim.range.upperBound, preferredTimescale: 60_000)
                if start > .zero {
                    let reached = await player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
                    guard reached else { throw ClipError.encodingFailed }
                }
                try Task.checkCancellation()
                presentTimeline(item: item, trim: trim)
                await connectToolbar()
                guard !Task.isCancelled, onFinish != nil else { return }
                progress.stopAnimation(nil)
                progress.isHidden = true
                poster.isHidden = true
                controlsChanged()
            } catch {
                try? FileManager.default.removeItem(at: url)
                if !Task.isCancelled { self?.finishTrim(nil, failed: true) }
            }
        }
    }

    private func presentTimeline(item: AVPlayerItem, trim: PreviewToast.Trim) {
        playerView.beginTrimming { [weak self, weak item] result in
            Task { @MainActor in
                guard let self, let item, result == .okButton else {
                    self?.finishTrim(nil)
                    return
                }
                let range = trim.selection(start: item.reversePlaybackEndTime.seconds,
                                           end: item.forwardPlaybackEndTime.seconds)
                if let range, range.lowerBound != trim.range.lowerBound {
                    // Use the held frame at the boundary, even between two samples.
                    let generator = AVAssetImageGenerator(asset: item.asset)
                    generator.requestedTimeToleranceBefore = .zero
                    generator.requestedTimeToleranceAfter = .zero
                    let time = CMTime(seconds: range.lowerBound, preferredTimescale: 60_000)
                    let frame = try? await generator.image(at: time)
                    guard self.onFinish != nil else { return }
                    if let frame { self.posterImage = frame.image }
                }
                self.finishTrim(range, failed: range == nil)
            }
        }
    }

    // AVKit owns the two handles and commits playback limits only through its
    // own Trim action. Match standard key equivalents, independent of language.
    private func connectToolbar() async {
        func button(_ key: String, in parent: NSView) -> NSButton? {
            if let button = parent as? NSButton, button.keyEquivalent == key { return button }
            for child in parent.subviews {
                if let match = button(key, in: child) { return match }
            }
            return nil
        }
        for _ in 0..<20 {
            guard !Task.isCancelled, onFinish != nil else { return }
            if let cancel = button("\u{1b}", in: playerView), let apply = button("\r", in: playerView) {
                trimButton = apply
                done.isEnabled = apply.isEnabled
                trimObservation = apply.observe(\.isEnabled, options: [.new]) { [weak self] _, change in
                    guard let enabled = change.newValue else { return }
                    Task { @MainActor in self?.done.isEnabled = enabled }
                }
                cancel.isHidden = true
                apply.isHidden = true
                return
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        // If AVKit changes its UI, leave the system actions intact.
        toolbar = nil
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .markupCancel, .markupDone]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .markupCancel: return .editorAction(id, done: false, target: self, action: #selector(cancelTrim))
        case .markupDone: return done
        default: return nil
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if handleCenterShortcut(event) { return }
        if event.type == .keyDown, isKeyWindow, toolbar != nil,
           event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty {
            switch Int(event.keyCode) {
            case kVK_Escape: cancelTrim(); return
            case kVK_Return, kVK_ANSI_KeypadEnter: apply(); return
            default: break
            }
        }
        super.sendEvent(event)
    }

    @objc private func cancelTrim() { finishTrim(nil) }

    @objc private func apply() {
        guard onFinish != nil, let trimButton, trimButton.isEnabled else { return }
        trimButton.performClick(nil)
    }

    private func finishTrim(_ range: ClosedRange<Double>?, failed: Bool = false) {
        guard let finish = onFinish else { return }
        onFinish = nil
        preparation?.cancel()
        pause()
        finish(range, failed)
    }

    func collapse(to anchor: EditorAnchor, completion: @escaping @MainActor () -> Void) {
        collapseEditor(to: anchor, image: posterImage, imageRect: transitionImageRect, completion: completion)
    }

    func pause() { playerView.player?.pause() }

    func discard() {
        onFinish = nil
        preparation?.cancel()
        preparation = nil
        trimObservation = nil
        stopTransition()
        orderOut(nil)
        discardControls()
        progress.stopAnimation(nil)
        pause()
        playerView.player = nil
        poster.image = nil
        posterImage = nil
        contentView = nil
        if let movieURL { try? FileManager.default.removeItem(at: movieURL) }
        movieURL = nil
    }
}
