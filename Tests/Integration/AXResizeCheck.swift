import AppKit
import ApplicationServices

// Run manually on macOS with Accessibility access. Only the two windows of
// the child process are addressed, even if another application is active.
@main
struct AXResizeCheck {
    @MainActor
    static func main() throws {
        if CommandLine.arguments.contains("--fixture") {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let windows = (0..<2).map { index in
                let window = NSWindow(
                    contentRect: NSRect(x: 60 + index * 380, y: 160, width: 340, height: 230),
                    styleMask: [.titled, .closable, .miniaturizable, .resizable],
                    backing: .buffered, defer: false
                )
                window.title = "Resize check \(index)"
                window.orderFrontRegardless()
                return window
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { exit(0) }
            withExtendedLifetime(windows) { app.run() }
            return
        }
        guard AXIsProcessTrusted() else { throw Failure.accessibilityRequired }
        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        fixture.arguments = ["--fixture"]
        try fixture.run()
        defer {
            if fixture.isRunning { fixture.terminate() }
            fixture.waitUntilExit()
        }
        let app = AXUIElementCreateApplication(fixture.processIdentifier)
        for _ in 0..<60 {
            Thread.sleep(forTimeInterval: 0.05)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement], windows.count == 2 else { continue }
            try verify(windows)
            return
        }
        throw Failure.noWindows
    }

    private enum Failure: Error { case accessibilityRequired, noWindows, unreadableSize, wrongFinalSizes }

    private static func size(_ window: AXUIElement) throws -> CGSize {
        var value: CFTypeRef?
        var size = CGSize.zero
        guard AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgSize, &size) else { throw Failure.unreadableSize }
        return size
    }

    @MainActor
    private static func verify(_ windows: [AXUIElement]) throws {
        let original = try windows.map(size)
        var expected = original
        for (index, window) in windows.enumerated() {
            let applier = AXFrameApplier(window: window, initialFrame: CGRect(origin: .zero, size: original[index]))
            for step in 1...1000 {
                expected[index].width = original[index].width + CGFloat(step % 53 + index * 5)
                applier.enqueue(CGRect(origin: .zero, size: expected[index]))
                // Start the second gesture during the first one's frame interval.
                if index == 0 && step == 1 { Thread.sleep(forTimeInterval: 0.002) }
            }
            applier.finish()
        }
        for _ in 0..<60 {
            Thread.sleep(forTimeInterval: 0.02)
            if try windows.map(size) == expected {
                print("Both windows reached the requested sizes", expected)
                return
            }
        }
        print("Expected", expected, "observed", try windows.map(size))
        throw Failure.wrongFinalSizes
    }
}
