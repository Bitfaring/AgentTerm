//! Starts a program on a pseudo terminal, the same way on every system.

use std::{ffi::OsString, io, path::PathBuf};

#[cfg(unix)]
mod unix;
#[cfg(windows)]
mod windows;

#[cfg(unix)]
use unix as system;
#[cfg(windows)]
use windows as system;

pub use system::{Input, Output, Process};

/// What to start.
#[derive(Clone, Debug)]
pub struct Launch {
    pub program: PathBuf,
    pub args: Vec<OsString>,
    /// Added to this process's own environment; `None` takes a variable away.
    pub env: Vec<(OsString, Option<OsString>)>,
    pub cwd: PathBuf,
    pub cols: u16,
    pub rows: u16,
}

/// A program that was started. The three parts are for three threads: `output` blocks until the
/// program writes, `input` until it reads, and `process` never blocks but in `wait`.
pub struct Started {
    pub process: Process,
    pub input: Input,
    pub output: Output,
}

pub fn start(launch: &Launch) -> io::Result<Started> {
    system::start(launch)
}
