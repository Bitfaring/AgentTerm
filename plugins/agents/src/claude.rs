//! Claude Code's hooks: programs it runs to say what it does, and one of which may answer for the
//! user. Tried with 2.1.355: while a `PermissionRequest` hook runs its question is on the screen
//! too, whoever answers first is heard, and a hook that came too late is not told so.

use std::path::Path;

use agentterm_host::to_wire;
use serde_json::{Map, Value, json};

use crate::{
    Event,
    state::{Reply, State, Wants},
};

const QUESTION: &str = "AskUserQuestion";
/// Seconds. A question waits for the user, however long; the rest is told in no time.
const LONGEST_WAIT: u32 = 7 * 24 * 60 * 60;
const LONGEST_TELLING: u32 = 5;

/// The settings that make Claude Code run `program` with `args`. They come on top of the user's.
pub fn settings(program: &Path, args: &[String]) -> Value {
    let hook = |event: &str| {
        let timeout = if event == "PermissionRequest" {
            LONGEST_WAIT
        } else {
            LONGEST_TELLING
        };
        let hook =
            json!({ "type": "command", "command": to_wire(program), "args": args, "timeout": timeout });
        (event.to_owned(), json!([{ "hooks": [hook] }]))
    };
    let events = [
        "UserPromptSubmit",
        "PermissionRequest",
        "PostToolUse",
        "PostToolUseFailure",
        "Notification",
        "Stop",
        "StopFailure",
        "SessionEnd",
    ];
    json!({ "hooks": events.map(hook).into_iter().collect::<Map<_, _>>() })
}

/// What a hook was told, in the words of every agent.
pub fn read(input: &Value) -> Option<Event> {
    Some(match input["hook_event_name"].as_str()? {
        "UserPromptSubmit" => Event::Works { after: None },
        "PostToolUse" | "PostToolUseFailure" => Event::Works {
            after: Some(subject(input)),
        },
        "PermissionRequest" => Event::Asks {
            state: question(input),
            subject: subject(input),
        },
        "Stop" => Event::Is(State::done(input["last_assistant_message"].as_str())),
        "StopFailure" => Event::Is(State::done(
            input["error_details"].as_str().or(input["error"].as_str()),
        )),
        "Notification" if input["notification_type"] == "idle_prompt" => Event::Idles,
        "SessionEnd" => Event::Ends,
        _ => return None,
    })
}

/// By which the end of a tool's work is matched with the question before it: only the end has an id.
fn subject(input: &Value) -> String {
    let (tool, given) = (
        input["tool_name"].as_str().unwrap_or_default(),
        &input["tool_input"],
    );
    // The answers are added to it.
    let given = if tool == QUESTION {
        &given["questions"]
    } else {
        given
    };
    format!("{tool} {given}")
}

fn question(input: &Value) -> State {
    let (tool, given) = (
        input["tool_name"].as_str().unwrap_or_default(),
        &input["tool_input"],
    );
    if tool == QUESTION {
        let questions = given["questions"].as_array().map_or(&[][..], Vec::as_slice);
        let texts: Vec<_> = questions.iter().filter_map(|q| q["question"].as_str()).collect();
        let choices = match questions {
            [only] => labels(only).map(str::to_owned).collect(),
            _ => Vec::new(),
        };
        return State::waiting(Wants::Answer, &texts.join("\n"), choices);
    }
    let known = ["command", "file_path", "notebook_path", "url", "plan"];
    let text = match known.iter().find_map(|field| given[field].as_str()) {
        Some(text) => format!("{tool}: {text}"),
        None => format!("{tool}: {given}"),
    };
    State::waiting(Wants::Permission, &text, Vec::new())
}

fn labels(question: &Value) -> impl Iterator<Item = &str> {
    let options = question["options"].as_array().into_iter().flatten();
    options.filter_map(|option| option["label"].as_str())
}

/// What the hook writes to give the user's answer.
pub fn answer(input: &Value, reply: &Reply) -> Option<Value> {
    let deny = |message: &str| json!({ "behavior": "deny", "message": message });
    let given = &input["tool_input"];
    let questions = given["questions"].as_array().map_or(&[][..], Vec::as_slice);
    let chosen = |text: &str| {
        let question = questions.first()?["question"].as_str()?;
        let mut given = given.clone();
        given["answers"] = json!({ question: text });
        Some(json!({ "behavior": "allow", "updatedInput": given }))
    };
    let decision = match (input["tool_name"] == QUESTION, reply) {
        (_, Reply::Allow(false)) => deny("The user said no."),
        (true, Reply::Choice(number)) => chosen(labels(questions.first()?).nth(*number)?)?,
        (true, Reply::Text(text)) if questions.len() == 1 => chosen(text)?,
        (false, Reply::Allow(true)) => json!({ "behavior": "allow" }),
        (_, Reply::Text(text)) => deny(text),
        // An answer to something else.
        (true, Reply::Allow(true)) | (false, Reply::Choice(_)) => return None,
    };
    Some(json!({ "hookSpecificOutput": { "hookEventName": "PermissionRequest", "decision": decision } }))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn asked_which_drink() -> Value {
        json!({
            "hook_event_name": "PermissionRequest", "tool_name": "AskUserQuestion",
            "tool_input": { "questions": [{
                "question": "Tea or coffee?", "header": "Drink", "multiSelect": false,
                "options": [{ "label": "Tea", "description": "" }, { "label": "Coffee", "description": "" }],
            }] },
        })
    }

    fn asked_to_run() -> Value {
        json!({
            "hook_event_name": "PermissionRequest", "tool_name": "Bash",
            "tool_input": { "command": "echo hello > made.txt", "description": "Write hello" },
        })
    }

    fn decision(input: &Value, reply: &Reply) -> Value {
        answer(input, reply).unwrap()["hookSpecificOutput"]["decision"].take()
    }

    #[test]
    fn a_question_is_asked_with_its_choices_and_answered_with_one() {
        let input = asked_which_drink();
        let Some(Event::Asks {
            state: State::Waiting {
                wants, text, choices, ..
            },
            ..
        }) = read(&input)
        else {
            panic!("it asks");
        };
        assert_eq!((wants, text.as_str()), (Wants::Answer, "Tea or coffee?"));
        assert_eq!(choices, ["Tea", "Coffee"]);
        let chosen = decision(&input, &Reply::Choice(1));
        assert_eq!(chosen["behavior"], "allow");
        assert_eq!(
            chosen["updatedInput"]["answers"],
            json!({ "Tea or coffee?": "Coffee" })
        );
        let typed = decision(&input, &Reply::Text("water".into()));
        assert_eq!(
            typed["updatedInput"]["answers"],
            json!({ "Tea or coffee?": "water" })
        );
        assert_eq!(answer(&input, &Reply::Choice(2)), None);
        assert_eq!(answer(&input, &Reply::Allow(true)), None);
    }

    #[test]
    fn leave_is_asked_for_the_whole_command() {
        let input = asked_to_run();
        let Some(Event::Asks {
            state: State::Waiting { wants, text, .. },
            ..
        }) = read(&input)
        else {
            panic!("it asks");
        };
        assert_eq!(
            (wants, text.as_str()),
            (Wants::Permission, "Bash: echo hello > made.txt")
        );
        assert_eq!(
            decision(&input, &Reply::Allow(true)),
            json!({ "behavior": "allow" })
        );
        assert_eq!(decision(&input, &Reply::Allow(false))["behavior"], "deny");
        assert_eq!(
            decision(&input, &Reply::Text("use printf".into())),
            json!({ "behavior": "deny", "message": "use printf" })
        );
        assert_eq!(answer(&input, &Reply::Choice(0)), None);
    }

    #[test]
    fn the_end_of_a_tool_is_matched_with_its_question() {
        for asked in [asked_to_run(), asked_which_drink()] {
            let mut ended = asked.clone();
            ended["hook_event_name"] = json!("PostToolUse");
            if ended["tool_name"] == QUESTION {
                ended["tool_input"]["answers"] = json!({ "Tea or coffee?": "Tea" });
            }
            let Some(Event::Works { after: Some(after) }) = read(&ended) else {
                panic!("it works");
            };
            assert_eq!(after, subject(&asked));
        }
    }

    #[test]
    fn the_end_of_a_turn_says_how() {
        let stop = json!({ "hook_event_name": "Stop", "last_assistant_message": "You chose coffee." });
        assert!(
            matches!(read(&stop), Some(Event::Is(State::Done { said: Some(said), .. })) if said == "You chose coffee.")
        );
        let told =
            |kind: &str| read(&json!({ "hook_event_name": "Notification", "notification_type": kind }));
        assert_eq!(told("idle_prompt"), Some(Event::Idles));
        assert_eq!(told("permission_prompt"), None);
    }
}
