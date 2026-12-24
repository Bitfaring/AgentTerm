//! The middle of the window: one or two halves, each with its tabs, its terminal and what is in the
//! terminal's place. The desk says where they are.

use agentterm_desktop::{Axis, Desk, Program};
use agentterm_model::Side;
use agentterm_protocol::ui::{Launcher, View};
use gtk::{glib, prelude::*};

use crate::{
    controls::{self, Region, column, icon_button, label, row, text},
    folders,
    icons::Icon,
    layout::{Shown, end_button, on_view_menu},
    menu::Item,
    theme,
    views::Page,
    window::{Data, Window},
    words,
};

/// Between the halves, as wide as the style has the edges.
const LINE: i32 = 4;

mod imp {
    use std::cell::OnceCell;

    use agentterm_desktop::rect::Rect;
    use gtk::subclass::prelude::*;

    use super::*;

    #[derive(Default)]
    pub struct Places {
        pub window: OnceCell<Window>,
        /// The halves, and the lines that are dragged: the upright one and the level one.
        pub halves: OnceCell<[gtk::Box; 2]>,
        pub edges: OnceCell<[gtk::Box; 2]>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Places {
        const NAME: &'static str = "AgentTermPlaces";
        type Type = super::Places;
        type ParentType = gtk::LayoutManager;
    }

    impl ObjectImpl for Places {}

    impl LayoutManagerImpl for Places {
        fn request_mode(&self, _: &gtk::Widget) -> gtk::SizeRequestMode {
            gtk::SizeRequestMode::ConstantSize
        }

        fn measure(&self, _: &gtk::Widget, orientation: gtk::Orientation, _: i32) -> (i32, i32, i32, i32) {
            let Some(halves) = self.halves.get() else {
                return (0, 0, -1, -1);
            };
            let there = halves.iter().filter(|half| half.should_layout());
            // Both beside and above each other: which it is may change without another size.
            let least: i32 = there.map(|half| half.measure(orientation, -1).0 + LINE).sum();
            (least, least, -1, -1)
        }

        fn allocate(&self, _: &gtk::Widget, width: i32, height: i32, _: i32) {
            let (Some(window), Some(halves), Some(edges)) =
                (self.window.get(), self.halves.get(), self.edges.get())
            else {
                return;
            };
            let area = Rect::new(0.0, 0.0, width as f32, height as f32);
            let (places, split) =
                window.with(|data| (data.desk.places(area, LINE as f32), data.desk.split()));
            for (side, place) in &places {
                put(&halves[*side as usize], *place);
            }
            let Some(split) = split else { return };
            let first = places[0].1;
            let line = LINE as f32;
            match split.axis {
                Axis::SideBySide => put(&edges[0], Rect::new(first.right(), 0.0, line, area.h)),
                Axis::Stacked => put(&edges[1], Rect::new(0.0, first.bottom(), area.w, line)),
            }
        }
    }

    /// No smaller than it can be: what does not fit is cut off.
    fn put(widget: &gtk::Box, place: Rect) {
        if !widget.should_layout() {
            return;
        }
        let least = |orientation| widget.measure(orientation, -1).0;
        let width = (place.w as i32).max(least(gtk::Orientation::Horizontal));
        let height = (place.h as i32).max(least(gtk::Orientation::Vertical));
        let place = gtk::Allocation::new(place.x as i32, place.y as i32, width, height);
        widget.size_allocate(&place, -1);
    }
}

glib::wrapper! {
    pub struct Places(ObjectSubclass<imp::Places>) @extends gtk::LayoutManager;
}

pub struct Halves {
    pub holder: gtk::Box,
    halves: [Half; 2],
    edges: [gtk::Box; 2],
}

impl Halves {
    pub fn new(window: &Window) -> Self {
        let halves = Side::BOTH.map(|side| Half::new(window, side));
        let edges = [Axis::SideBySide, Axis::Stacked].map(|axis| split_edge(window, axis));
        let holder = gtk::Box::builder()
            .hexpand(true)
            .vexpand(true)
            .overflow(gtk::Overflow::Hidden)
            .build();
        for half in &halves {
            holder.append(&half.whole);
        }
        for edge in &edges {
            holder.append(edge);
        }
        let places: Places = glib::Object::new();
        let imp = gtk::subclass::prelude::ObjectSubclassIsExt::imp(&places);
        _ = imp.window.set(window.clone());
        _ = imp.halves.set(halves.each_ref().map(|half| half.whole.clone()));
        _ = imp.edges.set(edges.clone());
        holder.set_layout_manager(Some(places));
        Self {
            holder,
            halves,
            edges,
        }
    }

    pub fn show(&self, window: &Window, data: &Data) {
        let axis = data.desk.split().map(|split| split.axis);
        for (half, side) in self.halves.iter().zip(Side::BOTH) {
            let is_there = data.desk.is_there(side);
            half.whole.set_visible(is_there);
            if is_there {
                half.show(window, data);
            }
        }
        for (edge, its) in self.edges.iter().zip([Axis::SideBySide, Axis::Stacked]) {
            edge.set_visible(axis == Some(its));
        }
        self.holder.queue_allocate();
    }

    /// Under the tabs of the one half there is, or over both.
    pub fn place_top(&self, desk: &Desk, top: &gtk::Box) {
        let (parent, after) = if desk.split().is_none() {
            let half = &self.halves[desk.side() as usize];
            (half.whole.clone(), Some(half.bar.clone()))
        } else {
            let middle = self.holder.parent().and_downcast::<gtk::Box>();
            (middle.expect("they are in the window"), None)
        };
        if top.parent().as_ref() != Some(parent.upcast_ref()) {
            if top.parent().is_some() {
                top.unparent();
            }
            parent.insert_child_after(top, after.as_ref());
        }
    }
}

fn split_edge(window: &Window, axis: Axis) -> gtk::Box {
    let window = window.clone();
    controls::edge(axis == Axis::SideBySide, move |by| {
        window.move_split(by);
    })
}

struct Half {
    side: Side,
    whole: gtk::Box,
    bar: gtk::Box,
    tabs: Region,
    scroller: gtk::ScrolledWindow,
    splits: Region,
    center: Page,
    start: Region,
    over: Region,
}

impl Half {
    fn new(window: &Window, side: Side) -> Self {
        let half = Self {
            side,
            whole: column(0, &[]),
            bar: row(0, &["tabs"]),
            tabs: Region::new(gtk::Orientation::Horizontal, &[]),
            scroller: controls::sideways(),
            splits: Region::new(gtk::Orientation::Horizontal, &["splits"]),
            center: Page::new(),
            start: Region::new(gtk::Orientation::Vertical, &[]),
            over: Region::new(gtk::Orientation::Vertical, &[]),
        };
        half.put_together(window);
        half
    }

    fn put_together(&self, window: &Window) {
        self.tabs.holder.set_spacing(4);
        self.tabs.holder.set_margin_start(8);
        self.tabs.holder.set_margin_end(8);
        self.scroller.set_child(Some(&self.tabs.holder));
        self.scroller.set_hexpand(true);
        // A wheel goes along the tabs.
        let wheel = gtk::EventControllerScroll::new(gtk::EventControllerScrollFlags::VERTICAL);
        let along = self.scroller.hadjustment();
        wheel.connect_scroll(move |_, _, by| {
            along.set_value(along.value() + by * 40.0);
            glib::Propagation::Stop
        });
        self.scroller.add_controller(wheel);
        self.bar.append(&self.scroller);
        self.bar.append(&self.splits.holder);

        // The terminal stays, under what is in its place: a session is not drawn anew each time.
        let stack = gtk::Overlay::builder()
            .child(window.terminal_on(self.side))
            .vexpand(true)
            .build();
        self.center.widget().add_css_class("start");
        stack.add_overlay(self.center.widget());
        stack.add_overlay(&self.start.holder);
        self.over.holder.set_halign(gtk::Align::Center);
        self.over.holder.set_valign(gtk::Align::End);
        stack.add_overlay(&self.over.holder);
        self.whole.append(&self.bar);
        self.whole.append(&stack);
        self.whole.set_overflow(gtk::Overflow::Hidden);

        // The user goes on where they press, before what is there hears of it.
        let click = gtk::GestureClick::builder()
            .button(0)
            .propagation_phase(gtk::PropagationPhase::Capture)
            .build();
        let (to, side) = (window.clone(), self.side);
        click.connect_pressed(move |_, _, _, _| to.turn_to(side));
        self.whole.add_controller(click);
    }

    fn show(&self, window: &Window, data: &Data) {
        let desk = &data.desk;
        self.show_tabs(window, data);
        self.show_splits(window, desk);
        if desk.split().is_some() && desk.side() == self.side {
            self.bar.add_css_class("in-use");
        } else {
            self.bar.remove_css_class("in-use");
        }
        let center = desk.half_on(self.side).center.as_ref();
        let is_seen = desk.is_terminal_seen_on(self.side);
        self.center.widget().set_visible(center.is_some());
        if let Some(view) = center {
            self.center.show(window, data, view);
        }
        let is_start = center.is_none() && !is_seen;
        self.start.holder.set_visible(is_start);
        if is_start {
            self.show_start(window, desk);
        }
        let used_by = desk.state.on(self.side).used_by.clone().filter(|_| is_seen);
        self.over.holder.set_visible(used_by.is_some());
        self.over.show(used_by, |over, name| {
            let Some(name) = name else { return };
            let card = row(16, &["floating", "used-by"]);
            card.append(&label(&words::used_by(name), &[]));
            let (to, side) = (window.clone(), self.side);
            let take = controls::button(words::USE_HERE, true, move || {
                to.app().on(side).take_control();
                to.focus_terminal();
            });
            card.append(&take);
            over.append(&card);
        });
    }

    /// The sessions, and the views that were opened in the place of the terminal.
    fn show_tabs(&self, window: &Window, data: &Data) {
        let desk = &data.desk;
        let opened: Vec<View> = desk.opened_views_on(self.side).cloned().collect();
        let center = desk.half_on(self.side).center.clone();
        let from = (Shown::tabs(data, self.side), opened, center, desk.is_connected());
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
                    bar.append(&start_button(window));
                }
                if let Some(open) = open {
                    bring_into_view(&self.scroller, &open);
                }
            });
    }

    /// The button of the way the window is split already makes it one again.
    fn show_splits(&self, window: &Window, desk: &Desk) {
        let is_here = desk.can_split() && desk.is_at_the_corner(self.side);
        let from = (is_here, desk.split().map(|split| split.axis));
        self.splits.show(from, |bar, (is_here, now)| {
            if !is_here {
                return;
            }
            for (axis, icon, name, keys) in [
                (
                    Axis::SideBySide,
                    "split-right",
                    words::SPLIT_RIGHT,
                    words::SPLIT_RIGHT_KEYS,
                ),
                (
                    Axis::Stacked,
                    "split-down",
                    words::SPLIT_DOWN,
                    words::SPLIT_DOWN_KEYS,
                ),
            ] {
                let is_so = *now == Some(axis);
                let name = format!("{} ({keys})", if is_so { words::JOIN } else { name });
                let to = window.clone();
                let button = icon_button(icon, &name, 15, move || to.split_by(axis));
                if is_so {
                    button.add_css_class("lit");
                }
                bar.append(&button);
            }
        });
    }

    fn show_start(&self, window: &Window, desk: &Desk) {
        let from = (
            desk.folder.is_some(),
            desk.recent().to_vec(),
            desk.is_connected(),
            desk.is_on_this_computer(),
            desk.programs(),
            desk.terminal_name().to_owned(),
        );
        self.start.show(
            from,
            |page, (has_folder, recent, is_connected, is_here, programs, terminal)| {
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
                        show_what_starts(window, &middle, programs, terminal);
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

/// `terminal` is what the usual one is called.
fn show_what_starts(window: &Window, middle: &gtk::Box, programs: &[Program], terminal: &str) {
    let list = column(6, &[]);
    list.set_size_request(300, -1);
    list.set_halign(gtk::Align::Center);
    middle.append(&list);
    for program in programs {
        let line = match program {
            Program::Launcher(Launcher {
                icon, color, title, ..
            }) => choice(icon, theme::tint(*color), title, ""),
            Program::Terminal => choice("terminal", "", terminal, words::NEW_TERMINAL_KEYS),
            Program::Shell(name) => choice("terminal", "", name, ""),
        };
        let (window, program) = (window.clone(), program.clone());
        let act = move || window.start(program.clone());
        controls::with_keys(&line, act.clone());
        controls::pressable(&line, act);
        list.append(&line);
    }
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

/// Asks what to start: one of the agents there are, or a terminal of one of the shells.
pub fn start_button(window: &Window) -> gtk::Button {
    let button = icon_button("add", words::START, 14, || {});
    let window = window.clone();
    button.connect_clicked(move |button| {
        let (programs, terminal) =
            window.with(|data| (data.desk.programs(), data.desk.terminal_name().to_owned()));
        if programs.len() == 1 {
            return window.start(Program::Terminal);
        }
        let items = programs.into_iter().map(|program| {
            let name = match &program {
                Program::Launcher(launcher) => launcher.title.clone(),
                Program::Terminal => terminal.clone(),
                Program::Shell(name) => name.clone(),
            };
            let is_first_shell = program == Program::Terminal;
            let to = window.clone();
            let item = Item::new(name, move || to.start(program.clone()));
            if is_first_shell { item.apart() } else { item }
        });
        window.show_menu(button, None, items.collect());
    });
    button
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
