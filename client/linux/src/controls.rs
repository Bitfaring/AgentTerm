//! Small pieces the window is made of, and what draws a part of it anew only when it changed.

use std::{
    any::Any,
    cell::{Cell, RefCell},
    rc::Rc,
};

use gtk::{gdk, glib, graphene, prelude::*};

use crate::icons::Icon;

/// A part of the window, made anew when what it is made from is another.
pub struct Region {
    pub holder: gtk::Box,
    last: RefCell<Option<Box<dyn Any>>>,
}

impl Region {
    pub fn new(orientation: gtk::Orientation, classes: &[&str]) -> Self {
        let holder = gtk::Box::new(orientation, 0);
        holder.set_css_classes(classes);
        Self {
            holder,
            last: RefCell::default(),
        }
    }

    pub fn show<K: PartialEq + 'static>(&self, from: K, make: impl FnOnce(&gtk::Box, &K)) {
        let last = self.last.borrow();
        if last.as_ref().and_then(|last| last.downcast_ref()) == Some(&from) {
            return;
        }
        drop(last);
        clear(&self.holder);
        make(&self.holder, &from);
        self.last.replace(Some(Box::new(from)));
    }
}

pub fn clear(holder: &gtk::Box) {
    while let Some(child) = holder.first_child() {
        holder.remove(&child);
    }
}

pub fn row(gap: i32, classes: &[&str]) -> gtk::Box {
    let row = gtk::Box::new(gtk::Orientation::Horizontal, gap);
    row.set_css_classes(classes);
    row
}

pub fn column(gap: i32, classes: &[&str]) -> gtk::Box {
    let column = gtk::Box::new(gtk::Orientation::Vertical, gap);
    column.set_css_classes(classes);
    column
}

/// Of one line, cut off at its end where there is no room.
pub fn label(text: &str, classes: &[&str]) -> gtk::Label {
    gtk::Label::builder()
        .label(text)
        .css_classes(classes.to_vec())
        .ellipsize(gtk::pango::EllipsizeMode::End)
        .xalign(0.0)
        .build()
}

/// Of as many lines as it needs.
pub fn text(text: &str, classes: &[&str]) -> gtk::Label {
    gtk::Label::builder()
        .label(text)
        .css_classes(classes.to_vec())
        .wrap(true)
        .wrap_mode(gtk::pango::WrapMode::WordChar)
        .natural_wrap_mode(gtk::NaturalWrapMode::None)
        .xalign(0.0)
        .build()
}

pub fn space() -> gtk::Box {
    gtk::Box::builder().hexpand(true).build()
}

pub fn dot(class: &str) -> gtk::Box {
    gtk::Box::builder()
        .css_classes(["dot", class])
        .valign(gtk::Align::Center)
        .halign(gtk::Align::Center)
        .build()
}

/// What a button without words does is said where the pointer rests, and to who does not see it.
pub fn name(widget: &impl IsA<gtk::Widget>, name: &str) {
    widget.set_tooltip_text(Some(name));
    let widget = widget.upcast_ref::<gtk::Widget>();
    widget.update_property(&[gtk::accessible::Property::Label(name)]);
}

/// An icon that can be clicked, lit while the pointer is on it. `size` is that of the icon.
pub fn icon_button(icon: &str, label: &str, size: i32, act: impl Fn() + 'static) -> gtk::Button {
    let button = gtk::Button::builder()
        .child(&Icon::new(icon, size))
        .css_classes(["bare", "icon"])
        .valign(gtk::Align::Center)
        .focus_on_click(false)
        .build();
    name(&button, label);
    button.connect_clicked(move |_| act());
    button
}

pub fn button(label: &str, is_main: bool, act: impl Fn() + 'static) -> gtk::Button {
    let button = gtk::Button::with_label(label);
    button.set_css_classes(if is_main {
        &["bare", "push", "main"]
    } else {
        &["bare", "push"]
    });
    button.set_valign(gtk::Align::Center);
    // The keys stay the terminal's.
    button.set_focus_on_click(false);
    button.connect_clicked(move |_| act());
    button
}

/// All of it is a button, which may have others in it. It is there on the press: what is drawn
/// anew before the release would lose a click.
pub fn pressable(widget: &impl IsA<gtk::Widget>, act: impl Fn() + 'static) {
    let widget = widget.upcast_ref::<gtk::Widget>();
    let click = gtk::GestureClick::builder().button(gdk::BUTTON_PRIMARY).build();
    click.connect_pressed(move |click, _, x, y| {
        let Some(widget) = click.widget() else { return };
        let mut under = widget.pick(x, y, gtk::PickFlags::DEFAULT);
        while let Some(part) = under.filter(|part| *part != widget) {
            if part.is::<gtk::Button>() || part.is::<gtk::Switch>() {
                return;
            }
            under = part.parent();
        }
        act();
    });
    widget.add_controller(click);
}

/// The same with the keys, for what Tab goes to.
pub fn with_keys(widget: &impl IsA<gtk::Widget>, act: impl Fn() + 'static) {
    widget.set_focusable(true);
    let keys = gtk::EventControllerKey::new();
    keys.connect_key_pressed(move |keys, key, _, _| {
        let is_own = keys.widget().is_some_and(|widget| widget.is_focus());
        if is_own && matches!(key, gdk::Key::Return | gdk::Key::KP_Enter | gdk::Key::space) {
            act();
            return glib::Propagation::Stop;
        }
        glib::Propagation::Proceed
    });
    widget.add_controller(keys);
}

pub fn on_right_click(widget: &impl IsA<gtk::Widget>, act: impl Fn(&gtk::Widget, (f32, f32)) + 'static) {
    let click = gtk::GestureClick::builder().button(gdk::BUTTON_SECONDARY).build();
    click.connect_pressed(move |click, _, x, y| {
        if let Some(widget) = click.widget() {
            act(&widget, (x as f32, y as f32));
        }
    });
    widget.add_controller(click);
}

/// A line that resizes what is beside it. `moved` is told how far it was dragged since it last was.
pub fn edge(is_upright: bool, moved: impl Fn(f32) + 'static) -> gtk::Box {
    let edge = gtk::Box::builder()
        .css_classes([if is_upright { "edge-upright" } else { "edge-level" }])
        .build();
    edge.set_cursor_from_name(Some(if is_upright { "col-resize" } else { "row-resize" }));
    let drag = gtk::GestureDrag::new();
    // It goes with what it resizes, so the pointer is followed in the window and not in it.
    let place = move |drag: &gtk::GestureDrag, x: f64, y: f64| {
        let (edge, start) = (drag.widget()?, drag.start_point()?);
        let point = graphene::Point::new((start.0 + x) as f32, (start.1 + y) as f32);
        let point = edge.compute_point(&edge.root()?, &point)?;
        Some(if is_upright { point.x() } else { point.y() })
    };
    let last = Rc::new(Cell::new(0.0));
    let first = last.clone();
    drag.connect_drag_begin(move |drag, _, _| {
        drag.set_state(gtk::EventSequenceState::Claimed);
        first.set(place(drag, 0.0, 0.0).unwrap_or_default());
    });
    drag.connect_drag_update(move |drag, x, y| {
        if let Some(now) = place(drag, x, y) {
            moved(now - last.replace(now));
        }
    });
    edge.add_controller(drag);
    edge
}

/// Goes sideways, without a bar that says so.
pub fn sideways() -> gtk::ScrolledWindow {
    gtk::ScrolledWindow::builder()
        .hscrollbar_policy(gtk::PolicyType::External)
        .vscrollbar_policy(gtk::PolicyType::Never)
        .propagate_natural_width(true)
        .build()
}
