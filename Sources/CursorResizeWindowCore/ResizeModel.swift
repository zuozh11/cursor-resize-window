import CoreGraphics

/// Quartz coordinates, with the origin at the top left.
struct ResizeTarget: Hashable, CaseIterable {
    enum Band: Int {
        case start = -1, middle = 0, end = 1

        private static let margin: CGFloat = 3.0 / 8.0

        static func at(_ fraction: CGFloat) -> Band {
            if fraction < margin { return .start }
            if fraction > 1 - margin { return .end }
            return .middle
        }

        func range(_ length: CGFloat) -> Range<CGFloat> {
            let inset = length * Self.margin
            switch self {
            case .start: return 0..<inset
            case .middle: return inset..<(length - inset)
            case .end: return (length - inset)..<length
            }
        }

        func anchor(min: CGFloat, max: CGFloat, inset: CGFloat, pointer: CGFloat) -> CGFloat {
            switch self {
            case .start: return min + inset
            case .middle: return pointer
            case .end: return max - inset
            }
        }
    }

    let column: Band
    let row: Band

    static let leftTop = Self(column: .start, row: .start)
    static let top = Self(column: .middle, row: .start)
    static let rightTop = Self(column: .end, row: .start)
    static let left = Self(column: .start, row: .middle)
    static let move = Self(column: .middle, row: .middle)
    static let right = Self(column: .end, row: .middle)
    static let leftBottom = Self(column: .start, row: .end)
    static let bottom = Self(column: .middle, row: .end)
    static let rightBottom = Self(column: .end, row: .end)

    static let allCases: [Self] = [
        .leftTop, .top, .rightTop, .left, .move, .right, .leftBottom, .bottom, .rightBottom
    ]

    static func from(point: CGPoint, frame: CGRect) -> Self {
        Self(
            column: .at((point.x - frame.minX) / frame.width),
            row: .at((point.y - frame.minY) / frame.height)
        )
    }

    func region(in bounds: CGRect) -> CGRect {
        let x = column.range(bounds.width)
        let y = row.range(bounds.height)
        return CGRect(
            x: bounds.minX + x.lowerBound, y: bounds.minY + y.lowerBound,
            width: x.upperBound - x.lowerBound, height: y.upperBound - y.lowerBound
        )
    }

    func applying(dx: CGFloat, dy: CGFloat, to frame: CGRect) -> CGRect {
        if self == .move { return frame.offsetBy(dx: dx, dy: dy) }
        let width = max(1, frame.width + dx * CGFloat(column.rawValue))
        let height = max(1, frame.height + dy * CGFloat(row.rawValue))
        return CGRect(
            x: column == .start ? frame.maxX - width : frame.minX,
            y: row == .start ? frame.maxY - height : frame.minY,
            width: width, height: height
        )
    }

    var anchorInset: CGFloat {
        column != .middle && row != .middle ? 5 : 2
    }

    func lockAxes(of point: CGPoint, at anchor: CGPoint) -> CGPoint {
        if self == .move { return point }
        return CGPoint(
            x: column == .middle ? anchor.x : point.x,
            y: row == .middle ? anchor.y : point.y
        )
    }
}

struct NativeDragMapping: Equatable {
    static let defaultTitleBarYOffset: CGFloat = 3
    private static let windowDisplayInset: CGFloat = 8

    let anchor: CGPoint
    let target: ResizeTarget
    private let pointer: CGPoint
    private let offset: CGPoint

    init(
        pointer: CGPoint,
        frame: CGRect,
        target: ResizeTarget,
        titleBarYOffset: CGFloat = NativeDragMapping.defaultTitleBarYOffset,
        moveAnchor: CGPoint? = nil
    ) {
        self.target = target
        self.pointer = pointer
        if target == .move {
            anchor = moveAnchor ?? CGPoint(x: pointer.x, y: frame.minY + titleBarYOffset)
        } else {
            let inset = target.anchorInset
            anchor = CGPoint(
                x: target.column.anchor(min: frame.minX, max: frame.maxX, inset: inset, pointer: pointer.x),
                y: target.row.anchor(min: frame.minY, max: frame.maxY, inset: inset, pointer: pointer.y)
            )
        }
        offset = CGPoint(x: anchor.x - pointer.x, y: anchor.y - pointer.y)
    }

    /// Try a different title-bar location only before sending mouse-down.
    /// A known but off-screen gap needs a verified background on the same window.
    static func move(
        pointer: CGPoint, frame: CGRect, displays: [CGRect], gap: CGPoint?,
        fallbackOffset: @autoclosure () -> CGFloat,
        isBackground: (CGPoint) -> Bool
    ) -> Self? {
        if let gap, frame.contains(gap) {
            let preferred = Self(pointer: pointer, frame: frame, target: .move, moveAnchor: gap)
            if preferred.isClickable(in: displays) { return preferred }
        }
        let fallback = Self(pointer: pointer, frame: frame, target: .move, titleBarYOffset: fallbackOffset())
        guard frame.contains(fallback.anchor), fallback.isClickable(in: displays),
              gap == nil || isBackground(fallback.anchor) else { return nil }
        return fallback
    }

    func translate(_ point: CGPoint) -> CGPoint {
        let translated = CGPoint(x: point.x + offset.x, y: point.y + offset.y)
        return target.lockAxes(of: translated, at: anchor)
    }

    func visiblePointer(for translatedPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: translatedPoint.x - offset.x,
            y: translatedPoint.y - offset.y
        )
    }

    func isInWarpedCoordinateSpace(_ point: CGPoint) -> Bool {
        squaredDistance(from: point, to: anchor) <= squaredDistance(from: point, to: pointer)
    }

    func translate(_ point: CGPoint, constrainedTo bounds: CGRect) -> CGPoint {
        constrainResizePointer(translate(point), to: bounds)
    }

    func constrainWarpedPointer(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
        constrainResizePointer(target.lockAxes(of: point, at: anchor), to: bounds)
    }

    private func constrainResizePointer(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
        // A window can start closer than 8 pt to an edge. Include its starting
        // anchor on each axis so the first event never snaps it backwards.
        let inset = Self.windowDisplayInset + target.anchorInset
        let left = min(anchor.x, bounds.minX + inset)
        let right = max(anchor.x, bounds.maxX - inset)
        let top = min(anchor.y, bounds.minY + inset)
        let bottom = max(anchor.y, bounds.maxY - inset)
        return CGPoint(x: min(max(point.x, left), right), y: min(max(point.y, top), bottom))
    }

    func translate(_ point: CGPoint, constrainedToAny bounds: [CGRect]) -> CGPoint {
        constrain(translate(point), toAny: bounds)
    }

    func constrain(_ point: CGPoint, toAny bounds: [CGRect]) -> CGPoint {
        guard !bounds.contains(where: { $0.contains(point) }) else {
            return point
        }

        return bounds
            .map { bounds in
                CGPoint(
                    x: min(max(point.x, bounds.minX), bounds.maxX),
                    y: min(max(point.y, bounds.minY), bounds.maxY)
                )
            }
            .min { lhs, rhs in
                squaredDistance(from: point, to: lhs) < squaredDistance(from: point, to: rhs)
            } ?? point
    }

    private func squaredDistance(from lhs: CGPoint, to rhs: CGPoint) -> CGFloat {
        let dx = lhs.x - rhs.x
        let dy = lhs.y - rhs.y
        return dx * dx + dy * dy
    }

    func clickableDisplay(in bounds: [CGRect]) -> CGRect? {
        bounds.first { $0.contains(pointer) && $0.contains(anchor) }
    }

    func isClickable(in bounds: [CGRect]) -> Bool {
        clickableDisplay(in: bounds) != nil
    }
}
