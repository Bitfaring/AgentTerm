//! Shapes on whole pixels, into what GTK draws.

use agentterm_desktop::{boxes::Canvas, rect::Rect};
use gtk::{graphene, gsk, prelude::*};

use crate::theme::{Color, rgba};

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
        self.to.append_color(&rgba(color), &self.rect(rect));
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
            .append_border(&rounded, &[thick / self.scale; 4], &[rgba(color); 4]);
    }

    pub fn lines(&self, points: &[(f32, f32)], thick: f32, color: Color) {
        self.to.append_stroke(
            &self.path(points).to_path(),
            &gsk::Stroke::new(thick / self.scale),
            &rgba(color),
        );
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

impl Canvas for Painter<'_> {
    fn fill(&self, rect: Rect, color: Color) {
        self.fill(rect, color);
    }

    fn line(&self, from: (f32, f32), to: (f32, f32), thick: f32, color: Color) {
        self.lines(&[from, to], thick, color);
    }

    fn curve(&self, from: (f32, f32), by: (f32, f32), to: (f32, f32), thick: f32, color: Color) {
        let path = self.path(&[from]);
        let (by, to) = (self.point(by.0, by.1), self.point(to.0, to.1));
        path.arc_to(by.x(), by.y(), to.x(), to.y());
        let stroke = gsk::Stroke::new(thick / self.scale);
        self.to.append_stroke(&path.to_path(), &stroke, &rgba(color));
    }

    fn shape(&self, points: &[(f32, f32)], color: Color) {
        let path = self.path(points);
        path.close();
        self.to
            .append_fill(&path.to_path(), gsk::FillRule::Winding, &rgba(color));
    }
}
