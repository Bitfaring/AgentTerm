use agentterm_protocol::ui::View;
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// The section of the file that holds the manifest, so that it is read without running anything.
pub const SECTION: &str = "agentterm.manifest";

/// `plugin.json`: what a plugin is, and what it asks to be allowed.
#[derive(Clone, Debug, PartialEq, Deserialize)]
pub struct Manifest {
    /// Small letters, digits and `-`. It never changes.
    pub id: String,
    pub name: String,
    pub version: String,
    #[serde(default)]
    pub description: String,
    /// What it may do. Everything else is refused.
    #[serde(default)]
    pub needs: Needs,
    #[serde(default)]
    pub views: Vec<View>,
    /// The subjects it hears of from other plugins.
    #[serde(default)]
    pub hears: Vec<String>,
}

/// One that is not known here is not ignored: a plugin that asks for more than this release can
/// give would not work, and its user would not be told what it asks for.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Needs {
    /// Commands whose sessions are its own: it prepares how they start, sees what is typed in
    /// them, and can type there itself.
    pub commands: Vec<String>,
    /// Programs it can run, by the names a shell finds them by.
    pub run: Vec<String>,
    /// The user's files: to read them, or to write them too.
    pub files: Option<Files>,
    /// Every session: it can type in them and start others.
    pub sessions: bool,
    /// Letting paired devices reach this computer, at an address it says.
    pub network: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Files {
    Read,
    Write,
}

impl Manifest {
    pub fn read(json: &[u8]) -> Result<Self, String> {
        let json: Value = serde_json::from_slice(json).map_err(|_| "Its manifest cannot be read.")?;
        serde_json::from_value::<Needs>(
            json.get("needs")
                .cloned()
                .unwrap_or(Value::Object(Default::default())),
        )
        .map_err(|_| "It asks for something this AgentTerm does not have. A newer one may.")?;
        let manifest: Self =
            serde_json::from_value(json).map_err(|error| format!("Its manifest cannot be read: {error}"))?;
        let is_id = |id: &str| {
            let is_fit = |c: char| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-';
            (1..=40).contains(&id.len()) && id.chars().all(is_fit) && !id.starts_with('-')
        };
        if !is_id(&manifest.id) || !manifest.views.iter().all(|view| is_id(&view.id)) {
            return Err("Its manifest has an id that is not one.".into());
        }
        if manifest.name.trim().is_empty() || manifest.version.trim().is_empty() {
            return Err("Its manifest has no name or no version.".into());
        }
        Ok(manifest)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_plugin_that_asks_for_what_is_not_known_is_refused() {
        let read = |needs: &str| {
            Manifest::read(
                format!(r#"{{"id":"a","name":"A","version":"1","new":1,"needs":{needs}}}"#).as_bytes(),
            )
        };
        assert_eq!(read(r#"{"run":["git"]}"#).unwrap().needs.run, ["git"]);
        assert!(read(r#"{"camera":true}"#).unwrap_err().contains("newer"));
    }

    #[test]
    fn an_id_is_good_for_the_name_of_a_file() {
        for id in ["", "../a", "A", "a/b", "-a", "a.b"] {
            let json = format!(r#"{{"id":"{id}","name":"A","version":"1"}}"#);
            assert!(Manifest::read(json.as_bytes()).is_err(), "{id}");
        }
    }
}
