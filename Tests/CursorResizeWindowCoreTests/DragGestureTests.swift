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
        let result = try XCTUnwrap(move.deliverySignal())
        XCTAssertEqual(result.type, .null)
        XCTAssertEqual(result.getIntegerValueField(.eventSourceUserData), move.marker)
        return result
    }

    func testMovingPressSendsOneTitleBarDownBeforeBufferedTravelAndRelease() throws {
        let app = WindowResizeApp()
        let state = state()
        let down = try event(.leftMouseDown)
        down.setIntegerValueField(.mouseEventNumber, value: 43)
        app.gesture = .pressed(.native(state), down: down)
        let input = try event(.leftMouseDragged, dx: -90)
        input.setIntegerValueField(.mouseEventDeltaX, value: -90)
        var presses: [CGEvent] = []
        XCTAssertFalse(app.handle(.leftMouseDragged, event: input) { presses.append($0) })
        XCTAssertEqual(presses.count, 1)
        let sample = try XCTUnwrap(presses.first)
        XCTAssertEqual(sample.type, .leftMouseDown)
        XCTAssertEqual(sample.location, state.mapping.anchor)
        XCTAssertEqual(sample.getIntegerValueField(.mouseEventNumber), 43)
        XCTAssertEqual(sample.getIntegerValueField(.mouseEventDeltaX), 0)
        XCTAssertFalse(sample.flags.contains(.maskControl))
        guard case .waiting(let move) = app.gesture else { return XCTFail("Missing buffered drag") }
        XCTAssertEqual(move.drag.type, .leftMouseDragged)
        XCTAssertEqual(move.drag.location, CGPoint(x: 310, y: 103))
        XCTAssertFalse(move.drag.flags.contains(.maskControl))
        XCTAssertEqual(move.drag.getIntegerValueField(.mouseEventDeltaX), -90)
        let expired = InitialMove(state: state, drag: move.drag, deadline: .now())
        app.gesture = .waiting(expired)
        let up = try event(.leftMouseUp, dx: -90)
        var sent: [CGEvent] = []
        XCTAssertFalse(app.handle(.leftMouseUp, event: up) { sent.append($0) })
        XCTAssertEqual(sent.map(\.type), [.leftMouseDragged, .leftMouseUp])
        XCTAssertEqual(sent.map(\.location), [move.drag.location, move.drag.location])
        XCTAssertGreaterThan(try XCTUnwrap(sent.first).timestamp, sample.timestamp)
        XCTAssertGreaterThan(try XCTUnwrap(sent.last).timestamp, move.drag.timestamp)
        let late = try signal(expired)
        XCTAssertFalse(app.handle(late.type, event: late) { _ in XCTFail("Duplicate delivery") })
        guard case .idle = app.gesture else { return XCTFail("Stuck button") }
    }

    func testWakeUpDoesNotReuseMouseEventOrConsumeUnrelatedNullEvent() throws {
        let app = WindowResizeApp()
        let move = try fastMove(dx: -180, deadline: .distantFuture)
        app.gesture = .waiting(move)
        _ = try signal(move)
        XCTAssertEqual(move.drag.type, .leftMouseDragged)
        XCTAssertFalse(InitialMove.isDelivery(move.drag.getIntegerValueField(.eventSourceUserData)))
        let wake = try XCTUnwrap(CGEvent(source: nil))
        XCTAssertEqual(wake.type, .null)
        XCTAssertTrue(app.handle(wake.type, event: wake) { _ in XCTFail("Unexpected delivery") })
        guard case .waiting = app.gesture else { return XCTFail("Lost pending movement") }
    }

    private func fastMove(dx: CGFloat, deadline: DispatchTime) throws -> InitialMove {
        let anchor = CGPoint(x: 246, y: 116)
        let window = frame.offsetBy(dx: 100, dy: 0)
        let map = NativeDragMapping(pointer: start, frame: window, target: .move, moveAnchor: anchor)
        let state = NativeDragState(
            windowID: nil, mapping: map, displayBounds: screen, screenBounds: [screen], frame: window, buttonGapRadius: 4
        )
        let first = try event(.leftMouseDragged, dx: dx)
        first.flags = []
        first.location = state.translate(first.location)
        first.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
        state.didWarpToAnchor()
        return InitialMove(state: state, drag: first, deadline: deadline)
    }

    func testFastPressThenPauseStartsNearTitleBarAndDeliversFullTravelWithoutMoreInput() throws {
        for dx in [CGFloat(-44), -180, -6, 90] {
            let app = WindowResizeApp()
            let move = try fastMove(dx: dx, deadline: .distantFuture)
            let anchor = move.state.mapping.anchor
            app.gesture = .waiting(move)
            var sent: [CGEvent] = []
            let first = try signal(move)
            XCTAssertFalse(app.handle(first.type, event: first) { sent.append($0) })
            let step = try XCTUnwrap(sent.first)
            XCTAssertEqual(sent.count, 1)
            XCTAssertEqual(step.location.y, anchor.y)
            XCTAssertGreaterThan((step.location.x - anchor.x) * dx, 0)
            XCTAssertLessThanOrEqual(abs(step.location.x - anchor.x), 2)
            XCTAssertEqual(step.getIntegerValueField(.mouseEventDeltaX), Int64(step.location.x - anchor.x))
            guard case .waiting(let rest) = app.gesture else { return XCTFail("Lost remaining travel") }
            XCTAssertNotEqual(rest.marker, move.marker)
            XCTAssertFalse(app.handle(first.type, event: first) { _ in XCTFail("Stale signal") })
            let second = try signal(rest)
            XCTAssertFalse(app.handle(second.type, event: second) { sent.append($0) })
            XCTAssertEqual(sent.map(\.type), [.leftMouseDragged, .leftMouseDragged])
            XCTAssertEqual(sent.last?.location, CGPoint(x: anchor.x + dx, y: anchor.y))
            XCTAssertGreaterThan(try XCTUnwrap(sent.last).timestamp, step.timestamp)
            XCTAssertEqual(sent.reduce(0) { $0 + $1.getIntegerValueField(.mouseEventDeltaX) }, Int64(dx))
            let up = try event(.leftMouseUp)
            up.location = anchor
            XCTAssertTrue(app.handle(.leftMouseUp, event: up) { _ in XCTFail("Duplicate release") })
            XCTAssertEqual(up.location, sent.last?.location)
        }
    }

    func testFastInputBeatingTimerCanReverseAndReleaseDuringCatchUp() throws {
        let app = WindowResizeApp()
        let move = try fastMove(dx: -44, deadline: .now())
        app.gesture = .waiting(move)
        let fast = try event(.leftMouseDragged)
        fast.location = CGPoint(x: 110, y: 116)
        XCTAssertTrue(app.handle(.leftMouseDragged, event: fast) { _ in XCTFail("Duplicate drag") })
        XCTAssertEqual(fast.location, CGPoint(x: 244, y: 116))
        guard case .waiting(let rest) = app.gesture else { return XCTFail("Missing catch-up") }
        let stale = try signal(move)
        XCTAssertFalse(app.handle(stale.type, event: stale) { _ in XCTFail("Late timer") })
        let reverse = try event(.leftMouseDragged)
        reverse.location = CGPoint(x: 320, y: 122)
        var sent: [CGEvent] = []
        let pass = app.handle(.leftMouseDragged, event: reverse) { sent.append($0) }
        if pass { sent.append(reverse) }
        let up = try event(.leftMouseUp)
        up.location = CGPoint(x: 320, y: 122)
        if app.handle(.leftMouseUp, event: up, post: { sent.append($0) }) { sent.append(up) }
        let delivery = try signal(rest)
        XCTAssertFalse(app.handle(delivery.type, event: delivery) { sent.append($0) })
        XCTAssertEqual(sent.map(\.type), [.leftMouseDragged, .leftMouseUp])
        XCTAssertEqual(sent.map(\.location), Array(repeating: CGPoint(x: 276, y: 122), count: 2))
        XCTAssertEqual(sent.first?.getIntegerValueField(.mouseEventDeltaX), 32)
        XCTAssertEqual(sent.first?.getIntegerValueField(.mouseEventDeltaY), 6)
        XCTAssertFalse(sent.contains { $0.flags.contains(.maskControl) })
        guard case .idle = app.gesture else { return XCTFail("Missing release cleanup") }
    }

    func testQuickRegrabFlushesCatchUpOnceAndIgnoresBothOldTimers() throws {
        let app = WindowResizeApp()
        let move = try fastMove(dx: -180, deadline: .distantFuture)
        app.gesture = .waiting(move)
        var sent: [CGEvent] = []
        let first = try signal(move)
        XCTAssertFalse(app.handle(first.type, event: first) { sent.append($0) })
        guard case .waiting(let rest) = app.gesture else { return XCTFail("Missing catch-up") }
        let up = try event(.leftMouseUp)
        up.location = move.state.mapping.anchor
        XCTAssertFalse(app.handle(.leftMouseUp, event: up) { sent.append($0) })
        let click = try event(.leftMouseDown)
        click.flags = []
        XCTAssertTrue(app.handle(.leftMouseDown, event: click) { sent.append($0) })
        XCTAssertEqual(sent.map(\.type), [.leftMouseDragged, .leftMouseDragged, .leftMouseUp])
        XCTAssertEqual(sent.map { $0.location.x }, [244, 66, 66])
        let next = try fastMove(dx: 8, deadline: .distantFuture)
        app.gesture = .waiting(next)
        for stale in [first, try signal(rest)] {
            XCTAssertFalse(app.handle(stale.type, event: stale) { _ in XCTFail("Stale timer") })
        }
        guard case .waiting(let current) = app.gesture else { return XCTFail("Lost new press") }
        XCTAssertTrue(current === next)
    }

    func testSmallDragInsideButtonGapNeedsNoSecondSignal() throws {
        let app = WindowResizeApp()
        let move = try fastMove(dx: -3, deadline: .distantFuture)
        app.gesture = .waiting(move)
        let first = try signal(move)
        var sent: [CGPoint] = []
        XCTAssertFalse(app.handle(first.type, event: first) { sent.append($0.location) })
        XCTAssertEqual(sent, [CGPoint(x: 243, y: 116)])
        guard case .dragging = app.gesture else { return XCTFail("Extra delay") }
    }

    func testFirstStepLeavesRoomForRoundingAtTheButtonBoundary() throws {
        let move = try fastMove(dx: 0, deadline: .distantFuture)
        let anchor = move.state.mapping.anchor
        let almostOnButton = CGPoint(x: anchor.x + 3.9, y: anchor.y)
        XCTAssertEqual(move.state.titleBarStep(toward: almostOnButton), CGPoint(x: 248, y: 116))
        let fallback = state()
        XCTAssertNil(fallback.titleBarStep(toward: CGPoint(x: 417, y: 103)))
        XCTAssertEqual(fallback.titleBarStep(toward: CGPoint(x: 400, y: 98)), CGPoint(x: 400, y: 101))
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
        XCTAssertFalse(app.handle(late.type, event: late) { sent.append($0) })
        XCTAssertTrue(sent.isEmpty)
        let delivery = try signal(move)
        for _ in 0..<2 {
            XCTAssertFalse(app.handle(delivery.type, event: delivery) { sent.append($0) })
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
            next.drag.location = next.state.mapping.anchor
            app.gesture = .waiting(next)
            let stale = try signal(old)
            XCTAssertFalse(app.handle(stale.type, event: stale) { _ in XCTFail("Stale event") })
            let fresh = try signal(next)
            var sent: [CGEventType] = []
            XCTAssertFalse(app.handle(fresh.type, event: fresh) { sent.append($0.type) })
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
        XCTAssertFalse(app.handle(stale.type, event: stale) { _ in XCTFail("Late signal") })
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
        XCTAssertFalse(app.handle(delivery.type, event: delivery) { sent.append($0.location) })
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
        XCTAssertFalse(app.handle(late.type, event: late) { _ in XCTFail("Late signal") })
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
        XCTAssertFalse(app.handle(delivery.type, event: delivery) { sent.append($0.location) })
        XCTAssertEqual(sent, [CGPoint(x: 416, y: 103)])
        let up = try event(.leftMouseUp)
        up.location = drag.mapping.anchor
        XCTAssertTrue(app.handle(.leftMouseUp, event: up) { _ in XCTFail("Duplicate release") })
        XCTAssertEqual(up.location, CGPoint(x: 416, y: 103))
    }
}
