import AgentTermCore
import CoreGraphics

/// Lines, blocks and arrows that have to meet across cells, drawn to the pixel: core/desktop says
/// what to draw. A font's own leave gaps wherever a cell is not exactly as it was designed.
@MainActor
struct Boxes {
    /// What the core is given to draw with.
    private final class Pen {
        let context: CGContext
        let color: (UInt32) -> CGColor

        init(_ context: CGContext, _ color: @escaping (UInt32) -> CGColor) {
            (self.context, self.color) = (context, color)
        }

        static func of(_ given: UnsafeMutableRawPointer?) -> Pen? {
            given.map { Unmanaged<Pen>.fromOpaque($0).takeUnretainedValue() }
        }

        func stroke(_ width: Float, _ color: UInt32, path: (CGContext) -> Void) {
            context.setStrokeColor(self.color(color))
            context.setLineWidth(CGFloat(width))
            context.beginPath()
            path(context)
            context.strokePath()
        }
    }

    private let pen: Pen
    private let scale: CGFloat

    /// `color` makes one of a `0xAARRGGBB`.
    init(context: CGContext, scale: CGFloat, color: @escaping (UInt32) -> CGColor) {
        pen = Pen(context, color)
        self.scale = scale
    }

    /// `cell` is in pixels. False for a character that a font is to draw.
    func draw(_ codepoint: UInt32, in cell: CGRect, _ color: UInt32) -> Bool {
        // The core keeps none of it.
        withExtendedLifetime(pen) {
            var canvas = ATCanvas(
                context: Unmanaged.passUnretained(pen).toOpaque(),
                fill: { given, x, y, width, height, color in
                    guard let pen = Pen.of(given) else { return }
                    pen.context.setFillColor(pen.color(color))
                    pen.context.fill(CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height)))
                },
                line: { given, from, to, width, color in
                    Pen.of(given)?.stroke(width, color) { path in
                        path.move(to: from.point)
                        path.addLine(to: to.point)
                    }
                },
                curve: { given, from, by, to, width, color in
                    Pen.of(given)?.stroke(width, color) { path in
                        let radius = max(abs(to.x - from.x), abs(to.y - from.y))
                        path.move(to: from.point)
                        path.addArc(tangent1End: by.point, tangent2End: to.point, radius: CGFloat(radius))
                    }
                },
                shape: { given, points, count, color in
                    guard let pen = Pen.of(given) else { return }
                    pen.context.setFillColor(pen.color(color))
                    pen.context.beginPath()
                    pen.context.addLines(between: UnsafeBufferPointer(start: points, count: count).map(\.point))
                    pen.context.fillPath()
                })
            return at_box(
                &canvas, codepoint, Float(cell.minX), Float(cell.minY), Float(cell.width), Float(cell.height), color,
                Float(scale))
        }
    }
}

extension ATPoint {
    fileprivate var point: CGPoint { CGPoint(x: CGFloat(x), y: CGFloat(y)) }
}
