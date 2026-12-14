@preconcurrency import ApplicationServices
import Foundation

enum DragRoute {
    case native(NativeDragState)
    case accessibility(AccessibilityDrag)
}

@MainActor
enum DragGesture {
    case idle
    case pressed(DragRoute, down: CGEvent)
    case waiting(InitialMove)
    case dragging(DragRoute)
}

@MainActor
final class InitialMove {
    private static var sequence: UInt32 = 0
    private static let prefix: Int64 = 0x4352_5749_0000_0000

    let marker: Int64
    let state: NativeDragState
    let deadline: DispatchTime
    private let continuationFrom: CGPoint?
    private(set) var drag: CGEvent
    private(set) var release: CGEvent?

    init(
        state: NativeDragState, drag: CGEvent, deadline: DispatchTime = .now() + .milliseconds(10),
        continuationFrom: CGPoint? = nil
    ) {
        Self.sequence &+= 1
        marker = Self.prefix | Int64(Self.sequence)
        self.state = state
        self.deadline = deadline
        self.continuationFrom = continuationFrom
        self.drag = drag
    }

    static func isDelivery(_ marker: Int64) -> Bool {
        marker & ~Int64(UInt32.max) == prefix
    }

    func coalesce(_ event: CGEvent) {
        guard release == nil else { return }
        if event.type == .leftMouseUp {
            release = event
        } else {
            drag = event
        }
    }

    /// A fast press can put the first coalesced drag over a title-bar button
    /// or outside the window. Give the app a short movement at the press first.
    /// Keep the full destination separate, even if the mouse stops immediately.
    func prepareDelivery(_ event: CGEvent) -> InitialMove? {
        func setDelta(from origin: CGPoint) {
            event.flags.insert(.maskNonCoalesced)
            event.setIntegerValueField(.mouseEventDeltaX, value: Int64((event.location.x - origin.x).rounded()))
            event.setIntegerValueField(.mouseEventDeltaY, value: Int64((event.location.y - origin.y).rounded()))
        }

        if let continuationFrom {
            setDelta(from: continuationFrom)
            return nil
        }

        defer { state.beginPreviewMovement(at: event.location) }
        guard release == nil, let step = state.titleBarStep(toward: event.location),
              let destination = event.copy() else { return nil }
        event.location = step
        setDelta(from: state.mapping.anchor)
        return InitialMove(
            state: state, drag: destination, deadline: .now() + .milliseconds(8),
            continuationFrom: event.location
        )
    }

    // A posted mouse event moves the system pointer before the HID tap can
    // discard it. A wake-up must never carry the buffered destination.
    func deliverySignal() -> CGEvent? {
        guard let source = CGEventSource(stateID: .privateState) else { return nil }
        source.userData = marker
        return CGEvent(source: source)
    }

    func schedule() {
        DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
            self?.deliverySignal()?.post(tap: .cghidEventTap)
        }
    }
}

final class AccessibilityDrag {
    let applier: AXFrameApplier
    private var previousPoint: CGPoint
    private var frame: CGRect
    private let target: ResizeTarget

    init(window: AXUIElement, point: CGPoint, frame: CGRect, target: ResizeTarget) {
        applier = AXFrameApplier(window: window, initialFrame: frame)
        previousPoint = point
        self.frame = frame
        self.target = target
    }

    func update(to point: CGPoint) -> CGRect? {
        let next = target.applying(dx: point.x - previousPoint.x, dy: point.y - previousPoint.y, to: frame)
        previousPoint = point
        guard next != frame else { return nil }
        frame = next
        return frame
    }
}

final class NativeDragState {
    let windowID: CGWindowID?
    private(set) var mapping: NativeDragMapping
    private let displayBounds: CGRect
    private let screenBounds: [CGRect]
    private let buttonGapRadius: CGFloat?
    private var synthesizedPointer: CGPoint
    private(set) var previewFrame: CGRect
    private enum PointerSpace { case original, awaitingWarp, warped }
    private var pointerSpace = PointerSpace.original
    private var moveOffset = CGVector.zero

    var isMove: Bool {
        mapping.target == .move
    }

    init(
        windowID: CGWindowID?,
        mapping: NativeDragMapping,
        displayBounds: CGRect,
        screenBounds: [CGRect],
        frame: CGRect,
        buttonGapRadius: CGFloat? = nil
    ) {
        self.windowID = windowID
        self.mapping = mapping
        self.displayBounds = displayBounds
        self.screenBounds = screenBounds
        self.buttonGapRadius = buttonGapRadius
        synthesizedPointer = mapping.anchor
        previewFrame = frame
    }

    /// Recheck only before native mouse-down. Never replay a press after dispatch.
    func rebaseMove(to frame: CGRect) -> Bool {
        guard isMove, frame != previewFrame else { return true }
        let start = mapping.visiblePointer(for: mapping.anchor)
        let anchor = CGPoint(
            x: frame.minX + (mapping.anchor.x - previewFrame.minX),
            y: frame.minY + (mapping.anchor.y - previewFrame.minY)
        )
        guard frame.contains(anchor), displayBounds.contains(anchor), frame.contains(start) else { return false }
        mapping = NativeDragMapping(pointer: start, frame: frame, target: .move, moveAnchor: anchor)
        synthesizedPointer = anchor
        previewFrame = frame
        return true
    }

    func titleBarStep(toward destination: CGPoint) -> CGPoint? {
        let anchor = mapping.anchor
        let dx = destination.x - anchor.x
        let dy = destination.y - anchor.y
        let distance = hypot(dx, dy)
        // Leave half a point for hit testing at rounded coordinates. Without
        // button geometry, split only large jumps or exits from the window.
        let limit = buttonGapRadius.map { $0 - 0.5 } ?? 20
        guard distance > 0, distance >= limit || !previewFrame.contains(destination) else { return nil }
        let stepLength = min(2, buttonGapRadius.map { $0 / 2 } ?? 2)
        let scale = min(1, stepLength / distance)
        let step = CGPoint(x: anchor.x + dx * scale, y: anchor.y + dy * scale)
        return previewFrame.contains(step) && displayBounds.contains(step) ? step : anchor
    }

    func translate(_ point: CGPoint) -> CGPoint {
        if pointerSpace == .awaitingWarp, mapping.isInWarpedCoordinateSpace(point) {
            pointerSpace = .warped
        }
        if pointerSpace == .warped {
            guard isMove else { return mapping.constrainWarpedPointer(point, to: displayBounds) }
            return continueMove(at: point)
        }
        guard isMove else { return mapping.translate(point, constrainedTo: displayBounds) }
        // Input queued before the warp is still relative to the press. Keep
        // the latest displacement, not a sum of absolute samples. After the
        // warp, the hardware reports movement relative to the title bar.
        let translated = mapping.translate(point, constrainedToAny: screenBounds)
        moveOffset = CGVector(dx: translated.x - mapping.anchor.x, dy: translated.y - mapping.anchor.y)
        return translated
    }

    private func continueMove(at point: CGPoint) -> CGPoint {
        guard moveOffset != .zero else { return mapping.constrain(point, toAny: screenBounds) }

        // If the physical pointer reaches an outer edge first, let the title
        // bar reach it too. Shared display edges must not reset the offset.
        func isOnScreen(_ point: CGPoint) -> Bool {
            screenBounds.contains { $0.contains(point) }
        }
        if moveOffset.dx != 0, !isOnScreen(CGPoint(x: point.x + (moveOffset.dx > 0 ? -1 : 1), y: point.y)) {
            moveOffset.dx = 0
        }
        if moveOffset.dy != 0, !isOnScreen(CGPoint(x: point.x, y: point.y + (moveOffset.dy > 0 ? -1 : 1))) {
            moveOffset.dy = 0
        }

        let continued = CGPoint(x: point.x + moveOffset.dx, y: point.y + moveOffset.dy)
        let bounded = mapping.constrain(continued, toAny: screenBounds)
        // Drop clipped travel so reversing off the edge is immediate.
        if bounded != continued {
            moveOffset = CGVector(dx: bounded.x - point.x, dy: bounded.y - point.y)
        }
        return bounded
    }

    func warpPointerToAnchor() -> Bool {
        _ = setLocalEventsSuppressionInterval(0)
        guard CGWarpMouseCursorPosition(mapping.anchor) == .success else { return false }
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        didWarpToAnchor()
        return true
    }

    func didWarpToAnchor() {
        pointerSpace = .awaitingWarp
    }

    func beginPreviewMovement(at point: CGPoint) {
        synthesizedPointer = point
    }

    func observeWindowFrame(_ actual: CGRect) -> Bool {
        guard windowID != nil, !actual.isEmpty, !actual.isInfinite, !actual.isNull,
              actual != previewFrame else { return false }
        previewFrame = actual
        return true
    }

    func updatePreviewFrame(for point: CGPoint) -> CGRect {
        // Only estimate geometry when no Window Server window could be identified.
        guard windowID == nil else { return previewFrame }
        previewFrame = mapping.target.applying(
            dx: point.x - synthesizedPointer.x, dy: point.y - synthesizedPointer.y, to: previewFrame
        )
        synthesizedPointer = point
        return previewFrame
    }
}
