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

    /// The delayed HID event is only a delivery signal. Real input may have
    /// updated the buffered drag or ended this gesture while it was in flight.
    mutating func takeInitialMove(marker: Int64) -> InitialMove? {
        guard case .waiting(let move) = self, move.marker == marker else { return nil }
        self = .dragging(.native(move.state))
        return move
    }
}

@MainActor
final class InitialMove {
    private static var sequence: UInt32 = 0
    private static let prefix: Int64 = 0x4352_5749_0000_0000

    let marker: Int64
    let state: NativeDragState
    let deadline: DispatchTime
    private(set) var drag: CGEvent
    private(set) var release: CGEvent?

    init(state: NativeDragState, drag: CGEvent, deadline: DispatchTime = .now() + .milliseconds(10)) {
        Self.sequence &+= 1
        marker = Self.prefix | Int64(Self.sequence)
        self.state = state
        self.deadline = deadline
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

    func schedule() {
        DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
            guard let self else { return }
            let signal = drag.copy() ?? drag
            signal.setIntegerValueField(.eventSourceUserData, value: marker)
            signal.post(tap: .cghidEventTap)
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
        frame: CGRect
    ) {
        self.windowID = windowID
        self.mapping = mapping
        self.displayBounds = displayBounds
        self.screenBounds = screenBounds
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
