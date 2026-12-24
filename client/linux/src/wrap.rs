//! Widgets side by side, and on a line below when they do not fit. A `GtkFlowBox` asks for the width
//! of one of them only, and is then not as high as its lines.

use gtk::{glib, prelude::*, subclass::prelude::*};

const GAP: i32 = 8;

mod imp {
    use super::*;

    #[derive(Default)]
    pub struct Wrap;

    #[glib::object_subclass]
    impl ObjectSubclass for Wrap {
        const NAME: &'static str = "AgentTermWrap";
        type Type = super::Wrap;
        type ParentType = gtk::LayoutManager;
    }

    impl ObjectImpl for Wrap {}

    impl LayoutManagerImpl for Wrap {
        fn request_mode(&self, _holder: &gtk::Widget) -> gtk::SizeRequestMode {
            gtk::SizeRequestMode::HeightForWidth
        }

        fn measure(
            &self,
            holder: &gtk::Widget,
            orientation: gtk::Orientation,
            other: i32,
        ) -> (i32, i32, i32, i32) {
            let (least, usual) = if orientation == gtk::Orientation::Horizontal {
                let widths = || children(holder).map(|child| child.measure(orientation, -1));
                let least = widths().map(|(least, ..)| least).max();
                let all: i32 = widths().map(|(_, usual, ..)| usual + GAP).sum();
                (least.unwrap_or(0), (all - GAP).max(0))
            } else {
                let height = place(holder, if other < 0 { i32::MAX } else { other }, |_, _| {});
                (height, height)
            };
            (least, usual, -1, -1)
        }

        fn allocate(&self, holder: &gtk::Widget, width: i32, _height: i32, _baseline: i32) {
            place(holder, width, |child, place| child.size_allocate(&place, -1));
        }
    }

    fn children(holder: &gtk::Widget) -> impl Iterator<Item = gtk::Widget> {
        let next = |child: &gtk::Widget| child.next_sibling();
        std::iter::successors(holder.first_child(), next).filter(|child| child.should_layout())
    }

    /// Returns how high all of them are.
    fn place(holder: &gtk::Widget, width: i32, mut put: impl FnMut(&gtk::Widget, gtk::Allocation)) -> i32 {
        let (mut x, mut y, mut line) = (0, 0, 0);
        for child in children(holder) {
            let (_, size) = child.preferred_size();
            let own = size.width().min(width);
            if x > 0 && own > width - x {
                (x, y, line) = (0, y + line + GAP, 0);
            }
            put(&child, gtk::Allocation::new(x, y, own, size.height()));
            x += own + GAP;
            line = line.max(size.height());
        }
        y + line
    }
}

glib::wrapper! {
    pub struct Wrap(ObjectSubclass<imp::Wrap>) @extends gtk::LayoutManager;
}

/// An empty one.
pub fn holder() -> gtk::Box {
    let holder = gtk::Box::new(gtk::Orientation::Horizontal, 0);
    holder.set_layout_manager(Some(glib::Object::new::<Wrap>()));
    holder
}
