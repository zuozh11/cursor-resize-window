import ApplicationServices
import XCTest
@testable import CursorResizeWindowCore

@MainActor
final class DragGestureTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private let frame = CGRect(x: 100, y: 100, width: 600, height: 400)
    private let start = CGPoint(x: 400, y: 300)

    private func event(_ type: CGEventType, dx: CGFloat = 0) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(
            mouseEventSource: nil, mouseType: type,
            mouseCursorPosition: CGPoint(x: start.x + dx, y: start.y), mouseButton: .left
        ))
        event.flags = .maskControl
        return event
    }

    private func state() -> NativeDragState {
        NativeDragState(
            windowID: nil, mapping: NativeDragMapping(pointer: start, frame: frame, target: .move),
            displayBounds: screen, screenBounds: [screen], frame: frame
        )
    }

    private func signal(_ move: InitialMove) throws -> CGEvent {
        let result = try event(.leftMouseDragged)
        result.setIntegerValueField(.eventSourceUserData, value: move.marker)
        return result
    }

    func testControlClickReplaysDownAtOriginalLocationAndPassesUp() throws {
        let app = WindowResizeApp()
        let down = try event(.leftMouseDown)
        app.gesture = .pressed(.native(state()), down: down)
        var sent: [CGEvent] = []
        let up = try event(.leftMouseUp)
        XCTAssertTrue(app.handle(.leftMouseUp, event: up) { sent.append($0) })
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.location, start)
        XCTAssertEqual(sent.first?.type, .leftMouseDown)
        XCTAssertTrue(sent.first?.flags.contains(.maskControl) == true)
        XCTAssertEqual(up.location, start)
        guard case .idle = app.gesture else { return XCTFail("Missing click cleanup") }
    }

    func testBufferedMoveDeliversLatestDragThenQuickReleaseExactlyOnce() throws {
        let app = WindowResizeApp()
        let first = try event(.leftMouseDragged)
        first.flags = []
        first.location = CGPoint(x: 403, y: 103)
        let move = InitialMove(state: state(), drag: first, deadline: .distantFuture)
        app.gesture = .waiting(move)
        var sent: [CGEvent] = []
        for dx in [CGFloat(8), 14] {
            let sample = try event(.leftMouseDragged, dx: dx)
            XCTAssertFalse(app.handle(.leftMouseDragged, event: sample) { sent.append($0) })
        }
        let up = try event(.leftMouseUp, dx: 16)
        XCTAssertFalse(app.handle(.leftMouseUp, event: up) { sent.append($0) })
        let late = try event(.leftMouseDragged, dx: 99)
        XCTAssertFalse(app.handle(.leftMouseDragged, event: late) { sent.append($0) })
        XCTAssertTrue(sent.isEmpty)
        let delivery = try signal(move)
        for _ in 0..<2 {
            XCTAssertFalse(app.handle(.leftMouseDragged, event: delivery) { sent.append($0) })
        }
        XCTAssertEqual(sent.map(\.type), [.leftMouseDragged, .leftMouseUp])
        XCTAssertEqual(sent.map(\.location), [CGPoint(x: 414, y: 103), CGPoint(x: 416, y: 103)])
        XCTAssertFalse(sent.contains { $0.flags.contains(.maskControl) })
        guard case .idle = app.gesture else { return XCTFail("Missing release cleanup") }
    }

    func testNextClickFlushesQuickReleaseBeforePassingThrough() throws {
        let app = WindowResizeApp()
        let move = InitialMove(state: state(), drag: try event(.leftMouseDragged))
        move.coalesce(try event(.leftMouseUp))
        app.gesture = .waiting(move)
        let click = try event(.leftMouseDown)
        click.flags = []
        var sent: [CGEventType] = []
        XCTAssertTrue(app.handle(.leftMouseDown, event: click) { sent.append($0.type) })
        XCTAssertEqual(sent, [.leftMouseDragged, .leftMouseUp])
        guard case .idle = app.gesture else { return XCTFail("Previous drag still active") }
    }

    func testDisabledTapAndOldDeliveryCannotAdvanceNewMove() throws {
        for disabled in [CGEventType.tapDisabledByTimeout, .tapDisabledByUserInput] {
            let app = WindowResizeApp()
            let old = InitialMove(state: state(), drag: try event(.leftMouseDragged))
            app.gesture = .waiting(old)
            XCTAssertTrue(app.handle(disabled, event: old.drag) { _ in XCTFail("Unexpected post") })
            guard case .idle = app.gesture else { return XCTFail("Did not cancel") }
            let next = InitialMove(state: state(), drag: try event(.leftMouseDragged))
            app.gesture = .waiting(next)
            let stale = try signal(old)
            XCTAssertFalse(app.handle(.leftMouseDragged, event: stale) { _ in XCTFail("Stale event") })
            let fresh = try signal(next)
            var sent: [CGEventType] = []
            XCTAssertFalse(app.handle(.leftMouseDragged, event: fresh) { sent.append($0.type) })
            XCTAssertEqual(sent, [.leftMouseDragged])
            let up = try event(.leftMouseUp)
            XCTAssertTrue(app.handle(.leftMouseUp, event: up) { _ in XCTFail("Unexpected post") })
            XCTAssertEqual(up.location, next.state.mapping.anchor)
            guard case .idle = app.gesture else { return XCTFail("Did not finish") }
        }
    }

    func testNativeEdgeDragPostsDownBeforeDragAndLocksAxisWithoutDelay() throws {
        let app = WindowResizeApp()
        let p = CGPoint(x: 600, y: 300)
        let map = NativeDragMapping(pointer: p, frame: frame, target: .right)
        let route = NativeDragState(
            windowID: nil, mapping: map, displayBounds: screen, screenBounds: [], frame: frame
        )
        let down = try event(.leftMouseDown, dx: 200)
        app.gesture = .pressed(.native(route), down: down)
        let sample = try event(.leftMouseDragged, dx: 220)
        sample.location.y += 14
        var sent: [CGEvent] = []
        XCTAssertTrue(app.handle(.leftMouseDragged, event: sample) { sent.append($0) })
        XCTAssertEqual(sent.map(\.location), [map.anchor])
        XCTAssertEqual(sample.location, CGPoint(x: 718, y: 300))
        XCTAssertFalse(sample.flags.contains(.maskControl))
        let up = try event(.leftMouseUp, dx: 231)
        XCTAssertTrue(app.handle(.leftMouseUp, event: up) { _ in XCTFail("Unexpected post") })
        XCTAssertEqual(up.location, CGPoint(x: 729, y: 300))
        guard case .idle = app.gesture else { return XCTFail("Missing edge cleanup") }
    }

    func testAccessibilityResizeUsesIncrementalDeltasAndIgnoresLockedAxis() {
        let drag = AccessibilityDrag(
            window: AXUIElementCreateSystemWide(), point: start, frame: frame, target: .left
        )
        XCTAssertNil(drag.update(to: CGPoint(x: 400, y: 490)))
        XCTAssertEqual(drag.update(to: CGPoint(x: 430, y: 501)), CGRect(x: 130, y: 100, width: 570, height: 400))
        XCTAssertEqual(drag.update(to: CGPoint(x: 420, y: 400)), CGRect(x: 120, y: 100, width: 580, height: 400))
    }

    func testRepeatedNativeDragDoesNotBecomeTitleBarDoubleClick() throws {
        let app = WindowResizeApp()
        app.gesture = .dragging(.native(state()))
        for type in [CGEventType.leftMouseDragged, .leftMouseUp] {
            let second = try event(type)
            second.setIntegerValueField(.mouseEventClickState, value: 2)
            XCTAssertTrue(app.handle(type, event: second) { _ in XCTFail("Unexpected post") })
            XCTAssertEqual(second.getIntegerValueField(.mouseEventClickState), 1)
        }
    }

    func testOrdinaryControlDoubleClickStaysDoubleClick() throws {
        let app = WindowResizeApp()
        let down = try event(.leftMouseDown)
        let up = try event(.leftMouseUp)
        for sample in [down, up] { sample.setIntegerValueField(.mouseEventClickState, value: 2) }
        app.gesture = .pressed(.native(state()), down: down)
        var counts: [Int64] = []
        XCTAssertTrue(app.handle(.leftMouseUp, event: up) { counts.append($0.getIntegerValueField(.mouseEventClickState)) })
        XCTAssertEqual(counts, [2])
        XCTAssertEqual(up.getIntegerValueField(.mouseEventClickState), 2)
    }

    func testRegrabRebasesTheButtonGapWithoutMovingTheVisiblePointer() {
        let mapping = NativeDragMapping(pointer: start, frame: frame, target: .move, moveAnchor: CGPoint(x: 146, y: 116))
        let drag = NativeDragState(windowID: 1, mapping: mapping, displayBounds: screen, screenBounds: [screen], frame: frame)
        XCTAssertTrue(drag.rebaseMove(to: frame.offsetBy(dx: 36, dy: 12)))
        XCTAssertEqual(drag.mapping.anchor, CGPoint(x: 182, y: 128))
        XCTAssertEqual(drag.mapping.visiblePointer(for: drag.mapping.anchor), start)
        XCTAssertFalse(drag.rebaseMove(to: frame.offsetBy(dx: -200, dy: 0)))
        XCTAssertEqual(drag.mapping.anchor, CGPoint(x: 182, y: 128))
    }

    func testRealInputAfterDeadlineWinsOverLateDeliverySignal() throws {
        let app = WindowResizeApp()
        let move = InitialMove(state: state(), drag: try event(.leftMouseDragged), deadline: .now())
        app.gesture = .waiting(move)
        let next = try event(.leftMouseDragged, dx: 8)
        XCTAssertTrue(app.handle(.leftMouseDragged, event: next) { _ in XCTFail("Duplicate drag") })
        XCTAssertEqual(next.location, CGPoint(x: 408, y: 103))
        let stale = try signal(move)
        XCTAssertFalse(app.handle(.leftMouseDragged, event: stale) { _ in XCTFail("Late signal") })
        let up = try event(.leftMouseUp, dx: 10)
        XCTAssertTrue(app.handle(.leftMouseUp, event: up) { _ in XCTFail("Duplicate release") })
        XCTAssertEqual(up.location, CGPoint(x: 410, y: 103))
        guard case .idle = app.gesture else { return XCTFail("Did not finish") }
    }

    func testPressInMotionCarriesQueuedTravelAcrossWarpAndStationaryRelease() throws {
        let app = WindowResizeApp()
        let drag = state()
        let first = try event(.leftMouseDragged, dx: 4)
        first.location = drag.translate(first.location)
        drag.didWarpToAnchor()
        let move = InitialMove(state: drag, drag: first, deadline: .distantFuture)
        app.gesture = .waiting(move)
        let queued = try event(.leftMouseDragged, dx: 16)
        XCTAssertFalse(app.handle(.leftMouseDragged, event: queued) { _ in XCTFail("Early event") })
        let warped = try event(.leftMouseDragged)
        warped.location = CGPoint(x: 401, y: 103)
        XCTAssertFalse(app.handle(.leftMouseDragged, event: warped) { _ in XCTFail("Early event") })
        let delivery = try signal(move)
        var sent: [CGPoint] = []
        XCTAssertFalse(app.handle(.leftMouseDragged, event: delivery) { sent.append($0.location) })
        XCTAssertEqual(sent, [CGPoint(x: 417, y: 103)])
        let up = try event(.leftMouseUp)
        up.location = CGPoint(x: 401, y: 103)
        XCTAssertTrue(app.handle(.leftMouseUp, event: up) { _ in XCTFail("Unexpected post") })
        XCTAssertEqual(up.location, CGPoint(x: 417, y: 103))
        XCTAssertEqual(drag.mapping.visiblePointer(for: up.location), CGPoint(x: 417, y: 300))
    }

    func testPressInMotionKeepsVerticalTravelAndCanReverseAfterPause() {
        let drag = state()
        XCTAssertEqual(drag.translate(CGPoint(x: 409, y: 292)), CGPoint(x: 409, y: 95))
        drag.didWarpToAnchor()
        XCTAssertEqual(drag.translate(CGPoint(x: 400, y: 103)), CGPoint(x: 409, y: 95))
        XCTAssertEqual(drag.translate(CGPoint(x: 397, y: 105)), CGPoint(x: 406, y: 97))
        XCTAssertEqual(drag.translate(CGPoint(x: 391, y: 111)), drag.mapping.anchor)
    }

    func testCarriedTravelDoesNotBlockThePhysicalTopEdgeOrStickOnReversal() {
        let drag = state()
        _ = drag.translate(CGPoint(x: 420, y: 308))
        drag.didWarpToAnchor()
        XCTAssertEqual(drag.translate(CGPoint(x: 401, y: 103)), CGPoint(x: 421, y: 111))
        XCTAssertEqual(drag.translate(CGPoint(x: 401, y: 0)), CGPoint(x: 421, y: 0))
        XCTAssertEqual(drag.translate(CGPoint(x: 401, y: 2)), CGPoint(x: 421, y: 2))
    }

    func testCarriedTravelStopsAtTheScreenBoundaryWithoutADeadZone() {
        let drag = state()
        _ = drag.translate(CGPoint(x: 400, y: 270))
        drag.didWarpToAnchor()
        XCTAssertEqual(drag.translate(CGPoint(x: 400, y: 10)), CGPoint(x: 400, y: 0))
        XCTAssertEqual(drag.translate(CGPoint(x: 400, y: 15)), CGPoint(x: 400, y: 5))
    }

    func testResizeStillUsesAbsoluteEdgeCoordinatesAfterWarp() {
        let map = NativeDragMapping(pointer: CGPoint(x: 610, y: 300), frame: frame, target: .right)
        let drag = NativeDragState(windowID: nil, mapping: map, displayBounds: screen, screenBounds: [], frame: frame)
        _ = drag.translate(CGPoint(x: 630, y: 305))
        drag.didWarpToAnchor()
        XCTAssertEqual(drag.translate(CGPoint(x: 711, y: 302)), CGPoint(x: 711, y: 300))
    }

    func testCarriedTravelSurvivesSharedDisplaySeam() {
        let mapping = NativeDragMapping(
            pointer: start, frame: frame, target: .move, moveAnchor: CGPoint(x: 146, y: 116)
        )
        let left = screen.offsetBy(dx: -screen.width, dy: 0)
        let drag = NativeDragState(
            windowID: 1, mapping: mapping, displayBounds: screen, screenBounds: [screen, left], frame: frame
        )
        _ = drag.translate(CGPoint(x: start.x + 12, y: start.y))
        drag.didWarpToAnchor()
        XCTAssertEqual(drag.translate(CGPoint(x: 0, y: 116)), CGPoint(x: 12, y: 116))
        XCTAssertEqual(drag.translate(CGPoint(x: -18, y: 116)), CGPoint(x: -6, y: 116))
    }

    func testMovingPressPreservesTravelWhenInputBeatsScheduledSignal() throws {
        let app = WindowResizeApp()
        let drag = state()
        let first = try event(.leftMouseDragged, dx: 16)
        first.location = drag.translate(first.location)
        drag.didWarpToAnchor()
        let move = InitialMove(state: drag, drag: first, deadline: .now())
        app.gesture = .waiting(move)
        let current = try event(.leftMouseDragged)
        current.location = CGPoint(x: 401, y: 103)
        XCTAssertTrue(app.handle(.leftMouseDragged, event: current) { _ in XCTFail("Duplicate drag") })
        XCTAssertEqual(current.location, CGPoint(x: 417, y: 103))
        let late = try signal(move)
        XCTAssertFalse(app.handle(.leftMouseDragged, event: late) { _ in XCTFail("Late signal") })
    }

    func testMovingPressWithNoFurtherInputStillDeliversBufferedTravel() throws {
        let app = WindowResizeApp()
        let drag = state()
        let first = try event(.leftMouseDragged, dx: 16)
        first.location = drag.translate(first.location)
        drag.didWarpToAnchor()
        let move = InitialMove(state: drag, drag: first, deadline: .distantFuture)
        app.gesture = .waiting(move)
        let delivery = try signal(move)
        var sent: [CGPoint] = []
        XCTAssertFalse(app.handle(.leftMouseDragged, event: delivery) { sent.append($0.location) })
        XCTAssertEqual(sent, [CGPoint(x: 416, y: 103)])
        let up = try event(.leftMouseUp)
        up.location = drag.mapping.anchor
        XCTAssertTrue(app.handle(.leftMouseUp, event: up) { _ in XCTFail("Duplicate release") })
        XCTAssertEqual(up.location, CGPoint(x: 416, y: 103))
    }
}
