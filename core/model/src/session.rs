use agentterm_protocol::{SessionId, SessionInfo, TermSize};
use agentterm_vt::{Error, Terminal};

const LINES_KEPT: usize = 10_000;

/// The session on screen, with a terminal of its own that is fed what the program writes.
pub struct OpenSession {
    pub id: SessionId,
    pub terminal: Terminal,
    /// How much of all the session wrote is in the terminal.
    pub position: i64,
    /// What comes was written before, and its questions were answered then.
    pub is_replaying: bool,
}

impl OpenSession {
    pub fn new(info: &SessionInfo) -> Result<Self, Error> {
        let size = info.size.clamped();
        let terminal = Terminal::new(size.cols as u16, size.rows as u16, LINES_KEPT)?;
        Ok(Self {
            id: info.id,
            terminal,
            position: 0,
            is_replaying: true,
        })
    }

    /// Either what was missed, which follows what the terminal has, or the whole screen, which
    /// starts by clearing it.
    pub fn start_replay(&mut self, from: i64) {
        self.position = from;
        self.is_replaying = true;
    }

    /// Returns what the terminal answers the program.
    pub fn feed(&mut self, bytes: &[u8]) -> Vec<u8> {
        self.terminal.feed(bytes);
        self.position += bytes.len() as i64;
        let answers = self.terminal.take_replies();
        if self.is_replaying { Vec::new() } else { answers }
    }

    pub fn resize(&mut self, size: TermSize) {
        let size = size.clamped();
        // It fails only when there is no memory; the old size is then still drawn.
        _ = self.terminal.resize(size.cols as u16, size.rows as u16);
    }
}
