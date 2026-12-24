//! Menus, and what is in those of the tool bar.

use agentterm_desktop::{Desk, Program, rect::Rect};
use agentterm_model::Computer;

use super::{Action, Item, Painter, ROW, TEXT, icons, panel};
use crate::{draw::Align, theme, views, words};

/// Returns how much taller it is than the window.
pub fn menu(p: &mut Painter, at: (f32, f32), items: &[Item], window: Rect, scrolled: f32) -> f32 {
    p.hit(window, Action::ClosePopup);
    let style = p.style(TEXT);
    let widest = items
        .iter()
        .map(|item| p.to.measure(&item.label, style, f32::MAX).0 + p.to.measure(item.keys, style, f32::MAX).0)
        .fold(0.0, f32::max);
    let width = (widest + p.px(92.0)).max(p.px(200.0));
    let row = p.px(ROW);
    let apart = p.px(9.0);
    let lines = items.iter().filter(|item| item.is_apart).count() as f32;
    let whole = items.len() as f32 * row + lines * apart + p.px(8.0);
    let height = whole.min(window.h - p.px(16.0));
    let x = at.0.min(window.right() - width - p.px(6.0)).max(0.0);
    let y = at.1.min(window.bottom() - height - p.px(6.0)).max(0.0);
    let rect = Rect::new(x.round(), y.round(), width, height);
    panel(p, rect);
    let first_hit = p.hits.len();
    p.to.clip(rect);
    let mut y = rect.y + p.px(4.0) - scrolled;
    for item in items {
        if item.is_apart {
            let line = Rect::new(rect.x, y + p.px(4.0), rect.w, p.px(1.0));
            p.to.fill(line, theme::EDGE);
            y += apart;
        }
        let line = Rect::new(rect.x + p.px(4.0), y, rect.w - p.px(8.0), row);
        y += row;
        p.light(line, 5.0);
        item_line(p, item, line);
        p.hit(line, item.action.clone());
    }
    p.to.unclip();
    p.keep_hits_within(first_hit, rect);
    whole - height
}

pub fn item_line(p: &mut Painter, item: &Item, rect: Rect) {
    let icon = Rect::new(rect.x + p.px(6.0), rect.y, p.px(30.0), rect.h);
    p.icon(item.icon, icon, 14.0, item.color);
    let label = Rect::new(
        icon.right() + p.px(4.0),
        rect.y,
        rect.right() - icon.right() - p.px(16.0),
        rect.h,
    );
    let style = p.style(TEXT);
    p.to.text(&item.label, label, style, theme::TEXT);
    p.to.text(item.keys, label, style.aligned(Align::End), theme::FAINT);
}

/// All that plugins start, and the shells.
pub fn start_items(desk: &Desk) -> Vec<Item> {
    let item = |program: Program| {
        let start = Action::Start(program.clone());
        let shell = |name: &str| Item::new(icons::TERMINAL, name, start.clone()).colored(theme::TEXT);
        match &program {
            Program::Terminal => {
                let usual = shell(desk.terminal_name()).with_keys(words::NEW_TERMINAL_KEYS);
                if desk.state.launchers.is_empty() {
                    usual
                } else {
                    usual.apart()
                }
            }
            Program::Shell(name) => shell(name),
            Program::Launcher(one) => {
                Item::new(icons::named(&one.icon), &one.title, start).colored(views::color(one.color))
            }
        }
    };
    desk.programs().into_iter().map(item).collect()
}

/// The computers there are, pairing with another, and forgetting one.
pub fn computer_items(desk: &Desk) -> Vec<Item> {
    let current = desk.computer();
    let known = desk.state.computers.iter().map(|computer| {
        let (icon, color) = match desk.is_connected() {
            _ if current != Some(computer) => (icons::COMPUTER, theme::DIM),
            true => (icons::DONE, theme::GREEN),
            false => (icons::DONE, theme::ORANGE),
        };
        Item::new(icon, name_of(computer), Action::Connect(computer.id.clone())).colored(color)
    });
    let add = Item::new(icons::ADD, words::ADD_COMPUTER, Action::AddComputer).apart();
    let others = desk.state.computers.iter().filter(|computer| !computer.is_here);
    let forget = others.map(|computer| {
        let label = words::forget(&computer.name);
        Item::new(icons::REMOVE, &label, Action::AskForget(computer.id.clone()))
    });
    known.chain([add]).chain(forget).collect()
}

pub fn name_of(computer: &Computer) -> &str {
    if computer.is_here {
        words::THIS_COMPUTER
    } else {
        &computer.name
    }
}
