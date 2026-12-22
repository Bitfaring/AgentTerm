//! What an agent is doing, as it says itself through its hooks, never guessed from the screen.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

/// Longer than any notification shows.
const LONGEST_TEXT: usize = 600;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum State {
    Working {
        since: f64,
    },
    /// It goes on once the user has answered.
    Waiting {
        since: f64,
        #[serde(rename = "for")]
        wants: Wants,
        /// The question, or what it asks leave for.
        text: String,
        /// Those it offers, when one of them is a whole answer.
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        choices: Vec<String>,
    },
    /// Its turn is over.
    Done {
        since: f64,
        /// How what it said last ends.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        said: Option<String>,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Wants {
    Permission,
    Answer,
}

/// What the user says to an agent without opening its session.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Reply {
    Text(String),
    Allow(bool),
    /// The number of one of the choices, from 0.
    Choice(usize),
}

impl State {
    pub fn working() -> Self {
        Self::Working { since: now() }
    }

    pub fn waiting(wants: Wants, text: &str, choices: Vec<String>) -> Self {
        Self::Waiting {
            since: now(),
            wants,
            text: start_of(text),
            choices,
        }
    }

    pub fn done(said: Option<&str>) -> Self {
        Self::Done {
            since: now(),
            said: said.map(end_of).filter(|said| !said.is_empty()),
        }
    }

    pub fn since(&self) -> f64 {
        match self {
            Self::Working { since } | Self::Waiting { since, .. } | Self::Done { since, .. } => *since,
        }
    }

    pub fn later(&mut self) {
        let (Self::Working { since } | Self::Waiting { since, .. } | Self::Done { since, .. }) = self;
        *since += 0.001;
    }

    /// Whether this is what a device means that was told `since`: to the millisecond, whatever
    /// writing the number down and reading it did to its last digit.
    pub fn is_since(&self, since: f64) -> bool {
        (self.since() - since).abs() < 0.0005
    }
}

/// What someone at the terminal did to an agent that waits or works.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Typed {
    Answer,
    Stop,
    Nothing,
}

impl Typed {
    pub fn read(bytes: &[u8]) -> Self {
        const ESCAPE: u8 = 0x1b;
        const CONTROL_C: u8 = 0x03;
        if bytes == [ESCAPE] || bytes.contains(&CONTROL_C) {
            Self::Stop
        } else if bytes.contains(&b'\r') || (!bytes.is_empty() && bytes.iter().all(u8::is_ascii_digit)) {
            Self::Answer
        } else {
            Self::Nothing
        }
    }
}

/// Seconds since 1970, to the millisecond.
fn now() -> f64 {
    let since = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or(Duration::ZERO);
    since.as_millis() as f64 / 1000.0
}

/// Leave is given by what is read here, so nothing in it may hide or turn around the rest.
fn plain(text: &str) -> String {
    let is_hidden = |c: char| {
        (c.is_control() && c != '\n')
            || matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{2069}' | '\u{feff}')
    };
    let lines = text.replace("\r\n", "\n").replace('\t', "    ");
    lines
        .trim()
        .chars()
        .map(|c| if is_hidden(c) { '\u{fffd}' } else { c })
        .collect()
}

fn start_of(text: &str) -> String {
    let text = plain(text);
    match text.char_indices().nth(LONGEST_TEXT) {
        Some((end, _)) => format!("{}…", &text[..end]),
        None => text,
    }
}

fn end_of(text: &str) -> String {
    let text = plain(text);
    let excess = text.chars().count().saturating_sub(LONGEST_TEXT);
    match text.char_indices().nth(excess) {
        Some((start, _)) if excess > 0 => format!("…{}", &text[start..]),
        _ => text,
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn it_is_said_in_words_that_stay() {
        let said = |state| serde_json::to_value::<State>(state).unwrap();
        assert_eq!(
            said(State::Working { since: 1.5 }),
            json!({ "working": { "since": 1.5 } })
        );
        let waiting = State::Waiting {
            since: 2.0,
            wants: Wants::Permission,
            text: "rm x".into(),
            choices: vec![],
        };
        assert_eq!(
            said(waiting),
            json!({ "waiting": { "since": 2.0, "for": "permission", "text": "rm x" } })
        );
        assert_eq!(
            said(State::Done {
                since: 3.0,
                said: Some("Done.".into())
            }),
            json!({ "done": { "since": 3.0, "said": "Done." } })
        );
    }

    #[test]
    fn long_texts_are_cut_between_characters() {
        let long = "ệ".repeat(LONGEST_TEXT + 5);
        assert_eq!(start_of(&long).chars().count(), LONGEST_TEXT + 1);
        assert_eq!(end_of(&format!("{long}!")).chars().last(), Some('!'));
        assert_eq!(end_of(" as it is \n"), "as it is");
    }

    #[test]
    fn nothing_hides_in_what_leave_is_given_for() {
        assert_eq!(
            start_of("ls \u{202e}x\u{200b}\x1b[2K\r\n-l"),
            "ls \u{fffd}x\u{fffd}\u{fffd}[2K\n-l"
        );
    }

    #[test]
    fn typing_answers_and_stops() {
        assert_eq!(Typed::read(b"1"), Typed::Answer);
        assert_eq!(Typed::read(b"\r"), Typed::Answer);
        assert_eq!(Typed::read(b"\x1b"), Typed::Stop);
        assert_eq!(Typed::read(b"\x03"), Typed::Stop);
        for other in [&b"\x1b[B"[..], b"a", b""] {
            assert_eq!(Typed::read(other), Typed::Nothing);
        }
    }
}
