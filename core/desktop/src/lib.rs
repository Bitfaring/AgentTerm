//! The window of a computer, but for its looks: what it remembers, what it decides, what it says and
//! what is drawn the same by hand. The Windows and the Linux app are this, drawn and given the user's
//! input each in the way of its system.

mod desk;

pub mod boxes;
pub mod folders;
pub mod rect;
pub mod settings;
pub mod theme;
pub mod words;

pub use desk::{Desk, News, Next};
