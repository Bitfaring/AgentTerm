//! The window of a computer, but for its looks: what it remembers, what it decides, what it says and
//! what is drawn the same by hand. The Windows, the Linux and the Mac app are this, drawn and given
//! the user's input each in the way of its system.

mod acts;
mod desk;

pub mod boxes;
pub mod folders;
mod halves;
pub mod rect;
pub mod settings;
pub mod theme;
pub mod words;

pub use acts::{Outcome, Shown};
pub use desk::{Beginning, Desk, News, Next, Program};
pub use halves::{Axis, Half, Split};
