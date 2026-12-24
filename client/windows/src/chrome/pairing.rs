//! The dialogs that pair: this computer with a device, and this window with a computer.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use agentterm_desktop::rect::Rect;
use agentterm_model::State;
use agentterm_protocol::DeviceInfo;
use qrcodegen::{QrCode, QrCodeEcc};

use super::{Action, Painter, SMALL, TEXT, dialog, heading, icons};
use crate::{
    draw::Align,
    fields,
    host::CHANNEL,
    theme::{self, Color},
    views::Field,
    words,
};

/// The field of the dialog, by its view and id.
pub const LINK: (&str, &str) = ("window/add", "link");

/// Pairs with another computer, by the link that shows.
pub fn add_computer(p: &mut Painter, window: Rect, state: &State, link: &str, time: u32) {
    let width = p.px(480.0).min(window.w - p.px(16.0));
    let room = width - p.px(48.0);
    let (text, small) = (p.style(TEXT).wrapped(), p.style(SMALL).wrapped());
    let steps = p.to.measure(words::ADD_STEPS, text, room).1;
    let network = p.to.measure(words::ADD_NETWORK, small, room).1;
    let problem = state.adding.as_ref().and_then(|adding| adding.problem.as_deref());
    let is_adding = state.adding.is_some() && problem.is_none();
    let mark = p.px(24.0);
    let said = problem.map_or(0.0, |problem| {
        p.to.measure(problem, text, room - mark).1 + p.px(12.0)
    });
    let height = p.px(40.0 + 26.0 + 8.0 + 14.0 + 34.0 + 12.0 + 20.0 + 32.0) + steps + said + network;
    let area = dialog(p, window, width, height);
    let line = heading(p, area, words::ADD_TITLE);
    let mut y = line.bottom() + p.px(8.0);
    p.to.text(
        words::ADD_STEPS,
        Rect::new(area.x, y, area.w, steps),
        text,
        theme::DIM,
    );
    y += steps + p.px(14.0);
    let field = Rect::new(area.x, y, area.w, p.px(34.0));
    p.to.round(field, p.px(5.0), theme::TERMINAL);
    p.to.outline(field, p.px(5.0), p.px(1.0), theme::EDGE);
    let is_written = fields::written(LINK.0, LINK.1).is_some_and(|link| !link.trim().is_empty());
    let can_pair = is_written && !is_adding;
    p.fields.push(Field {
        view: LINK.0.into(),
        id: LINK.1.into(),
        rect: field.inset(p.px(10.0), p.px(7.0)),
        value: link.into(),
        revision: time,
        hint: format!("{}://pair?…", CHANNEL.link_scheme()),
        is_long: false,
        is_shown: true,
        main: Some(if can_pair {
            Action::PairWithIt
        } else {
            Action::Nothing
        }),
        is_in_dialog: true,
    });
    y = field.bottom() + p.px(12.0);
    if let Some(problem) = problem {
        let sign = Rect::new(area.x, y, p.px(16.0), p.px(18.0));
        p.icon(icons::named("warning"), sign, 14.0, theme::ORANGE);
        let place = Rect::new(area.x + mark, y, area.w - mark, said);
        p.to.text(problem, place, text, theme::ORANGE);
        y += said;
    }
    let place = Rect::new(area.x, y, area.w, network);
    p.to.text(words::ADD_NETWORK, place, small, theme::FAINT);
    let foot = area.bottom() - p.px(32.0);
    let next = if can_pair {
        p.button(words::ADD, area.right(), foot, true, Action::PairWithIt)
    } else {
        p.idle_button(words::ADD, area.right(), foot)
    };
    p.button(words::CANCEL, next, foot, false, Action::ClosePopup);
    if is_adding {
        let place = Rect::new(area.x, foot, p.px(200.0), p.px(32.0));
        p.to.text(words::ADDING, place, p.style(TEXT), theme::DIM);
    }
}

fn now() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or(Duration::ZERO)
        .as_secs_f64()
}

pub fn pair(p: &mut Painter, window: Rect, state: &State, is_copied: bool) {
    let device_row = p.px(36.0);
    let shown = state.devices.len().min(5);
    let devices = if shown == 0 {
        0.0
    } else {
        p.px(40.0) + shown as f32 * device_row
    };
    let code_side = p.px(220.0);
    let (width, height) = (p.px(440.0), p.px(208.0) + code_side + devices);
    let area = dialog(p, window, width, height);
    let line = heading(p, area, words::PAIR);
    let steps = Rect::new(area.x, line.bottom() + p.px(6.0), area.w, p.px(40.0));
    let small = p.style(TEXT).wrapped();
    p.to.text(words::PAIR_STEPS, steps, small, theme::DIM);

    let left = (area.x + (area.w - code_side) / 2.0).round();
    let code = Rect::new(left, steps.bottom() + p.px(10.0), code_side, code_side);
    let under = Rect::new(area.x, code.bottom() + p.px(6.0), area.w, p.px(24.0));
    let middle = p.style(SMALL).aligned(Align::Middle);
    let left_for = state
        .pairing
        .as_ref()
        .map_or(0.0, |pairing| pairing.expires_at - now());
    let mut link = None;
    if let Some(name) = &state.paired {
        p.icon(icons::DONE, code, 56.0, theme::GREEN);
        p.to.text(&words::paired(name), under, middle, theme::TEXT);
    } else if let Some(pairing) = state.pairing.as_ref().filter(|_| left_for > 0.0) {
        link = Some(());
        qr(p, &pairing.link.to_url(CHANNEL), code);
        p.to.text(&words::good_for(left_for as u64), under, middle, theme::DIM);
    } else if let Some(reason) = &state.unreachable {
        let style = small.aligned(Align::Middle);
        let (_, height) = p.to.measure(reason, style, area.w);
        let y = code.y + (code.h - height) / 2.0;
        p.to.text(reason, Rect::new(area.x, y, area.w, height), style, theme::ORANGE);
    } else if state.pairing.is_none() {
        p.to.text(words::PAIR_WAIT, code, middle, theme::DIM);
    }

    if shown > 0 {
        let top = under.bottom() + p.px(10.0);
        devices_from(p, &state.devices[..shown], area, top, device_row);
    }

    let y = area.bottom() - p.px(32.0);
    if link.is_some() {
        let next = p.button(words::OK, area.right(), y, true, Action::ClosePopup);
        let copy = if is_copied {
            words::COPIED
        } else {
            words::COPY_LINK
        };
        p.button(copy, next, y, false, Action::CopyLink);
    } else {
        let next = p.button(words::OK, area.right(), y, true, Action::ClosePopup);
        if state.paired.is_some() || state.pairing.is_some() || state.unreachable.is_some() {
            p.button(words::PAIR_AGAIN, next, y, false, Action::PairDevice);
        }
    }
}

/// Those this computer is paired with, from `top` down, each as high as `row`.
fn devices_from(p: &mut Painter, devices: &[DeviceInfo], area: Rect, top: f32, row: f32) {
    let heading = Rect::new(area.x, top, area.w, p.px(30.0));
    p.to.text(words::DEVICES, heading, p.style(TEXT).strong(), theme::TEXT);
    for (index, device) in devices.iter().enumerate() {
        let y = heading.bottom() + index as f32 * row;
        let color = if device.is_connected {
            theme::GREEN
        } else {
            theme::FAINT
        };
        p.icon(icons::PHONE, Rect::new(area.x, y, p.px(24.0), row), 14.0, color);
        let label = Rect::new(area.x + p.px(32.0), y, area.w - p.px(130.0), row);
        p.to.text(&device.name, label, p.style(TEXT), theme::TEXT);
        let size = p.px(28.0);
        let button = Rect::new(area.right() - size, y + p.px(4.0), size, size);
        p.icon_button(
            icons::REMOVE,
            button,
            13.0,
            Action::RemoveDevice(device.id.clone()),
        );
    }
}

fn qr(p: &mut Painter, link: &str, area: Rect) {
    const QUIET: i32 = 3;
    // A name too long for a code would be a wonder; the link can still be copied.
    let Ok(code) = QrCode::encode_text(link, QrCodeEcc::Low) else {
        return;
    };
    let count = code.size() + 2 * QUIET;
    // Whole pixels, or cameras see lines between the parts.
    let side = (area.w / count as f32).floor().max(1.0);
    let whole = side * count as f32;
    let (x, y) = (
        (area.x + (area.w - whole) / 2.0).round(),
        (area.y + (area.h - whole) / 2.0).round(),
    );
    p.to.round(Rect::new(x, y, whole, whole), p.px(6.0), theme::WHITE);
    for row in 0..code.size() {
        for col in (0..code.size()).filter(|col| code.get_module(*col, row)) {
            let place = |at: i32| (at + QUIET) as f32 * side;
            p.to.fill(
                Rect::new(x + place(col), y + place(row), side, side),
                Color::rgb(0x101218),
            );
        }
    }
}
