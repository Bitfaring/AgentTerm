//! The terminal that is on screen: draws what the core has in view, and gives it what is typed,
//! clicked and turned.

use std::{
    cell::{Cell, OnceCell, RefCell},
    time::{Duration, Instant},
};

use agentterm_desktop::rect::Rect;
use agentterm_model::{Action, App, Button, Key, Modifiers, Place, Screen, Side};
use agentterm_protocol::SessionId;
use gtk::{gdk, gio, glib, graphene, prelude::*, subclass::prelude::*};

use crate::{
    draw::Painter,
    folders,
    grid::{Grid, Over},
    keys,
    menu::Item,
    theme,
    window::Window,
    words,
};

const LEFT: f32 = 10.0;
const TOP: f32 = 8.0;
const BOTTOM: f32 = 4.0;
/// The scroll bar is in it.
const RIGHT: f32 = 14.0;
const LEAST_THUMB: f32 = 28.0;
/// A cursor nobody types at stops blinking, and the window then does nothing at all.
const BLINKS_FOR: Duration = Duration::from_secs(10);
const BLINK_EVERY: Duration = Duration::from_millis(530);
const SCROLL_EVERY: Duration = Duration::from_millis(40);
const LINES_A_NOTCH: f64 = 3.0;

/// What the pointer holds, from the press to the release.
#[derive(Clone, Copy, PartialEq)]
pub enum Held {
    Nothing,
    Button(Button),
    /// Where on the thumb of the scroll bar.
    Thumb(f32),
}

mod imp {
    use super::*;

    pub struct Terminal {
        pub owner: OnceCell<Window>,
        /// The half it is in.
        pub side: Cell<Side>,
        pub grid: RefCell<Option<Grid>>,
        /// What `grid` was made for.
        pub font: RefCell<(String, f32)>,
        pub screen: RefCell<Option<Screen>>,
        /// The session `screen` was read from, and the one that is to be.
        pub screen_of: Cell<Option<SessionId>>,
        pub session: Cell<Option<SessionId>>,
        pub over: RefCell<Over>,
        pub typed_at: Cell<Instant>,
        pub started_at: Instant,
        pub blink: RefCell<Option<glib::SourceId>>,
        pub selecting: RefCell<Option<glib::SourceId>>,
        pub wheel: Cell<f64>,
        /// Where the pointer is, and what a click there opens while Control is held.
        pub pointer: Cell<Option<(f32, f32)>>,
        pub link: RefCell<Option<String>>,
        pub held: Cell<super::Held>,
        pub input: gtk::IMMulticontext,
    }

    impl Default for Terminal {
        fn default() -> Self {
            Self {
                owner: OnceCell::new(),
                side: Cell::new(Side::First),
                grid: RefCell::default(),
                font: RefCell::default(),
                screen: RefCell::default(),
                screen_of: Cell::default(),
                session: Cell::default(),
                over: RefCell::default(),
                typed_at: Cell::new(Instant::now()),
                started_at: Instant::now(),
                blink: RefCell::default(),
                selecting: RefCell::default(),
                wheel: Cell::default(),
                pointer: Cell::default(),
                link: RefCell::default(),
                held: Cell::new(super::Held::Nothing),
                input: gtk::IMMulticontext::new(),
            }
        }
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Terminal {
        const NAME: &'static str = "AgentTermTerminal";
        type Type = super::Terminal;
        type ParentType = gtk::Widget;

        fn class_init(class: &mut Self::Class) {
            class.set_css_name("terminal");
            class.set_accessible_role(gtk::AccessibleRole::Terminal);
        }
    }

    impl ObjectImpl for Terminal {}

    impl WidgetImpl for Terminal {
        fn measure(&self, _: gtk::Orientation, _: i32) -> (i32, i32, i32, i32) {
            (40, 200, -1, -1)
        }

        fn size_allocate(&self, width: i32, height: i32, baseline: i32) {
            self.parent_size_allocate(width, height, baseline);
            self.obj().fit();
            self.obj().owner().resized();
        }

        fn realize(&self) {
            self.parent_realize();
            self.input.set_client_widget(Some(&*self.obj()));
        }

        fn unrealize(&self) {
            self.input.set_client_widget(gtk::Widget::NONE);
            self.parent_unrealize();
        }

        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            self.obj().draw(snapshot);
        }
    }
}

glib::wrapper! {
    pub struct Terminal(ObjectSubclass<imp::Terminal>)
        @extends gtk::Widget,
        @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Terminal {
    pub fn new(side: Side) -> Self {
        let terminal: Self = glib::Object::new();
        terminal.imp().side.set(side);
        terminal.set_focusable(true);
        terminal.set_hexpand(true);
        terminal.set_vexpand(true);
        terminal.set_overflow(gtk::Overflow::Hidden);
        terminal.set_cursor_from_name(Some("text"));
        terminal.update_property(&[gtk::accessible::Property::Label(words::TERMINAL)]);
        terminal
    }

    /// Once, before it is shown.
    pub fn set_owner(&self, owner: &Window) {
        if self.imp().owner.set(owner.clone()).is_ok() {
            self.listen();
        }
    }

    fn owner(&self) -> &Window {
        self.imp().owner.get().expect("it is made with a window")
    }

    fn app(&self) -> App {
        self.owner().app().on(self.side())
    }

    fn side(&self) -> Side {
        self.imp().side.get()
    }

    // What is shown

    /// Something in it changed. It is read when it is drawn, however often that is.
    pub fn changed(&self) {
        self.queue_draw();
    }

    pub fn session_changed(&self, open: Option<SessionId>, is_opening: bool) {
        let imp = self.imp();
        imp.session.set(open);
        if open.is_none() && !is_opening {
            imp.screen.replace(None);
            imp.screen_of.set(None);
            self.owner().set_grid_size(self.side(), None);
        }
        self.forget_composing();
        self.queue_draw();
    }

    fn read(&self) {
        let imp = self.imp();
        let Some(session) = imp.session.get() else { return };
        let mut screen = imp.screen.borrow_mut();
        if imp.screen_of.get() == Some(session)
            && let Some(screen) = &mut *screen
        {
            self.app().draw(screen);
        } else if let Ok(mut fresh) = Screen::new()
            && self.app().draw(&mut fresh)
        {
            // The old one stays until the new one is there, all at once.
            *screen = Some(fresh);
            imp.screen_of.set(Some(session));
        }
        if let Some(screen) = screen.as_ref().filter(|screen| screen.cols > 0) {
            let cols = usize::from(screen.cols);
            self.owner()
                .set_grid_size(self.side(), Some((cols, screen.cells.len() / cols)));
        }
    }

    fn draw(&self, to: &gtk::Snapshot) {
        let imp = self.imp();
        self.read();
        let whole = graphene::Rect::new(0.0, 0.0, self.width() as f32, self.height() as f32);
        to.append_color(&theme::rgba(theme::TERMINAL), &whole);
        if imp.grid.borrow().as_ref().map(|grid| grid.scale) != Some(self.scale()) {
            // It is on another screen now.
            let terminal = self.downgrade();
            glib::idle_add_local_once(move || {
                if let Some(terminal) = terminal.upgrade() {
                    terminal.fit();
                }
            });
        }
        let (grid, screen) = (imp.grid.borrow(), imp.screen.borrow());
        let (Some(grid), Some(screen)) = (&*grid, &*screen) else {
            return;
        };
        let (x, y) = self.origin(grid, screen);
        to.save();
        to.translate(&graphene::Point::new(x, y));
        grid.draw(screen, to, &imp.over.borrow());
        to.restore();
        if let Some((_, thumb)) = self.scroll_bar(screen) {
            let bar = Rect::new(thumb.right() - 8.0, thumb.y + 2.0, 5.0, thumb.h - 4.0);
            let is_held = matches!(imp.held.get(), Held::Thumb(_));
            let color = theme::WHITE.faded(if is_held { 0.35 } else { 0.18 });
            Painter { to, scale: 1.0 }.round(bar, 2.5, color);
        }
        if let Some(cursor) = screen.cursor {
            let (wide, high) = grid.cell();
            let (left, top) = (x + f32::from(cursor.x) * wide, y + f32::from(cursor.y) * high);
            let place = gdk::Rectangle::new(left as i32, top as i32, wide as i32, high as i32);
            imp.input.set_cursor_location(&place);
        }
    }

    /// Where the first cell is. A session that has another window's size may not fit in this one:
    /// then it is moved up as far as the cursor needs.
    fn origin(&self, grid: &Grid, screen: &Screen) -> (f32, f32) {
        let Some(cursor) = screen.cursor else {
            return (LEFT, TOP);
        };
        let high = grid.cell().1;
        let needed = f32::from(cursor.y + 1) * high;
        let rows = ((needed - self.room().h) / high).max(0.0).ceil();
        (LEFT, TOP - rows * high)
    }

    fn room(&self) -> Rect {
        let (width, height) = (self.width() as f32, self.height() as f32);
        let (width, height) = ((width - LEFT - RIGHT).max(1.0), (height - TOP - BOTTOM).max(1.0));
        Rect::new(LEFT, TOP, width, height)
    }

    fn scale(&self) -> f32 {
        let surface = self.native().and_then(|native| native.surface());
        surface.map_or(1.0, |surface| surface.scale() as f32)
    }

    /// Says how many cells there is room for, after a change of the window or of the font.
    pub fn fit(&self) {
        let (imp, scale) = (self.imp(), self.scale());
        let font = self
            .owner()
            .with(|data| (data.desk.settings.font.clone(), data.desk.settings.font_size));
        let is_same = imp.grid.borrow().as_ref().is_some_and(|grid| grid.scale == scale);
        if !is_same || *imp.font.borrow() != font {
            let grid = Grid::new(self.create_pango_context(), &font.0, font.1, scale);
            imp.grid.replace(Some(grid));
            imp.font.replace(font);
        }
        self.queue_draw();
        if self.width() > 1 && self.height() > 1 {
            let (room, (wide, high)) = (self.room(), self.cell());
            self.app()
                .resize((room.w / wide).floor() as i64, (room.h / high).floor() as i64);
        }
    }

    /// Of a character, in GTK's pixels.
    pub fn cell(&self) -> (f32, f32) {
        self.imp().grid.borrow().as_ref().map_or((8.0, 16.0), Grid::cell)
    }

    /// What is in view.
    #[cfg(test)]
    pub fn text(&self) -> String {
        self.read();
        let screen = self.imp().screen.borrow();
        let Some(screen) = &*screen else {
            return String::new();
        };
        let mut text = String::new();
        for (index, cell) in screen.cells.iter().enumerate() {
            if index > 0 && index % usize::from(screen.cols) == 0 {
                text.truncate(text.trim_end_matches(' ').len());
                text.push('\n');
            }
            let cluster = screen.clusters.iter().find(|(at, _)| *at as usize == index);
            match (cluster, char::from_u32(cell.codepoint)) {
                (Some((_, cluster)), _) => text.push_str(cluster),
                (None, Some('\0') | None) => text.push(' '),
                (None, Some(c)) => text.push(c),
            }
        }
        text
    }

    // The cursor

    /// Something is done here: the cursor is lit, and blinks for a while.
    pub fn touch(&self) {
        let imp = self.imp();
        imp.typed_at.set(Instant::now());
        imp.over.borrow_mut().is_lit = true;
        self.queue_draw();
        let blinks = self.owner().with(|data| data.desk.settings.blinks);
        if !blinks || !self.has_keys() || imp.blink.borrow().is_some() {
            return;
        }
        let terminal = self.downgrade();
        let tick = move || match terminal.upgrade() {
            Some(terminal) => terminal.tick(),
            None => glib::ControlFlow::Break,
        };
        imp.blink
            .replace(Some(glib::timeout_add_local(BLINK_EVERY, tick)));
    }

    fn tick(&self) -> glib::ControlFlow {
        let imp = self.imp();
        let blinks = self.owner().with(|data| data.desk.settings.blinks);
        let is_over = !blinks || !self.has_keys() || imp.typed_at.get().elapsed() > BLINKS_FOR;
        {
            let mut over = imp.over.borrow_mut();
            over.is_lit = is_over || !over.is_lit;
        }
        self.queue_draw();
        if is_over {
            // It is gone once this returns.
            imp.blink.replace(None);
            return glib::ControlFlow::Break;
        }
        glib::ControlFlow::Continue
    }

    fn is_seen(&self) -> bool {
        self.owner()
            .with(|data| data.desk.is_terminal_seen_on(self.side()))
    }

    fn has_keys(&self) -> bool {
        self.imp().over.borrow().has_focus
    }

    /// The window or what in it has the keys is another.
    pub fn focus_changed(&self) {
        let imp = self.imp();
        let has_focus = self.is_focus() && self.owner().is_active();
        if imp.over.borrow().has_focus != has_focus {
            imp.over.borrow_mut().has_focus = has_focus;
            if has_focus {
                imp.input.focus_in();
            } else {
                imp.input.focus_out();
                self.forget_composing();
                self.set_link(None);
            }
        }
        self.touch();
    }

    // The keyboard

    fn listen(&self) {
        let keys = gtk::EventControllerKey::new();
        let terminal = self.clone();
        keys.connect_key_pressed(move |keys, key, code, state| {
            let event = keys.current_event();
            if event.is_some_and(|event| terminal.imp().input.filter_keypress(event)) {
                terminal.touch();
                return glib::Propagation::Stop;
            }
            match terminal.press(key, code, keys::modifiers(state)) {
                true => glib::Propagation::Stop,
                false => glib::Propagation::Proceed,
            }
        });
        let terminal = self.clone();
        keys.connect_key_released(move |keys, _, _, _| {
            if let Some(event) = keys.current_event() {
                terminal.imp().input.filter_keypress(event);
            }
        });
        let terminal = self.clone();
        keys.connect_modifiers(move |_, state| {
            terminal.follow(keys::modifiers(state));
            glib::Propagation::Proceed
        });
        self.add_controller(keys);

        let focus = gtk::EventControllerFocus::new();
        let terminal = self.clone();
        focus.connect_enter(move |_| terminal.focus_changed());
        let terminal = self.clone();
        focus.connect_leave(move |_| terminal.focus_changed());
        self.add_controller(focus);

        let terminal = self.clone();
        self.imp()
            .input
            .connect_commit(move |_, text| terminal.commit(text));
        let terminal = self.clone();
        self.imp().input.connect_preedit_changed(move |input| {
            terminal.compose(&input.preedit_string().0);
        });
        self.listen_to_the_pointer();
    }

    /// What an input method made, as Telex does for Vietnamese.
    pub fn commit(&self, text: &str) {
        self.imp().over.borrow_mut().composing.clear();
        self.touch();
        if self.is_seen() {
            self.app().text(text, Modifiers::default());
        }
    }

    pub fn compose(&self, text: &str) {
        self.imp().over.borrow_mut().composing = text.into();
        self.queue_draw();
    }

    fn forget_composing(&self) {
        let was = std::mem::take(&mut self.imp().over.borrow_mut().composing);
        if !was.is_empty() {
            self.imp().input.reset();
            self.queue_draw();
        }
    }

    /// A key no input method took. False when it is of no use here.
    pub fn press(&self, key: gdk::Key, code: u32, modifiers: Modifiers) -> bool {
        if !self.is_seen() {
            return false;
        }
        let shift = Modifiers {
            shift: true,
            ..Modifiers::default()
        };
        if let Some(special) = keys::special(key) {
            self.touch();
            if modifiers == shift && matches!(special, Key::PageUp | Key::PageDown) {
                let screen = self.imp().screen.borrow();
                let in_view = screen.as_ref().map_or(1, |screen| screen.scroll.in_view);
                let page = (in_view as isize - 1).max(1);
                drop(screen);
                self.app()
                    .scroll(if special == Key::PageUp { -page } else { page });
            } else {
                self.app().key(special, modifiers);
            }
            return true;
        }
        let key = if modifiers.control || modifiers.alt {
            keys::latin(key, code)
        } else {
            key
        };
        let Some(c) = key.to_unicode().filter(|c| !c.is_control()) else {
            return false;
        };
        self.touch();
        self.app().text(c.encode_utf8(&mut [0; 4]), modifiers);
        true
    }

    // The clipboard

    pub fn copy(&self) {
        if let Some(text) = self.app().selected_text().filter(|text| !text.is_empty()) {
            self.clipboard().set_text(&text);
        }
    }

    pub fn paste(&self) {
        self.paste_from(&self.clipboard());
    }

    fn paste_from(&self, board: &gdk::Clipboard) {
        let terminal = self.clone();
        board.read_text_async(gio::Cancellable::NONE, move |text| {
            // Nothing is said of a clipboard without text in it.
            if let Ok(Some(text)) = text {
                terminal.paste_text(&text);
            }
        });
    }

    fn paste_text(&self, text: &str) {
        if self.is_seen() {
            self.touch();
            self.app().paste(text);
        }
    }

    // The mouse

    fn listen_to_the_pointer(&self) {
        let drag = gtk::GestureDrag::builder().button(0).build();
        let terminal = self.clone();
        drag.connect_drag_begin(move |drag, x, y| {
            terminal.grab_focus();
            let button = match drag.current_button() {
                gdk::BUTTON_PRIMARY => Button::Left,
                gdk::BUTTON_SECONDARY => Button::Right,
                gdk::BUTTON_MIDDLE => Button::Middle,
                _ => return,
            };
            let state = drag.current_event_state();
            terminal.press_button(button, (x as f32, y as f32), keys::modifiers(state));
        });
        let terminal = self.clone();
        drag.connect_drag_update(move |drag, x, y| {
            if let Some(start) = drag.start_point() {
                let point = ((start.0 + x) as f32, (start.1 + y) as f32);
                terminal.move_pointer(point, keys::modifiers(drag.current_event_state()));
            }
        });
        let terminal = self.clone();
        drag.connect_end(move |drag, _| {
            terminal.release_button(keys::modifiers(drag.current_event_state()));
        });
        self.add_controller(drag);

        let motion = gtk::EventControllerMotion::new();
        let terminal = self.clone();
        motion.connect_motion(move |motion, x, y| {
            // While something is held the gesture says it, wherever the pointer is.
            if terminal.imp().held.get() == Held::Nothing {
                let state = motion.current_event_state();
                terminal.move_pointer((x as f32, y as f32), keys::modifiers(state));
            }
        });
        let terminal = self.clone();
        motion.connect_leave(move |_| {
            if terminal.imp().held.get() == Held::Nothing {
                terminal.imp().pointer.set(None);
                terminal.set_link(None);
            }
        });
        self.add_controller(motion);

        let scroll = gtk::EventControllerScroll::new(gtk::EventControllerScrollFlags::VERTICAL);
        let terminal = self.clone();
        scroll.connect_scroll(move |scroll, _, by| {
            let lines = match scroll.unit() {
                gdk::ScrollUnit::Wheel => by * LINES_A_NOTCH,
                _ => by / f64::from(terminal.cell().1),
            };
            terminal.turn(lines, keys::modifiers(scroll.current_event_state()));
            glib::Propagation::Stop
        });
        self.add_controller(scroll);

        let types = [gdk::FileList::static_type(), String::static_type()];
        let drop = gtk::DropTarget::new(glib::Type::INVALID, gdk::DragAction::COPY);
        drop.set_types(&types);
        let terminal = self.clone();
        drop.connect_drop(move |_, what, _, _| terminal.take_dropped(what));
        self.add_controller(drop);
    }

    fn take_dropped(&self, what: &glib::Value) -> bool {
        if let Ok(text) = what.get::<String>() {
            self.paste_text(&text);
            return true;
        }
        let Ok(files) = what.get::<gdk::FileList>() else {
            return false;
        };
        let paths: Vec<_> = files.files().iter().filter_map(|file| file.path()).collect();
        // They are of no use on another computer.
        if paths.is_empty() || !self.owner().with(|data| data.desk.is_on_this_computer()) {
            return false;
        }
        match &paths[..] {
            [one] if one.extension().is_some_and(|kind| kind == "wasm") => {
                self.app().look_at_plugin(Some(&one.to_string_lossy()), None);
            }
            _ => {
                let words = paths.iter().map(|path| folders::quoted(&path.to_string_lossy()));
                self.paste_text(&words.collect::<Vec<_>>().join(" "));
            }
        }
        self.grab_focus();
        true
    }

    fn place(&self, point: (f32, f32)) -> Place {
        let (grid, screen) = (self.imp().grid.borrow(), self.imp().screen.borrow());
        let origin = match (&*grid, &*screen) {
            (Some(grid), Some(screen)) => self.origin(grid, screen),
            _ => (LEFT, TOP),
        };
        let cell = grid.as_ref().map_or((8.0, 16.0), Grid::cell);
        Place {
            x: f64::from(point.0 - origin.0),
            y: f64::from(point.1 - origin.1),
            cell_width: f64::from(cell.0),
            cell_height: f64::from(cell.1),
        }
    }

    fn mouse(&self, action: Action, button: Option<Button>, point: (f32, f32), modifiers: Modifiers) {
        let at = self.imp().started_at.elapsed();
        self.app().mouse(action, button, self.place(point), modifiers, at);
    }

    pub fn press_button(&self, button: Button, point: (f32, f32), modifiers: Modifiers) {
        let imp = self.imp();
        imp.pointer.set(Some(point));
        if !self.is_seen() {
            return;
        }
        self.touch();
        if button != Button::Left && (modifiers.shift || !self.app().wants_mouse()) {
            return match button {
                // What is selected is pasted with the middle button, as everywhere on Linux.
                Button::Middle => self.paste_from(&self.primary_clipboard()),
                _ => self.show_menu(point),
            };
        }
        if button == Button::Left {
            self.follow(modifiers);
            if let Some(link) = imp.link.borrow().clone() {
                return self.owner().browse(&link);
            }
            let bar = imp.screen.borrow().as_ref().and_then(|s| self.scroll_bar(s));
            if let Some((_, thumb)) = bar.filter(|(track, _)| point.0 >= track.x) {
                let is_on_thumb = (thumb.y..thumb.bottom()).contains(&point.1);
                let at = if is_on_thumb {
                    point.1 - thumb.y
                } else {
                    thumb.h / 2.0
                };
                imp.held.set(Held::Thumb(at));
                return self.scroll_to(point.1, at);
            }
        }
        imp.held.set(Held::Button(button));
        self.mouse(Action::Press, Some(button), point, modifiers);
        if button == Button::Left {
            // Goes on through the lines while the pointer is held above or below.
            let terminal = self.downgrade();
            let go_on = move || match terminal.upgrade() {
                Some(terminal) => terminal.go_on_selecting(),
                None => glib::ControlFlow::Break,
            };
            let timer = glib::timeout_add_local(SCROLL_EVERY, go_on);
            if let Some(old) = imp.selecting.replace(Some(timer)) {
                old.remove();
            }
        }
    }

    pub fn move_pointer(&self, point: (f32, f32), modifiers: Modifiers) {
        self.imp().pointer.set(Some(point));
        if let Held::Thumb(at) = self.imp().held.get() {
            return self.scroll_to(point.1, at);
        }
        self.follow(modifiers);
        if self.is_seen() {
            self.mouse(Action::Move, None, point, modifiers);
        }
    }

    pub fn release_button(&self, modifiers: Modifiers) {
        let imp = self.imp();
        if let Some(timer) = imp.selecting.replace(None) {
            timer.remove();
        }
        let held = imp.held.replace(Held::Nothing);
        self.queue_draw();
        let (Held::Button(button), Some(point)) = (held, imp.pointer.get()) else {
            return;
        };
        self.mouse(Action::Release, Some(button), point, modifiers);
        if button == Button::Left
            && let Some(text) = self.app().selected_text().filter(|text| !text.is_empty())
        {
            self.primary_clipboard().set_text(&text);
        }
    }

    fn go_on_selecting(&self) -> glib::ControlFlow {
        let (room, app) = (self.room(), self.app());
        if let Some(point) = self.imp().pointer.get()
            && !(room.y..=room.bottom()).contains(&point.1)
            && !app.wants_mouse()
        {
            app.scroll(if point.1 < room.y { -1 } else { 1 });
            self.mouse(Action::Move, None, point, Modifiers::default());
        }
        glib::ControlFlow::Continue
    }

    fn turn(&self, lines: f64, modifiers: Modifiers) {
        let imp = self.imp();
        if !self.is_seen() {
            return;
        }
        let turned = imp.wheel.get() + lines;
        let whole = turned.trunc();
        imp.wheel.set(turned - whole);
        if whole != 0.0 {
            let place = self.place(imp.pointer.get().unwrap_or_default());
            self.app().wheel(whole as isize, place, modifiers);
        }
    }

    /// Finds the link under the pointer, while Control is held.
    fn follow(&self, modifiers: Modifiers) {
        let point = self.imp().pointer.get();
        let is_asked = modifiers.control && self.is_seen();
        let found = point
            .filter(|_| is_asked)
            .and_then(|point| self.app().link_at(self.place(point)));
        self.set_link(found);
    }

    fn set_link(&self, link: Option<String>) {
        if *self.imp().link.borrow() != link {
            self.set_tooltip_text(link.as_deref().map(words::open_link).as_deref());
            self.set_cursor_from_name(Some(if link.is_some() { "pointer" } else { "text" }));
            self.imp().link.replace(link);
        }
    }

    fn show_menu(&self, point: (f32, f32)) {
        let has_selection = self.app().selected_text().is_some_and(|text| !text.is_empty());
        let mut items = Vec::new();
        if has_selection {
            let terminal = self.clone();
            items.push(Item::new(words::COPY, move || terminal.copy()));
        }
        let terminal = self.clone();
        items.push(Item::new(words::PASTE, move || terminal.paste()));
        let terminal = self.clone();
        items.push(Item::new(words::SELECT_ALL, move || terminal.app().select_all()));
        self.owner().show_menu(self, Some(point), items);
    }

    /// The whole of it and the thumb, when there is something to scroll to.
    fn scroll_bar(&self, screen: &Screen) -> Option<(Rect, Rect)> {
        let scroll = screen.scroll;
        if scroll.in_view == 0 || scroll.total <= scroll.in_view {
            return None;
        }
        let (width, height) = (self.width() as f32, self.height() as f32);
        let track = Rect::new(width - RIGHT, 0.0, RIGHT, height);
        let thumb = (height * scroll.in_view as f32 / scroll.total as f32)
            .max(LEAST_THUMB)
            .min(height);
        let most = (scroll.total - scroll.in_view) as f32;
        let y = (height - thumb) * scroll.above as f32 / most;
        Some((track, Rect::new(track.x, y, RIGHT, thumb)))
    }

    /// Puts the thumb under the pointer, which holds it `at` that far from its top.
    fn scroll_to(&self, y: f32, at: f32) {
        let lines = {
            let screen = self.imp().screen.borrow();
            let Some(screen) = &*screen else { return };
            let Some((track, thumb)) = self.scroll_bar(screen) else {
                return;
            };
            let part = ((y - at) / (track.h - thumb.h).max(1.0)).clamp(0.0, 1.0);
            let most = (screen.scroll.total - screen.scroll.in_view) as f32;
            (part * most).round() as isize - screen.scroll.above as isize
        };
        if lines != 0 {
            self.app().scroll(lines);
        }
        self.queue_draw();
    }
}
