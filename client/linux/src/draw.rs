//! Shapes on whole pixels, into what GTK draws.

use gtk::{graphene, gsk, prelude::*};

use crate::theme::Color;

#[derive(Clone, Copy, Debug, PartialEq)]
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
}

/// Takes sizes in pixels of the screen, of which `scale` make one of GTK's.
pub struct Painter<'a> {
    pub to: &'a gtk::Snapshot,
    pub scale: f32,
}

impl Painter<'_> {
    pub fn point(&self, x: f32, y: f32) -> graphene::Point {
        graphene::Point::new(x / self.scale, y / self.scale)
    }

    pub fn rect(&self, rect: Rect) -> graphene::Rect {
        let scale = self.scale;
        graphene::Rect::new(rect.x / scale, rect.y / scale, rect.w / scale, rect.h / scale)
    }

    pub fn fill(&self, rect: Rect, color: Color) {
        self.to.append_color(&color.rgba(), &self.rect(rect));
    }

    pub fn round(&self, rect: Rect, radius: f32, color: Color) {
        let rounded = gsk::RoundedRect::from_rect(self.rect(rect), radius / self.scale);
        self.to.push_rounded_clip(&rounded);
        self.fill(rect, color);
        self.to.pop();
    }

    /// Along the inside of its edge.
    pub fn outline(&self, rect: Rect, thick: f32, color: Color) {
        let rounded = gsk::RoundedRect::from_rect(self.rect(rect), 0.0);
        self.to
            .append_border(&rounded, &[thick / self.scale; 4], &[color.rgba(); 4]);
    }

    pub fn line(&self, from: (f32, f32), to: (f32, f32), thick: f32, color: Color) {
        self.lines(&[from, to], thick, color);
    }

    pub fn lines(&self, points: &[(f32, f32)], thick: f32, color: Color) {
        self.to.append_stroke(
            &self.path(points).to_path(),
            &gsk::Stroke::new(thick / self.scale),
            &color.rgba(),
        );
    }

    /// From one point to another, by way of the corner `at`.
    pub fn curve(&self, from: (f32, f32), at: (f32, f32), to: (f32, f32), thick: f32, color: Color) {
        let path = self.path(&[from]);
        let (at, to) = (self.point(at.0, at.1), self.point(to.0, to.1));
        path.arc_to(at.x(), at.y(), to.x(), to.y());
        let stroke = gsk::Stroke::new(thick / self.scale);
        self.to.append_stroke(&path.to_path(), &stroke, &color.rgba());
    }

    pub fn shape(&self, points: &[(f32, f32)], color: Color) {
        let path = self.path(points);
        path.close();
        self.to
            .append_fill(&path.to_path(), gsk::FillRule::Winding, &color.rgba());
    }

    fn path(&self, points: &[(f32, f32)]) -> gsk::PathBuilder {
        let path = gsk::PathBuilder::new();
        for (index, (x, y)) in points.iter().enumerate() {
            let point = self.point(*x, *y);
            if index == 0 {
                path.move_to(point.x(), point.y());
            } else {
                path.line_to(point.x(), point.y());
            }
        }
        path
    }
}
