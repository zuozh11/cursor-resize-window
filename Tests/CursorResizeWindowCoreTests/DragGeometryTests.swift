import XCTest
@testable import CursorResizeWindowCore

final class DragGeometryTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 30, width: 1000, height: 800)

    func testGridAndHitTestingAgreeOnAllNineHandles() {
        let start = screen.insetBy(dx: 50, dy: 50)
        for x in [100, 500, 900] {
            for y in [100, 400, 700] {
                let point = CGPoint(x: x, y: y)
                let target = ResizeTarget.from(point: point, frame: start)
                XCTAssertTrue(target.region(in: start).contains(point))
                var drag = DragGeometry(target: target, frame: start, press: point, displays: [screen])
                let frame = drag.destination(at: CGPoint(x: x + 12, y: y + 15), actual: start)
                XCTAssertEqual(frame.width, start.width + (x == 500 ? 0 : x < 500 ? -12 : 12))
                XCTAssertEqual(frame.height, start.height + (y == 400 ? 0 : y < 400 ? -15 : 15))
            }
        }
    }

    func testCrossesMenuBarWithOneSampleOrMany() {
        let above = screen.offsetBy(dx: -100, dy: -830)
        let start = CGRect(x: 200, y: 100, width: 480, height: 320)
        var drag = DragGeometry(target: .move, frame: start, press: .zero, displays: [screen, above])
        let point = CGPoint(x: -250, y: -360)
        let expected = start.offsetBy(dx: point.x, dy: point.y)
        var single = drag
        XCTAssertEqual(single.destination(at: point, actual: start), expected)
        var actual = start
        for y in 1...360 {
            actual = drag.destination(at: CGPoint(x: -250, y: -y), actual: actual)
        }
        XCTAssertEqual(actual, expected)
    }

    func testReversesImmediatelyAtMinimumAndKeepsOppositeCornerFixed() {
        let target = ResizeTarget.from(point: screen.origin, frame: screen)
        var drag = DragGeometry(target: target, frame: screen, press: screen.origin, displays: [screen])
        _ = drag.destination(at: CGPoint(x: 950, y: 800), actual: screen)
        let limited = CGRect(x: 600, y: 530, width: 400, height: 300)
        let result = drag.destination(at: CGPoint(x: 949, y: 799), actual: limited)
        XCTAssertEqual(result, CGRect(x: 599, y: 529, width: 401, height: 301))
    }
}
