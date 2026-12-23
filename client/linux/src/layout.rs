//! Where everything is in the window, and what is drawn anew when something changed.

use std::cell::{Cell, RefCell};

use agentterm_model::App;
use agentterm_protocol::{
    SessionId, SessionInfo,
    ui::{Area, Launcher, Look, Notice, View},
};
use gtk::{glib, prelude::*};

use crate::{
    controls::{self, Region, column, dot, icon_button, label, row, space, text},
    dialogs::Dialogs,
    folders,
    icons::Icon,
    menu::Item,
    settings::Settings,
    theme,
    views::Page,
    window::{Data, Popup, Window},
    words,
};

const MOST_CARDS: usize = 3;
const CARD_WIDTH: i32 = 360;
const TOP_HEIGHT: i32 = 220;
/// Beside the buttons in the middle of the tool bar: the window's own, and that of the panel.
const BAR_SIDES: i32 = 220;

/// One session, as the lists show it.
#[derive(Clone, PartialEq)]
struct Shown {
    id: SessionId,
    title: String,
    cwd: String,
    look: Option<Look>,
    /// Whether what is for the user in it is a question.
    news: Option<bool>,
    is_shown: bool,
}

impl Shown {
    fn all(data: &Data) -> Vec<Self> {
        let shown = data.shown().filter(|_| data.center.is_none());
        let of = |one: &SessionInfo| {
            let mut notices = data.state.notices.iter();
            Self {
                id: one.id,
                title: one.title.clone(),
                cwd: one.cwd.clone(),
                look: one.look(),
                news: notices
                    .find(|notice| notice.session == Some(one.id))
                    .map(|notice| notice.is_question),
                is_shown: shown == Some(one.id),
            }
        };
        data.state.sessions.iter().map(of).collect()
    }

    /// With a dot when something in it is for the user.
    fn icon(&self) -> gtk::Overlay {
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
}

impl Panel {
    fn new(area: Area) -> Self {
        let whole = column(0, &["panel"]);
        let head = Region::new(gtk::Orientation::Horizontal, &["panel-head"]);
        let page = Page::new();
        whole.append(&head.holder);
        whole.append(page.widget());
        Self {
            area,
            whole,
            head,
            page,
        }
    }

    /// False when there is nothing in it.
    fn show(&self, window: &Window) -> bool {
        let data = window.data();
        let shown = data.settings.view(self.area, &data.state).cloned();
        self.whole.set_visible(shown.is_some());
        let Some(shown) = shown else { return false };
        let views = data.settings.views(self.area, &data.state);
        let views: Vec<View> = views.into_iter().cloned().collect();
        self.head.show((views, shown.id.clone()), |head, (views, shown)| {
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
                if view.id == *shown {
                    button.add_css_class("shown");
                }
                let (to, id) = (window.clone(), view.id.clone());
                button.connect_clicked(move |_| to.show_view(&id));
                on_view_menu(&button, window, view);
                head.append(&button);
            }
            head.append(&space());
            let (to, id) = (window.clone(), shown.clone());
            head.append(&icon_button("close", words::HIDE, 12, move || to.hide(&id)));
        });
        self.page.show(window, &data, &shown.id);
        true
    }
}

/// Where a view can go.
fn on_view_menu(widget: &impl IsA<gtk::Widget>, window: &Window, view: &View) {
    let (window, view) = (window.clone(), view.clone());
    controls::on_right_click(widget, move |widget, point| {
        let now = window.with(|data| data.settings.area(&view));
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
    tabs: Region,
    tab_scroller: gtk::ScrolledWindow,
    top: Panel,
    center: Page,
    start: Region,
    over: Region,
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
        let sideways = || {
            gtk::ScrolledWindow::builder()
                .hscrollbar_policy(gtk::PolicyType::External)
                .vscrollbar_policy(gtk::PolicyType::Never)
                .propagate_natural_width(true)
                .build()
        };
        let layout = Self {
            root: gtk::Overlay::new(),
            main: column(0, &["window"]),
            pills: Region::new(gtk::Orientation::Horizontal, &[]),
            pill_labels: RefCell::default(),
            pill_scroller: sideways(),
            panel_button,
            places: Region::new(gtk::Orientation::Vertical, &["places"]),
            list: column(0, &["list"]),
            list_head: Region::new(gtk::Orientation::Horizontal, &["list-head"]),
            sessions: Region::new(gtk::Orientation::Vertical, &[]),
            list_page: Page::new(),
            list_edge,
            tabs: Region::new(gtk::Orientation::Horizontal, &[]),
            tab_scroller: sideways(),
            top: Panel::new(Area::Top),
            center: Page::new(),
            start: Region::new(gtk::Orientation::Vertical, &[]),
            over: Region::new(gtk::Orientation::Vertical, &[]),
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

    fn put_together(&self, window: &Window) {
        self.pills.holder.set_spacing(8);
        self.pills.holder.set_valign(gtk::Align::Center);
        self.pill_scroller.set_child(Some(&self.pills.holder));
        let bar = gtk::HeaderBar::builder()
            .title_widget(&self.pill_scroller)
            .build();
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

        self.tabs.holder.set_spacing(4);
        self.tabs.holder.set_margin_start(8);
        self.tabs.holder.set_margin_end(8);
        self.tab_scroller.set_child(Some(&self.tabs.holder));
        self.tab_scroller.add_css_class("tabs");
        // A wheel goes along the tabs.
        let wheel = gtk::EventControllerScroll::new(gtk::EventControllerScrollFlags::VERTICAL);
        let along = self.tab_scroller.hadjustment();
        wheel.connect_scroll(move |_, _, by| {
            along.set_value(along.value() + by * 40.0);
            glib::Propagation::Stop
        });
        self.tab_scroller.add_controller(wheel);

        // The terminal stays, under what is in its place: a session is not drawn anew each time.
        let stack = gtk::Overlay::builder()
            .child(window.terminal())
            .vexpand(true)
            .build();
        self.center.widget().add_css_class("start");
        stack.add_overlay(self.center.widget());
        stack.add_overlay(&self.start.holder);
        self.over.holder.set_halign(gtk::Align::Center);
        self.over.holder.set_valign(gtk::Align::End);
        stack.add_overlay(&self.over.holder);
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
        middle.append(&self.tab_scroller);
        middle.append(&self.top.whole);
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
        self.show_tabs(window, &data);
        self.show_middle(window, &data);
        self.show_status(window, &data);
        let settings = &data.settings;
        self.top.show(window);
        self.bottom_edge.set_visible(self.bottom.show(window));
        self.right_edge.set_visible(self.right.show(window));
        self.right.whole.set_size_request(settings.right_width as i32, -1);
        self.bottom
            .whole
            .set_size_request(-1, settings.bottom_height as i32);
        let is_free = data.popup.is_none() && data.question.is_none();
        self.main.set_can_focus(is_free);
        self.main.set_can_target(is_free);
        self.dialogs.show(window, &data);
        self.fit_pills(window.win().width());
    }

    // The bars

    /// Which computer all of the window is about, what can be started on it, and pairing.
    fn show_pills(&self, window: &Window, data: &Data) {
        let state = &data.state;
        let has_views = !data.settings.views(Area::Right, state).is_empty();
        self.panel_button.set_visible(has_views);
        let devices = &state.devices;
        let device = devices
            .iter()
            .find(|one| one.is_connected)
            .map(|one| one.name.clone());
        let computer = state
            .current
            .is_some()
            .then(|| (data.is_on_this_computer(), data.computer_name()));
        let folder = data.folder.as_deref().map(folders::name).map(str::to_owned);
        let launchers = state.launchers.clone();
        let from = (computer, data.is_connected(), folder, launchers, device);
        self.pills.show(
            from,
            |bar, (computer, is_connected, folder, launchers, device)| {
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
                    divider();
                }
                let name = folder.as_deref().unwrap_or(words::OPEN_FOLDER);
                let to = window.clone();
                pill("folder", "blue", name, "", true, false)
                    .connect_clicked(move |button| show_folders(&to, button));
                if *is_connected {
                    divider();
                    for launcher in launchers {
                        let (to, what) = (window.clone(), launcher.clone());
                        let tint = theme::tint(launcher.color);
                        pill(&launcher.icon, tint, &launcher.title, "", false, true)
                            .connect_clicked(move |_| to.start(Some(what.clone())));
                    }
                    let to = window.clone();
                    pill("terminal", "", words::TERMINAL, "", false, true)
                        .connect_clicked(move |_| to.start(None));
                }
                if *is_connected && computer.as_ref().is_some_and(|(is_here, _)| *is_here) {
                    divider();
                    let (tint, name, back) = match device {
                        Some(name) => ("green", name.as_str(), ""),
                        None => ("", words::PAIR, "main"),
                    };
                    let to = window.clone();
                    pill("phone", tint, name, back, false, false).connect_clicked(move |_| to.pair_device());
                }
                self.pill_labels.replace(labels);
                self.bar_width.set(0);
            },
        );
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
        let settings = &data.settings;
        let shown = settings.view(Area::Left, &data.state).map(|view| view.id.clone());
        let views = settings.views(Area::Left, &data.state);
        let views: Vec<View> = views.into_iter().cloned().collect();
        let from = (settings.is_list_open, shown, views, data.is_here());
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
        let settings = &data.settings;
        self.list.set_visible(settings.is_list_open);
        self.list_edge.set_visible(settings.is_list_open);
        self.list.set_size_request(settings.list_width as i32, -1);
        if !settings.is_list_open {
            return;
        }
        let view = settings.view(Area::Left, &data.state);
        self.list_page.widget().set_visible(view.is_some());
        let title = view.map_or(words::SESSIONS, |view| &view.title).to_uppercase();
        let can_start = view.is_none() && data.is_connected();
        self.list_head
            .show((title, can_start), |head, (title, can_start)| {
                head.append(&label(title, &["heading", "dim"]));
                head.append(&space());
                if *can_start {
                    let to = window.clone();
                    head.append(&icon_button("add", words::NEW_TERMINAL, 14, move || {
                        to.start(None)
                    }));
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

    /// The sessions, and the views that were opened in the place of the terminal.
    fn show_tabs(&self, window: &Window, data: &Data) {
        let of = |id: &String| data.state.views.iter().find(|view| view.id == *id);
        let opened: Vec<View> = data.opened.iter().filter_map(of).cloned().collect();
        let from = (Shown::all(data), opened, data.center.clone(), data.is_connected());
        self.tabs
            .show(from, |bar, (sessions, opened, center, is_connected)| {
                let mut open = None;
                for session in sessions {
                    let tab = row(6, &["tab"]);
                    if session.is_shown {
                        tab.add_css_class("shown");
                        open = Some(tab.clone());
                    }
                    tab.set_valign(gtk::Align::Center);
                    tab.set_hexpand(false);
                    tab.set_tooltip_text(Some(&session.cwd));
                    tab.append(&session.icon());
                    let title = label(&session.title, &[]);
                    title.set_max_width_chars(24);
                    title.set_hexpand(true);
                    tab.append(&title);
                    tab.append(&end_button(window, session.id));
                    let (to, id) = (window.clone(), session.id);
                    controls::pressable(&tab, move || to.open(id));
                    bar.append(&tab);
                }
                for view in opened {
                    let tab = row(6, &["tab"]);
                    if center.as_ref() == Some(&view.id) {
                        tab.add_css_class("shown");
                        open = Some(tab.clone());
                    }
                    tab.set_valign(gtk::Align::Center);
                    tab.set_hexpand(false);
                    let icon = Icon::new(&view.icon, 15);
                    icon.add_css_class("blue");
                    tab.append(&icon);
                    let title = label(&view.title, &[]);
                    title.set_hexpand(true);
                    tab.append(&title);
                    let (to, id) = (window.clone(), view.id.clone());
                    let close = icon_button("close", words::CLOSE, 10, move || to.hide(&id));
                    close.add_css_class("close");
                    tab.append(&close);
                    let (to, id) = (window.clone(), view.id.clone());
                    controls::pressable(&tab, move || to.show_view(&id));
                    on_view_menu(&tab, window, view);
                    bar.append(&tab);
                }
                if *is_connected {
                    let to = window.clone();
                    let name = format!("{} ({})", words::NEW_TERMINAL, words::NEW_TERMINAL_KEYS);
                    bar.append(&icon_button("add", &name, 14, move || to.start(None)));
                }
                if let Some(open) = open {
                    bring_into_view(&self.tab_scroller, &open);
                }
            });
    }

    fn show_status(&self, window: &Window, data: &Data) {
        let state = &data.state;
        let is_connected = data.is_connected();
        let path = data.session(state.open).map(|one| one.cwd.clone());
        let said = match (is_connected, path) {
            (true, Some(path)) => path,
            (true, None) => words::CONNECTED.into(),
            (false, _) => words::CONNECTING.into(),
        };
        let size = data.grid_size.filter(|_| data.is_terminal_seen());
        let others = views_without_a_place(data);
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
        let state = &data.state;
        self.center.widget().set_visible(data.center.is_some());
        if let Some(view) = &data.center {
            self.center.show(window, data, view);
        }
        let is_start = data.center.is_none() && !data.is_terminal_seen();
        self.start.holder.set_visible(is_start);
        if is_start {
            self.show_start(window, data);
        }
        let used_by = state.used_by.clone().filter(|_| data.is_terminal_seen());
        self.over.show(used_by, |over, name| {
            let Some(name) = name else { return };
            let card = row(16, &["floating", "used-by"]);
            card.append(&label(&words::used_by(name), &[]));
            let to = window.clone();
            let take = controls::button(words::USE_HERE, true, move || {
                to.app().take_control();
                to.focus_terminal();
            });
            card.append(&take);
            over.append(&card);
        });
        self.over.holder.set_visible(state.used_by.is_some());
        let cards = data.cards();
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

    fn show_start(&self, window: &Window, data: &Data) {
        let from = (
            data.folder.is_some(),
            data.recent().to_vec(),
            data.is_connected(),
            data.is_on_this_computer(),
            data.state.launchers.clone(),
        );
        self.start.show(
            from,
            |page, (has_folder, recent, is_connected, is_here, launchers)| {
                page.add_css_class("start");
                let middle = column(0, &[]);
                middle.set_valign(gtk::Align::Center);
                middle.set_halign(gtk::Align::Center);
                middle.set_vexpand(true);
                page.append(&middle);
                let name = label(words::APP, &["name"]);
                name.set_halign(gtk::Align::Center);
                middle.append(&name);
                let says = |said: &str, below: i32| {
                    let said = text(said, &["dim"]);
                    said.set_halign(gtk::Align::Center);
                    said.set_margin_bottom(below);
                    middle.append(&said);
                };
                if *has_folder {
                    says(
                        if *is_connected {
                            words::TAGLINE
                        } else {
                            words::CONNECTING
                        },
                        24,
                    );
                    if *is_connected {
                        show_what_starts(window, &middle, launchers);
                    }
                    return;
                }
                says(words::FOLDER_WHY, 20);
                let to = window.clone();
                let open = controls::button(words::OPEN_FOLDER, true, move || to.choose_folder());
                open.add_css_class("wide");
                open.set_size_request(440, -1);
                open.set_margin_bottom(18);
                middle.append(&open);
                let home = folders::home()
                    .filter(|_| *is_here)
                    .filter(|home| !recent.iter().any(|one| folders::is_same(one, home)));
                if home.is_some() || !recent.is_empty() {
                    let heading = label(words::RECENT, &["heading", "faint"]);
                    heading.set_margin_start(10);
                    heading.set_margin_bottom(8);
                    middle.append(&heading);
                }
                let list = column(4, &[]);
                middle.append(&list);
                for folder in recent {
                    let shown = if *is_here {
                        folders::shortened(folder)
                    } else {
                        folder.clone()
                    };
                    let line = choice("folder", "dim", &shown, "");
                    let (to, path) = (window.clone(), folder.clone());
                    let forget =
                        icon_button("close", words::FORGET_FOLDER, 11, move || to.forget_folder(&path));
                    forget.add_css_class("close");
                    line.append(&forget);
                    open_on_press(window, &line, folder);
                    list.append(&line);
                }
                if let Some(home) = home {
                    let line = choice("home", "dim", "~", "");
                    open_on_press(window, &line, &home);
                    list.append(&line);
                }
            },
        );
    }
}

fn open_on_press(window: &Window, line: &gtk::Box, folder: &str) {
    let act = {
        let (window, folder) = (window.clone(), folder.to_owned());
        move || window.open_folder(&folder)
    };
    controls::with_keys(line, act.clone());
    controls::pressable(line, act);
}

fn show_what_starts(window: &Window, middle: &gtk::Box, launchers: &[Launcher]) {
    let list = column(6, &[]);
    list.set_size_request(300, -1);
    list.set_halign(gtk::Align::Center);
    middle.append(&list);
    let starts = |line: &gtk::Box, what: Option<Launcher>| {
        let window = window.clone();
        let act = move || window.start(what.clone());
        controls::with_keys(line, act.clone());
        controls::pressable(line, act);
        list.append(line);
    };
    for launcher in launchers {
        let line = choice(&launcher.icon, theme::tint(launcher.color), &launcher.title, "");
        starts(&line, Some(launcher.clone()));
    }
    let line = choice("terminal", "", words::TERMINAL, words::NEW_TERMINAL_KEYS);
    starts(&line, None);
}

fn choice(icon: &str, tint: &str, name: &str, keys: &str) -> gtk::Box {
    let line = row(10, &["choice", "pressable"]);
    let icon = Icon::new(icon, 17);
    if !tint.is_empty() {
        icon.add_css_class(tint);
    }
    line.append(&icon);
    let name = label(name, &[]);
    name.set_ellipsize(gtk::pango::EllipsizeMode::Start);
    name.set_hexpand(true);
    line.append(&name);
    line.append(&label(keys, &["faint"]));
    line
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

fn end_button(window: &Window, session: SessionId) -> gtk::Button {
    let window = window.clone();
    let button = icon_button("close", words::END, 10, move || window.ask_end(session));
    button.add_css_class("close");
    button
}

fn show_computers(window: &Window, button: &gtk::Button) {
    let data = window.data();
    let mut items = Vec::new();
    for computer in &data.state.computers {
        let name = if computer.id == App::HERE {
            words::THIS_COMPUTER
        } else {
            &computer.name
        };
        let is_now = data.state.current.as_ref() == Some(&computer.id);
        let (to, id) = (window.clone(), computer.id.clone());
        items.push(Item::new(name, move || to.connect(&id)).chosen(is_now));
    }
    let to = window.clone();
    items.push(Item::new(words::ADD_COMPUTER, move || to.add_computer()).apart());
    for computer in data.state.computers.iter().filter(|one| !one.is_here) {
        let (to, id, name) = (window.clone(), computer.id.clone(), computer.name.clone());
        items.push(Item::new(words::forget(&name), move || to.ask_forget(&id, &name)));
    }
    window.show_menu(button, None, items);
}

fn show_folders(window: &Window, button: &gtk::Button) {
    let data = window.data();
    let is_here = data.is_on_this_computer();
    let known = data.recent().iter().map(|folder| {
        let is_now = data
            .folder
            .as_ref()
            .is_some_and(|now| folders::is_same(now, folder));
        let name = if is_here {
            folders::shortened(folder)
        } else {
            folder.clone()
        };
        let (to, path) = (window.clone(), folder.clone());
        Item::new(name, move || to.open_folder(&path)).chosen(is_now)
    });
    let mut items: Vec<_> = known.collect();
    let to = window.clone();
    items.push(Item::new(words::OPEN_FOLDER, move || to.choose_folder()).apart());
    window.show_menu(button, None, items);
}

/// The views without a place of their own in the window's bars, and whether each is shown.
fn views_without_a_place(data: &Data) -> Vec<(View, bool)> {
    let (views, settings) = (&data.state.views, &data.settings);
    let plugin = |view: &View| view.id.split('/').next().map(str::to_owned);
    // The plugin's other views open it, with something in it.
    let is_opened_by_another = |view: &View| {
        let mut others = views.iter().filter(|other| other.area != Area::Center);
        view.area == Area::Center && others.any(|other| plugin(other) == plugin(view))
    };
    let mut found = Vec::new();
    for view in views {
        let area = settings.area(view);
        let is_shown = match area {
            Area::Left | Area::Right => continue,
            Area::Center if is_opened_by_another(view) => continue,
            Area::Center => data.center.as_ref() == Some(&view.id),
            Area::Top | Area::Bottom => settings.shown.get(&area) == Some(&view.id),
        };
        found.push((view.clone(), is_shown));
    }
    found
}

/// Once it has a place.
fn bring_into_view(scroller: &gtk::ScrolledWindow, tab: &gtk::Box) {
    let (scroller, tab) = (scroller.downgrade(), tab.downgrade());
    glib::idle_add_local_full(glib::Priority::LOW, move || {
        if let (Some(scroller), Some(tab)) = (scroller.upgrade(), tab.upgrade())
            && let Some(bounds) = tab.parent().and_then(|bar| tab.compute_bounds(&bar))
        {
            let start = f64::from(bounds.x());
            scroller
                .hadjustment()
                .clamp_page(start, start + f64::from(bounds.width()));
        }
        glib::ControlFlow::Break
    });
}
