import Foundation
import XCTest
@testable import CursorResizeWindowCore

final class TitleBarDragSettingsTests: XCTestCase {
    func testLoadsPerApplicationOffsetsIntoNativeDragMapping() throws {
        let domain = "com.zuozhi.cursor-resize-window.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set([
            "com.google.Chrome": 2.0,
            "com.jetbrains.intellij": 6.0,
            "zero-offset-app": 0.0
        ], forKey: TitleBarDragSettings.offsetsKey)

        let settings = TitleBarDragSettings(defaults: defaults)
        let frame = CGRect(x: 100, y: 200, width: 600, height: 400)
        let pointer = CGPoint(x: 350, y: 400)
        let cases: [(String?, CGFloat)] = [
            ("com.google.Chrome", 2),
            ("com.jetbrains.intellij", 6),
            ("zero-offset-app", 0),
            ("com.apple.Safari", 3),
            (nil, 3)
        ]

        for (bundleIdentifier, expectedOffset) in cases {
            let mapping = NativeDragMapping(
                pointer: pointer,
                frame: frame,
                target: .move,
                titleBarYOffset: settings.yOffset(for: bundleIdentifier)
            )
            XCTAssertEqual(mapping.anchor, CGPoint(x: 350, y: 200 + expectedOffset))
            let translated = mapping.translate(CGPoint(x: 380, y: 420))
            XCTAssertEqual(translated, CGPoint(x: 380, y: 220 + expectedOffset))
            XCTAssertEqual(mapping.visiblePointer(for: translated), CGPoint(x: 380, y: 420))
        }

        defaults.removeObject(forKey: TitleBarDragSettings.offsetsKey)
        let resetSettings = TitleBarDragSettings(defaults: defaults)
        XCTAssertEqual(resetSettings.yOffset(for: "com.google.Chrome"), 3)
    }

    func testTitleBarOffsetDoesNotChangeResizeAnchorsOrTranslation() {
        let frame = CGRect(x: 100, y: 200, width: 600, height: 400)
        let pointer = CGPoint(x: 350, y: 400)

        for target in ResizeTarget.allCases where target != .move {
            let defaultMapping = NativeDragMapping(pointer: pointer, frame: frame, target: target)
            let customMapping = NativeDragMapping(
                pointer: pointer,
                frame: frame,
                target: target,
                titleBarYOffset: 15
            )

            XCTAssertEqual(customMapping.anchor, defaultMapping.anchor)
            XCTAssertEqual(
                customMapping.translate(CGPoint(x: 380, y: 420)),
                defaultMapping.translate(CGPoint(x: 380, y: 420))
            )
        }
    }

    func testVisibleGapSkipsFallbackAndHitTest() {
        let frame = CGRect(x: 100, y: 100, width: 600, height: 400)
        let gap = CGPoint(x: 142, y: 120)
        func offset() -> CGFloat {
            XCTFail("Offset should only be read on fallback")
            return 3
        }
        let mapping = NativeDragMapping.move(
            pointer: CGPoint(x: 400, y: 300), frame: frame, displays: [frame],
            gap: gap, fallbackOffset: offset(), isBackground: { _ in XCTFail("Unexpected hit test"); return false }
        )
        XCTAssertEqual(mapping?.anchor, gap)
    }

    func testOffScreenGapUsesVerifiedSameWindowFallback() {
        let frame = CGRect(x: -120, y: 50, width: 800, height: 400)
        let pointer = CGPoint(x: 280, y: 250)
        let gap = CGPoint(x: -80, y: 70)
        let displays = [
            CGRect(x: -1000, y: 0, width: 1000, height: 800),
            CGRect(x: 0, y: 0, width: 1000, height: 800)
        ]
        for safe in [true, false] {
            let mapping = NativeDragMapping.move(
                pointer: pointer, frame: frame, displays: displays, gap: gap, fallbackOffset: 3,
                isBackground: { point in
                    XCTAssertEqual(point, CGPoint(x: 280, y: 53))
                    return safe
                }
            )
            XCTAssertEqual(mapping?.anchor, safe ? CGPoint(x: 280, y: 53) : nil)
            if let mapping { XCTAssertEqual(mapping.visiblePointer(for: mapping.anchor), pointer) }
        }
    }

    func testBothTitleBarLocationsOutsideVisibleScreenPassThrough() {
        let mapping = NativeDragMapping.move(
            pointer: CGPoint(x: 400, y: 120), frame: CGRect(x: 100, y: -80, width: 600, height: 400),
            displays: [CGRect(x: 0, y: 0, width: 1000, height: 800)],
            gap: CGPoint(x: 140, y: -60), fallbackOffset: 3,
            isBackground: { _ in XCTFail("Unreachable fallback"); return true }
        )
        XCTAssertNil(mapping)
    }

    func testMissingButtonsKeepConfiguredFallbackWithoutAXHitTest() {
        let frame = CGRect(x: 100, y: 100, width: 600, height: 400)
        let mapping = NativeDragMapping.move(
            pointer: CGPoint(x: 400, y: 300), frame: frame, displays: [frame],
            gap: nil, fallbackOffset: 6,
            isBackground: { _ in XCTFail("Missing button metadata must still work"); return false }
        )
        XCTAssertEqual(mapping?.anchor, CGPoint(x: 400, y: 106))
    }
}
