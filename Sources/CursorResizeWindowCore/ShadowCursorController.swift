import AppKit
import Darwin

@_silgen_name("CGSetLocalEventsSuppressionInterval")
func setLocalEventsSuppressionInterval(_ seconds: CFTimeInterval) -> CGError

@MainActor
final class ShadowCursorController {
    private struct Session {
        let id: UInt64
        let image: NSImage
        let hotSpot: CGPoint
        var visiblePoint: CGPoint
    }

    private let overlay: DragFeedbackOverlay
    private let backgroundCursorAccess = BackgroundCursorAccess()
    private var session: Session?
    private var nextSessionID: UInt64 = 0

    var visiblePoint: CGPoint? { session?.visiblePoint }

    var isActive: Bool {
        session != nil
    }

    init(overlay: DragFeedbackOverlay) {
        self.overlay = overlay
    }

    func begin(at point: CGPoint) -> Bool {
        cancel()
        guard let backgroundCursorAccess,
              backgroundCursorAccess.enable()
        else {
            return false
        }

        guard let cursor = NSCursor.currentSystem else {
            backgroundCursorAccess.disable()
            return false
        }
        // NSCursor images do not include the Accessibility pointer-size multiplier.
        // Read each gesture so settings changes take effect without restarting.
        let preferences = UserDefaults.standard.persistentDomain(forName: "com.apple.universalaccess")
        let scale = (preferences?["mouseDriverCursorSize"] as? NSNumber)?.doubleValue ?? 1
        let appearance = ShadowCursorAppearance(
            image: cursor.image,
            hotSpot: cursor.hotSpot,
            scale: CGFloat(scale)
        )
        guard CGDisplayHideCursor(CGMainDisplayID()) == .success else {
            backgroundCursorAccess.disable()
            return false
        }
        nextSessionID &+= 1
        session = Session(
            id: nextSessionID,
            image: appearance.image,
            hotSpot: appearance.hotSpot,
            visiblePoint: point
        )
        overlay.showShadowCursor(at: point, image: appearance.image, hotSpot: appearance.hotSpot)
        return true
    }

    func update(at point: CGPoint) {
        guard var session else {
            return
        }
        session.visiblePoint = point
        self.session = session
        overlay.showShadowCursor(at: point, image: session.image, hotSpot: session.hotSpot)
    }

    func finishAfterMouseUp(at point: CGPoint, restoreDelay: DispatchTimeInterval?) {
        update(at: point)
        guard let session else {
            return
        }
        if let restoreDelay {
            DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) { [weak self] in
                self?.restore(sessionID: session.id)
            }
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.restore(sessionID: session.id)
        }
    }

    func cancel() {
        restore(sessionID: nil)
    }

    private func restore(sessionID: UInt64?) {
        guard let session,
              sessionID == nil || session.id == sessionID
        else {
            return
        }

        _ = setLocalEventsSuppressionInterval(0)
        _ = CGWarpMouseCursorPosition(session.visiblePoint)
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        // Only a successful hide creates a session. Balance it exactly once.
        _ = CGDisplayShowCursor(CGMainDisplayID())
        self.session = nil
        overlay.hideShadowCursor()
    }
}

private final class BackgroundCursorAccess {
    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetConnectionProperty = @convention(c) (
        Int32,
        Int32,
        CFString,
        CFTypeRef
    ) -> CGError

    private let connection: Int32
    private let setConnectionProperty: SetConnectionProperty
    private var isEnabled = false

    init?() {
        guard
            let defaultConnectionSymbol = dlsym(
                UnsafeMutableRawPointer(bitPattern: -2),
                "_CGSDefaultConnection"
            ),
            let setConnectionPropertySymbol = dlsym(
                UnsafeMutableRawPointer(bitPattern: -2),
                "CGSSetConnectionProperty"
            )
        else {
            return nil
        }

        let defaultConnection = unsafeBitCast(defaultConnectionSymbol, to: DefaultConnection.self)
        setConnectionProperty = unsafeBitCast(
            setConnectionPropertySymbol,
            to: SetConnectionProperty.self
        )
        connection = defaultConnection()
    }

    func enable() -> Bool {
        if isEnabled {
            return true
        }
        let result = setConnectionProperty(
            connection,
            connection,
            "SetsCursorInBackground" as CFString,
            kCFBooleanTrue
        )
        isEnabled = result == .success
        return isEnabled
    }

    func disable() {
        guard isEnabled else {
            return
        }
        _ = setConnectionProperty(
            connection,
            connection,
            "SetsCursorInBackground" as CFString,
            kCFBooleanFalse
        )
        isEnabled = false
    }
}
