//! What the user did to the window, by name, and what there is to show, for the apps that are not
//! written in Rust: as `act_by_name` of core/model is for the core.

use std::{collections::BTreeMap, str::FromStr};

use agentterm_model::{OnScreen, Side};
use agentterm_protocol::{
    SessionId,
    ui::{Area, Notice, View},
};
use serde::{Deserialize, Serialize, de::DeserializeOwned};

use crate::{
    desk::{Desk, Next, Program},
    halves::{Axis, Split},
    settings::Settings,
};

const AREAS: [Area; 5] = [Area::Left, Area::Right, Area::Top, Area::Bottom, Area::Center];

/// What came of it.
#[derive(Clone, Debug, PartialEq)]
pub enum Outcome {
    /// A mistake of the app's: the name or the value is not known.
    Unknown,
    /// With what the app has to do now.
    Done(Option<Next>),
    /// Why not, in words.
    Failed(String),
}

/// What the window shows of itself, beside the state of the core.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Shown<'a> {
    settings: &'a Settings,
    title: String,
    folder: Option<&'a str>,
    first_folder: Option<&'a str>,
    recent: &'a [String],
    /// The half in use, both or the one there is from the left or the top, and how they are split.
    side: Side,
    halves: Vec<ShownHalf<'a>>,
    split: Option<Split>,
    can_split: bool,
    /// What the usual terminal is called, and the other shells there are.
    terminal: &'a str,
    shells: Vec<&'a str>,
    /// The views of each area, and the one that it shows.
    views: BTreeMap<&'static str, Vec<&'a View>>,
    shown: BTreeMap<&'static str, &'a str>,
    loose: Vec<Loose<'a>>,
    cards: Vec<&'a Notice>,
    is_terminal_seen: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ShownHalf<'a> {
    side: Side,
    on_screen: &'a OnScreen,
    /// The sessions that have a tab, in their order.
    tabs: Vec<SessionId>,
    /// The views that have a tab, and the one in the place of the terminal.
    opened: Vec<&'a View>,
    center: Option<&'a str>,
    is_terminal_seen: bool,
    /// It has the buttons that split the window.
    is_at_the_corner: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Loose<'a> {
    view: &'a View,
    is_shown: bool,
}

#[derive(Deserialize)]
struct Move {
    view: String,
    area: Area,
}

fn name_of(area: Area) -> &'static str {
    match area {
        Area::Left => "left",
        Area::Right => "right",
        Area::Top => "top",
        Area::Bottom => "bottom",
        Area::Center => "center",
    }
}

impl Desk {
    pub fn to_show(&self) -> Shown<'_> {
        let shown = AREAS.into_iter().filter(|area| *area != Area::Center);
        let shown = shown.filter_map(|area| Some((name_of(area), self.shown_in(area)?.id.as_str())));
        let loose = self.loose_views().into_iter();
        Shown {
            settings: &self.settings,
            title: self.title(),
            folder: self.folder.as_deref(),
            first_folder: self.first_folder(),
            recent: self.recent(),
            side: self.side(),
            halves: self.sides().iter().map(|side| self.half_to_show(*side)).collect(),
            split: self.split(),
            can_split: self.can_split(),
            terminal: self.terminal_name(),
            shells: self.other_shells().map(String::as_str).collect(),
            views: AREAS.map(|area| (name_of(area), self.views_in(area))).into(),
            shown: shown.collect(),
            loose: loose.map(|(view, is_shown)| Loose { view, is_shown }).collect(),
            cards: self.cards().collect(),
            is_terminal_seen: self.is_terminal_seen(),
        }
    }

    fn half_to_show(&self, side: Side) -> ShownHalf<'_> {
        ShownHalf {
            side,
            on_screen: self.state.on(side),
            tabs: self.tabs_on(side).map(|one| one.id).collect(),
            opened: self.opened_views_on(side).collect(),
            center: self.half_on(side).center.as_deref(),
            is_terminal_seen: self.is_terminal_seen_on(side),
            is_at_the_corner: self.is_at_the_corner(side),
        }
    }

    /// `value` is a text, or JSON where there is more than one thing to say.
    pub fn act_by_name(&mut self, name: &str, value: Option<&str>) -> Outcome {
        self.try_act(name, value).unwrap_or(Outcome::Unknown)
    }

    fn try_act(&mut self, name: &str, value: Option<&str>) -> Option<Outcome> {
        let given = value.unwrap_or_default();
        let next = match name {
            "start" => {
                // One that has gone meanwhile starts nothing, and never a shell in its place.
                let mut launchers = self.state.launchers.iter();
                match value.map(|id| launchers.find(|one| one.id == id).cloned()) {
                    Some(None) => None,
                    Some(Some(launcher)) => self.start(Program::Launcher(launcher)),
                    None => self.start(Program::Terminal),
                }
            }
            "startShell" => self.start(Program::Shell(given.into())),
            "open" => self.open(number(given)?),
            "openTabAfter" => self.tab_after(number(given)?).and_then(|tab| self.open(tab)),
            "openTabAt" => self.tab_at(number(given)?).and_then(|tab| self.open(tab)),
            "splitBy" => self.split_by(match given {
                "sideBySide" => Axis::SideBySide,
                "stacked" => Axis::Stacked,
                _ => return None,
            }),
            "openFolder" => match self.open_folder(given) {
                Ok(next) => next,
                Err(why) => return Some(Outcome::Failed(why)),
            },
            _ => {
                match name {
                    "turnTo" => self.turn_to(match given {
                        "first" => Side::First,
                        "second" => Side::Second,
                        _ => return None,
                    }),
                    "setShare" => self.set_share(number(given)?),
                    "chooseNone" => self.choose_none(),
                    "forgetFolder" => self.forget_folder(given),
                    "showView" => self.show_view(given),
                    "hideView" => self.hide_view(given),
                    "moveView" => {
                        let Move { view, area } = json(given)?;
                        self.move_view(&view, area);
                    }
                    "showSessions" => self.show_sessions(),
                    "hideNotice" => self.hide_notice(given),
                    "isActive" => self.is_active = given == "true",
                    "changeSettings" => self.settings = self.settings.changed(given)?,
                    "usualFontSize" => self.settings.set_font_size(crate::settings::FONT_SIZE),
                    _ => return None,
                }
                None
            }
        };
        Some(Outcome::Done(next))
    }
}

fn number<T: FromStr>(text: &str) -> Option<T> {
    text.parse().ok()
}

fn json<T: DeserializeOwned>(text: &str) -> Option<T> {
    serde_json::from_str(text).ok()
}

#[cfg(test)]
mod tests {
    use agentterm_model::{State, Status};
    use serde_json::{Value, json};

    use super::*;

    const DONE: Outcome = Outcome::Done(None);

    fn desk() -> Desk {
        let view = |id: &str, area| View {
            id: id.into(),
            title: id.into(),
            icon: String::new(),
            area,
        };
        let mut desk = Desk::new(Settings::default());
        desk.follow(State {
            current: Some("there".into()),
            status: Status::Connected,
            views: vec![view("files/tree", Area::Left), view("web/page", Area::Center)],
            ..State::default()
        });
        desk
    }

    fn shown(desk: &Desk) -> Value {
        serde_json::to_value(desk.to_show()).unwrap()
    }

    #[test]
    fn what_is_done_by_name_is_shown() {
        let mut desk = desk();
        assert_eq!(desk.act_by_name("showView", Some("files/tree")), DONE);
        assert_eq!(desk.act_by_name("showView", Some("web/page")), DONE);
        let now = shown(&desk);
        assert_eq!(now["shown"], json!({ "left": "files/tree" }));
        assert_eq!(now["halves"][0]["center"], "web/page");
        assert_eq!(now["loose"][0]["isShown"], true);
        assert_eq!(now["isTerminalSeen"], false);
        let to = r#"{"view": "web/page", "area": "right"}"#;
        assert_eq!(desk.act_by_name("moveView", Some(to)), DONE);
        let now = shown(&desk);
        assert_eq!(now["views"]["right"][0]["id"], "web/page");
        let half = &now["halves"][0];
        assert_eq!((&half["center"], &half["opened"]), (&Value::Null, &json!([])));
    }

    #[test]
    fn only_the_settings_that_are_named_change() {
        let mut desk = desk();
        desk.act_by_name("openFolder", Some("/work"));
        let change = r#"{"fontSize": 900, "isListOpen": true}"#;
        assert_eq!(desk.act_by_name("changeSettings", Some(change)), DONE);
        let now = shown(&desk);
        assert_eq!(now["settings"]["fontSize"], 40.0);
        assert_eq!(now["settings"]["isListOpen"], true);
        assert_eq!(now["recent"], json!(["/work"]));
        let odd = desk.act_by_name("changeSettings", Some(r#"{"cursor": "a cat"}"#));
        assert_eq!(odd, Outcome::Unknown);
    }

    #[test]
    fn what_follows_is_said() {
        let mut desk = desk();
        assert_eq!(
            desk.act_by_name("start", None),
            Outcome::Done(Some(Next::ChooseFolder))
        );
        let create = Next::Create(Side::First, Program::Terminal, "/work".into());
        assert_eq!(
            desk.act_by_name("openFolder", Some("/work")),
            Outcome::Done(Some(create))
        );
        assert_eq!(desk.act_by_name("start", Some("gone")), DONE);
        assert_eq!(desk.act_by_name("open", Some("a cat")), Outcome::Unknown);
        assert_eq!(desk.act_by_name("no such", None), Outcome::Unknown);
    }
}
