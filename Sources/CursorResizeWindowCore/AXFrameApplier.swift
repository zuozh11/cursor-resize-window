import ApplicationServices
import Foundation
import os

/// One serial lane for hit testing and writes. A new press sees the previous
/// release on the same window, even when the two arrive in the same run-loop turn.
final class AXFrameApplier: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "cursor-resize-window.ax", qos: .userInteractive)
    private let pending = OSAllocatedUnfairLock<CGPoint?>(initialState: nil)
    private let released = DispatchSemaphore(value: 0)

    let target: ResizeTarget
    private let window: AXUIElement

    // Mutable geometry and AX references are only used on queue.
    private var geometry: DragGeometry
    private var actual: CGRect
    private var nextUpdate = DispatchTime.now()

    init?(window: AXWindow, at point: CGPoint, displays: [CGRect]) {
        target = ResizeTarget.from(point: point, frame: window.frame)
        guard target == .move || window.element.canSet(kAXSizeAttribute) else { return nil }
        self.window = window.element
        AXUIElementSetMessagingTimeout(window.element, 0.08)
        actual = window.frame
        geometry = DragGeometry(target: target, frame: window.frame, press: point, displays: displays)
    }

    static func begin(at point: CGPoint, displays: [CGRect]) -> AXFrameApplier? {
        let result = OSAllocatedUnfairLock<AXFrameApplier?>(initialState: nil)
        let work = DispatchWorkItem {
            guard let hit = AXWindow.hit(at: point), let window = AXWindow(hit: hit, at: point),
                  let drag = AXFrameApplier(window: window, at: point, displays: displays) else { return }
            result.withLock { $0 = drag }
        }
        queue.async(execute: work)
        // A hung app must not hold up the event stream. Late lookups never write.
        guard work.wait(timeout: .now() + .milliseconds(35)) == .success else {
            work.cancel()
            return nil
        }
        return result.withLock { $0 }
    }

    func enqueue(
        _ point: CGPoint, final: Bool = false,
        feedback: @escaping @MainActor @Sendable (AXFrameApplier, CGRect) -> Void
    ) {
        let schedule = pending.withLock { latest in
            defer { latest = point }
            return latest == nil
        }
        if final { released.signal() }
        guard schedule else { return }
        Self.queue.async {
            // Apply the first sample immediately. Merge high-rate input between
            // frames, waking early on release so a re-grab never waits for a timer.
            if self.nextUpdate > .now() { _ = self.released.wait(timeout: self.nextUpdate) }
            let point = self.pending.withLock { latest in
                defer { latest = nil }
                return latest
            }
            guard let point else { return }
            self.nextUpdate = .now() + .milliseconds(8)
            guard let frame = self.apply(point) else { return }
            DispatchQueue.main.async { feedback(self, frame) }
        }
    }

    func cancel() {
        pending.withLock { $0 = nil }
        released.signal()
    }

    static func finishPendingUpdates() {
        queue.sync {}
    }

    private func apply(_ point: CGPoint) -> CGRect? {
        let next = geometry.destination(at: point, actual: actual)
        guard next != actual else { return actual }
        // AppKit can animate the size change past the subsequent position write.
        // Scope the exception to this update, even if the gesture is interrupted.
        let app = window.applicationWithEnhancedUI()
        let enhanced = "AXEnhancedUserInterface" as CFString
        if let app { AXUIElementSetAttributeValue(app, enhanced, kCFBooleanFalse) }
        defer {
            // AppKit can change the value even when the setter reports notImplemented.
            if let app, AXUIElementSetAttributeValue(app, enhanced, kCFBooleanTrue) == .cannotComplete {
                AXUIElementSetMessagingTimeout(app, 0.1)
                AXUIElementSetAttributeValue(app, enhanced, kCFBooleanTrue)
            }
        }
        var origin = next.origin
        if target != .move && next.size != actual.size {
            // The application owns its minimum, maximum and size increments.
            // Place the moving edges using the accepted size, never the request.
            guard window.setSize(next.size), let resized = window.frame else { return nil }
            actual = resized
            origin = target.anchored(size: resized.size, in: geometry.start).origin
        }
        guard origin != actual.origin else { return actual }
        guard window.setPosition(origin), let frame = window.frame else { return nil }
        actual = frame
        return frame
    }
}
