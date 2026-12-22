//! macOS and Linux: not written yet. Everything above this crate builds there already.

use std::{
    io::{self, ErrorKind, Read, Write},
    thread::{self, JoinHandle},
};

use crate::{Launch, Started};

// Never made, as `start` always fails.
#[derive(Clone)]
pub struct Process(());
pub struct Input(());
pub struct Output(());

fn unsupported<T>() -> io::Result<T> {
    Err(io::Error::new(
        ErrorKind::Unsupported,
        "sessions cannot be started on this system yet",
    ))
}

impl Process {
    pub fn resize(&self, _cols: u16, _rows: u16) -> io::Result<()> {
        unsupported()
    }
    pub fn wait(&self) -> io::Result<i32> {
        unsupported()
    }
    pub fn hang_up(&self) -> JoinHandle<()> {
        thread::spawn(|| {})
    }
}

impl Read for Output {
    fn read(&mut self, _: &mut [u8]) -> io::Result<usize> {
        unsupported()
    }
}

impl Write for Input {
    fn write(&mut self, _: &[u8]) -> io::Result<usize> {
        unsupported()
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

pub fn start(_: &Launch) -> io::Result<Started> {
    unsupported()
}
