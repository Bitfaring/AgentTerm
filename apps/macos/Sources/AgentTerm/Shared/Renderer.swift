import CAtFFI
import Metal
import QuartzCore
import simd

#if canImport(AppKit)
    import AppKit
#else
    import UIKit
#endif

/// A filled rectangle: a background run, a cursor, an underline. Matches `RectInstance` in the shader.
struct RectInstance {
    var origin: SIMD2<Float>
    var size: SIMD2<Float>
    var color: SIMD4<UInt8>
}

/// Where drawing lands in the drawable. Matches `Uniforms` in the shader.
private struct Uniforms {
    var viewport: SIMD2<Float>
    var offset: SIMD2<Float>
}

/// A glyph quad. Matches `GlyphInstance` in the shader.
struct GlyphInstance {
    var origin: SIMD2<Float>
    var size: SIMD2<Float>
    var uv: SIMD2<Float>
    var color: SIMD4<UInt8>
    var isColor: UInt32
}

private let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms { float2 viewport; float2 offset; };
    struct RectInstance { float2 origin; float2 size; uchar4 color; };
    struct GlyphInstance { float2 origin; float2 size; float2 uv; uchar4 color; uint is_color; };
    struct VertexOut {
        float4 position [[position]];
        float2 uv;
        float4 color;
        uint is_color [[flat]];
    };

    constant float2 corners[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };

    static float4 to_clip(float2 pixel, float2 viewport) {
        return float4(pixel.x / viewport.x * 2.0 - 1.0, 1.0 - pixel.y / viewport.y * 2.0, 0.0, 1.0);
    }

    vertex VertexOut rect_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 constant Uniforms &u [[buffer(0)]],
                                 const device RectInstance *rects [[buffer(1)]]) {
        RectInstance r = rects[iid];
        VertexOut out;
        out.position = to_clip(r.origin + corners[vid] * r.size + u.offset, u.viewport);
        out.color = float4(r.color) / 255.0;
        out.uv = float2(0);
        out.is_color = 0;
        return out;
    }

    fragment float4 rect_fragment(VertexOut in [[stage_in]]) {
        return float4(in.color.rgb * in.color.a, in.color.a);
    }

    vertex VertexOut glyph_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                  constant Uniforms &u [[buffer(0)]],
                                  const device GlyphInstance *glyphs [[buffer(1)]]) {
        GlyphInstance g = glyphs[iid];
        VertexOut out;
        out.position = to_clip(g.origin + corners[vid] * g.size + u.offset, u.viewport);
        out.uv = g.uv + corners[vid] * g.size;
        out.color = float4(g.color) / 255.0;
        out.is_color = g.is_color;
        return out;
    }

    fragment float4 glyph_fragment(VertexOut in [[stage_in]],
                                   texture2d<float> mask [[texture(0)]],
                                   texture2d<float> color [[texture(1)]]) {
        // Linear, so another device's larger grid drawn smaller stays legible. At full size glyphs sit
        // on whole pixels and it samples texel centres, as nearest does.
        constexpr sampler pixels(coord::pixel, filter::linear);
        if (in.is_color != 0) {
            return color.sample(pixels, in.uv);
        }
        float coverage = mask.sample(pixels, in.uv).r;
        return float4(in.color.rgb * coverage, coverage);
    }
    """

/// The Metal objects every terminal view shares. Made once, on any thread: Metal's device, queue
/// and pipeline states may be used from any thread, and nothing here changes after `init`.
final class MetalContext: @unchecked Sendable {
    static let shared = MetalContext()

    let device: MTLDevice
    let queue: MTLCommandQueue
    let rectPipeline: MTLRenderPipelineState
    let glyphPipeline: MTLRenderPipelineState
    /// Bound when no emoji has been drawn yet, so the colour atlas is never made for nothing.
    let emptyTexture: MTLTexture

    private init() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            fatalError("this Mac has no Metal device")
        }
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: shaderSource, options: nil)
            func pipeline(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: vertex)
                descriptor.fragmentFunction = library.makeFunction(name: fragment)
                let attachment = descriptor.colorAttachments[0]!
                attachment.pixelFormat = .bgra8Unorm
                attachment.isBlendingEnabled = true
                // Every fragment returns premultiplied colour.
                attachment.sourceRGBBlendFactor = .one
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            rectPipeline = try pipeline("rect_vertex", "rect_fragment")
            glyphPipeline = try pipeline("glyph_vertex", "glyph_fragment")
        } catch {
            fatalError("the terminal shaders did not compile: \(error)")
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        emptyTexture = device.makeTexture(descriptor: descriptor)!
    }
}

private func rgba(_ rgb: UInt32, alpha: UInt8 = 255) -> SIMD4<UInt8> {
    SIMD4(UInt8((rgb >> 16) & 0xff), UInt8((rgb >> 8) & 0xff), UInt8(rgb & 0xff), alpha)
}

/// East Asian wide and emoji code points take two cells; good enough for text an input method is
/// still composing (the terminal itself decides widths for real output).
func displayWidth(of character: Character) -> Int {
    guard let scalar = character.unicodeScalars.first?.value else { return 1 }
    switch scalar {
    case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F,
        0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1FAFF, 0x20000...0x3FFFD:
        return 2
    default:
        return 1
    }
}

/// Draws one terminal: keeps the instances of each row and rebuilds only rows that changed.
@MainActor
final class TerminalRenderer {
    struct RowInstances {
        var backgrounds: [RectInstance] = []
        var glyphs: [GlyphInstance] = []
        var decorations: [RectInstance] = []
    }

    struct CursorState: Equatable {
        var col = 0
        var row = 0
        var visible = false
        var shape: UInt8 = 0
        var wide = false
        var color: UInt32 = 0
    }

    let context = MetalContext.shared
    private(set) var atlas: GlyphAtlas
    private var atlasGeneration = -1
    private var rows: [RowInstances] = []

    /// A frame's instances, kept between frames with their capacity: building them anew for
    /// every frame left the allocator fragmented (about 1 MiB after 10,000 lines).
    private var frameBackgrounds: [RectInstance] = []
    private var frameGlyphs: [GlyphInstance] = []
    private var frameOverlays: [RectInstance] = []
    /// Two instance buffers used in turn, replaced only when a frame outgrows them: a new buffer
    /// for every frame left about 1 MiB with the GPU driver after 10,000 lines.
    private var instanceBuffers: [MTLBuffer?] = [nil, nil]
    private var nextBuffer = 0
    /// A buffer is written again only once the GPU has finished the frame that read it.
    private let buffersInFlight = DispatchSemaphore(value: 2)
    /// How much darker than the background the area around another device's smaller grid is.
    private static let surroundDimming = 0.6
    /// Vertex buffer offsets on macOS must be multiples of 256 bytes.
    private static let bufferOffsetAlignment = 256
    private var cols = 0
    /// The grid that fits the view.
    var viewGrid = (cols: 0, rows: 0)
    /// Set while another device drives the session (DESIGN section 9): a frame whose grid is not
    /// `viewGrid` is then that device's, drawn centred below `topInset`, scaled down when larger,
    /// on a dimmed surround. Otherwise a frame of another grid is only this view's own resize
    /// still on its way, and is drawn as it stands: scaling it would flash bands on both sides.
    var showsOtherDevice = false
    /// Pixels kept clear at the top for the badge naming the other device.
    var topInset = 0
    private(set) var background: UInt32 = 0
    private var foreground: UInt32 = 0
    private var cursor = CursorState()
    /// The cell under the cursor, kept to draw its glyph over a block cursor.
    private var cursorCell = AtCell()
    private var cursorExtra: [UInt32] = []
    let padding: Int

    var metrics: CellMetrics { atlas.metrics }

    init(font: PlatformFont, scale: CGFloat) {
        atlas = GlyphAtlas.shared(device: MetalContext.shared.device, font: font, scale: scale)
        padding = Int((4 * scale).rounded())
    }

    func setFont(_ font: PlatformFont, scale: CGFloat) {
        atlas = GlyphAtlas.shared(device: context.device, font: font, scale: scale)
        atlasGeneration = -1
    }

    /// Takes in what changed in the frame.
    func update(from frame: AtFrame) {
        let rowCount = Int(frame.rows)
        let colCount = Int(frame.cols)
        let full =
            rowCount != rows.count || colCount != cols || frame.background != background
            || atlas.generation != atlasGeneration
        if full {
            rows = Array(repeating: RowInstances(), count: rowCount)
            cols = colCount
            background = frame.background
            atlasGeneration = atlas.generation
        }
        foreground = frame.foreground
        let cells = UnsafeBufferPointer(start: frame.cells, count: rowCount * colCount)
        let dirty = UnsafeBufferPointer(start: frame.row_dirty, count: rowCount)
        let extra = UnsafeBufferPointer(start: frame.extra, count: frame.extra_len)
        for y in 0..<rowCount where full || dirty[y] != 0 {
            rows[y] = buildRow(y, cells: cells, extra: extra)
        }
        // Rasterizing may have filled the atlas and started it over: then every row is stale.
        if atlas.generation != atlasGeneration {
            atlasGeneration = atlas.generation
            for y in 0..<rowCount { rows[y] = buildRow(y, cells: cells, extra: extra) }
        }
        cursor = CursorState(
            col: Int(frame.cursor_col), row: Int(frame.cursor_row), visible: frame.cursor_visible,
            shape: frame.cursor_shape, wide: frame.cursor_wide, color: frame.cursor_color)
        if cursor.visible, cursor.row < rowCount, cursor.col < colCount {
            cursorCell = cells[cursor.row * colCount + cursor.col]
            cursorExtra = clusterRest(of: cursorCell, extra: extra)
        }
    }

    private func clusterRest(of cell: AtCell, extra: UnsafeBufferPointer<UInt32>) -> [UInt32] {
        guard cell.extra != 0 else { return [] }
        let at = Int(cell.extra) - 1
        let count = Int(extra[at])
        return Array(extra[(at + 1)..<(at + 1 + count)])
    }

    private func clusterText(_ codepoint: UInt32, rest: [UInt32]) -> String {
        var text = String.UnicodeScalarView()
        if let scalar = Unicode.Scalar(codepoint) { text.append(scalar) }
        for value in rest { if let scalar = Unicode.Scalar(value) { text.append(scalar) } }
        return String(text)
    }

    private func origin(col: Int, row: Int) -> SIMD2<Float> {
        SIMD2(Float(padding + col * metrics.width), Float(padding + row * metrics.height))
    }

    private func glyph(text: String, style: UInt8, span: Int, at origin: SIMD2<Float>, color: UInt32) -> GlyphInstance?
    {
        let entry = atlas.entry(for: GlyphAtlas.Key(text: text, style: style, span: UInt8(span)))
        if entry.isEmpty { return nil }
        return GlyphInstance(
            origin: origin + SIMD2(Float(entry.offsetX), Float(entry.offsetY)),
            size: SIMD2(Float(entry.width), Float(entry.height)),
            uv: SIMD2(Float(entry.x), Float(entry.y)),
            color: rgba(color),
            isColor: entry.isColor ? 1 : 0)
    }

    private func buildRow(_ y: Int, cells: UnsafeBufferPointer<AtCell>, extra: UnsafeBufferPointer<UInt32>)
        -> RowInstances
    {
        var out = RowInstances()
        let cellWidth = Float(metrics.width)
        let cellHeight = Float(metrics.height)
        let thickness = Float(metrics.lineThickness)
        for x in 0..<cols {
            let cell = cells[y * cols + x]
            let origin = origin(col: x, row: y)
            if cell.bg != background {
                // Runs of one colour become one rectangle.
                if var last = out.backgrounds.last, last.color == rgba(cell.bg),
                    last.origin.x + last.size.x == origin.x
                {
                    last.size.x += cellWidth
                    out.backgrounds[out.backgrounds.count - 1] = last
                } else {
                    out.backgrounds.append(
                        RectInstance(origin: origin, size: SIMD2(cellWidth, cellHeight), color: rgba(cell.bg)))
                }
            }
            if cell.flags & UInt16(AT_CELL_WIDE_TAIL) != 0 { continue }
            let span = cell.flags & UInt16(AT_CELL_WIDE) != 0 ? 2 : 1
            if cell.codepoint > 0x20 {
                var style: UInt8 = 0
                if cell.flags & UInt16(AT_CELL_BOLD) != 0 { style |= GlyphAtlas.styleBold }
                if cell.flags & UInt16(AT_CELL_ITALIC) != 0 { style |= GlyphAtlas.styleItalic }
                let text = clusterText(cell.codepoint, rest: clusterRest(of: cell, extra: extra))
                if let glyph = glyph(text: text, style: style, span: span, at: origin, color: cell.fg) {
                    out.glyphs.append(glyph)
                }
            }
            let width = cellWidth * Float(span)
            if cell.flags & UInt16(AT_CELL_UNDERLINE) != 0 {
                let top = origin.y + Float(metrics.underlineOffset)
                out.decorations.append(
                    RectInstance(origin: SIMD2(origin.x, top), size: SIMD2(width, thickness), color: rgba(cell.fg)))
                if cell.flags & UInt16(AT_CELL_DOUBLE_UNDERLINE) != 0 {
                    out.decorations.append(
                        RectInstance(
                            origin: SIMD2(origin.x, top - 2 * thickness), size: SIMD2(width, thickness),
                            color: rgba(cell.fg)))
                }
            }
            if cell.flags & UInt16(AT_CELL_STRIKETHROUGH) != 0 {
                let top = origin.y + (cellHeight / 2).rounded()
                out.decorations.append(
                    RectInstance(origin: SIMD2(origin.x, top), size: SIMD2(width, thickness), color: rgba(cell.fg)))
            }
        }
        return out
    }

    /// Draws everything into the layer's next drawable.
    func draw(
        into layer: CAMetalLayer, focused: Bool, markedText: String,
        onPresented: (@Sendable (CFTimeInterval) -> Void)? = nil
    ) {
        guard let drawable = layer.nextDrawable(), let commands = context.queue.makeCommandBuffer() else { return }
        #if os(macOS)
            // Only the Mac's measurements ask when a frame was on screen.
            if let onPresented {
                drawable.addPresentedHandler { onPresented($0.presentedTime) }
            }
        #endif
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let width = Float(drawable.texture.width)
        let height = Float(drawable.texture.height)
        let isForeign =
            showsOtherDevice && !rows.isEmpty && (cols, rows.count) != (viewGrid.cols, viewGrid.rows)
        let content = SIMD2(
            Float(cols * metrics.width + 2 * padding), Float(rows.count * metrics.height + 2 * padding))
        let inset = isForeign ? Float(min(topInset, Int(height) / 2)) : 0
        let fit = isForeign ? min(1, width / content.x, (height - inset) / content.y) : 1
        let viewport = SIMD2(width, height) / fit
        let free = viewport - content - SIMD2(0, inset / fit)
        let offset =
            isForeign ? (simd_max(free / 2, .zero) + SIMD2(0, inset / fit)).rounded(.down) : SIMD2<Float>.zero
        let bg = rgba(background)
        let surround = isForeign ? Self.surroundDimming : 1
        pass.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(bg.x) / 255 * surround, green: Double(bg.y) / 255 * surround,
            blue: Double(bg.z) / 255 * surround, alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }

        frameBackgrounds.removeAll(keepingCapacity: true)
        frameGlyphs.removeAll(keepingCapacity: true)
        frameOverlays.removeAll(keepingCapacity: true)
        if isForeign {
            frameBackgrounds.append(RectInstance(origin: .zero, size: content, color: bg))
        }
        for row in rows {
            frameBackgrounds += row.backgrounds
            frameGlyphs += row.glyphs
            frameOverlays += row.decorations
        }
        addCursor(
            focused: focused, markedText: markedText, backgrounds: &frameBackgrounds, glyphs: &frameGlyphs,
            overlays: &frameOverlays)

        // One buffer holds the frame's three lists, each at an aligned offset.
        let align = Self.bufferOffsetAlignment
        func aligned(_ bytes: Int) -> Int { (bytes + align - 1) / align * align }
        let glyphsOffset = aligned(frameBackgrounds.count * MemoryLayout<RectInstance>.stride)
        let overlaysOffset = glyphsOffset + aligned(frameGlyphs.count * MemoryLayout<GlyphInstance>.stride)
        let length = max(overlaysOffset + frameOverlays.count * MemoryLayout<RectInstance>.stride, align)

        buffersInFlight.wait()
        let semaphore = buffersInFlight
        commands.addCompletedHandler { _ in semaphore.signal() }
        guard let buffer = instanceBuffer(length: length) else {
            encoder.endEncoding()
            commands.commit()
            return
        }
        copy(frameBackgrounds, into: buffer, at: 0)
        copy(frameGlyphs, into: buffer, at: glyphsOffset)
        copy(frameOverlays, into: buffer, at: overlaysOffset)

        var uniforms = Uniforms(viewport: viewport, offset: offset)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        drawRects(count: frameBackgrounds.count, buffer: buffer, offset: 0, encoder: encoder)
        if !frameGlyphs.isEmpty {
            encoder.setRenderPipelineState(context.glyphPipeline)
            encoder.setVertexBuffer(buffer, offset: glyphsOffset, index: 1)
            encoder.setFragmentTexture(atlas.mask, index: 0)
            encoder.setFragmentTexture(atlas.color ?? context.emptyTexture, index: 1)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: frameGlyphs.count)
        }
        drawRects(count: frameOverlays.count, buffer: buffer, offset: overlaysOffset, encoder: encoder)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    /// Lets go of what only drawing needs, for a view that is hidden (a tab not shown).
    func releaseDrawingMemory() {
        frameBackgrounds = []
        frameGlyphs = []
        frameOverlays = []
        instanceBuffers = [nil, nil]
    }

    /// The next of the two instance buffers, replaced by a larger one when `length` outgrows it.
    private func instanceBuffer(length: Int) -> MTLBuffer? {
        let index = nextBuffer
        nextBuffer = (nextBuffer + 1) % instanceBuffers.count
        if let buffer = instanceBuffers[index], buffer.length >= length { return buffer }
        // Grown by half again, so a window being resized does not replace it every frame.
        let buffer = context.device.makeBuffer(length: length + length / 2, options: .storageModeShared)
        instanceBuffers[index] = buffer
        return buffer
    }

    private func copy<T>(_ items: [T], into buffer: MTLBuffer, at offset: Int) {
        items.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
            buffer.contents().advanced(by: offset).copyMemory(from: base, byteCount: bytes.count)
        }
    }

    private func drawRects(count: Int, buffer: MTLBuffer, offset: Int, encoder: MTLRenderCommandEncoder) {
        guard count > 0 else { return }
        encoder.setRenderPipelineState(context.rectPipeline)
        encoder.setVertexBuffer(buffer, offset: offset, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }

    private func addCursor(
        focused: Bool, markedText: String,
        backgrounds: inout [RectInstance], glyphs: inout [GlyphInstance], overlays: inout [RectInstance]
    ) {
        guard cursor.visible || !markedText.isEmpty, cursor.row < rows.count else { return }
        let origin = origin(col: cursor.col, row: cursor.row)
        let cellWidth = Float(metrics.width)
        let cellHeight = Float(metrics.height)
        let thickness = Float(max(1, metrics.lineThickness))

        if !markedText.isEmpty {
            // What an input method is composing, drawn over the cursor and underlined.
            var x = origin.x
            for character in markedText {
                let span = displayWidth(of: character)
                let width = cellWidth * Float(span)
                backgrounds.append(
                    RectInstance(origin: SIMD2(x, origin.y), size: SIMD2(width, cellHeight), color: rgba(background)))
                if let glyph = glyph(
                    text: String(character), style: 0, span: span, at: SIMD2(x, origin.y), color: foreground)
                {
                    glyphs.append(glyph)
                }
                x += width
            }
            overlays.append(
                RectInstance(
                    origin: SIMD2(origin.x, origin.y + Float(metrics.underlineOffset)),
                    size: SIMD2(x - origin.x, thickness), color: rgba(foreground)))
            overlays.append(
                RectInstance(
                    origin: SIMD2(x, origin.y), size: SIMD2(2 * thickness, cellHeight), color: rgba(cursor.color)))
            return
        }

        let width = cellWidth * (cursor.wide ? 2 : 1)
        let color = rgba(cursor.color)
        if !focused || cursor.shape == 3 {
            let line = thickness
            overlays += [
                RectInstance(origin: origin, size: SIMD2(width, line), color: color),
                RectInstance(
                    origin: SIMD2(origin.x, origin.y + cellHeight - line), size: SIMD2(width, line), color: color),
                RectInstance(origin: origin, size: SIMD2(line, cellHeight), color: color),
                RectInstance(
                    origin: SIMD2(origin.x + width - line, origin.y), size: SIMD2(line, cellHeight), color: color),
            ]
            return
        }
        switch cursor.shape {
        case 1:
            overlays.append(RectInstance(origin: origin, size: SIMD2(2 * thickness, cellHeight), color: color))
        case 2:
            overlays.append(
                RectInstance(
                    origin: SIMD2(origin.x, origin.y + cellHeight - 2 * thickness), size: SIMD2(width, 2 * thickness),
                    color: color))
        default:
            backgrounds.append(RectInstance(origin: origin, size: SIMD2(width, cellHeight), color: color))
            if cursorCell.codepoint > 0x20 {
                // The character under a block cursor, in the background colour so it stays readable.
                let text = clusterText(cursorCell.codepoint, rest: cursorExtra)
                if let glyph = glyph(text: text, style: 0, span: cursor.wide ? 2 : 1, at: origin, color: background) {
                    glyphs.append(glyph)
                }
            }
        }
    }

    /// The cursor's rectangle in drawable pixels, top-left origin.
    func cursorRect() -> CGRect {
        let origin = origin(col: cursor.col, row: cursor.row)
        return CGRect(
            x: CGFloat(origin.x), y: CGFloat(origin.y), width: CGFloat(metrics.width), height: CGFloat(metrics.height))
    }
}
