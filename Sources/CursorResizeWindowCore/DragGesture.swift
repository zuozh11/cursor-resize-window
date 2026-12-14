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
    private(set) var drag: CGEvent
    private(set) var release: CGEvent?

    init(state: NativeDragState, drag: CGEvent) {
        Self.sequence &+= 1
        marker = Self.prefix | Int64(Self.sequence)
        self.state = state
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
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in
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
    private(set) var awaitingWindowMovement: Bool
    let mapping: NativeDragMapping
    private let displayBounds: CGRect
    private let screenBounds: [CGRect]
    private var synthesizedPointer: CGPoint
    private var previewFrame: CGRect
    private enum PointerSpace { case original, awaitingWarp, warped }
    private var pointerSpace = PointerSpace.original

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
        awaitingWindowMovement = mapping.target == .move && windowID != nil
        self.mapping = mapping
        self.displayBounds = displayBounds
        self.screenBounds = screenBounds
        synthesizedPointer = mapping.anchor
        previewFrame = frame
    }

    func translate(_ point: CGPoint) -> CGPoint {
        if pointerSpace == .awaitingWarp, mapping.isInWarpedCoordinateSpace(point) {
            pointerSpace = .warped
        }
        if pointerSpace == .warped {
            return isMove ? mapping.constrain(point, toAny: screenBounds)
                          : mapping.constrainWarpedPointer(point, to: displayBounds)
        }
        return isMove ? mapping.translate(point, constrainedToAny: screenBounds)
                      : mapping.translate(point, constrainedTo: displayBounds)
    }

    func warpPointerToAnchor() -> Bool {
        _ = setLocalEventsSuppressionInterval(0)
        guard CGWarpMouseCursorPosition(mapping.anchor) == .success else { return false }
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        pointerSpace = .awaitingWarp
        return true
    }

    func beginPreviewMovement(at point: CGPoint) {
        synthesizedPointer = point
    }

    func observeInitialWindowFrame(_ actualFrame: CGRect) {
        guard awaitingWindowMovement, actualFrame != previewFrame else { return }
        previewFrame = actualFrame
        awaitingWindowMovement = false
    }

    func updatePreviewFrame(for nextSynthesizedPointer: CGPoint) -> CGRect {
        if awaitingWindowMovement {
            synthesizedPointer = nextSynthesizedPointer
            return previewFrame
        }
        let dx = nextSynthesizedPointer.x - synthesizedPointer.x
        let dy = nextSynthesizedPointer.y - synthesizedPointer.y

        previewFrame = mapping.target.applying(dx: dx, dy: dy, to: previewFrame)
        synthesizedPointer = nextSynthesizedPointer
        return previewFrame
    }
}
