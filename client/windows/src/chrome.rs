//! Everything around the terminal: the tool bar with what can be started, the bar of places and its
//! list, the tabs, the status bar, menus and dialogs. It is drawn anew each time from the [`Desk`],
//! and says where what can be clicked is.
//!
//! [`Desk`]: agentterm_desktop::Desk

mod action;
mod dialogs;
pub mod icons;
mod layout;
mod menu;
mod painter;
mod pairing;
mod places;
mod status_bar;
mod tabs;
mod terminal;
mod title_bar;

pub use action::{Action, Item, Popup};
pub use dialogs::{ask, dialog, heading};
pub use layout::{Areas, HalfPlace, Layout};
pub use menu::{computer_items, menu, start_items};
pub use painter::{Hit, Painter, Pointer, panel, shortened, tip};
pub use pairing::{LINK, add_computer, pair};
pub use places::{list, places};
pub use status_bar::status_bar;
pub use tabs::tabs;
pub use terminal::{message, start_page, used_by};
pub use title_bar::title_bar;

const ROW: f32 = 32.0;
const TEXT: f32 = 13.0;
const SMALL: f32 = 12.0;
