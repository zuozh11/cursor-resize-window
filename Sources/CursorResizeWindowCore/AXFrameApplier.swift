@preconcurrency import ApplicationServices
import Darwin
import Foundation
import os

/// One mailbox per gesture. A single serial queue orders the final write and
/// AX setting restoration before the next gesture, even on the same window.
final class AXFrameApplier: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "cursor-resize-window.ax-frame-applier", qos: .userInteractive)
    private static let enhancedUI = "AXEnhancedUserInterface" as CFString
    private static let interval: UInt64 = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return 8_333_333 * UInt64(timebase.denom) / UInt64(timebase.numer)
    }()

    private let window: AXUIElement
    private let pending = OSAllocatedUnfairLock<CGRect?>(initialState: nil)

    // Only accessed on the serial queue after initialization.
    private var lastFrame: CGRect
    private var nextWrite: UInt64 = 0
    private var restoreApplication: AXUIElement?

    init(window: AXUIElement, initialFrame: CGRect) {
        self.window = window
        lastFrame = initialFrame
    }

    @MainActor
    func enqueue(_ frame: CGRect) {
        let schedule = pending.withLock { latest in
            let needsWrite = latest == nil
            latest = frame
            return needsWrite
        }
        guard schedule else { return }
        Self.queue.async {
            if self.nextWrite == 0 {
                self.suspendEnhancedUI()
            } else if self.nextWrite > mach_absolute_time() {
                mach_wait_until(self.nextWrite)
            }
            let frame = self.pending.withLock { latest in
                defer { latest = nil }
                return latest
            }
            guard let frame else { return }
            self.nextWrite = mach_absolute_time() + Self.interval
            self.apply(frame)
        }
    }

    @MainActor
    func finish() {
        Self.queue.async {
            if let application = self.restoreApplication {
                AXUIElementSetAttributeValue(application, Self.enhancedUI, kCFBooleanTrue)
                self.restoreApplication = nil
            }
        }
    }

    private func suspendEnhancedUI() {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success else { return }
        let application = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, Self.enhancedUI, &value) == .success,
              (value as? Bool) == true,
              AXUIElementSetAttributeValue(application, Self.enhancedUI, kCFBooleanFalse) == .success
        else { return }
        restoreApplication = application
    }

    private func apply(_ frame: CGRect) {
        var origin = frame.origin
        var size = frame.size
        if lastFrame.origin != origin,
           let position = AXValueCreate(.cgPoint, &origin),
           AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) == .success {
            lastFrame.origin = origin
        }
        if lastFrame.size != size,
           let dimensions = AXValueCreate(.cgSize, &size),
           AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, dimensions) == .success {
            lastFrame.size = size
        }
    }
}
