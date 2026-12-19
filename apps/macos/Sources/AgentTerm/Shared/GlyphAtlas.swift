import CoreText
import Metal

#if canImport(AppKit)
    import AppKit
    typealias PlatformFont = NSFont
#else
    import UIKit
    typealias PlatformFont = UIFont
#endif

/// Cell geometry of the terminal font, in device pixels.
struct CellMetrics: Equatable {
    var width: Int
    var height: Int
    /// From the top of the cell to the baseline.
    var baseline: Int
    var underlineOffset: Int
    var lineThickness: Int
}

/// One rasterized cluster in an atlas.
struct GlyphEntry {
    var x: UInt16 = 0
    var y: UInt16 = 0
    var width: UInt16 = 0
    var height: UInt16 = 0
    /// From the cell's top-left corner to the bitmap's, in pixels.
    var offsetX: Int16 = 0
    var offsetY: Int16 = 0
    var isColor = false
    var isEmpty: Bool { width == 0 }
}

/// Rows of glyphs, filled left to right; a full shelf opens the next one below.
private struct ShelfPacker {
    private(set) var size: Int
    private var x = 0
    private var y = 0
    private var shelfHeight = 0

    init(size: Int) { self.size = size }

    /// The texture doubled: what is placed stays where it is, and the room to the right and below
    /// is free.
    mutating func grow(to newSize: Int) { size = newSize }

    mutating func place(width: Int, height: Int) -> (Int, Int)? {
        guard width <= size, height <= size else { return nil }
        if x + width > size {
            y += shelfHeight + 1
            x = 0
            shelfHeight = 0
        }
        guard y + height <= size else { return nil }
        defer {
            x += width + 1
            shelfHeight = max(shelfHeight, height)
        }
        return (x, y)
    }
}

/// Glyphs of one font at one scale, shared by every terminal view that uses them (DESIGN section 8):
/// a coverage texture for text, and a colour texture made only once an emoji is drawn.
@MainActor
final class GlyphAtlas {
    struct Key: Hashable {
        var text: String
        var style: UInt8
        var span: UInt8
    }

    static let styleBold: UInt8 = 1
    static let styleItalic: UInt8 = 2

    /// Atlases start small and double when full, up to these: most sessions use a few hundred
    /// glyphs, which fit in 256 x 256 (64 KiB) instead of the 1 MiB the largest takes.
    private static let maskSizes = (first: 256, largest: 1024)
    private static let colorSizes = (first: 128, largest: 512)
    private static var shared: [String: GlyphAtlas] = [:]

    let device: MTLDevice
    let metrics: CellMetrics
    let scale: CGFloat
    private let fonts: [CTFont]
    /// Room around a cell's box for marks above capitals (Vietnamese "Ễ") and italic overhang.
    private let pad: Int
    private(set) var mask: MTLTexture
    private(set) var color: MTLTexture?
    /// Bumped whenever cached entries become invalid; views then rebuild every row.
    private(set) var generation = 0
    private var entries: [Key: GlyphEntry] = [:]
    private var maskPacker = ShelfPacker(size: GlyphAtlas.maskSizes.first)
    private var colorPacker = ShelfPacker(size: GlyphAtlas.colorSizes.first)

    static func shared(device: MTLDevice, font: PlatformFont, scale: CGFloat) -> GlyphAtlas {
        let key = "\(font.fontName)-\(font.pointSize)-\(scale)"
        if let atlas = shared[key] { return atlas }
        let atlas = GlyphAtlas(device: device, font: font, scale: scale)
        shared[key] = atlas
        return atlas
    }

    /// Drops atlases no view uses any more (after a font or screen change), so their textures go.
    static func forget(keeping inUse: [GlyphAtlas]) {
        shared = shared.filter { _, atlas in inUse.contains { $0 === atlas } }
    }

    private init(device: MTLDevice, font: PlatformFont, scale: CGFloat) {
        self.device = device
        self.scale = scale
        let size = font.pointSize * scale
        let regular = CTFontCreateWithName(font.fontName as CFString, size, nil)
        let bold = CTFontCreateCopyWithSymbolicTraits(regular, size, nil, .traitBold, .traitBold) ?? regular
        let italic = CTFontCreateCopyWithSymbolicTraits(regular, size, nil, .traitItalic, .traitItalic) ?? regular
        let boldItalic = CTFontCreateCopyWithSymbolicTraits(bold, size, nil, .traitItalic, .traitItalic) ?? bold
        fonts = [regular, bold, italic, boldItalic]

        var glyph = CGGlyph(0)
        var m: UniChar = 0x4D  // "M": every cell of a monospaced font has its advance
        CTFontGetGlyphsForCharacters(regular, &m, &glyph, 1)
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(regular, .horizontal, &glyph, &advance, 1)
        let ascent = CTFontGetAscent(regular)
        let descent = CTFontGetDescent(regular)
        let leading = CTFontGetLeading(regular)
        let height = Int((ascent + descent + leading).rounded(.up))
        let baseline = Int((ascent + leading / 2).rounded(.up))
        let thickness = max(1, Int(CTFontGetUnderlineThickness(regular).rounded()))
        metrics = CellMetrics(
            width: Int(advance.width.rounded()),
            height: height,
            baseline: baseline,
            underlineOffset: min(
                height - thickness, baseline + max(1, Int(-CTFontGetUnderlinePosition(regular).rounded()))),
            lineThickness: thickness
        )
        pad = max(2, height / 3)
        mask = GlyphAtlas.makeTexture(device: device, format: .r8Unorm, size: GlyphAtlas.maskSizes.first)
    }

    private static func makeTexture(device: MTLDevice, format: MTLPixelFormat, size: Int) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: size, height: size, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            fatalError("Metal could not allocate a \(size)x\(size) glyph atlas")
        }
        return texture
    }

    /// Room for a bitmap in the mask or the colour atlas, doubling the atlas while it can.
    private func place(width: Int, height: Int, isColor: Bool) -> (MTLTexture, (Int, Int))? {
        if isColor, color == nil {
            color = GlyphAtlas.makeTexture(device: device, format: .bgra8Unorm, size: GlyphAtlas.colorSizes.first)
        }
        while true {
            let spot =
                isColor
                ? colorPacker.place(width: width, height: height) : maskPacker.place(width: width, height: height)
            if let spot { return (isColor ? color! : mask, spot) }
            let size = isColor ? colorPacker.size : maskPacker.size
            let largest = isColor ? GlyphAtlas.colorSizes.largest : GlyphAtlas.maskSizes.largest
            guard size < largest else { return nil }
            let grown = GlyphAtlas.grow(isColor ? color! : mask, to: size * 2, device: device)
            if isColor {
                color = grown
                colorPacker.grow(to: size * 2)
            } else {
                mask = grown
                maskPacker.grow(to: size * 2)
            }
        }
    }

    /// A texture of `size` holding `texture`'s pixels at the same place, so entries stay valid:
    /// their coordinates are in pixels.
    private static func grow(_ texture: MTLTexture, to size: Int, device: MTLDevice) -> MTLTexture {
        let grown = makeTexture(device: device, format: texture.pixelFormat, size: size)
        let bytesPerPixel = texture.pixelFormat == .bgra8Unorm ? 4 : 1
        let bytesPerRow = texture.width * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * texture.height)
        let region = MTLRegionMake2D(0, 0, texture.width, texture.height)
        pixels.withUnsafeMutableBytes { buffer in
            texture.getBytes(buffer.baseAddress!, bytesPerRow: bytesPerRow, from: region, mipmapLevel: 0)
            grown.replace(region: region, mipmapLevel: 0, withBytes: buffer.baseAddress!, bytesPerRow: bytesPerRow)
        }
        return grown
    }

    func entry(for key: Key) -> GlyphEntry {
        if let entry = entries[key] { return entry }
        var entry = rasterize(key)
        if entry == nil {
            // The atlas is full at its largest: start over, at the first size. Views notice the new
            // generation and rebuild rows.
            entries.removeAll(keepingCapacity: true)
            maskPacker = ShelfPacker(size: GlyphAtlas.maskSizes.first)
            colorPacker = ShelfPacker(size: GlyphAtlas.colorSizes.first)
            mask = GlyphAtlas.makeTexture(device: device, format: .r8Unorm, size: GlyphAtlas.maskSizes.first)
            color = nil
            generation += 1
            entry = rasterize(key)
        }
        let result = entry ?? GlyphEntry()
        entries[key] = result
        return result
    }

    private func usesColorFont(_ line: CTLine) -> Bool {
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return false }
        for run in runs {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            if let font = attributes[kCTFontAttributeName] {
                // swiftlint:disable:next force_cast
                let ctFont = font as! CTFont
                if CTFontGetSymbolicTraits(ctFont).contains(.traitColorGlyphs) { return true }
            }
        }
        return false
    }

    /// Draws the cluster into a bitmap, trims it to its ink and copies it into an atlas. Returns nil
    /// when the atlas has no room.
    private func rasterize(_ key: Key) -> GlyphEntry? {
        let font = fonts[Int(key.style & 3)]
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorFromContextAttributeName: true,
        ]
        guard let string = CFAttributedStringCreate(nil, key.text as CFString, attributes as CFDictionary) else {
            return GlyphEntry()
        }
        let line = CTLineCreateWithAttributedString(string)
        let isColor = usesColorFont(line)
        let width = Int(key.span) * metrics.width + 2 * pad
        let height = metrics.height + 2 * pad
        let bytesPerPixel = isColor ? 4 : 1
        let bytesPerRow = width * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)

        let drew: Bool = pixels.withUnsafeMutableBytes { buffer in
            let context: CGContext?
            if isColor {
                context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            } else {
                context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue)
            }
            guard let context else { return false }
            context.setAllowsFontSmoothing(false)
            context.setShouldSmoothFonts(false)
            context.setAllowsAntialiasing(true)
            context.setShouldAntialias(true)
            context.setFillColor(gray: 1, alpha: 1)
            // Core Graphics counts y up from the bottom; the baseline sits `baseline` below the top.
            context.textPosition = CGPoint(x: CGFloat(pad), y: CGFloat(pad + metrics.height - metrics.baseline))
            CTLineDraw(line, context)
            return true
        }
        guard drew else { return GlyphEntry() }

        // Trim to the pixels that have ink, so the atlas holds only those.
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for row in 0..<height {
            let base = row * bytesPerRow
            for column in 0..<width {
                let ink = isColor ? pixels[base + column * 4 + 3] : pixels[base + column]
                if ink != 0 {
                    minX = min(minX, column)
                    maxX = max(maxX, column)
                    minY = min(minY, row)
                    maxY = max(maxY, row)
                }
            }
        }
        if maxX < 0 { return GlyphEntry() }
        let inkWidth = maxX - minX + 1
        let inkHeight = maxY - minY + 1

        guard let (texture, (x, y)) = place(width: inkWidth, height: inkHeight, isColor: isColor) else { return nil }
        pixels.withUnsafeBytes { buffer in
            let start = buffer.baseAddress!.advanced(by: minY * bytesPerRow + minX * bytesPerPixel)
            texture.replace(
                region: MTLRegionMake2D(x, y, inkWidth, inkHeight), mipmapLevel: 0,
                withBytes: start, bytesPerRow: bytesPerRow)
        }
        return GlyphEntry(
            x: UInt16(x), y: UInt16(y), width: UInt16(inkWidth), height: UInt16(inkHeight),
            offsetX: Int16(minX - pad), offsetY: Int16(minY - pad), isColor: isColor)
    }
}
