#if os(macOS)
import AppKit
import CoreText

/// The size of a terminal's cells and where its text sits in them, in pixels.
struct CellMetrics: Equatable {
    var width: Int
    var height: Int
    /// From the top of the cell to the line the text stands on.
    var baseline: Int
    var underline: Int
    var line: Int

    /// Worked out from the font alone, so what fits an area is known before
    /// any terminal is shown in it.
    init(font: CTFont) {
        var letter: UniChar = 0x4D, glyph = CGGlyph(0), advance = CGSize.zero
        CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1)
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
        let ascent = CTFontGetAscent(font), leading = CTFontGetLeading(font)
        width = max(1, Int(advance.width.rounded()))
        height = max(1, Int((ascent + CTFontGetDescent(font) + leading).rounded(.up)))
        baseline = Int((ascent + leading / 2).rounded(.up))
        line = max(1, Int(CTFontGetUnderlineThickness(font).rounded()))
        underline = min(height - line, baseline + max(1, Int(-CTFontGetUnderlinePosition(font).rounded())))
    }
}

/// Characters drawn once and kept, for every terminal with the same font at
/// the same scale: how much of each pixel they cover, or for an emoji its
/// colors.
@MainActor
final class GlyphAtlas {
    /// Where a drawn character is among `pixels`, and in its cell.
    struct Entry {
        var offset: UInt32 = 0
        var width: UInt16 = 0, height: UInt16 = 0
        var left: Int16 = 0, top: Int16 = 0
        var isColor = false
    }

    struct Style: OptionSet, Hashable {
        /// 1 for bold, 2 for italic, 3 for both.
        let rawValue: UInt8
    }

    let metrics: CellMetrics
    let scale: CGFloat
    /// Counted up when what was drawn is thrown away: rows made of it are
    /// made again.
    private(set) var generation = 0
    /// One after the other: a byte for each pixel of a character, four of an
    /// emoji's.
    private(set) var pixels: [UInt8] = []

    private let fonts: [CTFont]
    /// Looked for when a character first needs it: that takes some time.
    private lazy var wideFont = WideGlyphs.shared.fallbackFont(forPointSize: CTFontGetSize(fonts[0]))
    /// Room around the cell for what reaches out of it: the marks over a
    /// Vietnamese capital, a slanted letter's end.
    private let margin: Int
    private var single: [UInt64: Entry] = [:]
    private var clusters: [String: Entry] = [:]
    /// Thousands of characters. Past it they are thrown away and begun anew.
    private static let largest = 4 * 1024 * 1024
    private static var shared: [String: WeakAtlas] = [:]
    private struct WeakAtlas { weak var atlas: GlyphAtlas? }

    static func shared(font: NSFont, scale: CGFloat) -> GlyphAtlas {
        let key = "\(font.fontName) \(font.pointSize) \(scale)"
        if let atlas = shared[key]?.atlas { return atlas }
        let atlas = GlyphAtlas(font: font, scale: scale)
        shared[key] = WeakAtlas(atlas: atlas)
        return atlas
    }

    static func pixelFont(_ font: NSFont, scale: CGFloat) -> CTFont {
        // Copied, not made by its name: the system's own font has none that
        // may be asked for.
        CTFontCreateCopyWithAttributes(font as CTFont, font.pointSize * scale, nil, nil)
    }

    private init(font: NSFont, scale: CGFloat) {
        self.scale = scale
        let regular = Self.pixelFont(font, scale: scale)
        let size = CTFontGetSize(regular)
        let bold = CTFontCreateCopyWithSymbolicTraits(regular, size, nil, .traitBold, .traitBold) ?? regular
        let italic = CTFontCreateCopyWithSymbolicTraits(regular, size, nil, .traitItalic, .traitItalic) ?? regular
        fonts = [regular, bold, italic, CTFontCreateCopyWithSymbolicTraits(bold, size, nil, .traitItalic, .traitItalic) ?? bold]
        metrics = CellMetrics(font: regular)
        margin = max(2, metrics.height / 3)
    }

    /// One character. The common case: no string is made to look it up.
    func entry(for scalar: UInt32, style: Style, columns: Int) -> Entry {
        let key = UInt64(scalar) | UInt64(style.rawValue) << 32 | UInt64(columns) << 40
        if let entry = single[key] { return entry }
        guard let character = Unicode.Scalar(scalar) else { return Entry() }
        let entry = drawn(String(Character(character)), style: style, columns: columns)
        single[key] = entry
        return entry
    }

    /// Several that make one: a letter and its marks, a flag.
    func entry(for cluster: String, style: Style, columns: Int) -> Entry {
        let key = "\(style.rawValue)\(columns)\(cluster)"
        if let entry = clusters[key] { return entry }
        let entry = drawn(cluster, style: style, columns: columns)
        clusters[key] = entry
        return entry
    }

    private func drawn(_ text: String, style: Style, columns: Int) -> Entry {
        if pixels.count > Self.largest {
            pixels.removeAll()
            single.removeAll(keepingCapacity: true)
            clusters.removeAll(keepingCapacity: true)
            generation += 1
        }
        if columns == 1, text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first?.value, let entry = boxLines(scalar) { return entry }
        return draw(text, style: style, columns: columns)
    }

    /// Keeps what has ink of a picture of the cell and the room around it.
    private func keep(_ picture: [UInt8], width: Int, height: Int, isColor: Bool) -> Entry {
        let pixelBytes = isColor ? 4 : 1
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            for x in 0..<width where picture[(y * width + x) * pixelBytes + pixelBytes - 1] != 0 {
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = y
            }
        }
        guard right >= left else { return Entry() }
        // An emoji's are read four bytes at a time.
        while pixels.count % 4 != 0 { pixels.append(0) }
        let offset = pixels.count
        for y in top...bottom { pixels += picture[(y * width + left) * pixelBytes..<(y * width + right + 1) * pixelBytes] }
        return Entry(
            offset: UInt32(offset), width: UInt16(right - left + 1), height: UInt16(bottom - top + 1), left: Int16(left - margin),
            top: Int16(top - margin), isColor: isColor)
    }

    private func draw(_ text: String, style: Style, columns: Int) -> Entry {
        var font = fonts[Int(style.rawValue & 3)]
        var isSquare = false
        // Japanese, Chinese and Korean at the size of their two cells.
        if columns == 2, let first = text.unicodeScalars.first, WideGlyphs.shared.isWide(first), let wideFont {
            font = wideFont
            isSquare = true
        }
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return Entry() }
        let line = CTLineCreateWithAttributedString(string)
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        let isColor = runs.contains { run in
            guard let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] else { return false }
            return CTFontGetSymbolicTraits(used as! CTFont).contains(.traitColorGlyphs)
        }
        let slot = columns * metrics.width
        let width = slot + 2 * margin, height = metrics.height + 2 * margin
        let pixelBytes = isColor ? 4 : 1, rowBytes = width * pixelBytes
        var pixels = [UInt8](repeating: 0, count: rowBytes * height)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            let space = isColor ? CGColorSpace(name: CGColorSpace.sRGB)! : CGColorSpaceCreateDeviceGray()
            let info =
                isColor
                ? CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue : CGImageAlphaInfo.none.rawValue
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes, space: space,
                    bitmapInfo: info)
            else { return false }
            context.setAllowsFontSmoothing(false)
            context.setFillColor(gray: 1, alpha: 1)
            var x = CGFloat(margin)
            let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
            // Wider than its cells, as some symbols of other fonts are: made
            // to fit. Narrower in a square, or an emoji: in the middle.
            if advance > Double(slot) * 1.02 {
                let ratio = Double(slot) / advance
                context.translateBy(x: x, y: CGFloat(margin + metrics.height - metrics.baseline))
                context.scaleBy(x: ratio, y: ratio)
                context.textPosition = .zero
            } else {
                if isSquare || isColor { x += (Double(slot) - advance) / 2 }
                context.textPosition = CGPoint(x: x, y: CGFloat(margin + metrics.height - metrics.baseline))
            }
            CTLineDraw(line, context)
            return true
        }
        return isDrawn ? keep(pixels, width: width, height: height, isColor: isColor) : Entry()
    }

    // MARK: Lines

    /// What reaches up, right, down and left from the middle of each
    /// character of U+2500 to U+257F: 1 a light line, 2 a heavy, 3 a double.
    /// Those with none are drawn another way.
    private static let arms = """
        0101 0202 1010 2020 0000 0000 0000 0000 0000 0000 0000 0000 0110 0210 0120 0220
        0011 0012 0021 0022 1100 1200 2100 2200 1001 1002 2001 2002 1110 1210 2110 1120
        2120 2210 1220 2220 1011 1012 2011 1021 2021 2012 1022 2022 0111 0112 0211 0212
        0121 0122 0221 0222 1101 1102 1201 1202 2101 2102 2201 2202 1111 1112 1211 1212
        2111 1121 2121 2112 2211 1122 1221 2212 1222 2122 2221 2222 0000 0000 0000 0000
        0303 3030 0310 0130 0330 0013 0031 0033 1300 3100 3300 1003 3001 3003 1310 3130
        3330 1013 3031 3033 0313 0131 0333 1303 3101 3303 1313 3131 3333 0000 0000 0000
        0000 0000 0000 0000 0001 1000 0100 0010 0002 2000 0200 0020 0201 1020 0102 2010
        """.split(whereSeparator: \.isWhitespace).map { $0.utf8.map { Int($0) - 48 } }

    /// Lines, corners and crossings, drawn here and not from a font so that
    /// they meet from one cell to the next. Nil for any other character.
    /// How the arms join is after Ghostty's `box.zig` (MIT).
    private func boxLines(_ scalar: UInt32) -> Entry? {
        guard (0x2500...0x257F).contains(scalar) else { return nil }
        let w = metrics.width, h = metrics.height, light = max(metrics.line, (w + 4) / 8), heavy = light * 2
        let width = w + 2 * margin, height = h + 2 * margin
        var picture = [UInt8](repeating: 0, count: width * height)
        func box(_ left: Int, _ top: Int, _ right: Int, _ bottom: Int) {
            for y in max(0, top)..<max(0, top, min(h, bottom)) {
                for x in max(0, left)..<max(0, left, min(w, right)) { picture[(y + margin) * width + x + margin] = 255 }
            }
        }
        let dashes: [UInt32: (count: Int, isHeavy: Bool, isUpright: Bool)] = [
            0x2504: (3, false, false), 0x2505: (3, true, false), 0x2506: (3, false, true), 0x2507: (3, true, true), 0x2508: (4, false, false),
            0x2509: (4, true, false), 0x250A: (4, false, true), 0x250B: (4, true, true), 0x254C: (2, false, false), 0x254D: (2, true, false),
            0x254E: (2, false, true), 0x254F: (2, true, true),
        ]
        if let dash = dashes[scalar] {
            let thick = dash.isHeavy ? heavy : light, length = dash.isUpright ? h : w, gap = max(1, length / dash.count / 3)
            for index in 0..<dash.count {
                let from = length * index / dash.count + gap / 2, to = length * (index + 1) / dash.count - (gap - gap / 2)
                if dash.isUpright { box((w - thick) / 2, from, (w - thick) / 2 + thick, to) } else { box(from, (h - thick) / 2, to, (h - thick) / 2 + thick) }
            }
            return keep(picture, width: width, height: height, isColor: false)
        }
        if (0x256D...0x2570).contains(scalar) {
            // Round corners: a quarter of a circle, and straight on to the edges.
            let toRight = scalar == 0x256D || scalar == 0x2570, toBottom = scalar == 0x256D || scalar == 0x256E
            let middle = CGPoint(x: Double((w - light) / 2) + Double(light) / 2, y: Double((h - light) / 2) + Double(light) / 2)
            let radius = Double(min(w, h)) / 2, across = toRight ? 1.0 : -1.0
            picture.withUnsafeMutableBytes { buffer in
                guard
                    let context = CGContext(
                        data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
                else { return }
                // From the top left, as the rest is.
                context.translateBy(x: CGFloat(margin), y: CGFloat(margin + h))
                context.scaleBy(x: 1, y: -1)
                context.clip(to: CGRect(x: 0, y: 0, width: w, height: h))
                context.setStrokeColor(gray: 1, alpha: 1)
                context.setLineWidth(CGFloat(light))
                context.move(to: CGPoint(x: middle.x, y: toBottom ? Double(h) : 0))
                context.addArc(
                    tangent1End: middle, tangent2End: CGPoint(x: middle.x + across * radius, y: middle.y), radius: radius)
                context.addLine(to: CGPoint(x: toRight ? Double(w) : 0, y: middle.y))
                context.strokePath()
            }
            return keep(picture, width: width, height: height, isColor: false)
        }
        let arm = Self.arms[Int(scalar - 0x2500)]
        guard arm != [0, 0, 0, 0] else { return nil }
        let (up, right, down, left) = (arm[0], arm[1], arm[2], arm[3])
        // The lines' edges: across (rows) and upright (columns).
        let rowLight = (h - light) / 2, rowLightEnd = rowLight + light, rowHeavy = (h - heavy) / 2, rowHeavyEnd = rowHeavy + heavy
        let rowDouble = rowLight - light, rowDoubleEnd = rowLightEnd + light
        let columnLight = (w - light) / 2, columnLightEnd = columnLight + light, columnHeavy = (w - heavy) / 2, columnHeavyEnd = columnHeavy + heavy
        let columnDouble = columnLight - light, columnDoubleEnd = columnLightEnd + light
        /// How far an arm goes past the middle: to the far or the near edge of what crosses it.
        func reach(_ a: Int, _ b: Int, _ own: Int, _ opposite: Int, heavy: Int, double: Int, far: Int, near: Int) -> Int {
            if a == 2 || b == 2 { return heavy }
            if a != b || own == opposite { return a == 3 || b == 3 ? double : far }
            return a == 0 ? far : near
        }
        let upEnd = reach(left, right, down, up, heavy: rowHeavyEnd, double: rowDoubleEnd, far: rowLightEnd, near: rowLight)
        let downStart = reach(left, right, up, down, heavy: rowHeavy, double: rowDouble, far: rowLight, near: rowLightEnd)
        let leftEnd = reach(up, down, left, right, heavy: columnHeavyEnd, double: columnDoubleEnd, far: columnLightEnd, near: columnLight)
        let rightStart = reach(up, down, right, left, heavy: columnHeavy, double: columnDouble, far: columnLight, near: columnLightEnd)
        switch up {
        case 1: box(columnLight, 0, columnLightEnd, upEnd)
        case 2: box(columnHeavy, 0, columnHeavyEnd, upEnd)
        case 3:
            box(columnDouble, 0, columnLight, left == 3 ? rowLight : upEnd)
            box(columnLightEnd, 0, columnDoubleEnd, right == 3 ? rowLight : upEnd)
        default: break
        }
        switch right {
        case 1: box(rightStart, rowLight, w, rowLightEnd)
        case 2: box(rightStart, rowHeavy, w, rowHeavyEnd)
        case 3:
            box(up == 3 ? columnLightEnd : rightStart, rowDouble, w, rowLight)
            box(down == 3 ? columnLightEnd : rightStart, rowLightEnd, w, rowDoubleEnd)
        default: break
        }
        switch down {
        case 1: box(columnLight, downStart, columnLightEnd, h)
        case 2: box(columnHeavy, downStart, columnHeavyEnd, h)
        case 3:
            box(columnDouble, left == 3 ? rowLightEnd : downStart, columnLight, h)
            box(columnLightEnd, right == 3 ? rowLightEnd : downStart, columnDoubleEnd, h)
        default: break
        }
        switch left {
        case 1: box(0, rowLight, leftEnd, rowLightEnd)
        case 2: box(0, rowHeavy, leftEnd, rowHeavyEnd)
        case 3:
            box(0, rowDouble, up == 3 ? columnLight : leftEnd, rowLight)
            box(0, rowLightEnd, down == 3 ? columnLight : leftEnd, rowDoubleEnd)
        default: break
        }
        return keep(picture, width: width, height: height, isColor: false)
    }
}
#endif
