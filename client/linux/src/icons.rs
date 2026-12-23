//! The icons, drawn as lines in the color of the text around them. They are the app's own: which
//! ones a desktop's theme has is not known.

use std::cell::{Cell, RefCell};

use gtk::{glib, graphene, gsk, prelude::*, subclass::prelude::*};

/// Each is drawn on a square this wide.
const SIDE: f32 = 24.0;
const THICK: f32 = 1.8;

/// By the names plugins use, which docs/PLUGINS.md lists, and a few of the window's own.
fn path(name: &str) -> &'static str {
    match name {
        "agent" => {
            "M12 3 C12.8 8.6 15.4 11.2 21 12 C15.4 12.8 12.8 15.4 12 21 C11.2 15.4 8.6 12.8 3 12 C8.6 11.2 11.2 8.6 12 3 Z"
        }
        "terminal" => {
            "M5 4.5 H19 A2 2 0 0 1 21 6.5 V17.5 A2 2 0 0 1 19 19.5 H5 A2 2 0 0 1 3 17.5 V6.5 A2 2 0 0 1 5 4.5 Z M7 9 L10 12 L7 15 M12.5 15 H16.5"
        }
        "computer" => {
            "M5 4 H19 A2 2 0 0 1 21 6 V14 A2 2 0 0 1 19 16 H5 A2 2 0 0 1 3 14 V6 A2 2 0 0 1 5 4 Z M12 16 V20 M8 20 H16"
        }
        "folder" => {
            "M3.5 18.5 V6.5 A1.5 1.5 0 0 1 5 5 H9 L11 7.5 H19 A1.5 1.5 0 0 1 20.5 9 V18.5 A1 1 0 0 1 19.5 19.5 H4.5 A1 1 0 0 1 3.5 18.5 Z"
        }
        "phone" => {
            "M8.5 3 H15.5 A1.5 1.5 0 0 1 17 4.5 V19.5 A1.5 1.5 0 0 1 15.5 21 H8.5 A1.5 1.5 0 0 1 7 19.5 V4.5 A1.5 1.5 0 0 1 8.5 3 Z M11 18 H13"
        }
        "add" => "M12 5 V19 M5 12 H19",
        "remove" => {
            "M4.5 7 H19.5 M9.5 7 V4.5 H14.5 V7 M6.5 7 L7.5 20 H16.5 L17.5 7 M10.3 11 V16 M13.7 11 V16"
        }
        "close" => "M6 6 L18 18 M18 6 L6 18",
        "check" => "M5 12.5 L10 17.5 L19 7",
        "up" => "M12 19.5 V5 M6 11 L12 5 L18 11",
        "home" => "M4 11 L12 4 L20 11 M6 9.5 V20 H18 V9.5 M10 20 V14 H14 V20",
        "file" => "M6.5 3.5 H14 L18.5 8 V20.5 H6.5 Z M14 3.5 V8 H18.5 M9.5 12.5 H15.5 M9.5 16 H15.5",
        "refresh" => "M19.5 12 A7.5 7.5 0 1 1 17 6.4 M19.5 3.5 V8 H15",
        "undo" => "M8.5 5 L4 9.5 L8.5 14 M4 9.5 H14 A5 5 0 0 1 14 19.5 H9",
        "edit" => "M4.5 19.5 L5.5 15 L16 4.5 L19.5 8 L9 18.5 Z M13.5 7 L17 10.5",
        "search" => "M10.5 4 A6.5 6.5 0 1 1 10.5 17 A6.5 6.5 0 1 1 10.5 4 Z M15.3 15.3 L20 20",
        "settings" => {
            "M4 7 H8.5 M13.5 7 H20 M11 4.5 A2.5 2.5 0 1 1 11 9.5 A2.5 2.5 0 1 1 11 4.5 Z M4 17 H10.5 M15.5 17 H20 M13 14.5 A2.5 2.5 0 1 1 13 19.5 A2.5 2.5 0 1 1 13 14.5 Z"
        }
        "book" => {
            "M12 6.5 C10 4.8 7 4.5 4 5 V18.5 C7 18 10 18.3 12 20 C14 18.3 17 18 20 18.5 V5 C17 4.5 14 4.8 12 6.5 Z M12 6.5 V20"
        }
        "server" => "M4.5 4.5 H19.5 V10.5 H4.5 Z M4.5 13.5 H19.5 V19.5 H4.5 Z M8 7.5 H8.1 M8 16.5 H8.1",
        "link" => {
            "M10 14 A4 4 0 0 0 15.7 14 L19 10.7 A4 4 0 0 0 13.3 5 L12 6.3 M14 10 A4 4 0 0 0 8.3 10 L5 13.3 A4 4 0 0 0 10.7 19 L12 17.7"
        }
        "history" => "M5 8 A8 8 0 1 1 4 12 M4.5 3.5 V8 H9 M12 8 V12.5 L15 14.5",
        "star" => {
            "M12 3.5 L14.6 9 L20.5 9.8 L16.2 13.9 L17.3 19.8 L12 16.9 L6.7 19.8 L7.8 13.9 L3.5 9.8 L9.4 9 Z"
        }
        "warning" => "M12 4 L21 19.5 H3 Z M12 10 V14 M12 16.8 V16.9",
        "bolt" => "M13 3 L5.5 13.5 H11.5 L10.5 21 L18.5 10.5 H12.5 Z",
        "branch" => {
            "M7 8 V16 M7 3.5 A2.2 2.2 0 1 1 7 7.9 A2.2 2.2 0 1 1 7 3.5 Z M7 16 A2.2 2.2 0 1 1 7 20.4 A2.2 2.2 0 1 1 7 16 Z M17 5.5 A2.2 2.2 0 1 1 17 9.9 A2.2 2.2 0 1 1 17 5.5 Z M17 10 C17 13.5 13 13 7 14.5"
        }
        "download" => "M12 4 V15 M6.5 10 L12 15.5 L17.5 10 M5 20 H19",
        "upload" => "M12 16 V5 M6.5 10 L12 4.5 L17.5 10 M5 20 H19",
        "open" => "M13 4.5 H19.5 V11 M19.5 4.5 L11 13 M17.5 14 V19.5 H4.5 V6.5 H10",
        "panel" => {
            "M5 4.5 H19 A2 2 0 0 1 21 6.5 V17.5 A2 2 0 0 1 19 19.5 H5 A2 2 0 0 1 3 17.5 V6.5 A2 2 0 0 1 5 4.5 Z M15 4.5 V19.5"
        }
        "down" => "M6 9.5 L12 15.5 L18 9.5",
        "right" => "M9.5 6 L15.5 12 L9.5 18",
        // Another is shown as a plugin's.
        _ => {
            "M10 5.5 A2 2 0 0 1 14 5.5 V7 H18 V11 H19 A2 2 0 0 1 19 15 H18 V19.5 H5 V15 H6 A2 2 0 0 0 6 11 H5 V7 H10 Z"
        }
    }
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
