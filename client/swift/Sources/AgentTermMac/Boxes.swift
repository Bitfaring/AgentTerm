import CoreGraphics

/// Lines, blocks and arrows that have to meet across cells, drawn to the pixel, as
/// client/windows/src/boxes.rs does. A font's own leave gaps wherever a cell is not exactly as it
/// was designed. All sizes are in pixels.
struct Boxes {
    /// What each character of U+2500..U+2580 has going up, right, down and left, two bits each:
    /// nothing, a light line, a heavy or a double one. None for the dashed, round and slanted ones,
    /// which are drawn apart.
    // swift-format-ignore
    private static let arms: [UInt8] = [
        0x44, 0x88, 0x11, 0x22, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x14, 0x18, 0x24, 0x28,
        0x50, 0x90, 0x60, 0xA0, 0x05, 0x09, 0x06, 0x0A, 0x41, 0x81, 0x42, 0x82, 0x15, 0x19, 0x16, 0x25,
        0x26, 0x1A, 0x29, 0x2A, 0x51, 0x91, 0x52, 0x61, 0x62, 0x92, 0xA1, 0xA2, 0x54, 0x94, 0x58, 0x98,
        0x64, 0xA4, 0x68, 0xA8, 0x45, 0x85, 0x49, 0x89, 0x46, 0x86, 0x4A, 0x8A, 0x55, 0x95, 0x59, 0x99,
        0x56, 0x65, 0x66, 0x96, 0x5A, 0xA5, 0x69, 0x9A, 0xA9, 0xA6, 0x6A, 0xAA, 0x00, 0x00, 0x00, 0x00,
        0xCC, 0x33, 0x1C, 0x34, 0x3C, 0xD0, 0x70, 0xF0, 0x0D, 0x07, 0x0F, 0xC1, 0x43, 0xC3, 0x1D, 0x37,
        0x3F, 0xD1, 0x73, 0xF3, 0xDC, 0x74, 0xFC, 0xCD, 0x47, 0xCF, 0xDD, 0x77, 0xFF, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x40, 0x01, 0x04, 0x10, 0x80, 0x02, 0x08, 0x20, 0x48, 0x21, 0x84, 0x12,
    ]
    private static let heavy: UInt8 = 2
    private static let double: UInt8 = 3

    let context: CGContext
    let cell: CGRect
    let color: CGColor
    let light: CGFloat

    static func isDrawn(_ codepoint: UInt32) -> Bool {
        (0x2500...0x259F).contains(codepoint) || (0xE0B0...0xE0B3).contains(codepoint)
    }

    init(context: CGContext, cell: CGRect, color: CGColor, scale: CGFloat) {
        (self.context, self.cell, self.color) = (context, cell, color)
        light = max((scale * 1.1).rounded(), 1)
    }

    func draw(_ codepoint: UInt32) {
        context.setFillColor(color)
        context.setStrokeColor(color)
        context.setLineWidth(light)
        switch codepoint {
        case 0x2504...0x250B, 0x254C...0x254F: dashes(codepoint)
        case 0x256D...0x2570: arc(codepoint)
        case 0x2571...0x2573: slants(codepoint)
        case 0x2500...0x257F: lines(Self.arms[Int(codepoint - 0x2500)])
        case 0x2580...0x259F: blocks(codepoint)
        default: arrow(codepoint)
        }
    }

    private func fill(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        context.fill(CGRect(x: x, y: y, width: width, height: height))
    }

    /// The middle line of a cell, as thick as asked and on whole pixels.
    private func middle(_ start: CGFloat, _ size: CGFloat, _ thickness: CGFloat) -> CGFloat {
        (start + (size - thickness) / 2).rounded()
    }

    private func lines(_ arms: UInt8) {
        let (up, right, down, left) = (arms & 3, arms >> 2 & 3, arms >> 4 & 3, arms >> 6 & 3)
        arm(up, isLevel: false, isForward: false, before: left, after: right, opposite: down)
        arm(down, isLevel: false, isForward: true, before: left, after: right, opposite: up)
        arm(left, isLevel: true, isForward: false, before: up, after: down, opposite: right)
        arm(right, isLevel: true, isForward: true, before: up, after: down, opposite: left)
    }

    /// How thick a line of this weight is, and where it starts beside the light one in the middle.
    private func span(_ weight: UInt8) -> (offset: CGFloat, thick: CGFloat) {
        let thick = weight == Self.heavy ? light * 2 : light
        return (-((thick - light) / 2).rounded(), thick)
    }

    /// `before` and `after` are the arms across it, on the side of the lower and of the higher
    /// coordinate; `opposite` is the one it goes on in.
    private func arm(
        _ weight: UInt8, isLevel: Bool, isForward: Bool, before: UInt8, after: UInt8, opposite: UInt8
    ) {
        guard weight != 0 else { return }
        let (x, y) = (middle(cell.minX, cell.width, light), middle(cell.minY, cell.height, light))
        let (start, end) = isLevel ? (cell.minX, cell.maxX) : (cell.minY, cell.maxY)
        let (across, along) = isLevel ? (y, x) : (x, y)
        // From the edge of the cell up to and with a line `at` this far from the middle.
        func part(_ offset: CGFloat, _ thick: CGFloat, _ at: CGFloat, _ atThick: CGFloat) {
            let (from, until) = isForward ? (along + at, end) : (start, along + at + atThick)
            if isLevel {
                fill(from, across + offset, until - from, thick)
            } else {
                fill(across + offset, from, thick, until - from)
            }
        }
        let outward = isForward ? light : -light
        guard weight == Self.double else {
            let (offset, thick) = span(weight)
            let meets: (CGFloat, CGFloat)
            switch (before == Self.double, after == Self.double) {
            // Up to the near one of the two it meets, or through both.
            case (true, true): meets = (opposite == 0 ? outward : 0, light)
            case (false, false): meets = span(max(before, after))
            // Up to the far one, whose corner it is.
            default: meets = (-outward, light)
            }
            return part(offset, thick, meets.0, meets.1)
        }
        for (offset, near, far) in [(-light, before, after), (light, after, before)] {
            // Each of the two turns the corner by itself: inside with a line on its own side,
            // outside with one only on the other.
            let at: CGFloat =
                if near == Self.double { outward } else if near == 0, far == Self.double { -outward } else { 0 }
            part(offset, light, at, light)
        }
    }

    private func dashes(_ codepoint: UInt32) {
        let index = codepoint - 0x2504
        let count =
            switch codepoint {
            case 0x2504...0x2507: 3
            case 0x2508...0x250B: 4
            default: 2
            }
        let thick = index.isMultiple(of: 2) ? light : light * 2
        let isLevel = index & 2 == 0
        let step = (isLevel ? cell.width : cell.height) / CGFloat(count)
        let gap = max((step * 0.35).rounded(), 1)
        for i in 0..<count {
            let from = (CGFloat(i) * step + gap / 2).rounded()
            let size = max((step - gap).rounded(), 1)
            if isLevel {
                fill(cell.minX + from, middle(cell.minY, cell.height, thick), size, thick)
            } else {
                fill(middle(cell.minX, cell.width, thick), cell.minY + from, thick, size)
            }
        }
    }

    private func arc(_ codepoint: UInt32) {
        let x = middle(cell.minX, cell.width, light) + light / 2
        let y = middle(cell.minY, cell.height, light) + light / 2
        let isRight = codepoint == 0x256D || codepoint == 0x2570
        let isDown = codepoint == 0x256D || codepoint == 0x256E
        let side = CGPoint(x: isRight ? cell.maxX : cell.minX, y: y)
        let end = CGPoint(x: x, y: isDown ? cell.maxY : cell.minY)
        context.beginPath()
        context.move(to: end)
        context.addArc(
            tangent1End: CGPoint(x: x, y: y), tangent2End: side, radius: min(cell.width, cell.height) / 2 - light)
        context.addLine(to: side)
        context.strokePath()
    }

    private func slants(_ codepoint: UInt32) {
        context.beginPath()
        if codepoint != 0x2572 {
            context.move(to: CGPoint(x: cell.maxX, y: cell.minY))
            context.addLine(to: CGPoint(x: cell.minX, y: cell.maxY))
        }
        if codepoint != 0x2571 {
            context.move(to: CGPoint(x: cell.minX, y: cell.minY))
            context.addLine(to: CGPoint(x: cell.maxX, y: cell.maxY))
        }
        context.strokePath()
    }

    private func part(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        let (left, top) = ((cell.minX + cell.width * x).rounded(), (cell.minY + cell.height * y).rounded())
        let right = (cell.minX + cell.width * (x + width)).rounded()
        let bottom = (cell.minY + cell.height * (y + height)).rounded()
        fill(left, top, right - left, bottom - top)
    }

    private func blocks(_ codepoint: UInt32) {
        switch codepoint {
        case 0x2580: part(0, 0, 1, 0.5)
        case 0x2581...0x2588:
            let height = CGFloat(codepoint - 0x2580) / 8
            part(0, 1 - height, 1, height)
        case 0x2589...0x258F: part(0, 0, CGFloat(0x2590 - codepoint) / 8, 1)
        case 0x2590: part(0.5, 0, 0.5, 1)
        case 0x2591...0x2593:
            let shade = CGFloat(codepoint - 0x2590) * 0.25
            context.setFillColor(color.copy(alpha: color.alpha * shade) ?? color)
            context.fill(cell)
        case 0x2594: part(0, 0, 1, 0.125)
        case 0x2595: part(0.875, 0, 0.125, 1)
        default:
            // Which quarters are filled, from the lowest bit: upper left, upper right, lower left,
            // lower right.
            let quarters: [UInt8] = [
                0b0100, 0b1000, 0b0001, 0b1101, 0b1001, 0b0111, 0b1011, 0b0010, 0b0110, 0b1110,
            ]
            let filled = quarters[Int(codepoint - 0x2596)]
            for quarter in 0..<4 where filled >> quarter & 1 == 1 {
                part(CGFloat(quarter % 2) * 0.5, CGFloat(quarter / 2) * 0.5, 0.5, 0.5)
            }
        }
    }

    /// The separators of status lines (Powerline).
    private func arrow(_ codepoint: UInt32) {
        let isRight = codepoint < 0xE0B2
        let (base, tip) = isRight ? (cell.minX, cell.maxX) : (cell.maxX, cell.minX)
        context.beginPath()
        context.move(to: CGPoint(x: base, y: cell.minY))
        context.addLine(to: CGPoint(x: tip, y: cell.midY))
        context.addLine(to: CGPoint(x: base, y: cell.maxY))
        if codepoint.isMultiple(of: 2) { context.fillPath() } else { context.strokePath() }
    }
}
