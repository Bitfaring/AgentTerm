use std::collections::BTreeSet;

use serde::{Deserialize, Serialize};

/// The core's own feature. A client that names no features at all is AgentTerm 0.15.2 or earlier.
pub const TERMINAL: &str = "terminal";

/// The names of what one side can do, said once by each side when it connects.
///
/// This takes the place of a protocol version. A name is never given a second meaning: a change the
/// other side could not live with is a new name (`git.2`) offered beside the old one, so it touches
/// one plugin and nothing else.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct Features(BTreeSet<String>);

impl Features {
    pub fn new<S: Into<String>>(names: impl IntoIterator<Item = S>) -> Self {
        Self(names.into_iter().map(Into::into).collect())
    }

    pub fn add(&mut self, name: impl Into<String>) {
        self.0.insert(name.into());
    }

    pub fn has(&self, name: &str) -> bool {
        self.0.contains(name)
    }

    /// What both sides can do.
    pub fn shared_with(&self, other: &Self) -> Self {
        Self(self.0.intersection(&other.0).cloned().collect())
    }

    pub fn iter(&self) -> impl Iterator<Item = &str> {
        self.0.iter().map(String::as_str)
    }
}
