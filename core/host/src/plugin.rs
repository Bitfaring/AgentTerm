//! What a plugin is written to. See docs/ARCHITECTURE.md.

use agentterm_protocol::{CreateRequest, SessionId};
use agentterm_pty::Launch;
use serde::Serialize;
use serde_json::Value;

use crate::{ClientId, hub::Core};

/// The places of a window a plugin's views go in. On a phone each is a page.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Area {
    Left,
    Right,
    Top,
    Bottom,
    Center,
}

/// A view a plugin has, and where it is until the user moves it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct View {
    /// Its own, and never changed: where the user put it is kept by it.
    pub id: String,
    pub title: String,
    pub area: Area,
}

/// Everything is called on the host's one thread, so nothing here may take long: long work goes to
/// [`Core::background`].
pub trait Plugin: Send {
    /// What it can do, as clients are told: "git". A change older clients could not live with is
    /// another name beside it: "git.2".
    fn features(&self) -> Vec<String>;

    /// The names of the messages it takes from clients.
    fn messages(&self) -> Vec<String> {
        Vec::new()
    }

    fn views(&self) -> Vec<View> {
        Vec::new()
    }

    /// One of its messages came from a client that has signed in.
    fn on_message(&mut self, _core: &mut Core, _client: ClientId, _name: &str, _body: Value) {}

    /// A client has signed in and was told what the core has to say.
    fn on_client(&mut self, _core: &mut Core, _client: ClientId) {}

    /// A session is about to start: its launch may be changed, and what is returned is added to
    /// what clients are told of the session.
    fn prepare(&mut self, _request: &CreateRequest, _launch: &mut Launch) -> serde_json::Map<String, Value> {
        serde_json::Map::new()
    }

    fn on_session_start(&mut self, _core: &mut Core, _session: SessionId) {}

    /// Someone typed this in a session. Called for every key, so it has to be quick.
    fn on_input(&mut self, _core: &mut Core, _session: SessionId, _bytes: &[u8]) {}

    fn on_session_end(&mut self, _core: &mut Core, _session: SessionId, _status: i32) {}
}
