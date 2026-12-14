import AppKit

@MainActor
final class DragFeedbackOverlay {
    private let panel = makePanel(frame: .zero)
    private let view = ResizeRegionPreviewView(frame: .zero)

    init() {
        panel.contentView = view
        panel.setAccessibilityElement(false)
    }

    func show(_ target: ResizeTarget, frame: CGRect) {
        guard let top = NSScreen.screens.first?.frame.maxY else { return }
        var rect = frame
        rect.origin.y = top - frame.maxY
        if view.target != target { view.target = target }
        if panel.frame != rect { panel.setFrame(rect, display: false) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
    }

    private static func makePanel(frame: NSRect) -> NSPanel {
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary
        ]
        return panel
    }
}

private final class ResizeRegionPreviewView: NSView {
    var target: ResizeTarget = .move {
        didSet {
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let center = ResizeTarget.move.region(in: bounds)
        NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        NSRect(x: center.minX, y: bounds.minY, width: center.width, height: bounds.height).fill()
        NSRect(x: bounds.minX, y: center.minY, width: bounds.width, height: center.height).fill()

        NSColor.systemRed.withAlphaComponent(0.28).setFill()
        target.region(in: bounds).fill()

        let grid = NSBezierPath()
        grid.lineWidth = 1
        for x in [center.minX, center.maxX] {
            grid.move(to: NSPoint(x: x, y: bounds.minY))
            grid.line(to: NSPoint(x: x, y: bounds.maxY))
        }
        for y in [center.minY, center.maxY] {
            grid.move(to: NSPoint(x: bounds.minX, y: y))
            grid.line(to: NSPoint(x: bounds.maxX, y: y))
        }
        NSColor.white.withAlphaComponent(0.72).setStroke()
        grid.stroke()

        let border = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        NSColor.controlAccentColor.withAlphaComponent(0.9).setStroke()
        border.stroke()
    }
}
