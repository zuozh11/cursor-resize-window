import AppKit

struct ShadowCursorAppearance {
    let image: NSImage
    let hotSpot: CGPoint

    init(image: NSImage, hotSpot: CGPoint, scale: CGFloat) {
        let scale = scale.isFinite && scale >= 1 ? scale : 1
        // Copy before resizing: NSCursor owns the original, potentially shared image.
        self.image = image.copy() as! NSImage
        self.image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        self.hotSpot = CGPoint(x: hotSpot.x * scale, y: hotSpot.y * scale)
    }
}

@MainActor
final class DragFeedbackOverlay {
    private static let dotSize: CGFloat = 12

    private let dotPanel: NSPanel
    private let cursorPanel: NSPanel
    private let dotView: NSView
    private let cursorImageView: NSImageView
    private let regionPanel: NSPanel
    private let regionView: ResizeRegionPreviewView

    init() {
        dotPanel = Self.makePanel(
            frame: NSRect(
                x: 0,
                y: 0,
                width: Self.dotSize,
                height: Self.dotSize
            )
        )

        dotView = NSView(
            frame: NSRect(
                x: 0,
                y: 0,
                width: Self.dotSize,
                height: Self.dotSize
            )
        )
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = Self.dotSize / 2
        dotView.layer?.backgroundColor = NSColor.systemRed.cgColor
        dotView.layer?.borderColor = NSColor.white.cgColor
        dotView.layer?.borderWidth = 2
        dotPanel.contentView = dotView

        cursorPanel = Self.makePanel(frame: .zero)
        cursorImageView = NSImageView(frame: .zero)
        cursorPanel.contentView = cursorImageView

        regionPanel = Self.makePanel(frame: .zero)
        regionView = ResizeRegionPreviewView(frame: .zero)
        regionPanel.contentView = regionView
    }

    func begin(at point: CGPoint, windowFrame: CGRect, target: ResizeTarget) {
        showPointer(at: point)
        regionView.target = target
        updateRegionFrame(windowFrame)
        regionPanel.orderFrontRegardless()
    }

    func update(at point: CGPoint, windowFrame: CGRect) {
        showPointer(at: point)
        updateRegionFrame(windowFrame)
    }

    func showPointer(at point: CGPoint) {
        guard let appKitPoint = appKitPoint(from: point) else {
            hideDot()
            return
        }

        dotPanel.setFrame(
            NSRect(
                x: point.x - Self.dotSize / 2,
                y: appKitPoint.y - Self.dotSize / 2,
                width: Self.dotSize,
                height: Self.dotSize
            ),
            display: false
        )

        if !dotPanel.isVisible {
            dotPanel.orderFrontRegardless()
        }
    }

    func showShadowCursor(at point: CGPoint, image: NSImage, hotSpot: CGPoint) {
        guard let appKitPoint = appKitPoint(from: point) else {
            hideShadowCursor()
            return
        }

        cursorImageView.image = image
        cursorImageView.imageScaling = .scaleNone
        cursorImageView.frame = NSRect(origin: .zero, size: image.size)
        cursorPanel.setFrame(
            NSRect(
                x: point.x - hotSpot.x,
                y: appKitPoint.y - image.size.height + hotSpot.y,
                width: image.size.width,
                height: image.size.height
            ),
            display: false
        )

        if !cursorPanel.isVisible {
            cursorPanel.orderFrontRegardless()
        }
    }

    func hide(keepingShadowCursor: Bool = false) {
        if regionPanel.isVisible {
            regionPanel.orderOut(nil)
        }
        if dotPanel.isVisible {
            dotPanel.orderOut(nil)
        }
        if !keepingShadowCursor {
            hideShadowCursor()
        }
    }

    func hideShadowCursor() {
        if cursorPanel.isVisible {
            cursorPanel.orderOut(nil)
        }
    }

    private func hideDot() {
        if dotPanel.isVisible {
            dotPanel.orderOut(nil)
        }
    }

    func updateRegionFrame(_ windowFrame: CGRect) {
        guard let regionFrame = appKitFrame(from: windowFrame) else {
            return
        }

        regionPanel.setFrame(regionFrame, display: true)
    }

    private func appKitFrame(from frame: CGRect) -> NSRect? {
        guard let primaryScreen = NSScreen.screens.first else {
            return nil
        }

        return NSRect(
            x: frame.minX,
            y: primaryScreen.frame.maxY - frame.maxY,
            width: frame.width,
            height: frame.height
        )
    }

    private func appKitPoint(from point: CGPoint) -> CGPoint? {
        guard let primaryScreen = NSScreen.screens.first else {
            return nil
        }

        return CGPoint(x: point.x, y: primaryScreen.frame.maxY - point.y)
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
        panel.level = .screenSaver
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
