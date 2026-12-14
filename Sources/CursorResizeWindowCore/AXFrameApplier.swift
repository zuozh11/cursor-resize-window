@preconcurrency import ApplicationServices
import Darwin
import Foundation
import os

private struct FrameUpdate: @unchecked Sendable {
    let window: AXUIElement
    let frame: CGRect
}

private struct FrameApplierState {
    var pendingUpdate: FrameUpdate?
    var applying = false
}

final class AXFrameApplier: @unchecked Sendable {
    private static let frameIntervalNanoseconds: UInt64 = 8_333_333
    private static let frameIntervalAbsoluteTime = nanosecondsToAbsoluteTime(frameIntervalNanoseconds)
    private static let positionAttribute = kAXPositionAttribute as CFString
    private static let sizeAttribute = kAXSizeAttribute as CFString
    private static let enhancedUIAttribute = "AXEnhancedUserInterface" as CFString

    private let queue = DispatchQueue(label: "cursor-resize-window.ax-frame-applier", qos: .userInteractive)
    private let state = OSAllocatedUnfairLock(initialState: FrameApplierState())
    private var enhancedUISession: EnhancedUISession?
    private var lastAppliedFrame: CGRect?
    private var lastFrameStartTime: UInt64 = 0

    func beginDrag(for window: AXUIElement, initialFrame: CGRect) {
        lastAppliedFrame = initialFrame
        lastFrameStartTime = 0

        guard let application = applicationElement(for: window) else {
            enhancedUISession = nil
            return
        }

        let shouldRestore = boolAttribute(application, Self.enhancedUIAttribute)
        enhancedUISession = EnhancedUISession(application: application, shouldRestore: shouldRestore)

        if shouldRestore {
            AXUIElementSetAttributeValue(application, Self.enhancedUIAttribute, kCFBooleanFalse)
        }
    }

    func endDrag() {
        guard let session = enhancedUISession else {
            return
        }
        enhancedUISession = nil

        queue.async {
            if session.shouldRestore {
                AXUIElementSetAttributeValue(
                    session.application,
                    Self.enhancedUIAttribute,
                    kCFBooleanTrue
                )
            }
        }
    }

    func enqueue(window: AXUIElement, frame: CGRect) {
        let shouldStart = state.withLock { state in
            state.pendingUpdate = FrameUpdate(window: window, frame: frame)

            if state.applying {
                return false
            }

            state.applying = true
            return true
        }

        if shouldStart {
            queue.async { [weak self] in
                self?.drain()
            }
        }
    }

    private func drain() {
        while true {
            guard let queuedUpdate = takePendingUpdateOrFinish() else {
                return
            }

            waitForNextFrame()
            let update = takeLatestUpdate(replacing: queuedUpdate)
            apply(update)
        }
    }

    private func takePendingUpdateOrFinish() -> FrameUpdate? {
        state.withLock { state in
            guard let update = state.pendingUpdate else {
                state.applying = false
                return nil
            }

            state.pendingUpdate = nil
            return update
        }
    }

    private func takeLatestUpdate(replacing queuedUpdate: FrameUpdate) -> FrameUpdate {
        state.withLock { state in
            guard let latestUpdate = state.pendingUpdate else {
                return queuedUpdate
            }

            state.pendingUpdate = nil
            return latestUpdate
        }
    }

    private func set(_ update: FrameUpdate) {
        let previousFrame = lastAppliedFrame
        let shouldSetPosition: Bool
        let shouldSetSize: Bool

        if let previousFrame {
            shouldSetPosition = previousFrame.origin != update.frame.origin
            shouldSetSize = previousFrame.size != update.frame.size
        } else {
            shouldSetPosition = true
            shouldSetSize = true
        }

        if shouldSetPosition {
            var position = update.frame.origin
            if let positionValue = AXValueCreate(.cgPoint, &position) {
                AXUIElementSetAttributeValue(update.window, Self.positionAttribute, positionValue)
            }
        }

        if shouldSetSize {
            var size = update.frame.size
            if let sizeValue = AXValueCreate(.cgSize, &size) {
                AXUIElementSetAttributeValue(update.window, Self.sizeAttribute, sizeValue)
            }
        }

        lastAppliedFrame = update.frame
    }

    private func apply(_ update: FrameUpdate) {
        lastFrameStartTime = mach_absolute_time()
        set(update)
    }

    private func waitForNextFrame() {
        guard lastFrameStartTime > 0 else {
            return
        }

        let now = mach_absolute_time()
        let nextFrameTime = lastFrameStartTime + Self.frameIntervalAbsoluteTime
        guard now < nextFrameTime else {
            return
        }

        mach_wait_until(nextFrameTime)
    }

    private static func nanosecondsToAbsoluteTime(_ nanoseconds: UInt64) -> UInt64 {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)

        let numerator = nanoseconds * UInt64(timebase.denom)
        let denominator = UInt64(timebase.numer)
        return max(1, (numerator + denominator - 1) / denominator)
    }

    private func applicationElement(for window: AXUIElement) -> AXUIElement? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success else {
            return nil
        }

        return AXUIElementCreateApplication(pid)
    }

    private func boolAttribute(_ element: AXUIElement, _ attribute: CFString) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value
        else {
            return false
        }

        return CFBooleanGetValue((value as! CFBoolean))
    }
}

private struct EnhancedUISession {
    let application: AXUIElement
    let shouldRestore: Bool
}
