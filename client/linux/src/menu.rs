//! Menus, which hang from the window: what was clicked may be drawn anew while one is open.

use std::rc::Rc;

use gtk::{gdk, glib, graphene, prelude::*};

use crate::icons::Icon;

pub struct Item {
    label: String,
    is_chosen: bool,
    /// Apart from the one above it.
    is_apart: bool,
    act: Rc<dyn Fn()>,
}

impl Item {
    pub fn new(label: impl Into<String>, act: impl Fn() + 'static) -> Self {
        Self {
            label: label.into(),
            is_chosen: false,
            is_apart: false,
            act: Rc::new(act),
        }
    }

    pub fn chosen(mut self, is_chosen: bool) -> Self {
        self.is_chosen = is_chosen;
        self
    }

    pub fn apart(mut self) -> Self {
        self.is_apart = true;
        self
    }
}

/// At `point` of a widget, or under the whole of it.
pub fn show(
    root: &gtk::Overlay,
    at: &gtk::Widget,
    point: Option<(f32, f32)>,
    items: Vec<Item>,
    closed: impl Fn() + 'static,
) {
    let popover = gtk::Popover::builder()
        .has_arrow(false)
        .position(gtk::PositionType::Bottom)
        .css_classes(["menu"])
        .build();
    let list = gtk::Box::new(gtk::Orientation::Vertical, 0);
    let has_chosen = items.iter().any(|item| item.is_chosen);
    for (index, item) in items.into_iter().enumerate() {
        if item.is_apart && index > 0 {
            list.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        }
        let line = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        if has_chosen {
            let mark = Icon::new("check", 14);
            mark.set_opacity(if item.is_chosen { 1.0 } else { 0.0 });
            line.append(&mark);
        }
        let label = gtk::Label::builder().label(&item.label).xalign(0.0).build();
        line.append(&label);
        let button = gtk::Button::builder()
            .child(&line)
            .css_classes(["bare", "item"])
            .build();
        let popover = popover.downgrade();
        button.connect_clicked(move |_| {
            if let Some(popover) = popover.upgrade() {
                popover.popdown();
            }
            (item.act)();
        });
        list.append(&button);
    }
    let scroller = gtk::ScrolledWindow::builder()
        .hscrollbar_policy(gtk::PolicyType::Never)
        .propagate_natural_height(true)
        .propagate_natural_width(true)
        .max_content_height(420)
        .child(&list)
        .build();
    popover.set_child(Some(&scroller));
    popover.set_parent(root);
    let (x, y, height) = match point {
        Some((x, y)) => (x, y, 1.0),
        None => (at.width() as f32 / 2.0, 0.0, at.height() as f32),
    };
    if let Some(corner) = at.compute_point(root, &graphene::Point::new(x, y)) {
        let place = gdk::Rectangle::new(corner.x() as i32, corner.y() as i32, 1, height as i32);
        popover.set_pointing_to(Some(&place));
    }
    popover.connect_closed(move |popover| {
        closed();
        // After what was chosen is done.
        let popover = popover.clone();
        glib::idle_add_local_once(move || popover.unparent());
    });
    popover.popup();
}
