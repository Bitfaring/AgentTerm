//! What plugins show, said in words that every app draws with its own controls: the views in the
//! areas of a window, what can be started, notices, and how a session looks.
//!
//! What a release does not know it leaves out: a part of a view, a color, an area.

use serde::{Deserialize, Deserializer, Serialize};
use serde_json::{Map, Value};

use crate::SessionId;

/// The feature of a client that shows what plugins have to say.
pub const PLUGINS: &str = "plugins";

/// The field of a session that holds its [`Look`].
pub const LOOK: &str = "look";

/// The places of a window a plugin's views go in. On a phone each is a page.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Area {
    Left,
    Top,
    Bottom,
    Center,
    #[serde(other)]
    Right,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Color {
    Red,
    Orange,
    Yellow,
    Green,
    Blue,
    Purple,
    #[default]
    #[serde(other)]
    Dim,
}

/// A view a plugin has, and where it is until the user moves it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct View {
    /// Its own, and never changed: where the user put it is kept by it.
    pub id: String,
    pub title: String,
    /// By name. An app that does not have it shows a common one.
    #[serde(default)]
    pub icon: String,
    pub area: Area,
}

/// What a view holds, from top to bottom.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(transparent)]
pub struct Content(pub Vec<Part>);

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Part {
    Heading {
        text: String,
    },
    Text {
        text: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        color: Option<Color>,
    },
    Row(Row),
    Buttons {
        buttons: Vec<Button>,
    },
    Input(Input),
    Switch {
        action: String,
        title: String,
        #[serde(default)]
        detail: String,
        #[serde(rename = "isOn")]
        is_on: bool,
    },
    /// Text in the terminal's font, line by line: a file, or what was changed in it.
    Code {
        lines: Vec<Line>,
    },
}

/// One of a list, or of a tree by its depth.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Row {
    pub title: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub detail: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub icon: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub color: Option<Color>,
    /// A few letters at its end.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub badge: String,
    pub depth: u8,
    /// Whether what is in it is shown below; `None` when nothing is in it.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub is_open: Option<bool>,
    pub is_chosen: bool,
    /// Said back to the plugin when the row is clicked.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub action: Option<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub buttons: Vec<Button>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Button {
    pub title: String,
    pub action: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub icon: String,
    pub is_main: bool,
    /// Asked before it is done.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ask: Option<String>,
}

/// A text the user writes. All of a view's go with every action in it.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Input {
    pub id: String,
    pub value: String,
    /// What is written is the user's, whatever else in the view changes. A new number replaces it
    /// with `value`.
    pub revision: u32,
    pub hint: String,
    pub lines: u8,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Line {
    pub text: String,
    #[serde(skip_serializing_if = "LineKind::is_plain")]
    pub kind: LineKind,
    /// Its number in the file.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub number: Option<u32>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum LineKind {
    Added,
    Removed,
    /// Says what follows.
    Heading,
    #[default]
    #[serde(other)]
    Plain,
}

impl LineKind {
    fn is_plain(&self) -> bool {
        *self == Self::Plain
    }
}

impl<'de> Deserialize<'de> for Content {
    fn deserialize<D: Deserializer<'de>>(from: D) -> Result<Self, D::Error> {
        lenient(from).map(Self)
    }
}

/// Those of a list that can be read. One that is new to this release does not cost the others.
fn lenient<'de, D: Deserializer<'de>, T: serde::de::DeserializeOwned>(from: D) -> Result<Vec<T>, D::Error> {
    let all = Vec::<Value>::deserialize(from)?;
    Ok(all
        .into_iter()
        .filter_map(|one| serde_json::from_value(one).ok())
        .collect())
}

/// What can be started beside a shell.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Launcher {
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub icon: String,
    #[serde(default)]
    pub color: Color,
    /// Run by the user's shell.
    pub command: String,
}

/// How a session of a plugin's is shown.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Look {
    pub icon: String,
    pub color: Color,
    /// Something is at work in it.
    pub is_busy: bool,
    /// Ending it is asked about first.
    pub is_careful: bool,
}

/// Something the user should hear of, on whatever device they are.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Notice {
    pub id: String,
    /// It is seen when this session is.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub session: Option<SessionId>,
    pub title: String,
    pub text: String,
    /// It waits for the user. Else it only tells, and is gone once it was seen.
    pub is_question: bool,
    #[serde(deserialize_with = "lenient")]
    pub buttons: Vec<NoticeButton>,
    /// It takes a text as well. This is what is said where that is written.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub input: Option<String>,
    /// Seconds since 1970.
    pub since: f64,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct NoticeButton {
    pub title: String,
    pub action: String,
    /// Offered only where the whole text is seen: it agrees to what the text says.
    pub is_careful: bool,
}

/// A plugin that is on the computer, or could be.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct PluginInfo {
    pub id: String,
    pub name: String,
    pub version: String,
    pub description: String,
    /// What it may do, in words for the user.
    pub may: Vec<String>,
    pub is_on: bool,
    /// It came with AgentTerm, and can be put back without a download.
    pub is_included: bool,
    /// Why it does not run.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub problem: Option<String>,
    /// The version it would replace, for one that is offered.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub replaces: Option<String>,
    /// Names exactly what is agreed to.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub sha256: String,
}

/// The messages of the feature, from a client.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum FromClient {
    /// Shows a view. `pane` is the client's own number for it.
    ViewOpen {
        pane: u32,
        view: String,
        /// The session beside it.
        #[serde(default)]
        session: Option<SessionId>,
    },
    ViewClose {
        pane: u32,
    },
    ViewAction {
        pane: u32,
        action: String,
        /// Of a switch.
        #[serde(default)]
        is_on: Option<bool>,
        #[serde(default)]
        inputs: Map<String, Value>,
    },
    NoticeAnswer {
        notice: String,
        #[serde(default)]
        action: Option<String>,
        #[serde(default)]
        text: Option<String>,
    },
    /// From a program that a plugin had run by another: see `hook` in docs/PLUGINS.md.
    PluginHook {
        plugin: String,
        #[serde(default)]
        session: Option<SessionId>,
        args: Vec<String>,
        input: String,
    },
    PluginSwitch {
        id: String,
        is_on: bool,
    },
    PluginRemove {
        id: String,
    },
    /// Which plugins could be installed.
    PluginMarket {},
    /// Says what a plugin is, before it is installed: a file of this computer, or one of the
    /// market's by its id.
    PluginLook {
        #[serde(default)]
        file: Option<String>,
        #[serde(default)]
        id: Option<String>,
    },
    PluginInstall {
        sha256: String,
    },
}

/// The messages of the feature, from the host.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum FromHost {
    Views {
        views: Vec<View>,
    },
    Launchers {
        launchers: Vec<Launcher>,
    },
    Notices {
        #[serde(deserialize_with = "lenient")]
        notices: Vec<Notice>,
    },
    ViewContent {
        pane: u32,
        content: Content,
    },
    /// Asks the client to show a view: something the user did in another leads to it.
    ViewReveal {
        view: String,
    },
    /// To a hook: that it was heard, and then, when it waits, what it writes.
    HookHeard {},
    HookAnswer {
        #[serde(default)]
        output: Option<String>,
    },
    Plugins {
        plugins: Vec<PluginInfo>,
    },
    PluginMarket {
        plugins: Vec<PluginInfo>,
        #[serde(default)]
        problem: Option<String>,
    },
    PluginLook {
        plugin: PluginInfo,
    },
}

macro_rules! named {
    ($type:ident) => {
        impl $type {
            /// `None` for a message that is not of this feature, or not readable.
            pub fn read(name: &str, body: Value) -> Option<Self> {
                serde_json::from_value(Value::Object(Map::from_iter([(name.to_owned(), body)]))).ok()
            }

            pub fn into_named(self) -> (String, Value) {
                match serde_json::to_value(self) {
                    Ok(Value::Object(message)) => message.into_iter().next().unwrap_or_default(),
                    _ => unreachable!("each is an object with one key"),
                }
            }
        }
    };
}

named!(FromClient);
named!(FromHost);

impl FromClient {
    /// The names it goes by, to tell one that is broken from one that is not known.
    pub fn is_name(name: &str) -> bool {
        const NAMES: [&str; 10] = [
            "viewOpen",
            "viewClose",
            "viewAction",
            "noticeAnswer",
            "pluginHook",
            "pluginSwitch",
            "pluginRemove",
            "pluginMarket",
            "pluginLook",
            "pluginInstall",
        ];
        NAMES.contains(&name)
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn what_is_new_to_this_release_is_left_out_and_the_rest_is_read() {
        let content: Content = serde_json::from_value(json!([
            { "hologram": { "of": "a cat" } },
            { "text": { "text": "kept", "color": "ultraviolet", "blinks": true } },
            { "row": { "title": "a.rs" } },
        ]))
        .unwrap();
        let text = Part::Text {
            text: "kept".into(),
            color: Some(Color::Dim),
        };
        let row = Row {
            title: "a.rs".into(),
            ..Row::default()
        };
        assert_eq!(content.0, [text, Part::Row(row)]);
        assert_eq!(
            serde_json::from_value::<Area>(json!("ceiling")).unwrap(),
            Area::Right
        );
    }

    #[test]
    fn messages_go_by_their_name() {
        let open = FromClient::ViewOpen {
            pane: 3,
            view: "git/changes".into(),
            session: None,
        };
        let (name, body) = open.clone().into_named();
        assert!(FromClient::is_name(&name));
        assert_eq!(FromClient::read(&name, body), Some(open));
        assert_eq!(FromClient::read("viewOpen", json!({ "pane": "three" })), None);
        assert_eq!(
            FromClient::PluginMarket {}.into_named(),
            ("pluginMarket".into(), json!({}))
        );
    }
}
