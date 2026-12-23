//! Direct2D on a swap chain, with only what this window draws. Everything is in the window's own
//! pixels; what is sized for people is scaled by the caller.

use std::{
    cell::RefCell,
    collections::HashMap,
    time::{Duration, Instant},
};

use windows::{
    Win32::{
        Foundation::{D2DERR_RECREATE_TARGET, HMODULE, HWND},
        Graphics::{
            Direct2D::{Common::*, *},
            Direct3D::{D3D_DRIVER_TYPE, D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP},
            Direct3D11::*,
            DirectWrite::*,
            Dxgi::{Common::*, *},
        },
    },
    core::{HSTRING, Interface, Result, w},
};
use windows_numerics::Vector2;

use crate::theme::Color;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Rect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

impl Rect {
    pub const fn new(x: f32, y: f32, w: f32, h: f32) -> Self {
        Self { x, y, w, h }
    }

    pub fn right(self) -> f32 {
        self.x + self.w
    }

    pub fn bottom(self) -> f32 {
        self.y + self.h
    }

    pub fn contains(self, (x, y): (f32, f32)) -> bool {
        x >= self.x && x < self.right() && y >= self.y && y < self.bottom()
    }

    /// Smaller by `x` and `y` on each side.
    /// The part of it that is in `other` too.
    pub fn within(self, other: Self) -> Self {
        let (x, y) = (self.x.max(other.x), self.y.max(other.y));
        let (right, bottom) = (self.right().min(other.right()), self.bottom().min(other.bottom()));
        Self::new(x, y, (right - x).max(0.0), (bottom - y).max(0.0))
    }

    pub fn inset(self, x: f32, y: f32) -> Self {
        Self::new(self.x + x, self.y + y, self.w - 2.0 * x, self.h - 2.0 * y)
    }

    fn native(self) -> D2D_RECT_F {
        D2D_RECT_F {
            left: self.x,
            top: self.y,
            right: self.right(),
            bottom: self.bottom(),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Align {
    Start,
    Middle,
    End,
}

/// How a text of the window looks. The size is in tenths of a pixel.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Style {
    size: u32,
    is_strong: bool,
    is_icon: bool,
    is_code: bool,
    pub align: Align,
    pub wraps: bool,
}

impl Style {
    pub fn text(size: f32) -> Self {
        Self {
            size: (size * 10.0).round() as u32,
            is_strong: false,
            is_icon: false,
            is_code: false,
            align: Align::Start,
            wraps: false,
        }
    }

    pub fn icon(size: f32) -> Self {
        Self {
            is_icon: true,
            align: Align::Middle,
            ..Self::text(size)
        }
    }

    /// In the terminal's font.
    pub fn code(size: f32) -> Self {
        Self {
            is_code: true,
            ..Self::text(size)
        }
    }

    pub fn strong(self) -> Self {
        Self {
            is_strong: true,
            ..self
        }
    }

    pub fn aligned(self, align: Align) -> Self {
        Self { align, ..self }
    }

    pub fn wrapped(self) -> Self {
        Self { wraps: true, ..self }
    }
}

pub struct Renderer {
    device: ID3D11Device,
    pub write: IDWriteFactory2,
    factory: ID2D1Factory1,
    pub context: ID2D1DeviceContext,
    chain: IDXGISwapChain1,
    brush: ID2D1SolidColorBrush,
    target: Option<ID2D1Bitmap1>,
    formats: RefCell<HashMap<Style, IDWriteTextFormat>>,
    /// The families of this Windows for the window's text, its icons and code.
    families: (HSTRING, HSTRING, HSTRING),
}

impl Renderer {
    /// Without a card the processor draws.
    pub fn new(window: HWND, width: u32, height: u32, card: Option<&Card>) -> Result<Self> {
        // SAFETY: plain calls into Windows, with values that live as long as each needs.
        unsafe {
            let device = match card {
                Some(Card(device)) => device.clone(),
                None => device(D3D_DRIVER_TYPE_WARP)?,
            };
            let dxgi: IDXGIDevice1 = device.cast()?;
            // A frame is shown as soon as it can be: what is typed is waited for.
            dxgi.SetMaximumFrameLatency(1)?;
            let description = DXGI_SWAP_CHAIN_DESC1 {
                Width: width.max(1),
                Height: height.max(1),
                Format: DXGI_FORMAT_B8G8R8A8_UNORM,
                SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
                BufferUsage: DXGI_USAGE_RENDER_TARGET_OUTPUT,
                BufferCount: 2,
                Scaling: DXGI_SCALING_NONE,
                SwapEffect: DXGI_SWAP_EFFECT_FLIP_DISCARD,
                AlphaMode: DXGI_ALPHA_MODE_IGNORE,
                ..Default::default()
            };
            let maker: IDXGIFactory2 = dxgi.GetAdapter()?.GetParent()?;
            let chain = maker.CreateSwapChainForHwnd(&device, window, &description, None, None)?;
            _ = maker.MakeWindowAssociation(window, DXGI_MWA_NO_ALT_ENTER);

            let factory: ID2D1Factory1 = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None)?;
            let context = factory
                .CreateDevice(&dxgi)?
                .CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE)?;
            let brush = context.CreateSolidColorBrush(&native(Color::rgb(0)), None)?;
            let write: IDWriteFactory2 = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED)?;
            let families = (
                installed(&write, &["Segoe UI Variable Text", "Segoe UI"])?,
                installed(&write, &["Segoe Fluent Icons", "Segoe MDL2 Assets"])?,
                installed(&write, &crate::grid::FAMILIES)?,
            );
            let mut renderer = Self {
                device,
                write,
                factory,
                context,
                chain,
                brush,
                target: None,
                formats: RefCell::default(),
                families,
            };
            renderer.aim()?;
            Ok(renderer)
        }
    }

    fn aim(&mut self) -> Result<()> {
        // SAFETY: as above.
        unsafe {
            let surface: IDXGISurface = self.chain.GetBuffer(0)?;
            let properties = D2D1_BITMAP_PROPERTIES1 {
                pixelFormat: D2D1_PIXEL_FORMAT {
                    format: DXGI_FORMAT_B8G8R8A8_UNORM,
                    alphaMode: D2D1_ALPHA_MODE_IGNORE,
                },
                dpiX: 96.0,
                dpiY: 96.0,
                bitmapOptions: D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
                ..Default::default()
            };
            let target = self
                .context
                .CreateBitmapFromDxgiSurface(&surface, Some(&properties))?;
            self.context.SetTarget(&target);
            self.target = Some(target);
        }
        Ok(())
    }

    pub fn resize(&mut self, width: u32, height: u32) -> Result<()> {
        // SAFETY: the buffers may change only when nothing holds one.
        unsafe {
            self.context.SetTarget(None);
            self.target = None;
            self.chain.ResizeBuffers(
                0,
                width.max(1),
                height.max(1),
                DXGI_FORMAT_UNKNOWN,
                DXGI_SWAP_CHAIN_FLAG(0),
            )?;
        }
        self.aim()
    }

    pub fn begin(&self, background: Color) {
        // SAFETY: a plain call. A failure in drawing is said by `end`.
        unsafe {
            self.context.BeginDraw();
            self.context.Clear(Some(&native(background)));
        }
    }

    /// False when the graphics device is gone, as after an update of its driver: nothing here can
    /// be used any more.
    pub fn end(&self) -> Result<bool> {
        // SAFETY: a plain call.
        unsafe {
            if let Err(error) = self.context.EndDraw(None, None) {
                return if error.code() == D2DERR_RECREATE_TARGET {
                    Ok(false)
                } else {
                    Err(error)
                };
            }
            let shown = self.chain.Present(1, DXGI_PRESENT(0));
            if shown == DXGI_ERROR_DEVICE_REMOVED || shown == DXGI_ERROR_DEVICE_RESET {
                return Ok(false);
            }
            shown.ok().map(|()| true)
        }
    }

    pub fn paint(&self, color: Color) -> &ID2D1SolidColorBrush {
        // SAFETY: a plain call.
        unsafe { self.brush.SetColor(&native(color)) };
        &self.brush
    }

    pub fn fill(&self, rect: Rect, color: Color) {
        // SAFETY: here and below, plain calls whose failures `end` tells.
        unsafe { self.context.FillRectangle(&rect.native(), self.paint(color)) };
    }

    pub fn round(&self, rect: Rect, radius: f32, color: Color) {
        let shape = D2D1_ROUNDED_RECT {
            rect: rect.native(),
            radiusX: radius,
            radiusY: radius,
        };
        unsafe { self.context.FillRoundedRectangle(&shape, self.paint(color)) };
    }

    pub fn outline(&self, rect: Rect, radius: f32, width: f32, color: Color) {
        let shape = D2D1_ROUNDED_RECT {
            rect: rect.inset(width / 2.0, width / 2.0).native(),
            radiusX: radius,
            radiusY: radius,
        };
        unsafe {
            self.context
                .DrawRoundedRectangle(&shape, self.paint(color), width, None);
        }
    }

    pub fn line(&self, from: (f32, f32), to: (f32, f32), width: f32, color: Color) {
        let point = |(x, y)| Vector2 { x, y };
        unsafe {
            self.context
                .DrawLine(point(from), point(to), self.paint(color), width, None);
        }
    }

    pub fn curve(
        &self,
        from: (f32, f32),
        by: (f32, f32),
        to: (f32, f32),
        width: f32,
        color: Color,
    ) -> Result<()> {
        let point = |(x, y)| Vector2 { x, y };
        unsafe {
            let shape = self.factory.CreatePathGeometry()?;
            let pen = shape.Open()?;
            pen.BeginFigure(point(from), D2D1_FIGURE_BEGIN_HOLLOW);
            pen.AddQuadraticBezier(&D2D1_QUADRATIC_BEZIER_SEGMENT {
                point1: point(by),
                point2: point(to),
            });
            pen.EndFigure(D2D1_FIGURE_END_OPEN);
            pen.Close()?;
            self.context.DrawGeometry(&shape, self.paint(color), width, None);
        }
        Ok(())
    }

    pub fn shape(&self, points: &[(f32, f32)], color: Color) -> Result<()> {
        let point = |(x, y): &(f32, f32)| Vector2 { x: *x, y: *y };
        let Some((first, others)) = points.split_first() else {
            return Ok(());
        };
        unsafe {
            let shape = self.factory.CreatePathGeometry()?;
            let pen = shape.Open()?;
            pen.BeginFigure(point(first), D2D1_FIGURE_BEGIN_FILLED);
            for other in others {
                pen.AddLine(point(other));
            }
            pen.EndFigure(D2D1_FIGURE_END_CLOSED);
            pen.Close()?;
            self.context.FillGeometry(&shape, self.paint(color), None);
        }
        Ok(())
    }

    /// Only what is within `rect` is drawn, until `unclip`.
    pub fn clip(&self, rect: Rect) {
        unsafe {
            self.context
                .PushAxisAlignedClip(&rect.native(), D2D1_ANTIALIAS_MODE_ALIASED);
        }
    }

    pub fn unclip(&self) {
        unsafe { self.context.PopAxisAlignedClip() };
    }

    /// In the middle of `rect` from top to bottom, and cut short with `…` when it is too long.
    pub fn text(&self, text: &str, rect: Rect, style: Style, color: Color) {
        let Ok(format) = self.format(style) else { return };
        let text: Vec<u16> = text.encode_utf16().collect();
        // Icons have few and thin lines: a color of their own on each edge would show.
        let smoothing = if style.is_icon {
            D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE
        } else {
            D2D1_TEXT_ANTIALIAS_MODE_DEFAULT
        };
        unsafe {
            self.context.SetTextAntialiasMode(smoothing);
            self.context.DrawText(
                &text,
                &format,
                &rect.native(),
                self.paint(color),
                D2D1_DRAW_TEXT_OPTIONS_CLIP | D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT,
                DWRITE_MEASURING_MODE_NATURAL,
            );
            self.context
                .SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_DEFAULT);
        }
    }

    /// The width and height of a text no wider than `width`.
    pub fn measure(&self, text: &str, style: Style, width: f32) -> (f32, f32) {
        let text: Vec<u16> = text.encode_utf16().collect();
        let measured = self.format(style).and_then(|format| unsafe {
            let layout = self.write.CreateTextLayout(&text, &format, width, 10_000.0)?;
            let mut metrics = DWRITE_TEXT_METRICS::default();
            layout.GetMetrics(&mut metrics)?;
            Ok((metrics.width.ceil(), metrics.height.ceil()))
        });
        measured.unwrap_or_default()
    }

    fn format(&self, style: Style) -> Result<IDWriteTextFormat> {
        if let Some(format) = self.formats.borrow().get(&style) {
            return Ok(format.clone());
        }
        let family = if style.is_code {
            &self.families.2
        } else if style.is_icon {
            &self.families.1
        } else {
            &self.families.0
        };
        let weight = if style.is_strong {
            DWRITE_FONT_WEIGHT_SEMI_BOLD
        } else {
            DWRITE_FONT_WEIGHT_NORMAL
        };
        let format = unsafe {
            let format = self.write.CreateTextFormat(
                family,
                None,
                weight,
                DWRITE_FONT_STYLE_NORMAL,
                DWRITE_FONT_STRETCH_NORMAL,
                style.size as f32 / 10.0,
                w!("en-us"),
            )?;
            format.SetTextAlignment(match style.align {
                Align::Start => DWRITE_TEXT_ALIGNMENT_LEADING,
                Align::Middle => DWRITE_TEXT_ALIGNMENT_CENTER,
                Align::End => DWRITE_TEXT_ALIGNMENT_TRAILING,
            })?;
            if style.wraps {
                format.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_NEAR)?;
            } else {
                format.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER)?;
                format.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP)?;
                let trimming = DWRITE_TRIMMING {
                    granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER,
                    ..Default::default()
                };
                let sign = self.write.CreateEllipsisTrimmingSign(&format)?;
                format.SetTrimming(&trimming, &sign)?;
            }
            format
        };
        self.formats.borrow_mut().insert(style, format.clone());
        Ok(format)
    }
}

impl Drop for Renderer {
    /// A window has one swap chain at a time, and Direct3D lets go of one only when told to.
    fn drop(&mut self) {
        // SAFETY: plain calls.
        unsafe {
            self.context.SetTarget(None);
            self.target = None;
            if let Ok(context) = self.device.GetImmediateContext() {
                context.ClearState();
                context.Flush();
            }
        }
    }
}

/// The graphics card, ready to draw. Its driver takes some 50 MB, and a while to load, which for a
/// terminal that mostly stands still is a lot: the processor draws until there is much to draw.
pub struct Card(ID3D11Device);

// SAFETY: Direct3D 11's devices can be used from any thread. Only the window's draws with it.
unsafe impl Send for Card {}

impl Card {
    /// Not for the window's thread, which it would hold up. It fails where there is none, as in a
    /// virtual machine.
    pub fn load() -> Result<Self> {
        device(D3D_DRIVER_TYPE_HARDWARE).map(Self)
    }
}

fn device(kind: D3D_DRIVER_TYPE) -> Result<ID3D11Device> {
    let mut device = None;
    // SAFETY: a valid place for the result.
    unsafe {
        D3D11CreateDevice(
            None,
            kind,
            HMODULE::default(),
            D3D11_CREATE_DEVICE_BGRA_SUPPORT,
            None,
            D3D11_SDK_VERSION,
            Some(&mut device),
            None,
            None,
        )?;
    }
    Ok(device.unwrap())
}

/// Tells when there is much to draw: many pictures a second, for a while.
#[derive(Default)]
pub struct Pace {
    /// When the second that is counted began.
    since: Option<Instant>,
    pictures: u32,
    busy_seconds: u32,
}

impl Pace {
    const MANY: u32 = 40;
    const A_WHILE: u32 = 2;

    /// For each picture that is drawn.
    pub fn is_much(&mut self, now: Instant) -> bool {
        let since = *self.since.get_or_insert(now);
        self.pictures += 1;
        let passed = now - since;
        if passed >= Duration::from_secs(1) {
            // A picture after a rest is counted with the rest.
            let is_busy = self.pictures as f32 / passed.as_secs_f32() >= Self::MANY as f32;
            self.busy_seconds = if is_busy { self.busy_seconds + 1 } else { 0 };
            (self.since, self.pictures) = (Some(now), 0);
        }
        self.busy_seconds >= Self::A_WHILE
    }
}

/// The first of the families this Windows has, or the last.
pub fn installed(write: &IDWriteFactory2, families: &[&str]) -> Result<HSTRING> {
    let mut fonts = None;
    // SAFETY: valid places for the results.
    unsafe {
        write.GetSystemFontCollection(&mut fonts, false)?;
        let fonts = fonts.unwrap();
        for family in families {
            let name = HSTRING::from(*family);
            let (mut index, mut exists) = (0, false.into());
            fonts.FindFamilyName(&name, &mut index, &mut exists)?;
            if exists.as_bool() {
                return Ok(name);
            }
        }
    }
    Ok(HSTRING::from(families.last().copied().unwrap_or_default()))
}

/// The families whose characters are all as wide, by name.
pub fn monospaced(write: &IDWriteFactory2) -> Result<Vec<String>> {
    let mut names = Vec::new();
    let mut fonts = None;
    // SAFETY: valid places for the results, with as much room as is said.
    unsafe {
        write.GetSystemFontCollection(&mut fonts, false)?;
        let fonts = fonts.unwrap();
        for index in 0..fonts.GetFontFamilyCount() {
            let family = fonts.GetFontFamily(index)?;
            let usual = (
                DWRITE_FONT_WEIGHT_NORMAL,
                DWRITE_FONT_STRETCH_NORMAL,
                DWRITE_FONT_STYLE_NORMAL,
            );
            let font = family.GetFirstMatchingFont(usual.0, usual.1, usual.2)?;
            // Fonts of signs only are no fonts to read.
            if font.IsSymbolFont().as_bool() || !font.cast::<IDWriteFont1>()?.IsMonospacedFont().as_bool() {
                continue;
            }
            let given = family.GetFamilyNames()?;
            let (mut place, mut exists) = (0, false.into());
            given.FindLocaleName(w!("en-us"), &mut place, &mut exists)?;
            let place = if exists.as_bool() { place } else { 0 };
            let mut name = vec![0; given.GetStringLength(place)? as usize + 1];
            given.GetString(place, &mut name)?;
            names.push(String::from_utf16_lossy(&name[..name.len() - 1]));
        }
    }
    names.sort_by_cached_key(|name| name.to_lowercase());
    Ok(names)
}

fn native(color: Color) -> D2D1_COLOR_F {
    let part = |shift: u32| (color.0 >> shift & 0xFF) as f32 / 255.0;
    D2D1_COLOR_F {
        r: part(16),
        g: part(8),
        b: part(0),
        a: part(24),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_many_pictures_for_a_while_are_much() {
        let start = Instant::now();
        let at = |ms: u64| start + Duration::from_millis(ms);
        // A clock in the corner, and a burst after a rest.
        let mut pace = Pace::default();
        let slow = (0..100).map(|n| n * 100);
        let burst = (0..60).map(|n| 60_000 + n * 16);
        assert!(!slow.chain(burst).any(|ms| pace.is_much(at(ms))));
        let mut pace = Pace::default();
        let first = (0..1000).map(|n| n * 16).find(|ms| pace.is_much(at(*ms)));
        assert!(first.is_some_and(|ms| (2000..2100).contains(&ms)), "{first:?}");
    }
}
