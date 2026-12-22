use std::{
    io::{self, Read, Write},
    net::{Shutdown, TcpStream},
    time::Duration,
};

/// A connection of any sort: a socket, a tunnel, a relay, or one of these with encryption around
/// it. Hosts and clients are written to this, so none of them knows how the two sides are joined.
pub trait Stream: Read + Write + Send {
    /// The same connection for another thread: one side reads while the other writes.
    fn try_clone(&self) -> io::Result<Box<dyn Stream>>;
    fn set_read_timeout(&self, timeout: Option<Duration>) -> io::Result<()>;
    fn set_write_timeout(&self, timeout: Option<Duration>) -> io::Result<()>;
    /// Ends it for every clone, also for one that is waiting in a read.
    fn shutdown(&self);
}

impl Stream for TcpStream {
    fn try_clone(&self) -> io::Result<Box<dyn Stream>> {
        Ok(Box::new(TcpStream::try_clone(self)?))
    }
    fn set_read_timeout(&self, timeout: Option<Duration>) -> io::Result<()> {
        TcpStream::set_read_timeout(self, timeout)
    }
    fn set_write_timeout(&self, timeout: Option<Duration>) -> io::Result<()> {
        TcpStream::set_write_timeout(self, timeout)
    }
    fn shutdown(&self) {
        // Fails when it has ended already, which is what is wanted.
        _ = TcpStream::shutdown(self, Shutdown::Both);
    }
}
