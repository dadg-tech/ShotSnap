import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Ultra-low-overhead global key monitor using a single session CGEventTap.
/// Non-matching keystrokes exit in ~nanoseconds with zero allocations.
final class HotkeyMonitor: @unchecked Sendable {
    var onElementCapture: (@Sendable () -> Void)?
    var onElementStep: (@Sendable (Int) -> Void)?
    enum CaptureMode { case idle, standard, element }
    var onTriggerCapture: (@Sendable () -> Void)?
    var onCancelCapture: (@Sendable () -> Void)?
    var onStopRecording: (@Sendable (Bool) -> Void)?
    var onEnterClipMode: (@Sendable () -> Void)?
    var onToggleWindowMode: (@Sendable () -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private static let shortcutModifierMask: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]

    // The event tap takes a consistent snapshot under the lock.
    private var _isEnabled: Bool = true
    private var captureMode: CaptureMode = .idle
    private var _isRecording = false
    private var _targetKeyCode: Int = kVK_ANSI_2
    private var _targetFlags: CGEventFlags = [.maskCommand, .maskShift]
    private let lock = os_unfair_lock_t.allocate(capacity: 1)

    init() {
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        stop()
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    var isEnabled: Bool {
        get {
            os_unfair_lock_lock(lock)
            defer { os_unfair_lock_unlock(lock) }
            return _isEnabled
        }
        set {
            os_unfair_lock_lock(lock)
            _isEnabled = newValue
            os_unfair_lock_unlock(lock)
        }
    }

    func setCaptureMode(_ mode: CaptureMode) {
        os_unfair_lock_lock(lock)
        captureMode = mode
        os_unfair_lock_unlock(lock)
    }

    func setRecording(_ active: Bool) {
        os_unfair_lock_lock(lock)
        _isRecording = active
        os_unfair_lock_unlock(lock)
    }

    var isRunning: Bool { eventTap != nil }

    func configure(preset: HotkeyPreset) {
        configure(keyCode: preset.keyCode, flags: preset.flags)
    }

    func configure(keyCode: Int?, flags: CGEventFlags) {
        os_unfair_lock_lock(lock)
        if let keyCode {
            _isEnabled = true
            _targetKeyCode = keyCode
            _targetFlags = flags.intersection(Self.shortcutModifierMask)
        } else {
            _isEnabled = false
        }
        os_unfair_lock_unlock(lock)
    }

    @discardableResult
    func start() -> Bool {
        if eventTap != nil { return true }

        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                return monitor.handle(type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        return true
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))

        os_unfair_lock_lock(lock)
        let mode = captureMode
        let recording = _isRecording
        let enabled = _isEnabled
        let targetCode = _targetKeyCode
        let targetFlags = _targetFlags
        os_unfair_lock_unlock(lock)

        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if mode == .element && (keyCode == kVK_UpArrow || keyCode == kVK_DownArrow) {
            onElementStep?(keyCode == kVK_UpArrow ? 1 : -1)
            return nil
        }
        if mode == .standard, keyCode == kVK_ANSI_G,
           event.flags.intersection(Self.shortcutModifierMask).isEmpty {
            if !isRepeat { onEnterClipMode?() }
            return nil
        }
        guard !isRepeat else { return Unmanaged.passUnretained(event) }

        if recording, event.flags.intersection(Self.shortcutModifierMask).isEmpty {
            switch keyCode {
            case kVK_Escape:
                onStopRecording?(true)
                return nil
            case kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter:
                onStopRecording?(false)
                return nil
            default:
                break
            }
        }

        if mode != .idle {
            if keyCode == kVK_Escape {
                onCancelCapture?()
                return nil
            }
            if keyCode == kVK_Space {
                onToggleWindowMode?()
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags.intersection(Self.shortcutModifierMask)
        if enabled, keyCode == kVK_ANSI_2, flags == [.maskCommand, .maskAlternate, .maskShift] {
            onElementCapture?()
            return nil
        }
        guard enabled, keyCode == targetCode else {
            return Unmanaged.passUnretained(event)
        }

        if flags == targetFlags {
            // Custom capture shortcuts must not swallow Fn-Control-C or the
            // focused editor's history commands. The tap runs on the main loop.
            if keyCode == kVK_ANSI_C, flags == .maskControl, event.flags.contains(.maskSecondaryFn) {
                return Unmanaged.passUnretained(event)
            }
            if keyCode == kVK_ANSI_Z, flags == .maskCommand || flags == [.maskCommand, .maskShift],
               MainActor.assumeIsolated({ NSApp.keyWindow?.delegate is QuickEditorController }) {
                return Unmanaged.passUnretained(event)
            }
            onTriggerCapture?()
            return nil
        }

        return Unmanaged.passUnretained(event)
    }

    /// Synthesizes ⌘V into the currently focused app (zero focus bounce needed).
    @discardableResult
    @MainActor static func postPasteCommand(to pid: pid_t? = nil) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            return false
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        if let pid {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
            down.postToPid(pid)
            up.postToPid(pid)
        } else {
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        return true
    }
}
