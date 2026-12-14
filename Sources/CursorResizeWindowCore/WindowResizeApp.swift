import ApplicationServices
import AppKit
@preconcurrency import CoreGraphics
import Darwin
import Foundation

public enum RuntimeError: Error, CustomStringConvertible {
    case accessibilityPermissionRequired
    case alreadyRunning
    case eventTapUnavailable

    public var description: String {
        switch self {
        case .accessibilityPermissionRequired:
            "Accessibility permission is required. Re-run after approving this app in System Settings > Privacy & Security > Accessibility."
        case .alreadyRunning:
            "another cursor-resize-window instance is already running. Stop it before starting a new instance."
        case .eventTapUnavailable:
            "unable to create the global event tap. Check Accessibility and Input Monitoring permissions."
        }
    }
}

@MainActor
public final class WindowResizeApp: NSObject, NSApplicationDelegate {
    private static let instanceLockPath = "/tmp/cursor-resize-window-\(getuid()).lock"

    private var instanceLockFileDescriptor: Int32 = -1
    private var mouseTap: CFMachPort?
    private var modifierTap: CFMachPort?
    private var gesture = DragGesture.idle
    private var overlay: DragFeedbackOverlay?
    private var releaseCheck: Task<Void, Never>?

    deinit {
        releaseCheck?.cancel()
        if instanceLockFileDescriptor >= 0 { close(instanceLockFileDescriptor) }
    }

    public func run() throws {
        try acquireInstanceLock()
        guard AXIsProcessTrusted() else { throw RuntimeError.accessibilityPermissionRequired }
        // Bound each AX message in this process, including those to a stalled app.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.025)

        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        application.delegate = self
        modifierTap = try installTap(for: [.flagsChanged], options: .listenOnly, callback: modifierCallback)
        mouseTap = try installTap(
            for: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown],
            options: .defaultTap, callback: mouseCallback
        )
        updateMouseTap(CGEventSource.flagsState(.hidSystemState))
        overlay = DragFeedbackOverlay()

        // Both launchd and Ctrl-C should let an in-flight AX update restore
        // the target's accessibility state before exiting.
        let signals = [SIGTERM, SIGINT].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            return source
        }
        withExtendedLifetime(signals) { application.run() }
    }

    private func acquireInstanceLock() throws {
        let fileDescriptor = open(Self.instanceLockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fileDescriptor >= 0 else {
            throw RuntimeError.alreadyRunning
        }
        guard flock(fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(fileDescriptor)
            throw RuntimeError.alreadyRunning
        }
        instanceLockFileDescriptor = fileDescriptor
    }

    private func installTap(
        for types: [CGEventType], options: CGEventTapOptions, callback: CGEventTapCallBack
    ) throws -> CFMachPort {
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: options,
            eventsOfInterest: mask, callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            throw RuntimeError.eventTapUnavailable
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return tap
    }

    public func applicationWillTerminate(_ notification: Notification) {
        cancelDrag()
        if let mouseTap { CFMachPortInvalidate(mouseTap) }
        if let modifierTap { CFMachPortInvalidate(modifierTap) }
        AXFrameApplier.finishPendingUpdates()
    }

    fileprivate func updateMouseTap(_ flags: CGEventFlags) {
        guard let mouseTap else { return }
        // Outside a Control gesture the only listener is a passive modifier observer.
        let enabled = gesture.isActive || DragGesture.controlOnly(flags)
        if CGEvent.tapIsEnabled(tap: mouseTap) != enabled {
            CGEvent.tapEnable(tap: mouseTap, enable: enabled)
        }
    }

    fileprivate func interrupted() {
        cancelDrag()
        guard AXIsProcessTrusted() else {
            if let mouseTap { CGEvent.tapEnable(tap: mouseTap, enable: false) }
            return
        }
        if let modifierTap { CGEvent.tapEnable(tap: modifierTap, enable: true) }
        updateMouseTap(CGEventSource.flagsState(.hidSystemState))
    }

    /// Return true to deliver the original event unchanged.
    func handle(_ type: CGEventType, event: CGEvent, post: (CGEvent) -> Void) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            interrupted()
            return true
        }
        // Restore a buffered press through the live proxy first. A shortcut or
        // button chord may end our gesture without another left mouse-up.
        let release = type == .leftMouseUp
        defer {
            if release && gesture.isActive { clearGesture() }
            if !gesture.isActive { updateMouseTap(event.flags) }
        }
        switch type {
        case .leftMouseDown:
            cancelDrag()
            guard DragGesture.controlOnly(event.flags),
                  !CGEventSource.buttonState(.hidSystemState, button: .right),
                  !CGEventSource.buttonState(.hidSystemState, button: .center),
                  let down = event.copy() else { return true }
            let displays = workAreas()
            guard displays.contains(where: { $0.contains(event.location) }),
                  let drag = AXFrameApplier.begin(at: event.location, displays: displays) else { return true }
            gesture = .pressed(down, drag)
            watchForLostRelease()
            return false
        case .rightMouseDown, .otherMouseDown:
            if case .pressed(let down, _) = gesture {
                cancelDrag()
                post(down)
            }
            return true
        case .leftMouseDragged, .leftMouseUp:
            let point = event.location
            let drag: AXFrameApplier
            switch gesture {
            case .idle:
                return true
            case .pressed(let down, let pending):
                guard DragGesture.controlOnly(event.flags),
                      DragGesture.moved(from: down.location, to: point) else {
                    if !release && DragGesture.controlOnly(event.flags) { return false }
                    // A click or shortcut gets its original down just before the
                    // current event. No coordinates, modifiers or timestamps change.
                    clearGesture()
                    post(down)
                    return true
                }
                drag = pending
                gesture = .dragging(drag)
            case .dragging(let current):
                drag = current
            }
            drag.enqueue(point, final: release) { [weak self] sender, frame in
                guard let self, case .dragging(let current) = gesture, sender === current else { return }
                overlay?.show(sender.target, frame: frame)
            }
            return false
        default:
            return true
        }
    }

    private func watchForLostRelease() {
        // A disconnected device or a session switch can lose the matching mouse-up.
        releaseCheck = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(300)) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                if !CGEventSource.buttonState(.hidSystemState, button: .left) || !AXIsProcessTrusted() {
                    self.interrupted()
                    return
                }
            }
        }
    }

    private func cancelDrag() {
        if case .dragging(let drag) = gesture { drag.cancel() }
        clearGesture()
    }

    private func clearGesture() {
        releaseCheck?.cancel()
        releaseCheck = nil
        gesture = .idle
        overlay?.hide()
    }

    private func workAreas() -> [CGRect] {
        let screens = NSScreen.screens
        guard let top = screens.first?.frame.maxY else { return [] }
        return screens.map {
            var rect = $0.visibleFrame
            rect.origin.y = top - rect.maxY
            return rect
        }
    }
}

private func modifierCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let refcon {
        let app = Unmanaged<WindowResizeApp>.fromOpaque(refcon).takeUnretainedValue()
        MainActor.assumeIsolated {
            if type == .flagsChanged { app.updateMouseTap(event.flags) }
            else { app.interrupted() }
        }
    }
    return Unmanaged.passUnretained(event)
}

private func mouseCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let app = Unmanaged<WindowResizeApp>.fromOpaque(refcon).takeUnretainedValue()
    // Both sources run on the main run loop. The proxy cannot escape the callback.
    nonisolated(unsafe) let tapProxy = proxy
    let pass = MainActor.assumeIsolated {
        app.handle(type, event: event) { $0.tapPostEvent(tapProxy) }
    }
    return pass ? Unmanaged.passUnretained(event) : nil
}
