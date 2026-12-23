//! What the user did, by name, for the apps that are not written in Rust: one function of theirs
//! in place of one for each.

use agentterm_protocol::SettingsChange;
use serde::Deserialize;
use serde_json::{Map, Value};

use crate::App;

/// What the user answers from a notification.
#[derive(Deserialize)]
struct Answer {
    notice: String,
    action: Option<String>,
    text: Option<String>,
}

/// What the user did in a view.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct InView {
    view: String,
    action: String,
    is_on: Option<bool>,
    inputs: Map<String, Value>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Switch {
    id: String,
    is_on: bool,
}

impl App {
    /// `value` is a text, or JSON where there is more than one thing to say. False for a name or a
    /// value that is not known, which is a mistake of the app's.
    pub fn act_by_name(&self, name: &str, value: Option<&str>) -> bool {
        let given = value.unwrap_or_default();
        match name {
            "pair" => self.pair(given),
            "cancelPair" => self.cancel_pair(),
            "connect" => self.connect(given),
            "disconnect" => self.disconnect(),
            "forget" => self.forget(given),
            "dismiss" => self.dismiss_message(),
            "startPairing" => self.start_pairing(),
            "endPairing" => self.end_pairing(),
            "removeDevice" => self.remove_device(given),
            "changeSettings" => match serde_json::from_str::<SettingsChange>(given) {
                Ok(change) => self.change_settings(change),
                Err(_) => return false,
            },
            "say" => self.say(given),
            "close" => self.close(),
            "scroll" => match given.parse() {
                Ok(lines) => self.scroll(lines),
                Err(_) => return false,
            },
            "paste" => self.paste(given),
            "takeControl" => self.take_control(),
            "listFolders" => self.list_folders(value),
            "lookInto" => {
                if let Some(listing) = self.state().listing {
                    self.list_folders(Some(&listing.path_of(given)));
                }
            }
            "endListing" => self.end_listing(),
            "selectAll" => self.select_all(),
            "clearSelection" => self.clear_selection(),
            "setCursor" => match given.parse() {
                Ok(style) => self.set_cursor(style),
                Err(_) => return false,
            },
            "inFront" => self.set_in_front(given == "true"),
            "showViews" => match serde_json::from_str::<Vec<String>>(given) {
                Ok(views) => self.show_views(&views),
                Err(_) => return false,
            },
            "inView" => match serde_json::from_str::<InView>(given) {
                Ok(act) => self.act(&act.view, &act.action, act.is_on, act.inputs),
                Err(_) => return false,
            },
            "switchPlugin" => match serde_json::from_str::<Switch>(given) {
                Ok(switch) => self.switch_plugin(&switch.id, switch.is_on),
                Err(_) => return false,
            },
            "removePlugin" => self.remove_plugin(given),
            "visitMarket" => self.visit_market(),
            "lookAtPlugin" => self.look_at_plugin(None, Some(given)),
            "lookAtPluginFile" => self.look_at_plugin(Some(given), None),
            "takeOffer" => self.take_offer(given == "true"),
            "answer" => match serde_json::from_str::<Answer>(given) {
                Ok(answer) => {
                    self.answer(&answer.notice, answer.action.as_deref(), answer.text.as_deref());
                }
                Err(_) => return false,
            },
            _ => return false,
        }
        true
    }
}
