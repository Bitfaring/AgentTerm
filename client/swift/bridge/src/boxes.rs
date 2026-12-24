//! Lines and blocks that meet across cells, drawn by core/desktop with what the app gives.

use std::ffi::c_void;

use agentterm_desktop::{
    boxes::{self, Canvas},
    rect::Rect,
    theme::Color,
};

#[repr(C)]
#[derive(Clone, Copy)]
pub struct AtPoint {
    x: f32,
    y: f32,
}

impl From<(f32, f32)> for AtPoint {
    fn from((x, y): (f32, f32)) -> Self {
        Self { x, y }
    }
}

#[repr(C)]
pub struct AtCanvas {
    context: *mut c_void,
    fill: extern "C" fn(*mut c_void, f32, f32, f32, f32, u32),
    line: extern "C" fn(*mut c_void, AtPoint, AtPoint, f32, u32),
    curve: extern "C" fn(*mut c_void, AtPoint, AtPoint, AtPoint, f32, u32),
    shape: extern "C" fn(*mut c_void, *const AtPoint, usize, u32),
}

impl Canvas for AtCanvas {
    fn fill(&self, rect: Rect, color: Color) {
        (self.fill)(self.context, rect.x, rect.y, rect.w, rect.h, color.0);
    }

    fn line(&self, from: (f32, f32), to: (f32, f32), width: f32, color: Color) {
        (self.line)(self.context, from.into(), to.into(), width, color.0);
    }

    fn curve(&self, from: (f32, f32), by: (f32, f32), to: (f32, f32), width: f32, color: Color) {
        (self.curve)(self.context, from.into(), by.into(), to.into(), width, color.0);
    }

    fn shape(&self, points: &[(f32, f32)], color: Color) {
        let points: Vec<AtPoint> = points.iter().copied().map(Into::into).collect();
        (self.shape)(self.context, points.as_ptr(), points.len(), color.0);
    }
}

/// # Safety
/// The canvas is as the header says, for as long as this takes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_box(
    canvas: &AtCanvas,
    codepoint: u32,
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    color: u32,
    scale: f32,
) -> bool {
    let is_drawn = boxes::is_drawn(codepoint);
    if is_drawn {
        let cell = Rect::new(x, y, width, height);
        boxes::draw(canvas, codepoint, cell, Color(color), scale);
    }
    is_drawn
}
