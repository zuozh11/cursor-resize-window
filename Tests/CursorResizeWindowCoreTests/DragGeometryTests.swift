import CoreGraphics
import XCTest
@testable import CursorResizeWindowCore

final class DragGeometryTests: XCTestCase {
    private let screen = CGRect(x: -1440, y: -280, width: 1440, height: 900)

    func testWarpedAndOriginalCoordinatesAgreeForAllResizeRegions() {
        let deltas: [CGFloat] = [-2000, -9, -1, 0, 1, 9, 2000]
        let positions: [CGFloat] = [0.2, 0.5, 0.8]
        for gap in 0...16 {
            let frame = screen.insetBy(dx: CGFloat(gap), dy: CGFloat(gap))
            for u in positions {
                for v in positions {
                    let p = CGPoint(x: frame.minX + u * frame.width, y: frame.minY + v * frame.height)
                    let target = ResizeTarget.from(point: p, frame: frame)
                    guard target != .move else { continue }
                    let map = NativeDragMapping(pointer: p, frame: frame, target: target)
                    for dx in deltas {
                        for dy in deltas {
                            let raw = CGPoint(x: p.x + dx, y: p.y + dy)
                            let warped = CGPoint(x: map.anchor.x + dx, y: map.anchor.y + dy)
                            let a = map.translate(raw, constrainedTo: screen)
                            let b = map.constrainWarpedPointer(warped, to: screen)
                            XCTAssertEqual(a.x, b.x, accuracy: 1e-9)
                            XCTAssertEqual(a.y, b.y, accuracy: 1e-9)
                        }
                    }
                }
            }
        }
    }

    func testMoveProjectsIntoNearestScreenAcrossGap() {
        let second = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let mapping = NativeDragMapping(pointer: CGPoint(x: -720, y: 170), frame: screen, target: .move)
        let screens = [screen, second]
        XCTAssertEqual(mapping.constrain(CGPoint(x: 4, y: -40), toAny: screens), CGPoint(x: 0, y: -40))
        XCTAssertEqual(mapping.constrain(CGPoint(x: 40, y: -4), toAny: screens), CGPoint(x: 40, y: 0))
    }
}
