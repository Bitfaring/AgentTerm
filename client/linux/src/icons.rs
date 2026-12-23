//! The icons, drawn as lines in the color of the text around them. They are the app's own: which
//! ones a desktop's theme has is not known.

use std::cell::{Cell, RefCell};

use gtk::{glib, graphene, gsk, prelude::*, subclass::prelude::*};

/// Each is drawn on a square this wide.
const SIDE: f32 = 24.0;
const THICK: f32 = 1.8;

fn path(name: &str) -> &'static str {
    let named = |wanted: &str| {
        let mut all = include_str!("../../icons/icons.txt").lines();
        all.find_map(|line| line.strip_prefix(wanted)?.strip_prefix(' '))
    };
    // One that is not known is shown as a plugin's.
    named(name).or_else(|| named("puzzle")).unwrap_or_default()
}

mod imp {
    use super::*;

    #[derive(Default)]
    pub struct Icon {
        pub path: RefCell<Option<gsk::Path>>,
        pub size: Cell<i32>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Icon {
        const NAME: &'static str = "AgentTermIcon";
        type Type = super::Icon;
        type ParentType = gtk::Widget;

        fn class_init(class: &mut Self::Class) {
            class.set_css_name("icon");
            class.set_accessible_role(gtk::AccessibleRole::Presentation);
        }
    }

    impl ObjectImpl for Icon {}

    impl WidgetImpl for Icon {
        fn measure(&self, _: gtk::Orientation, _: i32) -> (i32, i32, i32, i32) {
            (self.size.get(), self.size.get(), -1, -1)
        }

        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            let widget = self.obj();
            let Some(path) = &*self.path.borrow() else { return };
            let size = self.size.get() as f32;
            let (left, top) = (widget.width() as f32 - size, widget.height() as f32 - size);
            snapshot.save();
            snapshot.translate(&graphene::Point::new(left / 2.0, top / 2.0));
            snapshot.scale(size / SIDE, size / SIDE);
            let stroke = gsk::Stroke::new(THICK);
            stroke.set_line_cap(gsk::LineCap::Round);
            stroke.set_line_join(gsk::LineJoin::Round);
            snapshot.append_stroke(path, &stroke, &widget.color());
            snapshot.restore();
        }
    }
}

glib::wrapper! {
    pub struct Icon(ObjectSubclass<imp::Icon>)
        @extends gtk::Widget,
        @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Icon {
    pub fn new(name: &str, size: i32) -> Self {
        let icon: Self = glib::Object::new();
        icon.imp().size.set(size);
        icon.imp().path.replace(gsk::Path::parse(path(name)).ok());
        icon.set_valign(gtk::Align::Center);
        icon
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_can_be_drawn() {
        let all = include_str!("../../icons/icons.txt").lines();
        for line in all.filter(|line| !line.starts_with('#')) {
            let name = line.split(' ').next().unwrap_or_default();
            assert!(gsk::Path::parse(path(name)).is_ok(), "{line}");
        }
        assert_eq!(path("no such icon"), path("puzzle"));
        assert_ne!(path("agent"), path("puzzle"));
    }
}
