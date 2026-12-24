//! Where everything is, and the picture of it.

use std::{
    sync::mpsc::{self, Receiver},
    thread,
    time::Instant,
};

use agentterm_desktop::{Axis, rect::Rect};
use agentterm_model::{Change, Side};
use agentterm_protocol::ui::Area;
use windows::{
    Win32::{Graphics::Gdi::InvalidateRect, UI::WindowsAndMessaging::IsZoomed},
    core::Result,
};

use super::{After, Window, mouse::Drag};
use crate::{
    chrome::{self, Action, Areas, HalfPlace, Layout, Painter, Popup},
    draw::{Card, Pace},
    folders,
    grid::{Grid, Over},
    manager, options, theme, views, words,
};

/// Between the terminal's cells and its place's left edge.
const PADDING: f32 = 10.0;
/// Between them and the right edge, where the scroll bar is.
const GUTTER: f32 = 14.0;

impl Window {
    pub(super) fn redraw(&self) {
        // SAFETY: a plain call.
        unsafe { _ = InvalidateRect(Some(self.handle), None, false) };
    }

    pub(super) fn arrange(&mut self) {
        let (width, height) = self.size;
        let settings = &self.desk.settings;
        let of = |area, size: f32| {
            if self.desk.shown_in(area).is_some() {
                size
            } else {
                0.0
            }
        };
        let areas = Areas {
            // Until it was drawn once nobody knows how high it is.
            top: of(Area::Top, self.top_height.max(1.0)),
            left: if settings.is_list_open {
                settings.list_width
            } else {
                0.0
            },
            right: if settings.is_panel_open {
                settings.right_width
            } else {
                0.0
            },
            bottom: of(Area::Bottom, settings.bottom_height),
        };
        self.layout = Layout::new(width, height, self.scale, areas, self.desk.is_bare);
        self.halves = self.layout.halves(&self.desk, self.px(1.0));
        let listed = settings.shown.get(&Area::Left);
        if listed != self.listed.as_ref() {
            self.listed = listed.cloned();
            self.scrolled.0 = 0.0;
        }
        self.desk.tell(&self.app);
        let Some(grid) = &self.grid else { return };
        let count = |room: f32, size: f32| (room / size).floor().max(1.0) as i64;
        for half in &self.halves {
            let area = self.text_area(half.side);
            self.app
                .on(half.side)
                .resize(count(area.w, grid.cell_width), count(area.h, grid.cell_height));
        }
    }

    pub(super) fn px(&self, size: f32) -> f32 {
        (size * self.scale).round()
    }

    /// Of a half that is not there it is empty.
    fn terminal_on(&self, side: Side) -> Rect {
        let half = self.halves.iter().find(|half| half.side == side);
        half.map_or(Rect::default(), |half| half.terminal)
    }

    /// The half that is there, with its tabs.
    pub(super) fn half_at(&self, at: (f32, f32)) -> Option<Side> {
        let is_there = |half: &&HalfPlace| half.tabs.contains(at) || half.terminal.contains(at);
        self.halves.iter().find(is_there).map(|half| half.side)
    }

    /// Where the terminal's cells are.
    pub(super) fn text_area(&self, side: Side) -> Rect {
        let area = self.terminal_on(side);
        let (left, top) = (self.px(PADDING), self.px(PADDING * 0.8));
        Rect::new(
            area.x + left,
            area.y + top,
            (area.w - left - self.px(GUTTER)).max(1.0),
            (area.h - top - self.px(4.0)).max(1.0),
        )
    }

    /// Where the first cell is. A session that has another window's size may not fit in this one:
    /// then it is moved up as far as the cursor needs.
    pub(super) fn origin(&self, side: Side) -> (f32, f32) {
        let (area, screen) = (self.text_area(side), &self.screens[side as usize].screen);
        let (Some(grid), Some(cursor)) = (&self.grid, screen.cursor) else {
            return (area.x, area.y);
        };
        let needed = f32::from(cursor.y + 1) * grid.cell_height;
        let rows = ((needed - area.h) / grid.cell_height).max(0.0).ceil();
        (area.x, area.y - rows * grid.cell_height)
    }

    pub(super) fn paint(&mut self) {
        self.take_card();
        if self.renderer.is_none()
            && let Err(error) = self.set_up()
        {
            eprintln!("AgentTerm: the window cannot be drawn: {error}");
            // Without the card it still can.
            if self.card.take().is_some() {
                self.redraw();
            }
            return;
        }
        self.read_screens();
        match self.draw() {
            Ok(true) => {
                if self.loading.is_none() && self.pace.is_much(Instant::now()) {
                    self.load_card();
                }
            }
            // Anew with the next picture, and with the card once there is much to draw again.
            Ok(false) => {
                (self.renderer, self.card, self.loading) = (None, None, None);
                self.pace = Pace::default();
                self.redraw();
            }
            Err(error) => {
                eprintln!("AgentTerm: a picture could not be drawn: {error}");
                self.renderer = None;
            }
        }
    }

    fn load_card(&mut self) {
        let (sender, receiver) = mpsc::channel();
        let signal = self.signal.clone();
        self.loading = Some(receiver);
        thread::spawn(move || {
            _ = sender.send(Card::load());
            signal.say(Change::Screen);
        });
    }

    /// Goes over to the card as soon as it is ready.
    fn take_card(&mut self) {
        // It stays when there is no card, so that none is looked for again.
        let Some(Ok(loaded)) = self.loading.as_ref().map(Receiver::try_recv) else {
            return;
        };
        match loaded {
            Ok(card) => (self.card, self.renderer) = (Some(card), None),
            Err(error) => eprintln!("AgentTerm: there is no graphics card to draw with: {error}"),
        }
    }

    fn draw(&mut self) -> Result<bool> {
        let (Some(renderer), Some(grid)) = (&self.renderer, &self.grid) else {
            return Ok(true);
        };
        let window = Rect::new(0.0, 0.0, self.size.0, self.size.1);
        let mut turned = Vec::new();
        let mut hits = Vec::with_capacity(self.hits.len());
        renderer.begin(theme::TERMINAL);
        let mut painter = Painter {
            to: renderer,
            hits: &mut hits,
            pointer: self.pointer,
            scale: self.scale,
            is_live: self.popup.is_none(),
            fields: Vec::new(),
            tip: None,
        };
        for half in &self.halves {
            self.draw_middle(half, &mut painter, grid, &mut turned)?;
        }
        if !self.desk.is_bare {
            self.draw_bars(&mut painter);
            self.draw_areas(&mut painter, &mut turned);
            if self.desk.settings.is_list_open {
                let (area, scrolled) = (self.layout.list, self.scrolled.0);
                self.can_scroll.0 = chrome::list(&mut painter, &self.desk, area, scrolled);
            }
        }
        self.draw_split(&mut painter);
        // The part of the terminal's place that no card is over.
        let mut free = self.layout.terminal;
        free.h = manager::notices(&mut painter, self.desk.cards(), free) + painter.px(12.0) - free.y;
        painter.is_live = self.choices.is_none();
        self.can_scroll.1 = self.draw_popup(&mut painter, window);
        painter.is_live = true;
        if let Some((at, items)) = &self.choices {
            self.chosen_from.1 = chrome::menu(&mut painter, *at, items, window, self.chosen_from.0);
        }
        // Over a dialog too: it may say why what was asked for there cannot be.
        if let Some(text) = &self.desk.state.message {
            chrome::message(&mut painter, text, free, window);
        }
        if let (Some(link), Some(at)) = (&self.link, self.pointer) {
            let side = painter.px(12.0);
            let around = Rect::new(at.0, at.1, 0.0, 0.0).inset(-side, -side);
            painter.explain(around, &words::open_link(link));
        }
        chrome::tip(&mut painter, window);
        let fields = std::mem::take(&mut painter.fields);
        let is_drawn = renderer.end();
        self.hits = hits;
        self.scrolled.0 = self.scrolled.0.min(self.can_scroll.0);
        self.scrolled.1 = self.scrolled.1.min(self.can_scroll.1);
        self.fit_top(&turned);
        for (view, over) in turned {
            let place = self.turned.entry(view).or_default();
            let most = over.max(0.0);
            *place = (place.0.min(most), most);
        }
        if fields != self.fields {
            self.fields.clone_from(&fields);
            self.after.push(After::Fields(fields, 13.0 * self.scale));
        }
        is_drawn
    }

    /// Whether the terminal is there to be drawn.
    fn is_terminal_drawn(&self, side: Side) -> bool {
        let on_screen = self.desk.state.on(side);
        let is_read = on_screen.open.is_some() && self.screens[side as usize].of.is_some();
        self.desk.half_on(side).center.is_none() && (is_read || on_screen.opening.is_some())
    }

    /// The terminal, or what is in its place. `turned` is given how much taller each view is than
    /// the room for it.
    fn draw_middle(
        &self,
        half: &HalfPlace,
        painter: &mut Painter,
        grid: &Grid,
        turned: &mut Vec<(String, f32)>,
    ) -> Result<()> {
        let (state, area) = (&self.desk.state, half.terminal);
        if self.is_terminal_drawn(half.side) {
            return self.draw_terminal(half, painter, grid);
        }
        if let Some(view) = &self.desk.half_on(half.side).center {
            painter.hit(area, Action::Nothing);
            let over = views::page(painter, state, view, area, self.scrolled_to(view));
            turned.push((view.clone(), over));
        } else if self.desk.folder.is_none() {
            folders::page(painter, &self.desk, area);
        } else {
            chrome::start_page(painter, &self.desk, area);
        }
        Ok(())
    }

    fn draw_terminal(&self, half: &HalfPlace, painter: &mut Painter, grid: &Grid) -> Result<()> {
        let (renderer, side, area) = (painter.to, half.side, half.terminal);
        let is_in_use = side == self.desk.side();
        painter.hit(area, Action::Terminal(side));
        renderer.clip(area);
        let over = Over {
            has_focus: self.has_focus && is_in_use && self.popup.is_none(),
            is_lit: self.is_lit,
            composing: if is_in_use { &self.composing } else { "" },
        };
        grid.draw(
            renderer,
            &self.screens[side as usize].screen,
            self.origin(side),
            &over,
        )?;
        renderer.unclip();
        if let Some((track, thumb)) = self.scrollbar(side) {
            let is_wide = matches!(self.drag, Some(Drag::Scrollbar(held, _)) if held == side)
                || self.pointer.is_some_and(|pointer| track.contains(pointer));
            let width = painter.px(if is_wide { 8.0 } else { 4.0 });
            let bar = Rect::new(track.right() - width - painter.px(3.0), thumb.y, width, thumb.h);
            let color = theme::DIM.faded(if is_wide { 0.7 } else { 0.35 });
            renderer.round(bar, width / 2.0, color);
            painter.hit(track, Action::Scrollbar(side));
        }
        if let Some(name) = &self.desk.state.on(side).used_by {
            chrome::used_by(painter, name, area);
        }
        Ok(())
    }

    /// The line between the halves, which is dragged.
    fn draw_split(&self, painter: &mut Painter) {
        let (Some(split), [first, second]) = (self.desk.split(), &self.halves[..]) else {
            return;
        };
        let (line, grip) = (painter.px(1.0), painter.px(3.0));
        let (edge, grip) = if split.axis == Axis::SideBySide {
            let edge = Rect::new(
                first.tabs.right(),
                first.tabs.y,
                line,
                first.tabs.h + first.terminal.h,
            );
            (edge, edge.inset(-grip, 0.0))
        } else {
            let edge = Rect::new(second.tabs.x, second.tabs.y - line, second.tabs.w, line);
            (edge, edge.inset(0.0, -grip))
        };
        painter.to.fill(edge, theme::EDGE);
        painter.hit(grip, Action::SplitEdge);
    }

    fn draw_bars(&self, painter: &mut Painter) {
        let (desk, layout) = (&self.desk, &self.layout);
        // SAFETY: a plain call.
        let is_maximized = unsafe { IsZoomed(self.handle).as_bool() };
        chrome::title_bar(painter, desk, layout.title, is_maximized);
        chrome::places(painter, desk, layout.places);
        for half in &self.halves {
            chrome::tabs(painter, desk, half.side, half.tabs);
        }
        let screen = self.screen();
        let rows = screen.cells.len() / usize::from(screen.cols.max(1));
        let size = self.is_terminal_drawn(desk.side()).then_some((screen.cols, rows));
        chrome::status_bar(painter, desk, layout.status, size);
    }

    /// Returns how much taller what is in the dialog is than the room for it.
    fn draw_popup(&self, painter: &mut Painter, window: Rect) -> f32 {
        let (desk, state, scrolled) = (&self.desk, &self.desk.state, self.scrolled.1);
        match &self.popup {
            None => {}
            Some(Popup::Menu { at, items }) => {
                chrome::menu(painter, *at, items, window, 0.0);
            }
            Some(Popup::Pair) => chrome::pair(painter, window, state, self.is_copied),
            Some(Popup::AddComputer { link, time }) => {
                chrome::add_computer(painter, window, state, link, *time);
            }
            Some(Popup::Ask {
                title,
                text,
                yes,
                action,
            }) => chrome::ask(painter, window, title, text, yes, action),
            Some(Popup::Folders) => {
                let name = desk.computer().map_or("", |computer| &computer.name);
                return folders::browse(painter, window, state.listing.as_ref(), name, scrolled);
            }
            Some(Popup::Options) => return options::options(painter, window, desk, scrolled),
            Some(Popup::Plugins) => return manager::plugins(painter, window, state, scrolled),
            Some(Popup::Offer) => {
                if let Some(plugin) = &state.offered {
                    manager::offer(painter, window, plugin);
                }
            }
        }
        0.0
    }

    /// The area at the top is as high as what is in it, which is known once that is drawn.
    fn fit_top(&mut self, turned: &[(String, f32)]) {
        let Some(shown) = self.desk.shown_in(Area::Top) else {
            return;
        };
        let over = turned.iter().find(|(view, _)| *view == shown.id);
        let is_known = self.desk.state.contents.contains_key(&shown.id);
        if let Some((_, over)) = over.filter(|_| is_known) {
            let wanted = self.layout.top.h + over;
            if (wanted - self.top_height).abs() >= 1.0 {
                self.top_height = wanted;
                self.arrange();
                self.redraw();
            }
        }
    }

    fn scrolled_to(&self, view: &str) -> f32 {
        self.turned.get(view).map_or(0.0, |(scrolled, _)| *scrolled)
    }

    /// The areas around the terminal that a view was put in.
    fn draw_areas(&self, painter: &mut Painter, turned: &mut Vec<(String, f32)>) {
        let line = painter.px(1.0);
        let grip = painter.px(3.0);
        for (area, rect) in [
            (Area::Top, self.layout.top),
            (Area::Bottom, self.layout.bottom),
            (Area::Right, self.layout.right),
        ] {
            if rect.w <= 0.0 || rect.h <= 0.0 {
                continue;
            }
            if let Some(shown) = self.desk.shown_in(area) {
                let scrolled = self.scrolled_to(&shown.id);
                let all = self.desk.views_in(area);
                let over = views::panel(painter, &self.desk.state, &all, shown, rect, scrolled);
                turned.push((shown.id.clone(), over));
            } else if area == Area::Right {
                views::empty_panel(painter, &self.desk, rect);
            } else {
                continue;
            }
            let edge = match area {
                Area::Top => Rect::new(rect.x, rect.bottom() - line, rect.w, line),
                Area::Right => Rect::new(rect.x, rect.y, line, rect.h),
                _ => Rect::new(rect.x, rect.y, rect.w, line),
            };
            painter.to.fill(edge, theme::EDGE);
            match area {
                Area::Right => painter.hit(edge.inset(-grip, 0.0), Action::RightEdge),
                Area::Bottom => painter.hit(edge.inset(0.0, -grip), Action::BottomEdge),
                _ => {}
            }
        }
    }

    /// The whole of it and the thumb, when there is something to scroll to.
    pub(super) fn scrollbar(&self, side: Side) -> Option<(Rect, Rect)> {
        let scroll = self.screens[side as usize].screen.scroll;
        if scroll.total <= scroll.in_view || scroll.in_view == 0 {
            return None;
        }
        let area = self.terminal_on(side);
        let width = self.px(GUTTER);
        let track = Rect::new(area.right() - width, area.y, width, area.h);
        let part = |rows: u64| rows as f32 / scroll.total as f32;
        let height = (track.h * part(scroll.in_view)).max(self.px(28.0));
        let most = scroll.total - scroll.in_view;
        let y = track.y + (track.h - height) * (scroll.above as f32 / most as f32);
        Some((track, Rect::new(track.x, y, width, height)))
    }

    pub(super) fn scroll_to(&self, side: Side, y: f32, held: f32) {
        let Some((track, thumb)) = self.scrollbar(side) else {
            return;
        };
        let scroll = self.screens[side as usize].screen.scroll;
        let part = ((y - held - track.y) / (track.h - thumb.h).max(1.0)).clamp(0.0, 1.0);
        let wanted = part * (scroll.total - scroll.in_view) as f32;
        let lines = wanted.round() as isize - scroll.above as isize;
        if lines != 0 {
            self.app.on(side).scroll(lines);
        }
    }
}
