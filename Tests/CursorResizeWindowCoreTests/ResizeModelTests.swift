import CoreGraphics
import XCTest
@testable import CursorResizeWindowCore

final class ResizeModelTests: XCTestCase {
    private let frame = CGRect(x: 100, y: 200, width: 300, height: 300)

    func testMapsOuterRegionsToCornerTargets() {
        XCTAssertEqual(target(x: 0.1, y: 0.1), .leftTop)
        XCTAssertEqual(target(x: 0.9, y: 0.1), .rightTop)
        XCTAssertEqual(target(x: 0.1, y: 0.9), .leftBottom)
        XCTAssertEqual(target(x: 0.9, y: 0.9), .rightBottom)
    }

    func testMapsCrossArmsToEdgeTargets() {
        XCTAssertEqual(target(x: 0.1, y: 0.5), .left)
        XCTAssertEqual(target(x: 0.9, y: 0.5), .right)
        XCTAssertEqual(target(x: 0.5, y: 0.1), .top)
        XCTAssertEqual(target(x: 0.5, y: 0.9), .bottom)
    }

    func testMapsCenterIntersectionToMove() {
        XCTAssertEqual(target(x: 0.4, y: 0.5), .move)
        XCTAssertEqual(target(x: 0.5, y: 0.4), .move)
        XCTAssertEqual(target(x: 0.4, y: 0.4), .move)
        XCTAssertEqual(target(x: 0.5, y: 0.5), .move)
    }

    func testIncludesQuarterBandBoundariesInCross() {
        XCTAssertEqual(target(x: 3.0 / 8.0, y: 0.1), .top)
        XCTAssertEqual(target(x: 5.0 / 8.0, y: 0.1), .top)
        XCTAssertEqual(target(x: 0.1, y: 3.0 / 8.0), .left)
        XCTAssertEqual(target(x: 0.1, y: 5.0 / 8.0), .left)
        XCTAssertEqual(target(x: 3.0 / 8.0, y: 3.0 / 8.0), .move)
        XCTAssertEqual(target(x: 5.0 / 8.0, y: 5.0 / 8.0), .move)
    }

    func testIncludesExactQuarterBandBoundaryForNegativeNonDivisibleFrame() {
        let frame = CGRect(x: -1000, y: 200, width: 50, height: 50)
        let point = CGPoint(x: frame.minX + frame.width * 3.0 / 8.0, y: frame.minY + 5)

        XCTAssertEqual(ResizeTarget.from(point: point, frame: frame), .top)
    }

    func testAllRegionsAgreeWithHitTestingAndFrameChanges() {
        let frame = CGRect(x: -890, y: -120, width: 513, height: 337)
        let rows: [[ResizeTarget]] = [
            [.leftTop, .top, .rightTop], [.left, .move, .right], [.leftBottom, .bottom, .rightBottom]
        ]
        XCTAssertEqual(Set(rows.joined()), Set(ResizeTarget.allCases))
        for (y, row) in rows.enumerated() {
            for (x, target) in row.enumerated() {
                let rect = target.region(in: frame)
                let point = CGPoint(x: rect.midX, y: rect.midY)
                XCTAssertEqual(ResizeTarget.from(point: point, frame: frame), target)
                let changed = target.applying(dx: 7, dy: 9, to: frame)
                XCTAssertEqual(changed.minX, frame.minX + (x == 0 || target == .move ? 7 : 0))
                XCTAssertEqual(changed.maxX, frame.maxX + (x == 2 || target == .move ? 7 : 0))
                XCTAssertEqual(changed.minY, frame.minY + (y == 0 || target == .move ? 9 : 0))
                XCTAssertEqual(changed.maxY, frame.maxY + (y == 2 || target == .move ? 9 : 0))
            }
        }
    }

    func testMapsEveryTargetToNativeAnchor() {
        let pointer = CGPoint(x: 250, y: 350)
        let expected: [ResizeTarget: CGPoint] = [
            .move: CGPoint(x: 250, y: 203),
            .left: CGPoint(x: 102, y: 350),
            .right: CGPoint(x: 398, y: 350),
            .top: CGPoint(x: 250, y: 202),
            .bottom: CGPoint(x: 250, y: 498),
            .leftTop: CGPoint(x: 105, y: 205),
            .rightTop: CGPoint(x: 395, y: 205),
            .leftBottom: CGPoint(x: 105, y: 495),
            .rightBottom: CGPoint(x: 395, y: 495)
        ]

        for target in ResizeTarget.allCases {
            let mapping = NativeDragMapping(pointer: pointer, frame: frame, target: target)
            XCTAssertEqual(mapping.anchor, expected[target])
        }
    }

    func testResizesLeftTopUsingIncrementalDelta() {
        let resized = ResizeTarget.leftTop.applying(dx: 20, dy: 30, to: frame)

        XCTAssertEqual(resized, CGRect(x: 120, y: 230, width: 280, height: 270))
    }

    func testResizesRightBottomUsingIncrementalDelta() {
        let resized = ResizeTarget.rightBottom.applying(dx: 20, dy: 30, to: frame)

        XCTAssertEqual(resized, CGRect(x: 100, y: 200, width: 320, height: 330))
    }

    func testResizesHorizontalEdgesWithoutChangingHeight() {
        let left = ResizeTarget.left.applying(dx: 20, dy: 30, to: frame)
        let right = ResizeTarget.right.applying(dx: 20, dy: 30, to: frame)

        XCTAssertEqual(left, CGRect(x: 120, y: 200, width: 280, height: 300))
        XCTAssertEqual(right, CGRect(x: 100, y: 200, width: 320, height: 300))
    }

    func testResizesVerticalEdgesWithoutChangingWidth() {
        let top = ResizeTarget.top.applying(dx: 20, dy: 30, to: frame)
        let bottom = ResizeTarget.bottom.applying(dx: 20, dy: 30, to: frame)

        XCTAssertEqual(top, CGRect(x: 100, y: 230, width: 300, height: 270))
        XCTAssertEqual(bottom, CGRect(x: 100, y: 200, width: 300, height: 330))
    }

    func testClampsSizeToOneLikeYabai() {
        let smallFrame = CGRect(x: 100, y: 200, width: 20, height: 30)
        let resized = ResizeTarget.rightBottom.applying(dx: -100, dy: -100, to: smallFrame)

        XCTAssertEqual(resized.size, CGSize(width: 1, height: 1))
    }

    func testTranslatesNativeMoveEventsOnBothAxes() {
        let mapping = NativeDragMapping(pointer: CGPoint(x: 250, y: 350), frame: frame, target: .move)

        XCTAssertEqual(mapping.translate(CGPoint(x: 270, y: 380)), CGPoint(x: 270, y: 233))
    }

    func testUsesOriginalPointerXAndThreePointInsetForNativeMoveAnchor() {
        let mapping = NativeDragMapping(pointer: CGPoint(x: 150, y: 350), frame: frame, target: .move)

        XCTAssertEqual(mapping.anchor, CGPoint(x: 150, y: 203))
        XCTAssertEqual(mapping.visiblePointer(for: mapping.anchor), CGPoint(x: 150, y: 350))
    }

    func testKeepsVisiblePointerAtOriginalOffsetFromTrafficLightAnchor() {
        let mapping = NativeDragMapping(
            pointer: CGPoint(x: 250, y: 350),
            frame: frame,
            target: .move,
            moveAnchor: CGPoint(x: 180, y: 220)
        )

        XCTAssertEqual(mapping.anchor, CGPoint(x: 180, y: 220))
        XCTAssertEqual(mapping.visiblePointer(for: mapping.anchor), CGPoint(x: 250, y: 350))
        XCTAssertEqual(mapping.translate(CGPoint(x: 270, y: 380)), CGPoint(x: 200, y: 250))
        XCTAssertEqual(mapping.visiblePointer(for: CGPoint(x: 200, y: 250)), CGPoint(x: 270, y: 380))
    }

    func testDistinguishesPreWarpAndPostWarpEventCoordinates() {
        let mapping = NativeDragMapping(pointer: CGPoint(x: 150, y: 350), frame: frame, target: .move)

        XCTAssertFalse(mapping.isInWarpedCoordinateSpace(CGPoint(x: 170, y: 370)))
        XCTAssertTrue(mapping.isInWarpedCoordinateSpace(CGPoint(x: 170, y: 223)))
    }

    func testLocksUnrelatedAxisForNativeEdgeResizeEvents() {
        let left = NativeDragMapping(pointer: CGPoint(x: 150, y: 350), frame: frame, target: .left)
        let right = NativeDragMapping(pointer: CGPoint(x: 350, y: 350), frame: frame, target: .right)
        let top = NativeDragMapping(pointer: CGPoint(x: 250, y: 250), frame: frame, target: .top)
        let bottom = NativeDragMapping(pointer: CGPoint(x: 250, y: 450), frame: frame, target: .bottom)

        XCTAssertEqual(left.translate(CGPoint(x: 170, y: 380)), CGPoint(x: 122, y: 350))
        XCTAssertEqual(right.translate(CGPoint(x: 330, y: 380)), CGPoint(x: 378, y: 350))
        XCTAssertEqual(top.translate(CGPoint(x: 270, y: 280)), CGPoint(x: 250, y: 232))
        XCTAssertEqual(bottom.translate(CGPoint(x: 270, y: 420)), CGPoint(x: 250, y: 468))
    }

    func testTranslatesNativeCornerResizeEventsOnBothAxes() {
        let mapping = NativeDragMapping(pointer: CGPoint(x: 150, y: 250), frame: frame, target: .leftTop)

        XCTAssertEqual(mapping.translate(CGPoint(x: 170, y: 280)), CGPoint(x: 125, y: 235))
    }

    func testKeepsTranslatedNativeEventsInsideTheDisplayEdgeSafeArea() {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let top = NativeDragMapping(
            pointer: CGPoint(x: 250, y: 300),
            frame: frame,
            target: .top
        )
        let right = NativeDragMapping(
            pointer: CGPoint(x: 350, y: 350),
            frame: frame,
            target: .right
        )
        let bottom = NativeDragMapping(
            pointer: CGPoint(x: 250, y: 450),
            frame: frame,
            target: .bottom
        )

        XCTAssertEqual(
            top.translate(CGPoint(x: 250, y: 0), constrainedTo: display),
            CGPoint(x: 250, y: 10)
        )
        XCTAssertEqual(
            right.translate(CGPoint(x: 1200, y: 350), constrainedTo: display),
            CGPoint(x: 990, y: 350)
        )
        XCTAssertEqual(
            bottom.translate(CGPoint(x: 250, y: 900), constrainedTo: display),
            CGPoint(x: 250, y: 790)
        )
    }

    func testKeepsWarpedNativeResizeEventsOnTargetAxisAndInsideSafeArea() {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let left = NativeDragMapping(
            pointer: CGPoint(x: 150, y: 350),
            frame: frame,
            target: .left
        )
        let top = NativeDragMapping(
            pointer: CGPoint(x: 250, y: 250),
            frame: frame,
            target: .top
        )
        let rightBottom = NativeDragMapping(
            pointer: CGPoint(x: 350, y: 450),
            frame: frame,
            target: .rightBottom
        )

        XCTAssertEqual(
            left.constrainWarpedPointer(CGPoint(x: 0, y: 700), to: display),
            CGPoint(x: 10, y: 350)
        )
        XCTAssertEqual(
            top.constrainWarpedPointer(CGPoint(x: 700, y: 0), to: display),
            CGPoint(x: 250, y: 10)
        )
        XCTAssertEqual(
            rightBottom.constrainWarpedPointer(CGPoint(x: 1200, y: 900), to: display),
            CGPoint(x: 987, y: 787)
        )
    }

    func testDoesNotConstrainNativeMoveEventsToDisplaySafeArea() {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let mapping = NativeDragMapping(
            pointer: CGPoint(x: 250, y: 350),
            frame: frame,
            target: .move
        )

        XCTAssertEqual(
            mapping.translate(CGPoint(x: 10, y: 166), constrainedToAny: [display]),
            CGPoint(x: 10, y: 19)
        )
    }

    func testConstrainsNativeMoveEventsToAllScreenBounds() {
        let displays = [
            CGRect(x: 0, y: 0, width: 1000, height: 800),
            CGRect(x: 1000, y: 0, width: 1000, height: 800)
        ]
        let mapping = NativeDragMapping(
            pointer: CGPoint(x: 250, y: 350),
            frame: frame,
            target: .move
        )

        XCTAssertEqual(
            mapping.translate(CGPoint(x: 2100, y: 350), constrainedToAny: displays),
            CGPoint(x: 2000, y: 203)
        )
    }

    func testAllowsNativeMoveEventsToReachScreenTop() {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 800)
        for titleBarYOffset in [CGFloat(0), 3, 6, 15] {
            let mapping = NativeDragMapping(
                pointer: CGPoint(x: 250, y: 350),
                frame: frame,
                target: .move,
                titleBarYOffset: titleBarYOffset
            )

            let translated = mapping.translate(
                CGPoint(x: 250, y: 100),
                constrainedToAny: [display]
            )
            XCTAssertEqual(translated.y, 0)
        }
    }

    func testUsesNativeResizeWhenPointerAndAnchorAreOnSameDisplay() {
        let mapping = NativeDragMapping(pointer: CGPoint(x: 150, y: 350), frame: frame, target: .left)

        XCTAssertTrue(mapping.isClickable(in: [CGRect(x: 0, y: 0, width: 1440, height: 900)]))
    }

    func testFallsBackWhenNativeResizeAnchorIsOutsideClickableDisplayBounds() {
        let mapping = NativeDragMapping(
            pointer: CGPoint(x: 500, y: 300),
            frame: CGRect(x: -200, y: 100, width: 1600, height: 600),
            target: .right
        )

        XCTAssertFalse(mapping.isClickable(in: [CGRect(x: 0, y: 0, width: 1000, height: 800)]))
    }

    func testFallsBackWhenNativeResizeAnchorIsOnAnotherDisplay() {
        let mapping = NativeDragMapping(
            pointer: CGPoint(x: 800, y: 300),
            frame: CGRect(x: -200, y: 100, width: 1600, height: 600),
            target: .right
        )
        let displays = [
            CGRect(x: 0, y: 0, width: 1000, height: 800),
            CGRect(x: 1000, y: 0, width: 1000, height: 800)
        ]

        XCTAssertFalse(mapping.isClickable(in: displays))
    }

    private func target(x: CGFloat, y: CGFloat) -> ResizeTarget {
        ResizeTarget.from(
            point: CGPoint(x: frame.minX + frame.width * x, y: frame.minY + frame.height * y),
            frame: frame
        )
    }
}
