import CoreGraphics

/// Quartz coordinates, with the origin at the top left.
struct ResizeTarget: Equatable, Sendable {
    enum Band: Int {
        case start = -1, middle = 0, end = 1

        private static let margin: CGFloat = 3.0 / 8.0

        static func at(_ fraction: CGFloat) -> Band {
            if fraction < margin { return .start }
            if fraction >= 1 - margin { return .end }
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
    }

    let column: Band
    let row: Band

    static let move = Self(column: .middle, row: .middle)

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

    func anchored(size: CGSize, in frame: CGRect) -> CGRect {
        CGRect(
            x: column == .start ? frame.maxX - size.width : frame.minX,
            y: row == .start ? frame.maxY - size.height : frame.minY,
            width: size.width, height: size.height
        )
    }
}

/// All coordinates are in global Quartz points, including displays above the primary.
struct DragGeometry {
    let target: ResizeTarget
    let start: CGRect
    let press: CGPoint
    private let displays: [CGRect]
    private let top: CGFloat
    private let resizeLimits: CGRect

    // Keep fractional travel and size increments until the user reverses.
    private var previous = CGPoint.zero
    private(set) var requested: CGRect

    init(target: ResizeTarget, frame: CGRect, press: CGPoint, displays: [CGRect]) {
        self.target = target
        start = frame
        requested = frame
        self.press = press
        self.displays = displays
        top = displays.map(\.minY).min() ?? -.infinity
        // Keep the initial gap if a window already sits within 8 pt of an edge.
        let occupied = displays.filter { $0.intersects(frame) }
        resizeLimits = occupied.isEmpty ? .infinite : occupied.reduce(frame) {
            $0.union($1.insetBy(dx: 8, dy: 8))
        }
    }

    mutating func destination(at point: CGPoint, actual: CGRect) -> CGRect {
        let travel = CGPoint(x: (point.x - press.x).rounded(), y: (point.y - press.y).rounded())
        let dx = travel.x - previous.x
        let dy = travel.y - previous.y
        previous = travel
        if target == .move {
            requested = requested.offsetBy(dx: dx, dy: dy)
            // Retain travel through internal menu bars and gaps. Discard overshoot
            // at the outer top edge so reversing moves the window immediately.
            requested.origin.y = max(top, requested.minY)
            return reachable(requested)
        }

        // At a size limit, reverse from the accepted edge, without first
        // making the pointer travel back through the rejected distance.
        func dimension(_ wanted: CGFloat, _ accepted: CGFloat, _ delta: CGFloat) -> CGFloat {
            let reversing = (wanted - accepted) * delta < 0
            return max(1, (reversing ? accepted : wanted) + delta)
        }
        let size = CGSize(
            width: dimension(requested.width, actual.width, dx * CGFloat(target.column.rawValue)),
            height: dimension(requested.height, actual.height, dy * CGFloat(target.row.rawValue))
        )
        requested = target.anchored(size: size, in: start).intersection(resizeLimits)
        return requested
    }

    private func reachable(_ proposed: CGRect) -> CGRect {
        // Leave a grabbable part of the title bar on the nearest work area.
        var result = proposed
        var distance = CGFloat.infinity
        for screen in displays {
            let strip = min(64, proposed.width, screen.width)
            let x = min(max(proposed.minX, screen.minX + strip - proposed.width), screen.maxX - strip)
            let y = min(max(proposed.minY, screen.minY), screen.maxY - min(24, proposed.height))
            let delta = hypot(x - proposed.minX, y - proposed.minY)
            if delta < distance {
                result.origin = CGPoint(x: x, y: y)
                distance = delta
            }
        }
        return result
    }
}
