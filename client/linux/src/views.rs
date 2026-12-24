//! What a plugin shows, drawn as it says it.

use std::{
    cell::{Cell, RefCell},
    rc::Rc,
};

use agentterm_protocol::ui::{Button, Input, Line, LineKind, Part, Row};
use gtk::{glib, prelude::*};

use crate::{
    controls::{self, column, icon_button, label, row, text},
    icons::Icon,
    theme,
    window::{Data, Window},
};

const SIDE: i32 = 14;
const INDENT: i32 = 14;
const MOST_DEPTH: u8 = 20;
const MOST_FIELD_LINES: u8 = 20;
const FIELD_LINE: i32 = 18;

type SetText = Rc<dyn Fn(&str)>;

/// A part as it is on screen.
struct Drawn {
    part: Part,
    widget: gtk::Widget,
    /// Puts another text in a field, without that being taken for the user's.
    set_text: Option<SetText>,
}

impl Drawn {
    /// Whether it can stay for a part that is another: a field does, with what is being typed in
    /// it, while it is the same field.
    fn can_be(&self, part: &Part) -> bool {
        match (&self.part, part) {
            (Part::Input(was), Part::Input(is)) => {
                (&was.id, &was.hint, was.lines) == (&is.id, &is.hint, is.lines)
            }
            (was, is) => was == is,
        }
    }
}

pub struct Page {
    scroller: gtk::ScrolledWindow,
    list: gtk::Box,
    view: RefCell<String>,
    drawn: RefCell<Vec<Drawn>>,
}

impl Page {
    pub fn new() -> Self {
        let list = column(0, &["page"]);
        let scroller = gtk::ScrolledWindow::builder()
            .hscrollbar_policy(gtk::PolicyType::Never)
            .vexpand(true)
            .child(&list)
            .build();
        Self {
            scroller,
            list,
            view: RefCell::default(),
            drawn: RefCell::default(),
        }
    }

    pub fn widget(&self) -> &gtk::ScrolledWindow {
        &self.scroller
    }

    /// Draws only what is another: a list of files keeps its place, and a field its cursor.
    pub fn show(&self, window: &Window, data: &Data, view: &str) {
        let mut old = self.drawn.take();
        if *self.view.borrow() != view {
            self.view.replace(view.into());
            controls::clear(&self.list);
            old.clear();
            self.scroller.vadjustment().set_value(0.0);
        }
        let parts = data
            .desk
            .state
            .contents
            .get(view)
            .map_or(&[][..], |content| content.0.as_slice());
        let same_before = (old.iter().zip(parts))
            .take_while(|(drawn, part)| drawn.can_be(part))
            .count();
        let rest = old.len().min(parts.len()) - same_before;
        let same_after = (old.iter().rev().zip(parts.iter().rev()))
            .take(rest)
            .take_while(|(drawn, part)| drawn.can_be(part))
            .count();
        let changed = same_before..parts.len() - same_after;
        let after = old.split_off(old.len() - same_after);
        // Fields are found again wherever they are now.
        let mut gone = old.split_off(same_before);
        let mut after = after.into_iter();
        let mut before: Option<gtk::Widget> = None;
        let mut drawn = Vec::with_capacity(parts.len());
        let mut kept = old.into_iter();
        for (index, part) in parts.iter().enumerate() {
            let mut one = if index < changed.start {
                kept.next().expect("as many as are the same")
            } else if index >= changed.end {
                after.next().expect("as many as are the same")
            } else if let Some(found) = gone.iter().position(|one| one.can_be(part)) {
                gone.remove(found)
            } else {
                let made = draw(window, data, view, part);
                self.list.append(&made.widget);
                made
            };
            if changed.contains(&index) {
                self.list.reorder_child_after(&one.widget, before.as_ref());
            }
            if let (Part::Input(was), Part::Input(is), Some(set)) = (&one.part, part, &one.set_text)
                && was.revision != is.revision
            {
                set(data.written(view, &is.id).unwrap_or(&is.value));
            }
            one.part = part.clone();
            before = Some(one.widget.clone());
            drawn.push(one);
        }
        for one in gone {
            self.list.remove(&one.widget);
        }
        self.drawn.replace(drawn);
    }
}

fn draw(window: &Window, data: &Data, view: &str, part: &Part) -> Drawn {
    let mut set_text = None;
    let widget: gtk::Widget = match part {
        Part::Heading { text: said } => {
            let said = text(said, &["heading", "faint"]);
            margins(&said, 12, 6);
            said.upcast()
        }
        Part::Text { text: said, color } => {
            let said = text(said, color.map(theme::tint).as_slice());
            said.set_selectable(true);
            margins(&said, 4, 4);
            said.upcast()
        }
        Part::Row(row) => draw_row(window, view, row).upcast(),
        Part::Buttons { buttons } => draw_buttons(window, view, buttons).upcast(),
        Part::Input(input) => {
            let (field, set) = draw_field(window, data, view, input);
            set_text = Some(set);
            field.upcast()
        }
        Part::Switch {
            action,
            title,
            detail,
            is_on,
        } => {
            let line = row(8, &[]);
            margins(&line, 6, 6);
            let said = column(2, &[]);
            said.set_hexpand(true);
            said.append(&text(title, &[]));
            if !detail.is_empty() {
                said.append(&text(detail, &["small", "faint"]));
            }
            line.append(&said);
            let (window, view, action) = (window.clone(), view.to_owned(), action.clone());
            let switch = switch(title, *is_on, move |is_on| {
                window.act(&view, &action, Some(is_on))
            });
            line.append(&switch);
            line.upcast()
        }
        Part::Code { lines } => draw_code(lines).upcast(),
    };
    Drawn {
        part: part.clone(),
        widget,
        set_text,
    }
}

fn margins(widget: &impl IsA<gtk::Widget>, above: i32, below: i32) {
    widget.set_margin_start(SIDE);
    widget.set_margin_end(SIDE);
    widget.set_margin_top(above);
    widget.set_margin_bottom(below);
}

pub fn switch(name: &str, is_on: bool, turned: impl Fn(bool) + 'static) -> gtk::Switch {
    let switch = gtk::Switch::builder()
        .active(is_on)
        .valign(gtk::Align::Center)
        .build();
    switch.update_property(&[gtk::accessible::Property::Label(name)]);
    switch.connect_active_notify(move |switch| turned(switch.is_active()));
    switch
}

fn draw_row(window: &Window, view: &str, part: &Row) -> gtk::Box {
    let line = row(6, &["part-row"]);
    let inside = row(6, &[]);
    inside.set_hexpand(true);
    inside.set_margin_start(6 + i32::from(part.depth.min(MOST_DEPTH)) * INDENT);
    if let Some(is_open) = part.is_open {
        let mark = Icon::new(if is_open { "down" } else { "right" }, 11);
        mark.add_css_class("dim");
        inside.append(&mark);
    }
    let tint = part.color.map_or("dim", theme::tint);
    if !part.icon.is_empty() {
        let icon = Icon::new(&part.icon, 15);
        icon.add_css_class(tint);
        inside.append(&icon);
    }
    let title = label(&part.title, &[]);
    title.set_tooltip_text(Some(&part.title));
    inside.append(&title);
    if !part.detail.is_empty() {
        let detail = label(&part.detail, &["small", "faint"]);
        detail.set_ellipsize(gtk::pango::EllipsizeMode::Start);
        inside.append(&detail);
    }
    line.append(&inside);
    // What can be done takes the place of the badge under the pointer.
    let end = gtk::Overlay::new();
    let buttons = row(2, &["hover"]);
    for button in &part.buttons {
        let (window, view, what) = (window.clone(), view.to_owned(), button.clone());
        let act = move || window.act_button(&view, &what);
        if button.icon.is_empty() {
            buttons.append(&controls::button(&button.title, false, act));
        } else {
            buttons.append(&icon_button(&button.icon, &button.title, 13, act));
        }
    }
    end.set_child(Some(&buttons));
    if !part.badge.is_empty() {
        let badge = label(&part.badge, &["small", "strong", "badge", tint]);
        badge.set_halign(gtk::Align::End);
        if !part.buttons.is_empty() {
            badge.add_css_class("swaps");
        }
        // It has its own width where there are no buttons.
        end.add_overlay(&badge);
        end.set_measure_overlay(&badge, true);
        badge.set_can_target(false);
    }
    line.append(&end);
    if part.is_chosen {
        line.add_css_class("chosen");
    }
    if let Some(action) = &part.action {
        line.add_css_class("pressable");
        line.update_property(&[gtk::accessible::Property::Label(&part.title)]);
        let act = {
            let (window, view, action) = (window.clone(), view.to_owned(), action.clone());
            move || window.act(&view, &action, None)
        };
        controls::with_keys(&line, act.clone());
        controls::pressable(&line, act);
    }
    line
}

/// Side by side, and on a line below when they do not fit.
fn draw_buttons(window: &Window, view: &str, buttons: &[Button]) -> gtk::FlowBox {
    let flow = gtk::FlowBox::builder()
        .selection_mode(gtk::SelectionMode::None)
        .column_spacing(8)
        .row_spacing(8)
        .max_children_per_line(buttons.len().max(1) as u32)
        .halign(gtk::Align::Start)
        .build();
    margins(&flow, 6, 6);
    for button in buttons {
        let (window, view, what) = (window.clone(), view.to_owned(), button.clone());
        let widget = controls::button(&button.title, button.is_main, move || {
            window.act_button(&view, &what);
        });
        let child = gtk::FlowBoxChild::builder()
            .child(&widget)
            .focusable(false)
            .build();
        flow.append(&child);
    }
    flow
}

fn draw_field(window: &Window, data: &Data, view: &str, input: &Input) -> (gtk::Box, SetText) {
    let holder = column(4, &[]);
    margins(&holder, 4, 4);
    let now = data.written(view, &input.id).unwrap_or(&input.value);
    let is_set = Rc::new(Cell::new(false));
    let write = {
        let (window, view, id, is_set) = (window.clone(), view.to_owned(), input.id.clone(), is_set.clone());
        move |text: &str| {
            if !is_set.get() {
                window.write(&view, &id, text);
            }
        }
    };
    let set: SetText;
    if input.lines > 1 {
        if !input.hint.is_empty() {
            holder.append(&label(&input.hint, &["small", "dim"]));
        }
        let field = text_field(now, i32::from(input.lines.min(MOST_FIELD_LINES)), &input.hint);
        let buffer = field.1.buffer();
        buffer.connect_changed(move |buffer| write(&text_of(buffer)));
        set = Rc::new(move |text| {
            is_set.set(true);
            buffer.set_text(text);
            is_set.set(false);
        });
        holder.append(&field.0);
    } else {
        let field = gtk::Entry::builder()
            .text(now)
            .placeholder_text(&input.hint)
            .build();
        field.update_property(&[gtk::accessible::Property::Label(&input.hint)]);
        field.connect_changed(move |field| write(&field.text()));
        let (to, view) = (window.clone(), view.to_owned());
        field.connect_activate(move |_| {
            if let Some(main) = to.with(|data| main_button(data, &view)) {
                to.act_button(&view, &main);
            }
        });
        let entry = field.clone();
        set = Rc::new(move |text| {
            is_set.set(true);
            entry.set_text(text);
            is_set.set(false);
        });
        holder.append(&field);
    }
    (holder, set)
}

/// What Return does in a field of one line.
fn main_button(data: &Data, view: &str) -> Option<Button> {
    let parts = data.desk.state.contents.get(view)?.0.iter();
    let buttons = parts.filter_map(|part| match part {
        Part::Buttons { buttons } => Some(buttons),
        _ => None,
    });
    buttons.flatten().find(|button| button.is_main).cloned()
}

/// Of some lines, with what it scrolls in.
pub fn text_field(text: &str, lines: i32, name: &str) -> (gtk::ScrolledWindow, gtk::TextView) {
    let field = gtk::TextView::builder()
        .css_classes(["field"])
        .wrap_mode(gtk::WrapMode::WordChar)
        // Tab goes on to what is next, as in the other fields.
        .accepts_tab(false)
        .build();
    field.buffer().set_text(text);
    field.update_property(&[gtk::accessible::Property::Label(name)]);
    let scroller = gtk::ScrolledWindow::builder()
        .hscrollbar_policy(gtk::PolicyType::Never)
        .min_content_height(lines * FIELD_LINE + 14)
        .child(&field)
        .build();
    (scroller, field)
}

pub fn text_of(buffer: &gtk::TextBuffer) -> glib::GString {
    buffer.text(&buffer.start_iter(), &buffer.end_iter(), false)
}

/// Text in the terminal's font, line by line: a file, or what was changed in it. The numbers are
/// apart, so that what is copied is without them.
fn draw_code(lines: &[Line]) -> gtk::Box {
    let holder = row(0, &["mono"]);
    if lines.iter().any(|line| line.number.is_some()) {
        let numbers: Vec<_> = lines
            .iter()
            .map(|line| line.number.map_or_else(String::new, |number| number.to_string()))
            .collect();
        let gutter = code_text(&numbers.join("\n"));
        gutter.set_justification(gtk::Justification::Right);
        gutter.add_css_class("faint");
        gutter.set_can_target(false);
        gutter.set_can_focus(false);
        let most = numbers.iter().map(String::len).max().unwrap_or(0) as i32;
        gutter.set_size_request(most * 8 + 14, -1);
        holder.append(&gutter);
    }
    let said: Vec<_> = lines.iter().map(|line| line.text.replace('\t', "    ")).collect();
    let code = code_text(&said.join("\n"));
    let buffer = code.buffer();
    let tag = |name: &str, back: Option<&str>, front: Option<&str>| {
        let mut tag = gtk::TextTag::builder().name(name);
        if let Some(back) = back {
            tag = tag.paragraph_background(back);
        }
        if let Some(front) = front {
            tag = tag.foreground(front);
        }
        buffer.tag_table().add(&tag.build());
    };
    tag("added", Some("rgba(120, 209, 196, 0.16)"), None);
    tag("removed", Some("rgba(240, 113, 120, 0.16)"), None);
    tag("heading", None, Some("#85affa"));
    for (index, line) in lines.iter().enumerate() {
        let name = match line.kind {
            LineKind::Added => "added",
            LineKind::Removed => "removed",
            LineKind::Heading => "heading",
            LineKind::Plain => continue,
        };
        if let Some(start) = buffer.iter_at_line(index as i32) {
            let end = buffer
                .iter_at_line(index as i32 + 1)
                .unwrap_or_else(|| buffer.end_iter());
            buffer.apply_tag_by_name(name, &start, &end);
        }
    }
    let scroller = gtk::ScrolledWindow::builder()
        .vscrollbar_policy(gtk::PolicyType::Never)
        .propagate_natural_height(true)
        .hexpand(true)
        .child(&code)
        .build();
    holder.append(&scroller);
    holder
}

fn code_text(text: &str) -> gtk::TextView {
    let view = gtk::TextView::builder()
        .editable(false)
        .cursor_visible(false)
        .monospace(true)
        .left_margin(10)
        .right_margin(6)
        .build();
    view.buffer().set_text(text);
    view
}
