//! What is over the window until it is done.

use std::{
    cell::RefCell,
    rc::Rc,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use agentterm_desktop::settings::CursorShape;
use agentterm_protocol::{DeviceInfo, SettingsChange, ui::PluginInfo};
use gtk::{gdk, glib, prelude::*};
use qrcodegen::{QrCode, QrCodeEcc};

use crate::{
    autostart,
    controls::{self, Region, button, column, icon_button, label, row, space, text},
    host,
    icons::Icon,
    views,
    window::{Data, Popup, Window},
    words,
};

const PAGE: &str = "https://bitfaring.com/products/agentterm/";
const SOURCE: &str = "https://github.com/Bitfaring/AgentTerm";
const CODE_SIDE: i32 = 220;
const TICK: Duration = Duration::from_secs(1);

/// What a dialog follows while it is open.
type Follow = Rc<dyn Fn(&Data)>;

struct Made {
    /// Has the keys first.
    first: gtk::Widget,
    follow: Follow,
}

pub struct Dialogs {
    whole: gtk::Overlay,
    popup: gtk::Box,
    question: Region,
    open: RefCell<Option<(Popup, Follow)>>,
}

impl Dialogs {
    pub fn new() -> Self {
        let popup = column(0, &["shade"]);
        let question = Region::new(gtk::Orientation::Vertical, &["shade"]);
        let whole = gtk::Overlay::builder().child(&popup).visible(false).build();
        whole.add_overlay(&question.holder);
        Self {
            whole,
            popup,
            question,
            open: RefCell::default(),
        }
    }

    pub fn widget(&self) -> &gtk::Overlay {
        &self.whole
    }

    pub fn show(&self, window: &Window, data: &Data) {
        self.whole
            .set_visible(data.popup.is_some() || data.question.is_some());
        // The question alone is asked, though there is a dialog under it.
        self.popup.set_can_focus(data.question.is_none());
        self.popup.set_can_target(data.question.is_none());
        self.popup
            .set_opacity(if data.popup.is_some() { 1.0 } else { 0.0 });
        let is_same = self.open.borrow().as_ref().map(|(popup, _)| popup) == data.popup.as_ref();
        if !is_same {
            controls::clear(&self.popup);
            let made = data.popup.as_ref().map(|popup| {
                let dialog = dialog(&self.popup);
                let made = make(window, data, popup, &dialog);
                take_keys(&made.first);
                (popup.clone(), made.follow)
            });
            self.open.replace(made);
        }
        if let Some((_, follow)) = &*self.open.borrow() {
            follow(data);
        }
        self.show_question(window, data);
    }

    fn show_question(&self, window: &Window, data: &Data) {
        self.question.holder.set_visible(data.question.is_some());
        let asked = data.question.as_ref();
        let asked = asked.map(|one| (one.title.clone(), one.text.clone(), one.yes.clone()));
        self.question.show(asked, |holder, asked| {
            let Some((title, said, yes)) = asked else { return };
            let dialog = dialog(holder);
            dialog.set_size_request(380, -1);
            dialog.append(&text(title, &["title"]));
            if !said.is_empty() {
                dialog.append(&wide_text(said, &["dim"]));
            }
            let foot = foot(&dialog);
            let to = window.clone();
            let no = button(words::CANCEL, false, move || to.answer_question(false));
            foot.append(&no);
            let to = window.clone();
            foot.append(&button(yes, true, move || to.answer_question(true)));
            take_keys(&no);
        });
    }
}

/// In the middle of what is over the window.
fn dialog(holder: &gtk::Box) -> gtk::Box {
    let dialog = column(14, &["dialog"]);
    dialog.set_valign(gtk::Align::Center);
    dialog.set_halign(gtk::Align::Center);
    dialog.set_vexpand(true);
    holder.append(&dialog);
    dialog
}

/// Once it is on screen.
fn take_keys(widget: &impl IsA<gtk::Widget>) {
    let widget = widget.upcast_ref::<gtk::Widget>().downgrade();
    glib::idle_add_local_once(move || {
        if let Some(widget) = widget.upgrade() {
            widget.grab_focus();
        }
    });
}

/// Of as many lines as it needs at the width of a dialog.
fn wide_text(said: &str, classes: &[&str]) -> gtk::Label {
    let said = text(said, classes);
    said.set_max_width_chars(60);
    said
}

/// Buttons at the lower right, the main one last.
fn foot(dialog: &gtk::Box) -> gtk::Box {
    let foot = row(8, &[]);
    foot.append(&space());
    dialog.append(&foot);
    foot
}

fn close_button(window: &Window, name: &str, is_main: bool) -> gtk::Button {
    let window = window.clone();
    button(name, is_main, move || window.close_popup())
}

fn make(window: &Window, data: &Data, popup: &Popup, dialog: &gtk::Box) -> Made {
    match popup {
        Popup::Pair => pair(window, dialog),
        Popup::AddComputer(link) => add_computer(window, dialog, link),
        Popup::Folders => folders(window, data, dialog),
        Popup::Options => options(window, data, dialog),
        Popup::Plugins => plugins(window, dialog),
        Popup::Offer => offer(window, data, dialog),
    }
}

// Pairing

fn seconds_left(data: &Data) -> u64 {
    let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default();
    let pairing = data.desk.state.pairing.as_ref();
    pairing.map_or(0, |pairing| {
        (pairing.expires_at - now.as_secs_f64()).max(0.0) as u64
    })
}

#[derive(PartialEq)]
enum Code {
    Paired,
    /// With the link.
    There(String),
    Unreachable(String),
    Waiting,
    Over,
}

fn pair(window: &Window, dialog: &gtk::Box) -> Made {
    dialog.set_size_request(440, -1);
    dialog.append(&text(words::PAIR, &["title"]));
    dialog.append(&wide_text(words::PAIR_STEPS, &["dim"]));
    let code = Region::new(gtk::Orientation::Vertical, &[]);
    code.holder.set_size_request(-1, CODE_SIDE);
    dialog.append(&code.holder);
    let left = label("", &["small", "dim"]);
    left.set_halign(gtk::Align::Center);
    dialog.append(&left);
    let devices = Region::new(gtk::Orientation::Vertical, &[]);
    dialog.append(&devices.holder);
    let foot = foot(dialog);
    let other = Region::new(gtk::Orientation::Horizontal, &[]);
    foot.append(&other.holder);
    let done = close_button(window, words::OK, true);
    foot.append(&done);

    let to = window.clone();
    let said = left.clone();
    let follow: Follow = Rc::new(move |data| {
        let state = &data.desk.state;
        let seconds = seconds_left(data);
        let now = match (&state.paired, &state.pairing, &state.unreachable) {
            (Some(_), ..) => Code::Paired,
            (None, Some(pairing), _) if seconds > 0 => Code::There(pairing.link.to_url(host::CHANNEL)),
            (None, _, Some(reason)) => Code::Unreachable(reason.clone()),
            (None, None, None) => Code::Waiting,
            (None, Some(_), None) => Code::Over,
        };
        said.set_label(&match (&state.paired, seconds) {
            (Some(name), _) => words::paired(name),
            (None, 0) => String::new(),
            (None, seconds) => words::good_for(seconds),
        });
        let link = match &now {
            Code::There(link) => Some(link.clone()),
            _ => None,
        };
        other.show((link, now == Code::Waiting), |holder, (link, is_waiting)| {
            let to = to.clone();
            match link {
                Some(link) => holder.append(&copy_button(link)),
                None if *is_waiting => {}
                None => holder.append(&button(words::PAIR_AGAIN, false, move || to.pair_device())),
            }
        });
        code.show(now, show_code);
        let of = |one: &DeviceInfo| (one.id.clone(), one.name.clone(), one.is_connected);
        let known: Vec<_> = state.devices.iter().map(of).collect();
        devices.show(known, |holder, known| show_devices(&to, holder, known));
    });
    let (to, again) = (window.clone(), Rc::downgrade(&follow));
    glib::timeout_add_local(TICK, move || {
        // It is gone with the dialog.
        let Some(follow) = again.upgrade() else {
            return glib::ControlFlow::Break;
        };
        to.with(|data| follow(data));
        glib::ControlFlow::Continue
    });
    Made {
        first: done.upcast(),
        follow,
    }
}

fn copy_button(link: &str) -> gtk::Button {
    let link = link.to_owned();
    let copy = gtk::Button::builder()
        .label(words::COPY_LINK)
        .css_classes(["bare", "push"])
        .build();
    copy.connect_clicked(move |copy| {
        copy.clipboard().set_text(&link);
        copy.set_label(words::COPIED);
    });
    copy
}

fn show_code(holder: &gtk::Box, code: &Code) {
    let shown: gtk::Widget = match code {
        Code::Paired => {
            let icon = Icon::new("check", 72);
            icon.add_css_class("green");
            icon.upcast()
        }
        Code::There(link) => match picture_of(link) {
            Some(picture) => picture.upcast(),
            None => text(link, &["small"]).upcast(),
        },
        Code::Unreachable(reason) => {
            let reason = wide_text(reason, &["orange"]);
            reason.set_justify(gtk::Justification::Center);
            reason.upcast()
        }
        Code::Waiting => label(words::PAIR_WAIT, &["dim"]).upcast(),
        Code::Over => return,
    };
    shown.set_halign(gtk::Align::Center);
    shown.set_valign(gtk::Align::Center);
    shown.set_vexpand(true);
    holder.append(&shown);
}

fn picture_of(link: &str) -> Option<gtk::Picture> {
    /// White around the code, which a camera needs, and pixels for each of its squares.
    const EDGE: i32 = 3;
    const SQUARE: i32 = 8;
    let code = QrCode::encode_text(link, QrCodeEcc::Low).ok()?;
    let side = (code.size() + 2 * EDGE) * SQUARE;
    let places = (0..side).flat_map(|y| (0..side).map(move |x| (x, y)));
    let pixels = places.flat_map(|(x, y)| {
        let is_dark = code.get_module(x / SQUARE - EDGE, y / SQUARE - EDGE);
        [if is_dark { 0 } else { u8::MAX }; 3]
    });
    let bytes = glib::Bytes::from_owned(pixels.collect::<Vec<u8>>());
    let texture = gdk::MemoryTexture::new(side, side, gdk::MemoryFormat::R8g8b8, &bytes, side as usize * 3);
    let picture = gtk::Picture::for_paintable(&texture);
    picture.set_size_request(CODE_SIDE, CODE_SIDE);
    picture.set_alternative_text(Some(words::LINK));
    Some(picture)
}

fn show_devices(window: &Window, holder: &gtk::Box, known: &[(String, String, bool)]) {
    if known.is_empty() {
        return;
    }
    let heading = label(words::DEVICES, &["strong"]);
    heading.set_margin_bottom(6);
    holder.append(&heading);
    let list = column(4, &[]);
    for (id, name, is_connected) in known {
        let line = row(8, &[]);
        let icon = Icon::new("phone", 15);
        icon.add_css_class(if *is_connected { "green" } else { "faint" });
        line.append(&icon);
        line.append(&label(name, &[]));
        line.append(&space());
        let (app, id) = (window.app().clone(), id.clone());
        line.append(&icon_button("remove", words::REMOVE, 14, move || {
            app.remove_device(&id)
        }));
        list.append(&line);
    }
    holder.append(&scrolled(&list, 150));
}

fn scrolled(list: &gtk::Box, most: i32) -> gtk::ScrolledWindow {
    gtk::ScrolledWindow::builder()
        .hscrollbar_policy(gtk::PolicyType::Never)
        .propagate_natural_height(true)
        .max_content_height(most)
        .child(list)
        .build()
}

fn add_computer(window: &Window, dialog: &gtk::Box, link: &str) -> Made {
    dialog.set_size_request(480, -1);
    dialog.append(&text(words::ADD_TITLE, &["title"]));
    dialog.append(&wide_text(words::ADD_STEPS, &["dim"]));
    dialog.append(&wide_text(words::ADD_NETWORK, &["dim"]));
    let field = gtk::Entry::builder()
        .text(link)
        .placeholder_text("agentterm://pair?…")
        .build();
    field.update_property(&[gtk::accessible::Property::Label(words::LINK)]);
    dialog.append(&field);
    let problem = wide_text("", &["orange"]);
    dialog.append(&problem);
    let foot = foot(dialog);
    foot.append(&close_button(window, words::CANCEL, false));
    let app = window.app().clone();
    let from = field.clone();
    let add = button(words::ADD, true, move || app.pair(from.text().trim()));
    foot.append(&add);
    let press = add.clone();
    field.connect_activate(move |_| {
        press.activate();
    });
    let press = add.clone();
    field.connect_changed(move |field| press.set_sensitive(!field.text().is_empty()));
    let first = field.clone();
    let follow = move |data: &Data| {
        let adding = data.desk.state.adding.as_ref();
        let why = adding.and_then(|adding| adding.problem.as_deref());
        problem.set_visible(why.is_some());
        problem.set_label(why.unwrap_or_default());
        let is_under_way = adding.is_some() && why.is_none();
        add.set_label(if is_under_way { words::ADDING } else { words::ADD });
        add.set_sensitive(!is_under_way && !field.text().is_empty());
    };
    Made {
        first: first.upcast(),
        follow: Rc::new(follow),
    }
}

/// The folders of another computer.
fn folders(window: &Window, data: &Data, dialog: &gtk::Box) -> Made {
    dialog.set_size_request(500, -1);
    dialog.append(&text(
        &words::folder_on(data.desk.computer().map_or("", |one| &one.name)),
        &["title"],
    ));
    let path = label("", &["dim"]);
    path.set_ellipsize(gtk::pango::EllipsizeMode::Start);
    dialog.append(&path);
    let list = Region::new(gtk::Orientation::Vertical, &[]);
    let scroller = gtk::ScrolledWindow::builder()
        .css_classes(["well"])
        .hscrollbar_policy(gtk::PolicyType::Never)
        .min_content_height(320)
        .child(&list.holder)
        .build();
    dialog.append(&scroller);
    let foot = foot(dialog);
    let cancel = close_button(window, words::CANCEL, false);
    foot.append(&cancel);
    let to = window.clone();
    let open = button(words::OPEN_THIS, true, move || {
        let path = to.with(|data| {
            data.desk
                .state
                .listing
                .as_ref()
                .map(|listing| listing.path.clone())
        });
        if let Some(path) = path {
            to.open_folder(&path);
        }
    });
    foot.append(&open);
    let app = window.app().clone();
    let follow = move |data: &Data| {
        let listing = data.desk.state.listing.clone();
        path.set_label(match listing.as_ref().map(|listing| listing.path.as_str()) {
            Some("") => words::DRIVES,
            Some(path) => path,
            None => words::LOADING_FOLDERS,
        });
        open.set_sensitive(listing.as_ref().is_some_and(|listing| !listing.path.is_empty()));
        list.show(listing, |list, listing| {
            let Some(listing) = listing else { return };
            let line = |icon: &str, name: &str, path: String| {
                let app = app.clone();
                let inside = row(8, &[]);
                let icon = Icon::new(icon, 15);
                icon.add_css_class("blue");
                inside.append(&icon);
                inside.append(&label(name, &[]));
                let line = gtk::Button::builder()
                    .child(&inside)
                    .css_classes(["bare", "folder"])
                    .build();
                line.connect_clicked(move |_| app.list_folders(Some(&path)));
                list.append(&line);
            };
            if let Some(parent) = &listing.parent {
                line("up", words::ENCLOSING, parent.clone());
            }
            for folder in &listing.folders {
                line("folder", folder, listing.path_of(folder));
            }
            if listing.folders.is_empty() {
                let none = label(words::NO_FOLDERS, &["dim"]);
                none.set_margin_start(10);
                none.set_margin_top(8);
                list.append(&none);
            }
        });
    };
    Made {
        first: cancel.upcast(),
        follow: Rc::new(follow),
    }
}

// Settings

/// What a setting is, which `detail` explains under the pointer, with its control at the end of the
/// line.
fn setting(title: &str, detail: &str, control: Option<&gtk::Widget>) -> gtk::Box {
    let line = row(16, &["setting"]);
    let name = text(title, &[]);
    name.set_hexpand(true);
    if !detail.is_empty() {
        name.set_tooltip_text(Some(detail));
    }
    line.append(&name);
    if let Some(control) = control {
        control.set_valign(gtk::Align::Center);
        if !detail.is_empty() {
            control.update_property(&[gtk::accessible::Property::Description(detail)]);
        }
        line.append(control);
    }
    line
}

fn section(list: &gtk::Box, name: &str) {
    let name = label(name, &["heading", "faint"]);
    name.set_margin_top(8);
    list.append(&name);
}

fn choose_from(names: &[String], now: usize, label: &str, chosen: impl Fn(usize) + 'static) -> gtk::Widget {
    let names: Vec<&str> = names.iter().map(String::as_str).collect();
    let choice = gtk::DropDown::from_strings(&names);
    choice.set_selected(now as u32);
    choice.update_property(&[gtk::accessible::Property::Label(label)]);
    choice.connect_selected_notify(move |choice| chosen(choice.selected() as usize));
    choice.upcast()
}

fn options(window: &Window, data: &Data, dialog: &gtk::Box) -> Made {
    dialog.set_size_request(560, -1);
    dialog.append(&text(words::OPTIONS, &["title"]));
    let list = column(14, &[]);
    list.set_margin_end(14);
    dialog.append(&scrolled(&list, 520));

    section(&list, words::TERMINAL_HEADING);
    let shell = Region::new(gtk::Orientation::Vertical, &[]);
    list.append(&shell.holder);
    let mut fonts = vec![words::USUAL_FONT.to_owned()];
    fonts.extend(families(window));
    let now = fonts
        .iter()
        .position(|name| *name == data.desk.settings.font)
        .unwrap_or(0);
    let (to, names) = (window.clone(), fonts.clone());
    let font = choose_from(&fonts, now, words::FONT, move |chosen| {
        let name = names.get(chosen).filter(|_| chosen > 0).cloned();
        to.change_settings(|own| own.font = name.unwrap_or_default());
    });
    let size = gtk::SpinButton::with_range(8.0, 40.0, 1.0);
    size.set_value(data.desk.settings.font_size.into());
    controls::name(&size, words::FONT_SIZE);
    let to = window.clone();
    size.connect_value_changed(move |size| {
        let size = size.value() as f32;
        to.change_settings(|own| own.set_font_size(size));
    });
    let both = row(8, &[]);
    both.append(&font);
    both.append(&size);
    list.append(&setting(words::FONT, "", Some(both.upcast_ref())));
    let cursor = Region::new(gtk::Orientation::Horizontal, &["segments"]);
    list.append(&setting(words::CURSOR, "", Some(cursor.holder.upcast_ref())));
    let to = window.clone();
    let blinks = views::switch(words::BLINKS, data.desk.settings.blinks, move |is_on| {
        to.change_settings(|own| own.blinks = is_on);
    });
    list.append(&setting(words::BLINKS, "", Some(blinks.upcast_ref())));
    let startup = Region::new(gtk::Orientation::Vertical, &[]);
    list.append(&startup.holder);

    section(&list, words::GENERAL);
    list.append(&setting(
        words::AUTOSTART,
        words::AUTOSTART_DETAIL,
        Some(autostart_switch(window).upcast_ref()),
    ));
    let awake = Region::new(gtk::Orientation::Vertical, &[]);
    list.append(&awake.holder);
    let to = window.clone();
    let notifies = views::switch(words::NOTIFIES, data.desk.settings.notifies, move |is_on| {
        to.change_settings(|own| own.notifies = is_on);
    });
    list.append(&setting(
        words::NOTIFIES,
        words::NOTIFIES_DETAIL,
        Some(notifies.upcast_ref()),
    ));
    let to = window.clone();
    let restart = button(words::RESTART, false, move || to.ask_restart());
    list.append(&setting(
        words::HOST,
        words::HOST_DETAIL,
        Some(restart.upcast_ref()),
    ));

    let foot = row(8, &[]);
    foot.append(&label(
        &words::about(env!("CARGO_PKG_VERSION")),
        &["smaller", "faint"],
    ));
    for (name, link) in [(words::PROJECT_PAGE, PAGE), (words::SOURCE, SOURCE)] {
        let to = window.clone();
        foot.append(&button(name, false, move || to.browse(link)));
    }
    foot.append(&space());
    let done = close_button(window, words::DONE, true);
    foot.append(&done);
    dialog.append(&foot);

    let to = window.clone();
    let follow = move |data: &Data| {
        let host = data.desk.state.settings.as_ref();
        awake.show(host.and_then(|host| host.keep_awake), |holder, is_awake| {
            let Some(is_awake) = *is_awake else { return };
            let app = to.app().clone();
            let switch = views::switch(words::KEEP_AWAKE, is_awake, move |is_on| {
                app.change_settings(SettingsChange {
                    keep_awake: Some(is_on),
                    ..SettingsChange::default()
                });
            });
            let switch = switch.upcast_ref();
            holder.append(&setting(
                words::KEEP_AWAKE,
                words::KEEP_AWAKE_DETAIL,
                Some(switch),
            ));
        });
        let shells = host.map(|host| (host.shell.clone(), host.shells.clone()));
        shell.show(shells, |holder, shells| {
            let Some((shell, shells)) = shells else {
                return holder.append(&setting(words::SHELL_THERE, "", None));
            };
            let now = shells.iter().position(|one| one == shell).unwrap_or(0);
            let (app, names) = (to.app().clone(), shells.clone());
            let choice = choose_from(shells, now, words::SHELL, move |chosen| {
                app.change_settings(SettingsChange {
                    shell: names.get(chosen).cloned(),
                    ..SettingsChange::default()
                });
            });
            holder.append(&setting(words::SHELL, words::SHELL_DETAIL, Some(&choice)));
        });
        startup.show(host.map(|host| host.startup.clone()), |holder, saved| {
            if let Some(saved) = saved {
                show_startup(&to, holder, saved);
            }
        });
        cursor.show(data.desk.settings.cursor, |holder, now| {
            show_cursors(&to, holder, *now)
        });
    };
    Made {
        first: done.upcast(),
        follow: Rc::new(follow),
    }
}

fn autostart_switch(window: &Window) -> gtk::Switch {
    let switch = gtk::Switch::builder().active(autostart::is_on()).build();
    switch.update_property(&[gtk::accessible::Property::Label(words::AUTOSTART)]);
    let window = window.clone();
    switch.connect_active_notify(move |switch| {
        let is_wanted = switch.is_active();
        if is_wanted == autostart::is_on() {
            return;
        }
        if let Err(error) = autostart::set(is_wanted) {
            window.app().say(&error.to_string());
            // As it is, not as it was asked for.
            switch.set_active(autostart::is_on());
        }
    });
    switch
}

/// It is saved when the settings are closed.
fn show_startup(window: &Window, holder: &gtk::Box, saved: &str) {
    holder.set_spacing(6);
    holder.append(&setting(words::STARTUP, words::STARTUP_DETAIL, None));
    let (scroller, field) = views::text_field(saved, 3, words::STARTUP);
    field.set_monospace(true);
    holder.append(&scroller);
    let to = window.clone();
    field
        .buffer()
        .connect_changed(move |buffer| to.write_startup(views::text_of(buffer).into()));
}

fn show_cursors(window: &Window, holder: &gtk::Box, now: CursorShape) {
    let shapes = [
        (CursorShape::Block, words::CURSOR_BLOCK),
        (CursorShape::Underline, words::CURSOR_LINE),
        (CursorShape::Bar, words::CURSOR_BAR),
    ];
    for (shape, name) in shapes {
        let segment = gtk::Button::builder()
            .label(name)
            .css_classes(["bare", "segment"])
            .build();
        if shape == now {
            segment.add_css_class("shown");
        }
        let to = window.clone();
        segment.connect_clicked(move |_| to.change_settings(|own| own.cursor = shape));
        holder.append(&segment);
    }
}

/// Those whose characters are all as wide.
fn families(window: &Window) -> Vec<String> {
    let all = window.terminal().pango_context().list_families();
    let fixed = all.iter().filter(|family| family.is_monospace());
    let mut names: Vec<_> = fixed.map(|family| family.name().to_string()).collect();
    names.sort_unstable();
    names.dedup();
    names
}

// Plugins

fn plugins(window: &Window, dialog: &gtk::Box) -> Made {
    dialog.set_size_request(560, -1);
    dialog.append(&text(words::PLUGINS, &["title"]));
    let list = Region::new(gtk::Orientation::Vertical, &[]);
    list.holder.set_spacing(14);
    list.holder.set_margin_end(14);
    let scroller = scrolled(&list.holder, 420);
    dialog.append(&scroller);
    let foot = foot(dialog);
    let to = window.clone();
    foot.append(&button(words::INSTALL_FILE, false, move || {
        to.choose_plugin_file()
    }));
    let done = close_button(window, words::DONE, true);
    foot.append(&done);
    let to = window.clone();
    let follow = move |data: &Data| {
        let from = (data.desk.state.plugins.clone(), data.desk.state.market.clone());
        list.show(from, |list, (there, market)| {
            for plugin in there {
                let (app, id) = (to.app().clone(), plugin.id.clone());
                let line = about(plugin);
                line.append(&views::switch(&plugin.name, plugin.is_on, move |is_on| {
                    app.switch_plugin(&id, is_on);
                }));
                let (to, id, name) = (to.clone(), plugin.id.clone(), plugin.name.clone());
                line.append(&icon_button("remove", words::REMOVE, 15, move || {
                    to.ask_remove_plugin(&id, &name);
                }));
                list.append(&line);
            }
            list.append(&label(&words::MARKET.to_uppercase(), &["heading", "faint"]));
            let Some(market) = market else {
                return list.append(&label(words::MARKET_WAIT, &["dim"]));
            };
            for plugin in &market.plugins {
                let name = if plugin.replaces.is_none() {
                    words::INSTALL
                } else {
                    words::UPDATE
                };
                let (app, id) = (to.app().clone(), plugin.id.clone());
                let line = about(plugin);
                line.append(&button(name, false, move || app.look_at_plugin(None, Some(&id))));
                list.append(&line);
            }
            if let Some(problem) = &market.problem {
                list.append(&wide_text(problem, &["orange"]));
            } else if market.plugins.is_empty() {
                list.append(&label(words::MARKET_EMPTY, &["dim"]));
            }
        });
    };
    Made {
        first: done.upcast(),
        follow: Rc::new(follow),
    }
}

fn about(plugin: &PluginInfo) -> gtk::Box {
    let line = row(10, &[]);
    let said = column(3, &[]);
    said.set_hexpand(true);
    let head = row(8, &[]);
    head.append(&label(&plugin.name, &["strong"]));
    head.append(&label(&plugin.version, &["small", "faint"]));
    said.append(&head);
    let (what, tint) = match &plugin.problem {
        Some(problem) => (problem, "orange"),
        None => (&plugin.description, "dim"),
    };
    said.append(&wide_text(what, &["small", tint]));
    line.append(&said);
    line
}

/// What the plugin is and may do, before it is there.
fn offer(window: &Window, data: &Data, dialog: &gtk::Box) -> Made {
    dialog.set_size_request(440, -1);
    if let Some(plugin) = &data.desk.state.offered {
        dialog.append(&text(&words::install_question(&plugin.name), &["title"]));
        let version = words::version(&plugin.version, plugin.replaces.as_deref());
        dialog.append(&label(&version, &["small", "faint"]));
        dialog.append(&wide_text(&plugin.description, &["dim"]));
        let may = if plugin.may.is_empty() {
            words::MAY_NOTHING
        } else {
            words::MAY
        };
        dialog.append(&wide_text(may, &["strong"]));
        for what in &plugin.may {
            let line = row(8, &[]);
            let icon = Icon::new("check", 14);
            icon.add_css_class("orange");
            line.append(&icon);
            line.append(&wide_text(what, &[]));
            dialog.append(&line);
        }
    }
    let foot = foot(dialog);
    let cancel = close_button(window, words::CANCEL, false);
    foot.append(&cancel);
    let to = window.clone();
    foot.append(&button(words::INSTALL, true, move || to.take_offer()));
    Made {
        first: cancel.upcast(),
        follow: Rc::new(|_| {}),
    }
}
