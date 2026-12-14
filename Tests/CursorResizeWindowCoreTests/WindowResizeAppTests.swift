import ApplicationServices
import CoreGraphics
import XCTest
@testable import CursorResizeWindowCore

final class WindowResizeAppTests: XCTestCase {
    func testPreparesNativeMouseDownWithoutDraggedEventDelta() throws {
        let source = try XCTUnwrap(CGEventSource(stateID: .hidSystemState))
        let event = try XCTUnwrap(
            CGEvent(
                mouseEventSource: source,
                mouseType: .leftMouseDragged,
                mouseCursorPosition: CGPoint(x: 500, y: 600),
                mouseButton: .left
            )
        )
        event.setIntegerValueField(.mouseEventDeltaX, value: -8)
        event.setIntegerValueField(.mouseEventDeltaY, value: 12)

        prepareNativeMouseDown(event, at: CGPoint(x: 300, y: 106))

        XCTAssertEqual(event.type, .leftMouseDown)
        XCTAssertEqual(event.location, CGPoint(x: 300, y: 106))
        XCTAssertEqual(event.getIntegerValueField(.mouseEventDeltaX), 0)
        XCTAssertEqual(event.getIntegerValueField(.mouseEventDeltaY), 0)
        XCTAssertEqual(event.getIntegerValueField(.mouseEventButtonNumber), 0)
        XCTAssertEqual(event.getIntegerValueField(.mouseEventClickState), 1)
        XCTAssertEqual(event.getDoubleValueField(.mouseEventPressure), 1)
    }

    func testMovePreviewTracksSnapAndRestoreEvenWithoutAnotherPointerEvent() {
        let half = CGRect(x: 0, y: 30, width: 1280, height: 1410)
        let mapping = NativeDragMapping(pointer: CGPoint(x: 640, y: 725), frame: half, target: .move)
        let state = NativeDragState(
            windowID: 179, mapping: mapping, displayBounds: half, screenBounds: [half], frame: half
        )
        state.beginPreviewMovement(at: CGPoint(x: 410, y: 110))
        XCTAssertEqual(state.updatePreviewFrame(for: CGPoint(x: 430, y: 120)), half)
        XCTAssertFalse(state.observeWindowFrame(half))
        let first = half.offsetBy(dx: 20, dy: 0)
        XCTAssertTrue(state.observeWindowFrame(first))
        XCTAssertEqual(state.updatePreviewFrame(for: CGPoint(x: 900, y: 0)), first)
        let restored = CGRect(x: 63, y: 63, width: 2397, height: 1369)
        XCTAssertTrue(state.observeWindowFrame(restored))
        XCTAssertEqual(state.previewFrame, restored)
        XCTAssertFalse(state.observeWindowFrame(.zero))
        XCTAssertEqual(state.previewFrame, restored)
        XCTAssertTrue(state.observeWindowFrame(half))
        XCTAssertEqual(state.previewFrame, half)
    }

    func testUnmatchedWindowKeepsIncrementalPreviewFromDeliveredStart() {
        let frame = CGRect(x: 100, y: 100, width: 600, height: 400)
        let mapping = NativeDragMapping(pointer: CGPoint(x: 400, y: 300), frame: frame, target: .move)
        let state = NativeDragState(
            windowID: nil, mapping: mapping, displayBounds: frame, screenBounds: [frame], frame: frame
        )
        let delivered = CGPoint(x: 440, y: 110)
        state.beginPreviewMovement(at: delivered)
        XCTAssertEqual(state.updatePreviewFrame(for: delivered), frame)
        XCTAssertEqual(state.updatePreviewFrame(for: CGPoint(x: 455, y: 119)), frame.offsetBy(dx: 15, dy: 9))
        XCTAssertFalse(state.observeWindowFrame(frame))
    }

    func testResizePreviewWaitsForRealChangesWhenTheAppConsumesTheFirstDrag() {
        let frame = CGRect(x: 100, y: 100, width: 340, height: 262)
        let mapping = NativeDragMapping(pointer: CGPoint(x: 400, y: 200), frame: frame, target: .right)
        let state = NativeDragState(
            windowID: 9, mapping: mapping, displayBounds: frame, screenBounds: [], frame: frame
        )
        XCTAssertEqual(state.updatePreviewFrame(for: CGPoint(x: 449, y: 200)), frame)
        let observed = CGRect(x: 100, y: 100, width: 348, height: 262)
        XCTAssertTrue(state.observeWindowFrame(observed))
        XCTAssertEqual(state.updatePreviewFrame(for: CGPoint(x: 470, y: 200)), observed)
        let final = CGRect(x: 100, y: 100, width: 361, height: 262)
        XCTAssertTrue(state.observeWindowFrame(final))
        XCTAssertEqual(state.previewFrame, final)
    }

    func testWindowMinimumSizeWinsOverContinuedResizeInput() {
        let frame = CGRect(x: 100, y: 100, width: 340, height: 262)
        let mapping = NativeDragMapping(pointer: CGPoint(x: 380, y: 220), frame: frame, target: .right)
        let state = NativeDragState(
            windowID: 9, mapping: mapping, displayBounds: frame, screenBounds: [], frame: frame
        )
        XCTAssertTrue(state.observeWindowFrame(CGRect(x: 100, y: 100, width: 328, height: 262)))
        let minimum = CGRect(x: 100, y: 100, width: 300, height: 262)
        XCTAssertTrue(state.observeWindowFrame(minimum))
        XCTAssertEqual(state.updatePreviewFrame(for: CGPoint(x: 288, y: 220)), minimum)
    }
}
