//! The sessions an agent wants the user in: it asks something, or its turn is over and nobody has
//! seen how. What is shown of them, a list or notifications, is each app's.

use std::time::{SystemTime, UNIX_EPOCH};

use agentterm_protocol::{ClientMessage, SessionId};
use serde::{Deserialize, Serialize};
use serde_json::json;

use crate::{App, Inner};

/// Leave is given from afar only for what a notification shows whole.
const LONGEST_SHOWN: usize = 300;
const MOST_LINES_SHOWN: usize = 6;
/// Seconds. What ended longer ago when it is first heard of is no news.
const NEWS: f64 = 10.0 * 60.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Wants {
    Permission,
    Answer,
    /// Its turn is over.
    Nothing,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Attention {
    pub session: SessionId,
    pub title: String,
    pub wants: Wants,
    pub text: String,
    /// To answer with, instead of a text.
    pub choices: Vec<String>,
    /// Whether leave may be given without opening the session.
    pub can_allow: bool,
    /// Names what is answered.
    pub since: f64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Reply {
    Text(String),
    Allow(bool),
    /// The number of one of the choices, from 0.
    Choice(usize),
}

/// As the host's plugin for agents says it.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Doing {
    Working {},
    Waiting {
        since: f64,
        #[serde(rename = "for")]
        wants: String,
        text: String,
        #[serde(default)]
        choices: Vec<String>,
    },
    Done {
        since: f64,
        #[serde(default)]
        said: Option<String>,
    },
}

impl App {
    /// Whether the user sees this window. The session on screen then needs no telling of.
    pub fn set_in_front(&self, is_in_front: bool) {
        self.update(|inner| {
            inner.is_in_front = is_in_front;
            inner.pay_attention();
        });
    }

    /// Answers what an agent asked at `since`, or goes on from what it said then. False when it
    /// could not be sent.
    pub fn reply(&self, session: SessionId, since: f64, reply: &Reply) -> bool {
        let mut is_sent = false;
        self.update(|inner| {
            is_sent = inner.connection.is_some();
            inner.send(&ClientMessage::Other {
                name: "agentReply".into(),
                body: json!({ "session": session, "since": since, "reply": reply }),
            });
        });
        is_sent
    }
}

impl Inner {
    pub fn pay_attention(&mut self) {
        let mut attention = Vec::new();
        for session in &self.state.sessions {
            let is_looked_at = self.is_in_front && self.state.open == Some(session.id);
            let doing = session.extra.get("agentState").cloned();
            let (wants, text, choices, since) =
                match doing.and_then(|doing| serde_json::from_value(doing).ok()) {
                    Some(Doing::Waiting {
                        since,
                        wants,
                        text,
                        choices,
                    }) => {
                        let wants = if wants == "permission" {
                            Wants::Permission
                        } else {
                            Wants::Answer
                        };
                        (wants, text, choices, since)
                    }
                    Some(Doing::Done { since, said }) => {
                        let is_known = self
                            .state
                            .attention
                            .iter()
                            .any(|known| known.session == session.id && known.since == since);
                        if is_looked_at || (!is_known && now() - since > NEWS) {
                            self.seen.insert(session.id, since);
                        }
                        if self.seen.get(&session.id) == Some(&since) {
                            continue;
                        }
                        (Wants::Nothing, said.unwrap_or_default(), Vec::new(), since)
                    }
                    Some(Doing::Working {}) | None => continue,
                };
            if is_looked_at {
                continue;
            }
            let is_whole = text.chars().count() <= LONGEST_SHOWN && text.lines().count() <= MOST_LINES_SHOWN;
            attention.push(Attention {
                session: session.id,
                title: session.title.clone(),
                can_allow: wants == Wants::Permission && is_whole,
                wants,
                text,
                choices,
                since,
            });
        }
        self.state.attention = attention;
    }
}

fn now() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |since| since.as_secs_f64())
}
