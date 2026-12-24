//! Where everything is in the window, and what is drawn anew when something changed.

use std::cell::{Cell, RefCell};

use agentterm_desktop::{Program, settings::Settings};
use agentterm_model::Side;
use agentterm_protocol::{
    SessionId, SessionInfo,
    ui::{Area, Look, Notice, View},
};
use gtk::prelude::*;

use crate::{
    controls::{self, Region, column, dot, icon_button, label, row, space, text},
    dialogs::Dialogs,
    folders,
    halves::{Halves, start_button},
    icons::Icon,
    menu::Item,
    theme,
    views::Page,
    window::{Data, Popup, Window},
    words,
};

const MOST_CARDS: usize = 3;
const CARD_WIDTH: i32 = 360;
const TOP_HEIGHT: i32 = 220;
/// Beside the buttons in the middle of the tool bar: the window's own, that for another one, and that
/// of the panel.
const BAR_SIDES: i32 = 256;

/// One session, as the lists show it.
#[derive(Clone, PartialEq)]
pub struct Shown {
    pub id: SessionId,
    pub title: String,
    pub cwd: String,
    look: Option<Look>,
    /// Whether what is for the user in it is a question.
    news: Option<bool>,
    pub is_shown: bool,
}

impl Shown {
    fn all(data: &Data) -> Vec<Self> {
        Self::these(data, data.desk.state.sessions.iter())
    }

    /// Those with a tab in that half.
    pub fn tabs(data: &Data, side: Side) -> Vec<Self> {
        Self::these(data, data.desk.tabs_on(side))
    }

    fn these<'a>(data: &Data, sessions: impl Iterator<Item = &'a SessionInfo>) -> Vec<Self> {
        let seen = Side::BOTH.map(|side| {
            let is_seen = data.desk.is_there(side) && data.desk.is_terminal_seen_on(side);
            data.desk.state.on(side).shown().filter(|_| is_seen)
        });
        let of = |one: &SessionInfo| Self {
            id: one.id,
            title: one.title.clone(),
            cwd: one.cwd.clone(),
            look: one.look(),
            news: data.desk.notice_of(one.id).map(|notice| notice.is_question),
            is_shown: seen.contains(&Some(one.id)),
        };
        sessions.map(of).collect()
    }

    /// With a dot when something in it is for the user.
    pub fn icon(&self) -> gtk::Overlay {
        let (name, tint) = match &self.look {
            Some(look) => (look.icon.as_str(), theme::tint(look.color)),
            None => ("terminal", "dim"),
        };
        let icon = Icon::new(name, 15);
        if !tint.is_empty() {
            icon.add_css_class(tint);
        }
        if self.look.as_ref().is_some_and(|look| look.is_busy) {
            icon.add_css_class("busy");
        }
        let with_dot = gtk::Overlay::builder().child(&icon).build();
        if let Some(is_question) = self.news {
            let dot = dot(if is_question { "yellow" } else { "green" });
            dot.set_halign(gtk::Align::End);
            dot.set_valign(gtk::Align::Start);
            with_dot.add_overlay(&dot);
        }
        with_dot.set_valign(gtk::Align::Center);
        with_dot
    }
}

/// An area with views as tabs, and the one that is shown.
struct Panel {
    area: Area,
    whole: gtk::Box,
    head: Region,
    page: Page,
    /// In the page's place while no view is here.
    empty: Region,
}

impl Panel {
    fn new(area: Area) -> Self {
        let whole = column(0, &["panel"]);
        let head = Region::new(gtk::Orientation::Horizontal, &["panel-head"]);
        let page = Page::new();
        whole.append(&head.holder);
        whole.append(page.widget());
        let empty = Region::new(gtk::Orientation::Vertical, &["panel-empty"]);
        whole.append(&empty.holder);
        Self {
            area,
            whole,
            head,
            page,
            empty,
        }
    }

    /// False when it is not there: one with nothing in it is, at the right, for as long as it is open.
    fn show(&self, window: &Window) -> bool {
        let data = window.data();
        let shown = data.desk.shown_in(self.area).cloned();
        let is_open = shown.is_some() || (self.area == Area::Right && data.desk.settings.is_panel_open);
        self.whole.set_visible(is_open);
        if !is_open {
            return false;
        }
        self.page.widget().set_visible(shown.is_some());
        self.empty.holder.set_visible(shown.is_none());
        let views = data.desk.views_in(self.area);
        let views: Vec<View> = views.into_iter().cloned().collect();
        let shown = shown.map(|view| view.id);
        self.head.show((views, shown.clone()), |head, (views, shown)| {
            for view in views {
                let button = gtk::Button::builder()
                    .css_classes(["bare", "panel-tab"])
                    .focus_on_click(false)
                    .valign(gtk::Align::Center)
                    .build();
                let inside = row(5, &[]);
                inside.append(&Icon::new(&view.icon, 14));
                inside.append(&label(&view.title, &[]));
                button.set_child(Some(&inside));
                if Some(&view.id) == shown.as_ref() {
                    button.add_css_class("shown");
                }
                let (to, id) = (window.clone(), view.id.clone());
                button.connect_clicked(move |_| to.show_view(&id));
                on_view_menu(&button, window, view);
                head.append(&button);
            }
            head.append(&space());
            let (to, id) = (window.clone(), shown.clone());
            head.append(&icon_button("close", words::HIDE, 12, move || match &id {
                Some(id) => to.hide(id),
                None => to.change_settings(|own| own.is_panel_open = false),
            }));
        });
        if let Some(shown) = shown {
            self.page.show(window, &data, &shown);
            return true;
        }
        let from = (data.desk.is_connected(), data.desk.is_here());
        self.empty.show(from, |holder, (is_connected, is_here)| {
            if *is_connected {
                holder.append(&controls::text(words::PANEL_EMPTY, &["dim"]));
            }
            if *is_here {
                let to = window.clone();
                let plugins = controls::button(words::PLUGINS, false, move || to.show_popup(Popup::Plugins));
                plugins.set_halign(gtk::Align::Start);
                holder.append(&plugins);
            }
        });
        true
    }
}

/// Where a view can go.
pub fn on_view_menu(widget: &impl IsA<gtk::Widget>, window: &Window, view: &View) {
    let (window, view) = (window.clone(), view.clone());
    controls::on_right_click(widget, move |widget, point| {
        let now = window.with(|data| data.desk.settings.area(&view));
        let areas = [
            (Area::Left, words::MOVE_LEFT),
            (Area::Right, words::MOVE_RIGHT),
            (Area::Top, words::MOVE_TOP),
            (Area::Bottom, words::MOVE_BOTTOM),
            (Area::Center, words::MOVE_CENTER),
        ];
        let moves = areas.into_iter().filter(|(area, _)| *area != now);
        let mut items: Vec<_> = moves
            .map(|(area, name)| {
                let (window, id) = (window.clone(), view.id.clone());
                Item::new(name, move || window.move_view(&id, area))
            })
            .collect();
        let (to, id) = (window.clone(), view.id.clone());
        items.push(Item::new(words::HIDE, move || to.hide(&id)).apart());
        window.show_menu(widget, Some(point), items);
    });
}

pub struct Layout {
    root: gtk::Overlay,
    /// All that is under a dialog.
    main: gtk::Box,
    pills: Region,
    /// The words of the tool bar, those that go first when there is no room for them all, and how
    /// much of it is shown now.
    pill_labels: RefCell<[Vec<gtk::Label>; 2]>,
    pill_scroller: gtk::ScrolledWindow,
    panel_button: gtk::Button,
    places: Region,
    list: gtk::Box,
    list_head: Region,
    sessions: Region,
    list_page: Page,
    list_edge: gtk::Box,
    top: Panel,
    halves: Halves,
    cards: Region,
    banner: Region,
    bottom: Panel,
    bottom_edge: gtk::Box,
    right: Panel,
    right_edge: gtk::Box,
    status: Region,
    dialogs: Dialogs,
    bar_width: Cell<i32>,
}

impl Layout {
    pub fn new(window: &Window) -> Self {
        let resized = |change: fn(&mut Settings, f32)| {
            let window = window.clone();
            move |by: f32| window.change_settings(|own| change(own, by))
        };
        let list_edge = controls::edge(true, resized(|own, by| own.set_list_width(own.list_width + by)));
        let right_edge = controls::edge(true, resized(|own, by| own.set_right_width(own.right_width - by)));
        let bottom_edge = controls::edge(
            false,
            resized(|own, by| own.set_bottom_height(own.bottom_height - by)),
        );
        let to = window.clone();
        let panel_button = icon_button("panel", words::PANEL, 17, move || {
            to.change_settings(|own| own.is_panel_open = !own.is_panel_open);
        });
        let layout = Self {
            root: gtk::Overlay::new(),
            main: column(0, &["window"]),
            pills: Region::new(gtk::Orientation::Horizontal, &[]),
            pill_labels: RefCell::default(),
            pill_scroller: controls::sideways(),
            panel_button,
            places: Region::new(gtk::Orientation::Vertical, &["places"]),
            list: column(0, &["list"]),
            list_head: Region::new(gtk::Orientation::Horizontal, &["list-head"]),
            sessions: Region::new(gtk::Orientation::Vertical, &[]),
            list_page: Page::new(),
            list_edge,
            top: Panel::new(Area::Top),
            halves: Halves::new(window),
            cards: Region::new(gtk::Orientation::Vertical, &[]),
            banner: Region::new(gtk::Orientation::Vertical, &[]),
            bottom: Panel::new(Area::Bottom),
            bottom_edge,
            right: Panel::new(Area::Right),
            right_edge,
            status: Region::new(gtk::Orientation::Horizontal, &["status"]),
            dialogs: Dialogs::new(),
            bar_width: Cell::new(0),
        };
        layout.put_together(window);
        layout
    }

    pub fn root(&self) -> &gtk::Overlay {
        &self.root
    }

    /// Of the room both halves have.
    pub fn halves_size(&self) -> (i32, i32) {
        (self.halves.holder.width(), self.halves.holder.height())
    }

    fn put_together(&self, window: &Window) {
        self.pills.holder.set_spacing(8);
        self.pills.holder.set_valign(gtk::Align::Center);
        self.pill_scroller.set_child(Some(&self.pills.holder));
        let bar = gtk::HeaderBar::builder()
            .title_widget(&self.pill_scroller)
            .build();
        let to = window.clone();
        let name = format!("{} ({})", words::NEW_WINDOW, words::NEW_WINDOW_KEYS);
        bar.pack_start(&icon_button("window", &name, 17, move || to.open_another(None)));
        bar.pack_end(&self.panel_button);
        window.win().set_titlebar(Some(&bar));

        // What grows in them is not to make them wider than they were dragged.
        self.list.set_hexpand(false);
        self.right.whole.set_hexpand(false);
        self.list.append(&self.list_head.holder);
        let scroller = gtk::ScrolledWindow::builder()
            .hscrollbar_policy(gtk::PolicyType::Never)
            .vexpand(true)
            .child(&self.sessions.holder)
            .build();
        // In the place of the sessions while a view is there.
        let sessions = scroller.clone();
        self.list_page
            .widget()
            .bind_property("visible", &sessions, "visible")
            .invert_boolean()
            .sync_create()
            .build();
        self.list.append(&scroller);
        self.list.append(self.list_page.widget());

        // What is over both of them has another place when there are two.
        let halves = column(0, &[]);
        halves.append(&self.halves.holder);
        let stack = gtk::Overlay::builder().child(&halves).vexpand(true).build();
        self.cards.holder.set_halign(gtk::Align::End);
        self.cards.holder.set_valign(gtk::Align::End);
        self.cards.holder.set_spacing(10);
        self.cards.holder.set_margin_end(12);
        self.cards.holder.set_margin_bottom(12);
        stack.add_overlay(&self.cards.holder);
        self.banner.holder.set_halign(gtk::Align::Center);
        self.banner.holder.set_valign(gtk::Align::Start);

        self.top.whole.set_size_request(-1, TOP_HEIGHT);
        let middle = column(0, &[]);
        middle.set_hexpand(true);
        middle.append(&stack);
        middle.append(&self.bottom_edge);
        middle.append(&self.bottom.whole);

        let body = row(0, &[]);
        body.set_vexpand(true);
        body.append(&self.places.holder);
        body.append(&self.list);
        body.append(&self.list_edge);
        body.append(&middle);
        body.append(&self.right_edge);
        body.append(&self.right.whole);
        self.main.append(&body);
        self.main.append(&self.status.holder);
        self.root.set_child(Some(&self.main));
        self.root.add_overlay(self.dialogs.widget());
        // It may say why what was asked for in a dialog cannot be.
        self.root.add_overlay(&self.banner.holder);
        window.win().set_child(Some(&self.root));
    }

    pub fn show(&self, window: &Window) {
        let data = window.data();
        self.show_pills(window, &data);
        self.show_places(window, &data);
        self.show_list(window, &data);
        self.halves.show(window, &data);
        self.halves.place_top(&data.desk, &self.top.whole);
        self.show_middle(window, &data);
        self.show_status(window, &data);
        let settings = &data.desk.settings;
        self.top.show(window);
        self.bottom_edge.set_visible(self.bottom.show(window));
        self.right_edge.set_visible(self.right.show(window));
        self.right.whole.set_size_request(settings.right_width as i32, -1);
        self.bottom
            .whole
            .set_size_request(-1, settings.bottom_height as i32);
        let is_free = data.is_free();
        self.main.set_can_focus(is_free);
        self.main.set_can_target(is_free);
        self.dialogs.show(window, &data);
        self.fit_pills(window.win().width());
    }

    // The bars

    /// Which computer all of the window is about, what can be started on it, and pairing.
    fn show_pills(&self, window: &Window, data: &Data) {
        let state = &data.desk.state;
        let computer = data.desk.computer().map(|one| (one.is_here, one.name.clone()));
        let launchers = state.launchers.clone();
        let from = (computer, data.desk.is_connected(), launchers);
        self.pills.show(from, |bar, (computer, is_connected, launchers)| {
            let mut labels: [Vec<gtk::Label>; 2] = Default::default();
            let mut pill =
                |icon: &str, tint: &str, name: &str, back: &str, has_menu: bool, goes_first: bool| {
                    let button = gtk::Button::builder()
                        .css_classes(["bare", "pill"])
                        .focus_on_click(false)
                        .build();
                    if !back.is_empty() {
                        button.add_css_class(back);
                    }
                    let inside = row(6, &[]);
                    let icon = Icon::new(icon, 15);
                    if !tint.is_empty() {
                        icon.add_css_class(tint);
                    }
                    inside.append(&icon);
                    let text = label(name, &[]);
                    text.set_max_width_chars(28);
                    inside.append(&text);
                    labels[usize::from(!goes_first)].push(text);
                    if has_menu {
                        inside.append(&Icon::new("down", 10));
                    }
                    button.set_child(Some(&inside));
                    controls::name(&button, name);
                    bar.append(&button);
                    button
                };
            let divider = || {
                let divider = gtk::Box::builder().css_classes(["divider"]).build();
                bar.append(&divider);
            };
            if let Some((is_here, name)) = computer {
                let name = if *is_here { words::THIS_COMPUTER } else { name };
                // Another color for another computer, which is hard to miss.
                let (tint, back) = match (is_connected, is_here) {
                    (false, _) => ("orange", ""),
                    (true, true) => ("", "main"),
                    (true, false) => ("", "away"),
                };
                let to = window.clone();
                pill("computer", tint, name, back, true, false)
                    .connect_clicked(move |button| show_computers(&to, button));
            }
            if *is_connected {
                if computer.is_some() {
                    divider();
                }
                for launcher in launchers {
                    let (to, what) = (window.clone(), launcher.clone());
                    let tint = theme::tint(launcher.color);
                    pill(&launcher.icon, tint, &launcher.title, "", false, true)
                        .connect_clicked(move |_| to.start(Program::Launcher(what.clone())));
                }
                let to = window.clone();
                pill("terminal", "", words::TERMINAL, "", false, true)
                    .connect_clicked(move |_| to.start(Program::Terminal));
            }
            if *is_connected && computer.as_ref().is_some_and(|(is_here, _)| *is_here) {
                divider();
                let to = window.clone();
                pill("phone", "", words::PAIR, "main", false, false)
                    .connect_clicked(move |_| to.pair_device());
            }
            self.pill_labels.replace(labels);
            self.bar_width.set(0);
        });
    }

    /// Leaves out words of the tool bar where they do not all fit.
    fn fit_pills(&self, width: i32) {
        if width == 0 || self.bar_width.replace(width) == width {
            return;
        }
        let room = width - BAR_SIDES;
        let labels = self.pill_labels.borrow();
        for shown in [2, 1, 0] {
            for (order, labels) in labels.iter().enumerate() {
                for label in labels {
                    // The second ones stay longer.
                    label.set_visible(order + shown >= 2);
                }
            }
            let (_, natural, _, _) = self.pills.holder.measure(gtk::Orientation::Horizontal, -1);
            if natural <= room {
                break;
            }
        }
    }

    /// The bar at the window's left edge. The place that is shown hides its list when pressed again.
    fn show_places(&self, window: &Window, data: &Data) {
        let settings = &data.desk.settings;
        let shown = data.desk.shown_in(Area::Left).map(|view| view.id.clone());
        let views = data.desk.views_in(Area::Left);
        let views: Vec<View> = views.into_iter().cloned().collect();
        let from = (settings.is_list_open, shown, views, data.desk.is_here());
        self.places.show(from, |bar, (is_open, shown, views, is_here)| {
            let place = |icon: &str, name: &str, is_shown: bool| {
                let button = gtk::Button::builder()
                    .child(&Icon::new(icon, 19))
                    .css_classes(["bare", "place"])
                    .focus_on_click(false)
                    .build();
                if is_shown {
                    button.add_css_class("shown");
                }
                controls::name(&button, name);
                bar.append(&button);
                button
            };
            let to = window.clone();
            place("terminal", words::SESSIONS, *is_open && shown.is_none())
                .connect_clicked(move |_| to.show_sessions());
            for view in views {
                let is_shown = shown.as_ref() == Some(&view.id);
                let button = place(&view.icon, &view.title, is_shown);
                let (to, id) = (window.clone(), view.id.clone());
                button.connect_clicked(move |_| if is_shown { to.hide(&id) } else { to.show_view(&id) });
                on_view_menu(&button, window, view);
            }
            bar.append(&gtk::Box::builder().vexpand(true).build());
            if *is_here {
                let to = window.clone();
                place("puzzle", words::PLUGINS, false)
                    .connect_clicked(move |_| to.show_popup(Popup::Plugins));
            }
            let to = window.clone();
            place("settings", words::OPTIONS_KEYS, false)
                .connect_clicked(move |_| to.show_popup(Popup::Options));
        });
    }

    /// What the bar of places opened: the sessions, or a view.
    fn show_list(&self, window: &Window, data: &Data) {
        let settings = &data.desk.settings;
        self.list.set_visible(settings.is_list_open);
        self.list_edge.set_visible(settings.is_list_open);
        self.list.set_size_request(settings.list_width as i32, -1);
        if !settings.is_list_open {
            return;
        }
        let view = data.desk.shown_in(Area::Left);
        self.list_page.widget().set_visible(view.is_some());
        let title = view.map_or(words::SESSIONS, |view| &view.title).to_uppercase();
        let can_start = view.is_none() && data.desk.is_connected();
        self.list_head
            .show((title, can_start), |head, (title, can_start)| {
                head.append(&label(title, &["heading", "dim"]));
                head.append(&space());
                if *can_start {
                    head.append(&start_button(window));
                }
            });
        if let Some(view) = view {
            return self.list_page.show(window, data, &view.id);
        }
        self.sessions.show(Shown::all(data), |list, sessions| {
            for session in sessions {
                let line = row(8, &["session"]);
                if session.is_shown {
                    line.add_css_class("shown");
                }
                line.append(&session.icon());
                line.append(&label(&session.title, &[]));
                line.append(&label(folders::name(&session.cwd), &["small", "faint"]));
                line.append(&space());
                line.append(&end_button(window, session.id));
                let (to, id) = (window.clone(), session.id);
                controls::pressable(&line, move || to.open(id));
                list.append(&line);
            }
        });
    }

    fn show_status(&self, window: &Window, data: &Data) {
        let state = &data.desk.state;
        let is_connected = data.desk.is_connected();
        let path = state
            .open
            .and_then(|open| data.desk.session(open))
            .map(|one| one.cwd.clone());
        let said = match (is_connected, path) {
            (true, Some(path)) => path,
            (true, None) => words::CONNECTED.into(),
            (false, _) => words::CONNECTING.into(),
        };
        let size = data.grid_size().filter(|_| data.desk.is_terminal_seen());
        let others = data.desk.loose_views().into_iter();
        let others: Vec<(View, bool)> = others.map(|(view, is_shown)| (view.clone(), is_shown)).collect();
        self.status.show(
            (is_connected, said, size, others),
            |bar, (is_connected, said, size, others)| {
                bar.set_spacing(8);
                // Which computer it is, the tool bar says.
                bar.append(&dot(if *is_connected { "green" } else { "orange" }));
                let said = label(said, &["dim"]);
                said.set_ellipsize(gtk::pango::EllipsizeMode::Start);
                bar.append(&said);
                bar.append(&space());
                if let Some((cols, rows)) = size {
                    bar.append(&label(&format!("{cols} × {rows}"), &["faint"]));
                }
                for (view, is_shown) in others {
                    let (to, id, is_shown) = (window.clone(), view.id.clone(), *is_shown);
                    let button = icon_button(&view.icon, &view.title, 13, move || {
                        if is_shown { to.hide(&id) } else { to.show_view(&id) }
                    });
                    if is_shown {
                        button.add_css_class("lit");
                    }
                    on_view_menu(&button, window, view);
                    bar.append(&button);
                }
            },
        );
    }

    // In the place of a terminal, and over it

    fn show_middle(&self, window: &Window, data: &Data) {
        let state = &data.desk.state;
        let cards: Vec<Notice> = data.desk.cards().cloned().collect();
        self.cards.holder.set_visible(!cards.is_empty());
        self.cards.show(cards, |list, cards| {
            for notice in cards.iter().take(MOST_CARDS).rev() {
                list.append(&card(window, notice));
            }
        });
        self.banner.holder.set_visible(state.message.is_some());
        self.banner.show(state.message.clone(), |banner, message| {
            let Some(message) = message else { return };
            let card = row(10, &["floating", "banner"]);
            let icon = Icon::new("warning", 16);
            icon.add_css_class("orange");
            card.append(&icon);
            let said = text(message, &[]);
            said.set_selectable(true);
            said.set_can_focus(false);
            said.set_max_width_chars(70);
            card.append(&said);
            let to = window.clone();
            card.append(&icon_button("close", words::HIDE, 11, move || {
                to.app().dismiss_message()
            }));
            banner.append(&card);
        });
    }
}

/// What waits for the user in a session that is not on screen, in the corner of the terminal.
fn card(window: &Window, notice: &Notice) -> gtk::Box {
    let card = column(8, &["floating", "card"]);
    card.set_size_request(CARD_WIDTH, -1);
    let head = row(8, &[]);
    let title = label(&notice.title, &["strong", "yellow"]);
    title.set_hexpand(true);
    head.append(&title);
    let (to, id) = (window.clone(), notice.id.clone());
    head.append(&icon_button("close", words::HIDE, 11, move || {
        to.hide_notice(&id)
    }));
    card.append(&head);
    let said = text(notice.text.trim(), &[]);
    said.set_lines(8);
    said.set_ellipsize(gtk::pango::EllipsizeMode::End);
    said.set_max_width_chars(48);
    card.append(&said);
    if !notice.buttons.is_empty() {
        let buttons = row(8, &[]);
        for (index, button) in notice.buttons.iter().enumerate() {
            let (app, id, action) = (window.app().clone(), notice.id.clone(), button.action.clone());
            let answer = move || {
                app.answer(&id, Some(&action), None);
            };
            buttons.append(&controls::button(&button.title, index == 0, answer));
        }
        card.append(&buttons);
    }
    if let Some(session) = notice.session {
        let to = window.clone();
        controls::pressable(&card, move || to.open(session));
    }
    card
}

pub fn end_button(window: &Window, session: SessionId) -> gtk::Button {
    let window = window.clone();
    let button = icon_button("close", words::END, 10, move || window.ask_end(session));
    button.add_css_class("close");
    button
}

fn show_computers(window: &Window, button: &gtk::Button) {
    let data = window.data();
    let mut items = Vec::new();
    for computer in &data.desk.state.computers {
        let name = if computer.is_here {
            words::THIS_COMPUTER
        } else {
            &computer.name
        };
        let is_now = data.desk.state.current.as_ref() == Some(&computer.id);
        let (to, id) = (window.clone(), computer.id.clone());
        items.push(Item::new(name, move || to.connect(&id)).chosen(is_now));
    }
    let to = window.clone();
    items.push(Item::new(words::ADD_COMPUTER, move || to.add_computer()).apart());
    for computer in data.desk.state.computers.iter().filter(|one| !one.is_here) {
        let (to, id, name) = (window.clone(), computer.id.clone(), computer.name.clone());
        items.push(Item::new(words::forget(&name), move || to.ask_forget(&id, &name)));
    }
    window.show_menu(button, None, items);
}
