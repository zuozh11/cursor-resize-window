@preconcurrency import ApplicationServices
@preconcurrency import AppKit
@preconcurrency import CoreGraphics
import Darwin
import Foundation

public enum RuntimeError: Error, CustomStringConvertible {
    case accessibilityPermissionRequired
    case alreadyRunning
    case eventTapUnavailable

    public var description: String {
        switch self {
        case .accessibilityPermissionRequired:
            "Accessibility permission is required. Re-run after approving this app in System Settings > Privacy & Security > Accessibility."
        case .alreadyRunning:
            "another cursor-resize-window instance is already running. Stop it before starting a new instance."
        case .eventTapUnavailable:
            "unable to create the global event tap. Check Accessibility and Input Monitoring permissions."
        }
    }
}

@MainActor
public final class WindowResizeApp: NSObject, NSApplicationDelegate {
    private static let instanceLockPath = "/tmp/cursor-resize-window-\(getuid()).lock"

    private var eventTap: CFMachPort?
    private var instanceLockFileDescriptor: Int32 = -1
    private let titleBarDragSettings = TitleBarDragSettings()
    var gesture = DragGesture.idle
    private var previewTask: Task<Void, Never>?
    private var dragFeedbackOverlay: DragFeedbackOverlay?
    private var shadowCursorController: ShadowCursorController?

    public override init() {
        super.init()
    }

    deinit {
        previewTask?.cancel()
        if instanceLockFileDescriptor >= 0 {
            close(instanceLockFileDescriptor)
        }
    }

    public func run() throws {
        try acquireInstanceLock()

        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        application.delegate = self

        let promptOptions = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(promptOptions) else {
            throw RuntimeError.accessibilityPermissionRequired
        }

        let eventMask = [
            CGEventType.null,
            .leftMouseDown,
            .leftMouseDragged,
            .leftMouseUp,
            .tapDisabledByTimeout,
            .tapDisabledByUserInput
        ].reduce(CGEventMask(0)) { mask, type in
            mask | (1 << CGEventMask(type.rawValue))
        }

        let userInfo = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: eventCallback,
            userInfo: userInfo
        ) else {
            throw RuntimeError.eventTapUnavailable
        }

        eventTap = tap
        let dragFeedbackOverlay = DragFeedbackOverlay()
        self.dragFeedbackOverlay = dragFeedbackOverlay
        shadowCursorController = ShadowCursorController(overlay: dragFeedbackOverlay)
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        print("cursor-resize-window: running with ctrl")
        application.run()
    }

    private func acquireInstanceLock() throws {
        let fileDescriptor = open(Self.instanceLockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fileDescriptor >= 0 else {
            throw RuntimeError.alreadyRunning
        }
        guard flock(fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(fileDescriptor)
            throw RuntimeError.alreadyRunning
        }
        instanceLockFileDescriptor = fileDescriptor
    }

    public func applicationWillTerminate(_ notification: Notification) {
        cancelDrag()
    }

    /// Return true to pass the incoming event through the tap.
    func handle(_ type: CGEventType, event: CGEvent, post: (CGEvent) -> Void) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            cancelDrag()
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            return true
        case .leftMouseDown:
            // A quick release may still be buffered when the next click arrives.
            if case .waiting(let move) = gesture, move.release != nil {
                deliverInitialMove(move, post: post)
            }
            // During delayed cursor restoration, the hardware still points at
            // the previous title bar but the user is clicking the shadow.
            if case .idle = gesture, let visible = shadowCursorController?.visiblePoint {
                event.location = visible
            }
            cancelDrag()
            guard hasOnlyControlKey(event.flags), let down = event.copy(),
                  let route = beginDrag(at: event.location) else { return true }
            gesture = .pressed(route, down: down)
            return false
        case .null:
            let marker = event.getIntegerValueField(.eventSourceUserData)
            guard InitialMove.isDelivery(marker) else { return true }
            // A physical sample or a new press may have beaten this signal.
            if case .waiting(let move) = gesture, move.marker == marker {
                deliverInitialMove(move, post: post)
            }
            return false
        case .leftMouseDragged:
            return drag(event, post: post)
        case .leftMouseUp:
            switch gesture {
            case .idle:
                return true
            case .pressed(_, let down):
                post(down)
                finishDrag()
                return true
            case .waiting(let move):
                move.coalesce(event.copy() ?? event)
                if DispatchTime.now() >= move.deadline {
                    deliverInitialMove(move, post: post)
                }
                return false
            case .dragging(.native(let state)):
                releaseNative(event, state: state)
                return true
            case .dragging(.accessibility(let state)):
                resize(state, to: event.location)
                finishDrag()
                return false
            }
        default:
            return true
        }
    }

    private func drag(_ event: CGEvent, post: (CGEvent) -> Void) -> Bool {
        switch gesture {
        case .idle:
            return true
        case .pressed(let route, let down):
            gesture = .dragging(route)
            switch route {
            case .accessibility(let state):
                resize(state, to: event.location)
                return false
            case .native(let state):
                if state.isMove, let id = state.windowID,
                   let current = Self.readWindowFrame(id), !state.rebaseMove(to: current) {
                    finishDrag()
                    post(down)
                    return true
                }
                // The first drag was sampled before the physical pointer warp.
                let location = state.translate(event.location)
                let anchor = state.mapping.anchor
                let hidden = shadowCursorController?.begin(at: state.mapping.visiblePointer(for: anchor)) == true
                if state.isMove {
                    guard let sample = event.copy() else {
                        cancelDrag()
                        post(down)
                        return true
                    }
                    rewrite(sample, at: location, state: state)
                    down.flags.remove(.maskControl)
                    prepareNativeMouseDown(down, at: anchor)
                    if eventTap != nil && !state.warpPointerToAnchor() { shadowCursorController?.cancel() }
                    down.timestamp = DispatchTime.now().uptimeNanoseconds
                    // The original HID press was consumed. Send it once at the
                    // session boundary, independently of the discarded drag.
                    if eventTap != nil {
                        down.post(tap: .cgSessionEventTap)
                    } else {
                        post(down)
                    }
                    waitForMove(InitialMove(state: state, drag: sample))
                    return false
                }
                if hidden && !state.warpPointerToAnchor() {
                    shadowCursorController?.cancel()
                }
                down.flags.remove(.maskControl)
                prepareNativeMouseDown(down, at: anchor)
                post(down)
                rewrite(event, at: location, state: state)
                updateFeedback(state, at: location)
                return true
            }
        case .waiting(let move):
            guard move.release == nil else { return false }
            rewrite(event, at: move.state.translate(event.location), state: move.state)
            // If physical input beats the queued signal, deliver it directly.
            // The signal can no longer claim this gesture after the transition.
            if DispatchTime.now() >= move.deadline {
                prepareInitialMove(move, event: event)
                updateFeedback(move.state, at: event.location)
                return true
            }
            move.coalesce(event.copy() ?? event)
            return false
        case .dragging(.native(let state)):
            rewrite(event, at: state.translate(event.location), state: state)
            if state.isMove { event.timestamp = DispatchTime.now().uptimeNanoseconds }
            updateFeedback(state, at: event.location)
            return true
        case .dragging(.accessibility(let state)):
            resize(state, to: event.location)
            return false
        }
    }

    private func waitForMove(_ move: InitialMove) {
        gesture = .waiting(move)
        if eventTap != nil { move.schedule() }
    }

    private func prepareInitialMove(_ move: InitialMove, event: CGEvent) {
        // Buffered samples can predate the redirected down. Two steps cut
        // from one sample also need distinct delivery times.
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        if let continuation = move.prepareDelivery(event) {
            waitForMove(continuation)
        } else {
            gesture = .dragging(.native(move.state))
        }
    }

    private func deliverInitialMove(_ move: InitialMove, post: (CGEvent) -> Void) {
        prepareInitialMove(move, event: move.drag)
        post(move.drag)
        updateFeedback(move.state, at: move.drag.location)
        if let up = move.release {
            releaseNative(up, state: move.state)
            post(up)
        }
    }

    private func beginDrag(at point: CGPoint) -> DragRoute? {
        guard let window = windowElement(at: point),
              let route = dragRoute(for: window, at: point) else { return nil }
        if case .native(let state) = route {
            activateApplicationIfNeeded(for: window)
            dragFeedbackOverlay?.begin(
                at: state.mapping.anchor, windowFrame: state.previewFrame, target: state.mapping.target
            )
        }
        return route
    }

    func dragRoute(for window: AXUIElement, at point: CGPoint) -> DragRoute? {
        guard let axFrame = frame(of: window), !axFrame.isEmpty else { return nil }
        let server = windowSnapshot(for: window, axFrame: axFrame, at: point)
        let frame = server?.frame ?? axFrame
        let target = ResizeTarget.from(point: point, frame: frame)
        let displays = activeScreenBounds(visibleOnly: true)
        let nativeMapping: NativeDragMapping
        var buttonGapRadius: CGFloat?
        if target == .move {
            let buttons = trafficLightGap(for: window)
            let gap = buttons.map {
                CGPoint(x: frame.minX + ($0.midX - axFrame.minX), y: frame.minY + ($0.midY - axFrame.minY))
            }
            guard let move = NativeDragMapping.move(
                pointer: point, frame: frame, displays: displays,
                gap: gap, fallbackOffset: titleBarYOffset(for: window),
                isBackground: { self.isWindowBackground(at: $0, of: window) }
            ) else { return nil }
            nativeMapping = move
            if let buttons, move.anchor == gap {
                buttonGapRadius = min(buttons.width, buttons.height) / 2
            }
        } else {
            nativeMapping = NativeDragMapping(pointer: point, frame: frame, target: target)
        }
        if let displayBounds = nativeMapping.clickableDisplay(in: displays) {
            let state = NativeDragState(
                windowID: server?.id,
                mapping: nativeMapping,
                displayBounds: displayBounds,
                screenBounds: target == .move ? activeScreenBounds(visibleOnly: false) : [],
                frame: frame, buttonGapRadius: buttonGapRadius
            )
            return .native(state)
        }
        guard target != .move else { return nil }
        return .accessibility(AccessibilityDrag(window: window, point: point, frame: frame, target: target))
    }

    private func trafficLightGap(for window: AXUIElement) -> CGRect? {
        func buttonFrame(for attribute: String) -> CGRect? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, attribute as CFString, &value) == .success,
                  let value,
                  CFGetTypeID(value) == AXUIElementGetTypeID(),
                  let buttonFrame = frame(of: value as! AXUIElement),
                  buttonFrame.width > 0, buttonFrame.height > 0
            else {
                return nil
            }
            return buttonFrame
        }

        guard let yellowFrame = buttonFrame(for: kAXMinimizeButtonAttribute),
              let greenFrame = buttonFrame(for: kAXZoomButtonAttribute),
              yellowFrame.maxX < greenFrame.minX
        else {
            return nil
        }
        let gapTop = max(yellowFrame.minY, greenFrame.minY)
        let gapBottom = min(yellowFrame.maxY, greenFrame.maxY)
        guard gapTop < gapBottom else { return nil }

        return CGRect(
            x: yellowFrame.maxX, y: gapTop,
            width: greenFrame.minX - yellowFrame.maxX, height: gapBottom - gapTop
        )
    }

    private func titleBarYOffset(for window: AXUIElement) -> CGFloat {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success else {
            return NativeDragMapping.defaultTitleBarYOffset
        }

        let bundleIdentifier = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        return titleBarDragSettings.yOffset(for: bundleIdentifier)
    }

    private func activeScreenBounds(visibleOnly: Bool) -> [CGRect] {
        let screens = NSScreen.screens
        guard let primaryScreen = screens.first else {
            return []
        }

        let flipReference = primaryScreen.frame.maxY
        return screens.map { screen in
            let frame = visibleOnly ? screen.visibleFrame : screen.frame
            return CGRect(
                x: frame.minX,
                y: flipReference - frame.maxY,
                width: frame.width,
                height: frame.height
            )
        }
    }

    private func resize(_ state: AccessibilityDrag, to point: CGPoint) {
        if let frame = state.update(to: point) {
            state.applier.enqueue(frame)
        }
    }

    private func rewrite(_ event: CGEvent, at point: CGPoint, state: NativeDragState) {
        event.flags.remove(.maskControl)
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.location = point
        shadowCursorController?.update(at: state.mapping.visiblePointer(for: point))
    }

    private func updateFeedback(_ state: NativeDragState, at point: CGPoint) {
        guard let overlay = dragFeedbackOverlay else { return }
        overlay.showPointer(at: point)
        guard let id = state.windowID else {
            overlay.updateRegionFrame(state.updatePreviewFrame(for: point))
            return
        }
        guard previewTask == nil else { return }
        // Keep Window Server reads on the same actor as panel commits, but
        // outside the HID callback. Concurrent reads can stall AppKit commits.
        // Tiling can change the frame even when the pointer pauses.
        previewTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if let frame = Self.readWindowFrame(id) {
                    self?.displayPreview(frame, for: id)
                }
                do { try await Task.sleep(for: .milliseconds(8)) }
                catch { return }
            }
        }
    }

    private static func readWindowFrame(_ id: CGWindowID) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id else { return nil }
        return windowBounds(info)
    }

    private func displayPreview(_ frame: CGRect, for id: CGWindowID) {
        guard !Task.isCancelled, case .dragging(.native(let state)) = gesture,
              state.windowID == id, state.observeWindowFrame(frame) else { return }
        dragFeedbackOverlay?.updateRegionFrame(frame)
    }

    private func releaseNative(_ event: CGEvent, state: NativeDragState) {
        event.flags.remove(.maskControl)
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.location = state.translate(event.location)
        if state.isMove { event.timestamp = DispatchTime.now().uptimeNanoseconds }
        shadowCursorController?.finishAfterMouseUp(
            at: state.mapping.visiblePointer(for: event.location),
            restoreDelay: state.isMove ? .milliseconds(20) : nil
        )
        finishDrag()
    }

    private func finishDrag() {
        previewTask?.cancel()
        previewTask = nil
        if case .dragging(.accessibility(let state)) = gesture { state.applier.finish() }
        gesture = .idle
        dragFeedbackOverlay?.hide(keepingShadowCursor: shadowCursorController?.isActive == true)
    }

    private func cancelDrag() {
        shadowCursorController?.cancel()
        if case .idle = gesture { return }
        finishDrag()
    }

    private func activateApplicationIfNeeded(for window: AXUIElement) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success else {
            return
        }

        guard NSWorkspace.shared.frontmostApplication?.processIdentifier != pid else {
            return
        }
        _ = NSRunningApplication(processIdentifier: pid)?.activate()
    }

    private func element(at point: CGPoint) -> AXUIElement? {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
            AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element
        ) == .success else { return nil }
        return element
    }

    private func isWindowBackground(at point: CGPoint, of window: AXUIElement) -> Bool {
        guard let hit = element(at: point),
              let role = stringAttribute(hit, kAXRoleAttribute),
              [kAXWindowRole, kAXGroupRole, kAXToolbarRole, "AXTitleBar"].contains(role),
              let owner = enclosingWindow(for: hit) else { return false }
        return CFEqual(owner, window)
    }

    private func windowElement(at point: CGPoint) -> AXUIElement? {
        if let hit = element(at: point), let window = enclosingWindow(for: hit) {
            return window
        }
        return windowFromWindowServer(at: point)
    }

    private func windowFromWindowServer(at point: CGPoint) -> AXUIElement? {
        guard let pid = windowOwnerPIDFromWindowServer(at: point) else {
            return nil
        }

        let application = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement]
        else {
            return nil
        }

        // A full-window helper can precede its owner in AXWindows. Never
        // substitute a different window merely because it overlaps the hit.
        var helper: (window: AXUIElement, frame: CGRect)?
        var standard: AXUIElement?
        for window in windows {
            guard stringAttribute(window, kAXRoleAttribute) == kAXWindowRole as String,
                  let bounds = frame(of: window), bounds.contains(point) else { continue }
            let subrole = stringAttribute(window, kAXSubroleAttribute)
            if helper == nil {
                guard subrole == kAXUnknownSubrole as String else { return window }
                helper = (window, bounds)
            } else if bounds == helper?.frame, subrole == kAXStandardWindowSubrole as String {
                guard standard == nil else { return nil }
                standard = window
            }
        }
        return standard ?? helper?.window
    }

    private func windowSnapshot(
        for window: AXUIElement, axFrame: CGRect, at point: CGPoint
    ) -> (id: CGWindowID, frame: CGRect)? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success,
              let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
              ) as? [[String: Any]] else { return nil }
        // While a window is settling, AX can report the destination before
        // Window Server gets there. Only accept an unambiguous same-app hit.
        let hits: [(id: CGWindowID, frame: CGRect)] = windows.compactMap { item in
            guard windowOwnerPID(item) == pid, windowLayer(item) == 0,
                  let bounds = Self.windowBounds(item), bounds.contains(point),
                  let id = (item[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { return nil }
            return (id, bounds)
        }
        if hits.count <= 1 { return hits.first }
        // A helper and its owner can have identical bounds. Resolve the
        // actual AX owner when possible and never break a tie by list order.
        var id = CGWindowID(0)
        if Self.axWindowID?(window, &id) == .success, id != 0 {
            return hits.first { $0.id == id }
        }
        let exact = hits.filter { $0.frame == axFrame }
        return exact.count == 1 ? exact.first : nil
    }

    private typealias WindowIDLookup = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let axWindowID: WindowIDLookup? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        else { return nil }
        return unsafeBitCast(symbol, to: WindowIDLookup.self)
    }()

    private func windowOwnerPIDFromWindowServer(at point: CGPoint) -> pid_t? {
        guard let windowInfoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        for windowInfo in windowInfoList {
            guard windowLayer(windowInfo) == 0,
                  let bounds = Self.windowBounds(windowInfo),
                  bounds.contains(point),
                  let pid = windowOwnerPID(windowInfo)
            else {
                continue
            }

            return pid
        }

        return nil
    }

    private func windowLayer(_ windowInfo: [String: Any]) -> Int? {
        windowInfo[kCGWindowLayer as String] as? Int
    }

    private func windowOwnerPID(_ windowInfo: [String: Any]) -> pid_t? {
        guard let ownerPID = windowInfo[kCGWindowOwnerPID as String] as? pid_t else {
            return nil
        }

        return ownerPID
    }

    private static func windowBounds(_ windowInfo: [String: Any]) -> CGRect? {
        guard let boundsDictionary = windowInfo[kCGWindowBounds as String] else {
            return nil
        }

        return CGRect(dictionaryRepresentation: boundsDictionary as! CFDictionary)
    }

    func enclosingWindow(for element: AXUIElement) -> AXUIElement? {
        // AXWindow points straight to the owning window even inside deep
        // web content. Only walk parents for apps without that attribute.
        var owner: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &owner) == .success,
           let owner, CFGetTypeID(owner) == AXUIElementGetTypeID() {
            let window = owner as! AXUIElement
            if stringAttribute(window, kAXRoleAttribute) == kAXWindowRole as String { return window }
        }
        var current: AXUIElement? = element
        for _ in 0..<12 {
            guard let candidate = current else {
                return nil
            }

            if stringAttribute(candidate, kAXRoleAttribute) == kAXWindowRole as String {
                return candidate
            }

            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(candidate, kAXParentAttribute as CFString, &parent) == .success,
                  let parent, CFGetTypeID(parent) == AXUIElementGetTypeID()
            else {
                return nil
            }
            current = (parent as! AXUIElement)
        }

        return nil
    }

    private func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        var positionRef: CFTypeRef?
        var sizeRef: CFTypeRef?

        guard
            AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRef) == .success,
            AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
            let positionRef,
            let sizeRef,
            CFGetTypeID(positionRef) == AXValueGetTypeID(),
            CFGetTypeID(sizeRef) == AXValueGetTypeID()
        else {
            return nil
        }

        let positionValue = positionRef as! AXValue
        let sizeValue = sizeRef as! AXValue
        var position = CGPoint.zero
        var size = CGSize.zero
        guard
            AXValueGetValue(positionValue, .cgPoint, &position),
            AXValueGetValue(sizeValue, .cgSize, &size)
        else {
            return nil
        }

        return CGRect(origin: position, size: size)
    }
}

private func hasOnlyControlKey(_ flags: CGEventFlags) -> Bool {
    let keyMask: CGEventFlags = [.maskControl, .maskCommand, .maskAlternate, .maskShift, .maskSecondaryFn]
    return flags.intersection(keyMask) == .maskControl
}

func prepareNativeMouseDown(
    _ event: CGEvent,
    at point: CGPoint
) {
    event.type = .leftMouseDown
    event.location = point
    event.setIntegerValueField(.mouseEventDeltaX, value: 0)
    event.setIntegerValueField(.mouseEventDeltaY, value: 0)
    event.setIntegerValueField(.mouseEventButtonNumber, value: 0)
    event.setIntegerValueField(.mouseEventClickState, value: 1)
    event.setDoubleValueField(.mouseEventPressure, value: 1)
}

private func eventCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else {
        return Unmanaged.passUnretained(event)
    }

    let app = Unmanaged<WindowResizeApp>.fromOpaque(refcon).takeUnretainedValue()
    // The tap source is installed on the main run loop in run().
    // The proxy is only valid during this synchronous callback.
    nonisolated(unsafe) let tapProxy = proxy
    let passThrough = MainActor.assumeIsolated {
        app.handle(type, event: event) { $0.tapPostEvent(tapProxy) }
    }
    return passThrough ? Unmanaged.passUnretained(event) : nil
}
