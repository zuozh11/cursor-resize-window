import AppKit
import ApplicationServices

/// Read-only check against a running app. No activation, event injection or cursor warp.
@main
struct TitleBarTargetCheck {
    enum Failure: Error {
        case applicationUnavailable, missingMainWindow, missingButtons
        case wrongOwner, wrongTitleBar, wrongPreviewWindow
    }

    static func element(_ root: AXUIElement, _ key: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, key as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        var result = CGRect.zero
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &s) == .success,
              let p, let s, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &result.origin),
              AXValueGetValue(s as! AXValue, .cgSize, &result.size) else { return nil }
        return result
    }

    @MainActor
    static func main() {
        do {
            try check()
        } catch {
            print("Title-bar check failed:", error)
            exit(1)
        }
    }

    @MainActor
    static func check() throws {
        let bundle = CommandLine.arguments.dropFirst().first ?? "com.electron.lark"
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
        else { throw Failure.applicationUnavailable }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let main = element(root, kAXMainWindowAttribute), let bounds = frame(main)
        else { throw Failure.missingMainWindow }
        guard let yellow = element(main, kAXMinimizeButtonAttribute).flatMap(frame),
              let green = element(main, kAXZoomButtonAttribute).flatMap(frame)
        else { throw Failure.missingButtons }

        let handler = WindowResizeApp()
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &hit) == .success,
              let hit, let owner = handler.enclosingWindow(for: hit), CFEqual(owner, main)
        else { throw Failure.wrongOwner }
        guard case .native(let state) = handler.dragRoute(for: owner, at: point), state.isMove,
              state.mapping.anchor.x > yellow.maxX, state.mapping.anchor.x < green.minX,
              state.mapping.anchor.y > max(yellow.minY, green.minY),
              state.mapping.anchor.y < min(yellow.maxY, green.maxY)
        else { throw Failure.wrongTitleBar }

        // Check against the main window independently of the hit-test result.
        typealias Lookup = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
        var id: CGWindowID = 0
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow"),
              unsafeBitCast(symbol, to: Lookup.self)(main, &id) == .success, state.windowID == id
        else { throw Failure.wrongPreviewWindow }
        print("Center hit, title-bar gap and preview match main window", id)
    }
}
