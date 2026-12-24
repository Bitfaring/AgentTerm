//! Where the parts of the window are.

use agentterm_desktop::{Desk, rect::Rect};
use agentterm_model::Side;

pub const TITLE: f32 = 44.0;
pub const TABS: f32 = 37.0;
/// The bar of places at the window's left edge.
const PLACES: f32 = 46.0;
const STATUS: f32 = 26.0;
const WINDOW_BUTTON: f32 = 46.0;

/// Where the parts of the window are.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Layout {
    /// The tool bar, over the whole width.
    pub title: Rect,
    pub places: Rect,
    /// What the bar of places opens.
    pub list: Rect,
    pub tabs: Rect,
    /// Where the terminal is, or a view in its place.
    pub terminal: Rect,
    pub status: Rect,
    pub top: Rect,
    pub right: Rect,
    pub bottom: Rect,
}

/// A half of the middle, or all of it while the window is not split.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct HalfPlace {
    pub side: Side,
    pub tabs: Rect,
    /// Where the terminal is, or a view in its place.
    pub terminal: Rect,
}

/// How large the areas for views are, before the window's scale. 0 for one that is not there.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Areas {
    /// In pixels already: as high as what is in it.
    pub top: f32,
    pub left: f32,
    pub right: f32,
    pub bottom: f32,
}

impl Layout {
    pub fn new(width: f32, height: f32, scale: f32, areas: Areas, is_bare: bool) -> Self {
        let px = |size: f32| (size * scale).round();
        if is_bare {
            return Self {
                terminal: Rect::new(0.0, 0.0, width, height),
                ..Self::default()
            };
        }
        let (title, tabs, status, places) = (px(TITLE), px(TABS), px(STATUS), px(PLACES));
        // The terminal keeps a part of the window, however large the others were made.
        let room = (width - places).max(0.0);
        let list = px(areas.left).min((room * 0.4).round());
        let right = px(areas.right).min(((room - list) * 0.6).round());
        let (x, middle) = (places + list, room - list - right);
        let below = (height - title).max(0.0);
        let room = (below - tabs - status).max(0.0);
        let bottom = px(areas.bottom).min((room * 0.7).round());
        let top = areas.top.min((room * 0.3).round());
        let first = title + tabs;
        Self {
            title: Rect::new(0.0, 0.0, width, title),
            places: Rect::new(0.0, title, places, below),
            list: Rect::new(places, title, list, below),
            tabs: Rect::new(x, title, middle, tabs),
            top: Rect::new(x, first, middle, top),
            terminal: Rect::new(x, first + top, middle, (room - top - bottom).max(0.0)),
            bottom: Rect::new(x, first + room - bottom, middle, bottom),
            status: Rect::new(x, height - status, middle, status),
            right: Rect::new(x + middle, title, right, below),
        }
    }

    /// Where the halves are. The area at the top is then over both, and the terminal's place is what
    /// is under the tabs.
    pub fn halves(&mut self, desk: &Desk, line: f32) -> Vec<HalfPlace> {
        let tabs = self.tabs;
        if desk.split().is_none() {
            return vec![HalfPlace {
                side: desk.side(),
                tabs,
                terminal: self.terminal,
            }];
        }
        if !desk.is_bare {
            self.top.y = tabs.y;
        }
        let area = Rect::new(
            self.terminal.x,
            self.terminal.y - tabs.h,
            self.terminal.w,
            self.terminal.h + tabs.h,
        );
        let halves = desk.places(area, line).into_iter();
        let half = |(side, place): (Side, Rect)| HalfPlace {
            side,
            tabs: Rect { h: tabs.h, ..place },
            terminal: Rect::new(place.x, place.y + tabs.h, place.w, (place.h - tabs.h).max(0.0)),
        };
        halves.map(half).collect()
    }
}

/// The buttons Windows' own hit testing has to know of: minimize, maximize, close.
pub fn window_buttons(title: Rect, scale: f32) -> [Rect; 3] {
    let width = (WINDOW_BUTTON * scale).round();
    [3.0, 2.0, 1.0].map(|place| Rect::new(title.right() - place * width, 0.0, width, title.h))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_parts_fill_the_window() {
        let layout = Layout::new(1000.0, 700.0, 1.0, Areas::default(), false);
        assert_eq!((layout.title.w, layout.title.bottom()), (1000.0, layout.places.y));
        assert_eq!(layout.places.right(), layout.terminal.x);
        assert_eq!(layout.tabs.bottom(), layout.terminal.y);
        assert_eq!(layout.terminal.bottom(), layout.status.y);
        assert_eq!((layout.status.right(), layout.status.bottom()), (1000.0, 700.0));
        let areas = Areas {
            top: 40.0,
            left: 200.0,
            right: 300.0,
            bottom: 200.0,
        };
        let layout = Layout::new(1200.0, 900.0, 1.0, areas, false);
        assert_eq!(layout.places.right(), layout.list.x);
        assert_eq!(layout.list.right(), layout.tabs.x);
        assert_eq!(layout.tabs.bottom(), layout.top.y);
        assert_eq!(layout.top.bottom(), layout.terminal.y);
        assert_eq!(layout.terminal.bottom(), layout.bottom.y);
        assert_eq!(layout.bottom.bottom(), layout.status.y);
        assert_eq!(layout.terminal.right(), layout.right.x);
        assert_eq!((layout.right.y, layout.right.bottom()), (layout.title.h, 900.0));
        assert_eq!(layout.right.right(), 1200.0);
        let small = Layout::new(420.0, 300.0, 1.0, areas, false);
        assert!(small.terminal.w > 80.0 && small.terminal.h > 10.0, "{small:?}");
        let bare = Layout::new(1000.0, 700.0, 1.5, areas, true);
        assert_eq!(bare.terminal, Rect::new(0.0, 0.0, 1000.0, 700.0));
    }
}
