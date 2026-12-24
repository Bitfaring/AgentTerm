//! What the computer's owner has chosen: how shells start, and whether the computer stays awake
//! for them.

use std::{fs, io, path::PathBuf};

use agentterm_protocol::{HostSettings, SettingsChange};
use serde::{Deserialize, Serialize};

use crate::{awake, files, shell::Shell};

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Chosen {
    /// By its name. The usual one when empty, or when it is no longer there.
    shell: String,
    startup: String,
    keep_awake: bool,
}

pub fn find<'a>(shells: &'a [Shell], name: &str) -> io::Result<&'a Shell> {
    let found = shells.iter().find(|shell| shell.name == name);
    found.ok_or_else(|| io::Error::other(format!("there is no shell called “{name}”")))
}

pub struct Settings {
    file: PathBuf,
    chosen: Chosen,
}

impl Settings {
    pub fn load(folder: &std::path::Path) -> Self {
        let file = folder.join("settings.json");
        let read = match fs::read(&file) {
            Ok(json) => serde_json::from_slice(&json).map_err(io::Error::from),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(Chosen::default()),
            Err(error) => Err(error),
        };
        // A host without them is still a host.
        let chosen = read.unwrap_or_else(|error| {
            eprintln!("agenttermd: {} is not used: {error}", file.display());
            Chosen::default()
        });
        Self { file, chosen }
    }

    /// Nothing is other than before when it fails.
    pub fn change(&mut self, change: SettingsChange, shells: &[Shell]) -> io::Result<()> {
        let mut chosen = self.chosen.clone();
        if let Some(shell) = change.shell {
            find(shells, &shell)?;
            chosen.shell = shell;
        }
        chosen.startup = change.startup.unwrap_or(chosen.startup);
        chosen.keep_awake = change.keep_awake.unwrap_or(chosen.keep_awake);
        files::write(&self.file, &serde_json::to_vec_pretty(&chosen)?)?;
        self.chosen = chosen;
        Ok(())
    }

    /// The shell to type in. There is always one: the first of them.
    pub fn shell<'a>(&self, shells: &'a [Shell]) -> &'a Shell {
        let chosen = shells.iter().find(|shell| shell.name == self.chosen.shell);
        chosen.unwrap_or(&shells[0])
    }

    /// What is typed in a new shell: each line with Return.
    pub fn startup(&self) -> Option<String> {
        let lines = self.chosen.startup.lines().map(str::trim_end);
        let typed: String = lines
            .filter(|line| !line.is_empty())
            .map(|line| format!("{line}\r"))
            .collect();
        (!typed.is_empty()).then_some(typed)
    }

    pub fn keeps_awake(&self) -> bool {
        self.chosen.keep_awake
    }

    pub fn told(&self, shells: &[Shell]) -> HostSettings {
        HostSettings {
            shell: self.shell(shells).name.clone(),
            shells: shells.iter().map(|shell| shell.name.clone()).collect(),
            startup: self.chosen.startup.clone(),
            keep_awake: awake::is_known().then_some(self.chosen.keep_awake),
        }
    }
}
