import ApplicationServices
import Foundation
import os

/// One serial lane for hit testing and writes. A new press sees the previous
/// release on the same window, even when the two arrive in the same run-loop turn.
final class AXFrameApplier: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "cursor-resize-window.ax", qos: .userInteractive)
    private let input = OSAllocatedUnfairLock(initialState: (point: CGPoint?.none, scheduled: false))
    private let released = DispatchSemaphore(value: 0)

    let target: ResizeTarget
    private let window: AXUIElement

    // Mutable geometry and AX references are only used on queue.
    private var geometry: DragGeometry
    private var actual: CGRect
    private var rejectedPosition = false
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
        let schedule = input.withLock { latest in
            // An identical mouse-up must not replay a refused or externally
            // adjusted move. Keep the point until superseded or cancelled.
            if target == .move && latest.point == point { return false }
            latest.point = point
            defer { latest.scheduled = true }
            return !latest.scheduled
        }
        if final { released.signal() }
        guard schedule else { return }
        Self.queue.async {
            // Apply the first sample immediately. Merge high-rate input between
            // frames, waking early on release so a re-grab never waits for a timer.
            if self.nextUpdate > .now() { _ = self.released.wait(timeout: self.nextUpdate) }
            let point = self.input.withLock { latest in
                latest.scheduled = false
                return latest.point
            }
            guard let point else { return }
            self.nextUpdate = .now() + .milliseconds(8)
            guard let frame = self.apply(point) else { return }
            DispatchQueue.main.async { feedback(self, frame) }
        }
    }

    func cancel() {
        input.withLock { $0.point = nil }
        released.signal()
    }

    static func finishPendingUpdates() {
        queue.sync {}
    }

    private func apply(_ point: CGPoint) -> CGRect? {
        guard !rejectedPosition else { return nil }
        let previous = geometry.requested.size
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
        let result = target == .move ? move(to: next.origin, sample: point) : resize(to: next, from: previous)
        guard let frame = result else { return nil }
        actual = frame
        return frame
    }

    private func move(to origin: CGPoint, sample: CGPoint) -> CGRect? {
        // Commit each sampled frame even when input arrives faster than AX.
        // Only the retry needs to match the newest sample.
        guard origin != actual.origin, input.withLock({ $0.point != nil }) else { return actual }
        let start = DispatchTime.now()
        let deadline = start + .milliseconds(35)
        let placed = window.setPosition(origin)
        guard placed == actual, .now() < deadline else { return placed }
        // A delayed write can still arrive after mouse-up. Wait from the time
        // of the request, waking immediately if the gesture was cancelled.
        let check = start + .milliseconds(14)
        while released.wait(timeout: check) == .success {
            guard let latest = input.withLock({ $0.point }) else { return nil }
            if latest != sample {
                // Give a distinct release priority. When returning to the
                // starting position, first check whether the old write landed.
                var preview = geometry
                let end = preview.destination(at: latest, actual: actual).origin
                if end != actual.origin && end != origin {
                    nextUpdate = .now()
                    return placed
                }
            }
        }
        let observed = window.frame
        // A single flick may have no further samples. Only retry an unchanged
        // window, while this is still the latest request in the same gesture.
        guard observed == actual, .now() < deadline,
              input.withLock({ $0.point == sample }) else { return observed }
        return window.setPosition(origin)
    }

    private func resize(to next: CGRect, from previous: CGSize) -> CGRect? {
        // Some apps acknowledge a write before applying it on their next frame.
        // A stale size also gives a reversal the wrong starting point.
        func settled(_ result: CGRect?, from before: CGRect) -> CGRect? {
            guard result == before else { return result }
            Thread.sleep(forTimeInterval: 1.0 / 60)
            return window.frame
        }

        // Skip the extra read while pushing past a known limit. A reversal
        // crosses the accepted edge and must be checked again.
        func crosses(_ edge: CGFloat, from old: CGFloat, to new: CGFloat) -> Bool {
            new != edge && (old - edge) * (new - edge) <= 0
        }
        var result = next.size == actual.size ? actual : window.setSize(next.size)
        if crosses(actual.width, from: previous.width, to: next.width) ||
            crosses(actual.height, from: previous.height, to: next.height) {
            result = settled(result, from: actual)
        }
        guard let resized = result else { return nil }
        let origin = target.anchored(size: resized.size, in: geometry.start).origin
        guard origin != resized.origin else { return resized }

        // Retry a missed position write once. Never undo an external adjustment.
        let placed = settled(window.setPosition(origin), from: resized)
        guard placed == resized else { return placed }
        let retry = window.setPosition(origin)
        guard retry == resized else { return retry }
        // A window can advertise writable positions but refuse both attempts.
        // Restore the previous size once and avoid oscillating for the rest of this drag.
        rejectedPosition = true
        guard resized.origin == actual.origin else { return resized }
        return window.setSize(actual.size)
    }
}
