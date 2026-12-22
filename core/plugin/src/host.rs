use std::rc::Rc;

use agentterm_protocol::{
    SessionId, SessionInfo,
    ui::{Content, Launcher, Look, Notice},
};
use serde::de::DeserializeOwned;
use serde_json::Value;

use crate::wire::{Call, Entry, HookCommand, Output, Run};

/// AgentTerm, as a plugin sees it. What the manifest does not ask for fails, with the reason.
#[derive(Clone)]
pub struct Host(Rc<dyn Fn(Vec<u8>) -> Vec<u8>>);

impl Host {
    /// `carry` takes a call's JSON to the host and brings its answer. A test plays the host.
    pub fn new(carry: impl Fn(Vec<u8>) -> Vec<u8> + 'static) -> Self {
        Self(Rc::new(carry))
    }

    fn ask<T: DeserializeOwned>(&self, call: &Call) -> Result<T, String> {
        let call = serde_json::to_vec(call).map_err(|error| error.to_string())?;
        let mut answer: Value = serde_json::from_slice(&(self.0)(call)).unwrap_or_default();
        if let Some(error) = answer["error"].as_str() {
            return Err(error.to_owned());
        }
        serde_json::from_value(answer["ok"].take())
            .map_err(|_| "This AgentTerm gave an answer that cannot be read.".into())
    }

    /// For what is not worth stopping for. The host logs what it refuses.
    fn tell(&self, call: &Call) {
        _ = self.ask::<Value>(call);
    }

    // What is shown

    /// Everything the plugin can start now; what it said before is replaced.
    pub fn set_launchers(&self, launchers: Vec<Launcher>) {
        self.tell(&Call::Launchers { launchers });
    }

    /// What a view holds, whole, in the place of what it held.
    pub fn show(&self, pane: u64, content: Content) {
        self.tell(&Call::Show { pane, content });
    }

    /// Brings another of the plugin's views up on the device that looks at `pane`.
    pub fn reveal(&self, pane: u64, view: &str) {
        self.tell(&Call::Reveal {
            pane,
            view: view.into(),
        });
    }

    /// Tells the user something on every device, in the place of what had the same id.
    pub fn notify(&self, notice: Notice) {
        self.tell(&Call::Notice { notice });
    }

    pub fn end_notice(&self, id: &str) {
        self.tell(&Call::EndNotice { id: id.into() });
    }

    pub fn set_look(&self, session: SessionId, look: Look) {
        self.tell(&Call::Look { session, look });
    }

    // Sessions and folders

    pub fn sessions(&self) -> Vec<SessionInfo> {
        self.ask(&Call::Sessions {}).unwrap_or_default()
    }

    /// Those the user has added.
    pub fn folders(&self) -> Vec<String> {
        self.ask(&Call::Folders {}).unwrap_or_default()
    }

    /// Puts a text into a session as pasting does: no line of it runs by itself.
    pub fn paste(&self, session: SessionId, text: &str) -> Result<(), String> {
        self.ask(&Call::Paste {
            session,
            text: text.into(),
        })
    }

    /// Types into a session. `\r` is Return.
    pub fn type_in(&self, session: SessionId, text: &str) -> Result<(), String> {
        self.ask(&Call::Type {
            session,
            text: text.into(),
        })
    }

    /// Starts a session, and opens it for the device that looks at `pane`.
    pub fn start_session(
        &self,
        pane: Option<u64>,
        command: Option<&str>,
        title: Option<&str>,
        folder: Option<&str>,
    ) -> Result<(), String> {
        self.ask(&Call::StartSession {
            pane,
            command: command.map(Into::into),
            title: title.map(Into::into),
            folder: folder.map(Into::into),
        })
    }

    // Programs and files

    /// Where a program is, when it is installed.
    pub fn find(&self, program: &str) -> Option<String> {
        self.ask(&Call::Find {
            program: program.into(),
        })
        .ok()?
    }

    /// Runs a program to its end, without a window.
    pub fn run(&self, run: Run) -> Result<Output, String> {
        self.ask(&Call::Run(run))
    }

    pub fn read_file(&self, path: &str) -> Result<String, String> {
        self.ask(&Call::ReadFile { path: path.into() })
    }

    pub fn write_file(&self, path: &str, text: &str) -> Result<(), String> {
        self.ask(&Call::WriteFile {
            path: path.into(),
            text: text.into(),
        })
    }

    pub fn list_folder(&self, path: &str) -> Result<Vec<Entry>, String> {
        self.ask(&Call::ListFolder { path: path.into() })
    }

    // The plugin's own

    /// Keeps a text in the plugin's own folder, or removes it, and says where that is.
    pub fn keep(&self, name: &str, text: Option<&str>) -> Result<String, String> {
        self.ask(&Call::Keep {
            name: name.into(),
            text: text.map(Into::into),
        })
    }

    pub fn kept(&self, name: &str) -> Option<String> {
        self.ask(&Call::Kept { name: name.into() }).ok()?
    }

    /// Sends [`crate::Event::Time`] later. The same name asked for again replaces it.
    pub fn after(&self, name: &str, millis: u64) {
        self.tell(&Call::After {
            name: name.into(),
            millis,
        });
    }

    /// Seconds since 1970, to the millisecond.
    pub fn now(&self) -> f64 {
        self.ask(&Call::Now {}).unwrap_or_default()
    }

    /// A line for the host's log. Never put there what the user writes, or a secret.
    pub fn log(&self, text: &str) {
        self.tell(&Call::Log { text: text.into() });
    }

    /// What another program has to run for [`crate::Event::Hook`].
    pub fn hook_command(&self) -> Result<HookCommand, String> {
        self.ask(&Call::HookCommand {})
    }

    /// Lets the program that ran the hook go on, after it wrote `output`.
    pub fn answer_hook(&self, hook: u64, output: Option<String>) {
        self.tell(&Call::AnswerHook { hook, output });
    }

    /// Says something of a subject to every plugin that hears of it, now or later. `None` takes it
    /// back.
    pub fn say(&self, subject: &str, value: Option<Value>) {
        self.tell(&Call::Say {
            subject: subject.into(),
            value,
        });
    }

    // Networks

    /// Lets paired devices in at an address of this computer, and says the port.
    pub fn listen(&self, address: &str) -> Result<u16, String> {
        self.ask(&Call::Listen {
            address: address.into(),
        })
    }

    /// Where devices reach this computer, or why they cannot.
    pub fn set_reach(&self, reach: Result<String, String>) {
        let (url, reason) = match reach {
            Ok(url) => (Some(url), None),
            Err(reason) => (None, Some(reason)),
        };
        self.tell(&Call::Reach { url, reason });
    }
}
