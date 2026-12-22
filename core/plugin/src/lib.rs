//! What an AgentTerm plugin is written with. A plugin is one `.wasm` file for every platform, see
//! docs/PLUGINS.md:
//!
//! ```
//! use agentterm_plugin::{Event, Host, Plugin, ui::{Content, Part}};
//!
//! struct Hello(Host);
//!
//! impl Plugin for Hello {
//!     fn start(host: Host) -> Self {
//!         Self(host)
//!     }
//!     fn on_event(&mut self, event: Event) {
//!         if let Event::Shown(shown) = event {
//!             let text = Part::Text { text: "Hello.".into(), color: None };
//!             self.0.show(shown.pane, Content(vec![text]));
//!         }
//!     }
//! }
//! // And, with `plugin.json` beside the crate's Cargo.toml:
//! // agentterm_plugin::export!(Hello);
//! ```

mod host;
mod manifest;
#[cfg(target_arch = "wasm32")]
#[doc(hidden)]
pub mod wasm;
pub mod wire;

pub use agentterm_protocol::{SessionId, SessionInfo, ui};
pub use host::Host;
pub use manifest::{Files, Manifest, Needs, SECTION};
pub use serde_json;
pub use wire::{Action, Entry, Event, Hook, HookCommand, Output, Prepare, Prepared, Run, ShellKind, Shown};

use serde_json::Value;
use wire::Message;

/// One thing is told at a time, on a thread of the plugin's own: it may take its time.
pub trait Plugin: Sized + 'static {
    fn start(host: Host) -> Self;

    fn on_event(&mut self, _event: Event) {}

    /// A session of its own is about to start. The user waits for it.
    fn prepare(&mut self, _prepare: Prepare) -> Option<Prepared> {
        None
    }
}

/// A plugin that takes the host's messages. The host drops it when one makes it panic.
pub struct Running<P> {
    host: Host,
    plugin: Option<P>,
}

impl<P: Plugin> Running<P> {
    pub fn new(host: Host) -> Self {
        Self { host, plugin: None }
    }

    /// Returns what it answers, `null` for most.
    pub fn take(&mut self, message: &[u8]) -> Value {
        // One of a later release says nothing to this plugin.
        let Ok(message) = serde_json::from_slice(message) else {
            return Value::Null;
        };
        let plugin = self.plugin.get_or_insert_with(|| P::start(self.host.clone()));
        match message {
            Message::Start {} => Value::Null,
            Message::Event(event) => {
                plugin.on_event(event);
                Value::Null
            }
            Message::Prepare(prepare) => serde_json::to_value(plugin.prepare(prepare)).unwrap_or(Value::Null),
        }
    }
}

/// Makes the crate a plugin. Outside WebAssembly it does nothing, so that tests are written as in
/// any crate.
#[macro_export]
macro_rules! export {
    ($plugin:ty) => {
        /// `plugin.json`, for the host that includes it.
        pub const MANIFEST: &str = include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/plugin.json"));

        #[cfg(not(target_arch = "wasm32"))]
        const _: fn($crate::Host) -> $plugin = <$plugin as $crate::Plugin>::start;

        #[cfg(target_arch = "wasm32")]
        const _: () = {
            const BYTES: &[u8] = include_bytes!(concat!(env!("CARGO_MANIFEST_DIR"), "/plugin.json"));

            #[used]
            #[unsafe(link_section = "agentterm.manifest")]
            static SECTION: [u8; BYTES.len()] = {
                let mut copy = [0; BYTES.len()];
                let mut index = 0;
                while index < BYTES.len() {
                    copy[index] = BYTES[index];
                    index += 1;
                }
                copy
            };

            std::thread_local! {
                static RUNNING: std::cell::RefCell<$crate::Running<$plugin>> =
                    std::cell::RefCell::new($crate::Running::new($crate::wasm::host()));
            }

            #[unsafe(no_mangle)]
            extern "C" fn agentterm_room(length: u32) -> u32 {
                $crate::wasm::room(length)
            }

            #[unsafe(no_mangle)]
            extern "C" fn agentterm_take(place: u32, length: u32) -> u64 {
                let message = $crate::wasm::taken(place, length);
                let answer = RUNNING.with_borrow_mut(|running| running.take(&message));
                $crate::wasm::give(answer.to_string().into_bytes())
            }
        };
    };
}
