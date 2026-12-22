//! What a released app sends must be read by every later release. A folder of samples is added with
//! each release and never edited: a red test here is a change that would break an installed app.

use std::{fs, path::Path};

use agentterm_protocol::{ClientMessage, DeviceKind, Features, HostMessage, ServerMessage, TERMINAL};
use serde_json::{Value, json};

fn samples(file: &str) -> Vec<(String, String)> {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/samples");
    let mut found = Vec::new();
    for release in fs::read_dir(root).expect("the samples are in the repository") {
        let release = release.unwrap();
        let text = fs::read_to_string(release.path().join(file)).unwrap();
        let name = release.file_name().into_string().unwrap();
        found.extend(text.lines().map(|line| (name.clone(), line.to_owned())));
    }
    assert!(!found.is_empty());
    found
}

/// Everything the sample holds is still in what is written back.
fn contains(whole: &Value, part: &Value) -> bool {
    match (whole, part) {
        (Value::Object(whole), Value::Object(part)) => part
            .iter()
            .all(|(key, value)| whole.get(key).is_some_and(|found| contains(found, value))),
        (Value::Array(whole), Value::Array(part)) => {
            whole.len() == part.len() && whole.iter().zip(part).all(|(a, b)| contains(a, b))
        }
        (Value::Number(whole), Value::Number(part)) => whole.as_f64() == part.as_f64(),
        _ => whole == part,
    }
}

#[test]
fn every_released_client_is_still_read() {
    for (release, line) in samples("client.jsonl") {
        let message = ClientMessage::decode(line.as_bytes()).unwrap_or_else(|_| panic!("{release}: {line}"));
        assert!(
            !matches!(message, ClientMessage::Other { .. }),
            "{release}: no longer known: {line}"
        );
        let written: Value = serde_json::from_slice(&message.encode()).unwrap();
        assert!(
            contains(&written, &serde_json::from_str(&line).unwrap()),
            "{release}: {line} became {written}"
        );
    }
}

#[test]
fn every_released_host_is_still_read() {
    for (release, line) in samples("host.jsonl") {
        let Ok(HostMessage::Core(message)) = ServerMessage::decode(line.as_bytes()) else {
            panic!("{release}: no longer read: {line}")
        };
        let mut sample: Value = serde_json::from_str(&line).unwrap();
        // Said by the Mac's host only, and read by nobody here.
        if let Some(welcome) = sample.get_mut("welcome").and_then(Value::as_object_mut) {
            welcome.remove("revision");
        }
        let written: Value = serde_json::from_slice(&message.encode()).unwrap();
        assert!(contains(&written, &sample), "{release}: {line} became {written}");
    }
}

#[test]
fn what_a_later_release_adds_is_ignored() {
    let hello = br#"{"hello":{"token":"t","client":"x","kind":"glasses","colour":"red","features":["terminal","git.9"]}}"#;
    let Ok(ClientMessage::Hello { kind, features, .. }) = ClientMessage::decode(hello) else {
        panic!()
    };
    assert_eq!(kind, Some(DeviceKind::Other));
    let ours = Features::new([TERMINAL, "git"]);
    assert_eq!(ours.shared_with(&features.unwrap()), Features::new([TERMINAL]));

    let unknown = ClientMessage::decode(br#"{"teleport":{"to":"moon"}}"#).unwrap();
    assert_eq!(
        unknown,
        ClientMessage::Other {
            name: "teleport".into(),
            body: json!({"to": "moon"})
        }
    );
    let unknown = ServerMessage::decode(br#"{"teleported":{}}"#).unwrap();
    assert_eq!(
        unknown,
        HostMessage::Other {
            name: "teleported".into(),
            body: json!({})
        }
    );
}

#[test]
fn a_message_that_cannot_be_read_says_its_name_and_nothing_more() {
    let malformed = ClientMessage::decode(br#"{"attach":{"session":"secret"}}"#).unwrap_err();
    assert_eq!(malformed.name.as_deref(), Some("attach"));
    for bad in [&b"[]"[..], b"{}", br#"{"list":{},"kill":{}}"#, b"\xff", b""] {
        assert_eq!(ClientMessage::decode(bad).unwrap_err().name, None);
    }
}
