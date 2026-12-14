import ApplicationServices
import Foundation

extension AXUIElement {
    func attributes(_ names: [String]) -> [AnyObject]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(self, names as CFArray, [], &values) == .success,
              let result = values as? [AnyObject], result.count == names.count else { return nil }
        return result
    }

    func element(_ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    func canSet(_ attribute: String) -> Bool {
        var flag = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(self, attribute as CFString, &flag) == .success && flag.boolValue
    }

    static func rect(_ values: [AnyObject]) -> CGRect? {
        var frame = CGRect.zero
        guard CFGetTypeID(values[0]) == AXValueGetTypeID(), CFGetTypeID(values[1]) == AXValueGetTypeID(),
              AXValueGetValue(values[0] as! AXValue, .cgPoint, &frame.origin),
              AXValueGetValue(values[1] as! AXValue, .cgSize, &frame.size),
              frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.width.isFinite, frame.height.isFinite, !frame.isEmpty else { return nil }
        return frame
    }

    var frame: CGRect? {
        attributes([kAXPositionAttribute, kAXSizeAttribute]).flatMap(Self.rect)
    }

    func applicationWithEnhancedUI() -> AXUIElement? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(self, &pid) == .success else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXEnhancedUserInterface" as CFString, &value) == .success,
              value as? Bool == true else { return nil }
        return app
    }

    // A timed-out AX message may still take effect. Read back the window even
    // on failure instead of inferring the result from the setter's status.
    func setPosition(_ point: CGPoint) -> CGRect? {
        var value = point
        guard let position = AXValueCreate(.cgPoint, &value) else { return nil }
        AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, position)
        return frame
    }

    func setSize(_ size: CGSize) -> CGRect? {
        var value = size
        guard let dimensions = AXValueCreate(.cgSize, &value) else { return nil }
        AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, dimensions)
        return frame
    }
}

struct AXWindow {
    let element: AXUIElement
    let frame: CGRect

    static func hit(at point: CGPoint, in root: AXUIElement = AXUIElementCreateSystemWide()) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &hit) == .success
        else { return nil }
        return hit
    }

    init?(hit: AXUIElement, at point: CGPoint) {
        // AXWindow reaches through nested web views. Matching on bounds or PID alone
        // can select a companion window with exactly the same rectangle.
        let window = hit.element(kAXWindowAttribute) ?? hit.element(kAXTopLevelUIElementAttribute) ?? hit
        guard let values = window.attributes([
            kAXPositionAttribute, kAXSizeAttribute, kAXRoleAttribute, kAXSubroleAttribute,
            "AXFullScreen", kAXMinimizedAttribute, kAXModalAttribute, "AXSheets"
        ]), let frame = AXUIElement.rect(values), frame.contains(point),
           values[2] as? String == kAXWindowRole, values[3] as? String == kAXStandardWindowSubrole,
           values[4] as? Bool != true, values[5] as? Bool != true, values[6] as? Bool != true,
           (values[7] as? [AnyObject] ?? []).isEmpty,
           window.canSet(kAXPositionAttribute) else { return nil }
        element = window
        self.frame = frame
    }
}
