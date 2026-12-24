//! A place in the window, in pixels.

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

    /// The part of it that is in `other` too.
    pub fn within(self, other: Self) -> Self {
        let (x, y) = (self.x.max(other.x), self.y.max(other.y));
        let (right, bottom) = (self.right().min(other.right()), self.bottom().min(other.bottom()));
        Self::new(x, y, (right - x).max(0.0), (bottom - y).max(0.0))
    }

    /// Smaller by `x` and `y` on each side.
    pub fn inset(self, x: f32, y: f32) -> Self {
        Self::new(self.x + x, self.y + y, self.w - 2.0 * x, self.h - 2.0 * y)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parts_of_it() {
        let whole = Rect::new(10.0, 20.0, 100.0, 50.0);
        assert_eq!((whole.right(), whole.bottom()), (110.0, 70.0));
        assert!(whole.contains((10.0, 20.0)) && !whole.contains((110.0, 20.0)));
        assert_eq!(whole.inset(5.0, 10.0), Rect::new(15.0, 30.0, 90.0, 30.0));
        let other = Rect::new(100.0, 0.0, 50.0, 30.0);
        assert_eq!(whole.within(other), Rect::new(100.0, 20.0, 10.0, 10.0));
        assert_eq!(whole.within(Rect::new(200.0, 0.0, 5.0, 30.0)).w, 0.0);
    }
}
