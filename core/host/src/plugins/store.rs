//! Which plugins there are: those AgentTerm comes with, and those the user installed. And the
//! market, a list on the web of what could be installed.

use std::{
    cmp::Ordering,
    collections::BTreeSet,
    fs, io,
    path::{Path, PathBuf},
};

use agentterm_plugin::{Files, Manifest, Needs, Run};
use agentterm_protocol::ui::PluginInfo;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use super::{Code, Included, runner, wasm};
use crate::files;

const LARGEST_PLUGIN: u64 = 16 * 1024 * 1024;

/// What the user decided. Kept in `plugins.json`.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
struct Choices {
    off: BTreeSet<String>,
    /// Those AgentTerm comes with that the user removed.
    removed: BTreeSet<String>,
    /// Where the market's list is, instead of AgentTerm's own.
    market: Option<String>,
}

pub struct Store {
    /// `plugins`, in the host's folder.
    folder: PathBuf,
    choices: Choices,
    market: Option<String>,
    included: Vec<(Manifest, Included)>,
}

/// A plugin that is there.
#[derive(Clone)]
pub struct Found {
    pub manifest: Manifest,
    pub is_on: bool,
    pub is_included: bool,
    /// `None` for one AgentTerm comes with.
    file: Option<PathBuf>,
}

/// What the user is asked about before it is installed.
pub struct Offer {
    pub manifest: Manifest,
    pub sha256: String,
    /// `None` for one that AgentTerm comes with: only the choice to remove it is taken back.
    bytes: Option<Vec<u8>>,
}

#[derive(Deserialize)]
struct Market {
    plugins: Vec<serde_json::Value>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Listed {
    id: String,
    name: String,
    version: String,
    #[serde(default)]
    description: String,
    #[serde(default)]
    needs: Needs,
    /// Beside the list, or a whole address.
    file: String,
    sha256: String,
}

impl Store {
    pub fn load(folder: &Path, market: Option<String>, included: Vec<Included>) -> io::Result<Self> {
        let invalid = |problem: String| io::Error::new(io::ErrorKind::InvalidData, problem);
        let choices = match fs::read(folder.join("plugins.json")) {
            Ok(json) => {
                serde_json::from_slice(&json).map_err(|error| invalid(format!("plugins.json: {error}")))?
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => Choices::default(),
            Err(error) => return Err(error),
        };
        let included = included
            .into_iter()
            .map(|one| Ok((one.manifest().map_err(invalid)?, one)))
            .collect::<io::Result<_>>()?;
        Ok(Self {
            folder: folder.join("plugins"),
            choices,
            market,
            included,
        })
    }

    /// Of what is there twice, the newer: an update may come before the next release, or after it.
    pub fn all(&self) -> Vec<Found> {
        let is_on = |id: &str| !self.choices.off.contains(id);
        let mut found: Vec<Found> = self
            .included
            .iter()
            .filter(|(manifest, _)| !self.choices.removed.contains(&manifest.id))
            .map(|(manifest, _)| Found {
                manifest: manifest.clone(),
                is_on: is_on(&manifest.id),
                is_included: true,
                file: None,
            })
            .collect();
        for file in self.installed() {
            let read = fs::read(&file).map_err(|error| error.to_string());
            let manifest = match read.and_then(|bytes| manifest_of(&bytes)) {
                Ok(manifest) if file.file_stem().is_some_and(|name| *name == *manifest.id) => manifest,
                Ok(_) => continue,
                Err(reason) => {
                    eprintln!("agenttermd: {}: {reason}", file.display());
                    continue;
                }
            };
            let known = found.iter().position(|one| one.manifest.id == manifest.id);
            let one = Found {
                is_on: is_on(&manifest.id),
                is_included: self.included.iter().any(|(own, _)| own.id == manifest.id),
                manifest,
                file: Some(file),
            };
            match known {
                Some(index) if is_newer(&one.manifest.version, &found[index].manifest.version) => {
                    found[index] = one;
                }
                Some(_) => {}
                None => found.push(one),
            }
        }
        found
    }

    fn installed(&self) -> Vec<PathBuf> {
        let entries = fs::read_dir(&self.folder).into_iter().flatten().flatten();
        let mut files: Vec<PathBuf> = entries
            .map(|entry| entry.path())
            .filter(|file| file.extension().is_some_and(|ending| ending == "wasm"))
            .collect();
        files.sort();
        files
    }

    pub fn code(&self, one: &Found) -> Result<Code, String> {
        if let Some(file) = &one.file {
            return fs::read(file).map(Code::Wasm).map_err(|error| error.to_string());
        }
        self.included
            .iter()
            .find(|(manifest, _)| manifest.id == one.manifest.id)
            .map(|(_, included)| included.code())
            .ok_or_else(|| "It is not there any more.".into())
    }

    /// Where a plugin keeps what is its own. It stays when the plugin is removed, for the day it
    /// comes back.
    pub fn folder_of(&self, id: &str) -> PathBuf {
        self.folder.join(id)
    }

    pub fn switch(&mut self, id: &str, is_on: bool) -> io::Result<()> {
        if is_on {
            self.choices.off.remove(id);
        } else {
            self.choices.off.insert(id.to_owned());
        }
        self.save()
    }

    pub fn remove(&mut self, id: &str) -> io::Result<()> {
        let file = self.folder.join(format!("{id}.wasm"));
        if self.installed().contains(&file) {
            fs::remove_file(file)?;
        }
        if self.included.iter().any(|(manifest, _)| manifest.id == id) {
            self.choices.removed.insert(id.to_owned());
        }
        self.choices.off.remove(id);
        self.save()
    }

    pub fn install(&mut self, offer: &Offer) -> io::Result<()> {
        let id = &offer.manifest.id;
        if let Some(bytes) = &offer.bytes {
            files::write(&self.folder.join(format!("{id}.wasm")), bytes)?;
        }
        self.choices.removed.remove(id);
        self.choices.off.remove(id);
        self.save()
    }

    fn save(&self) -> io::Result<()> {
        let json = serde_json::to_vec_pretty(&self.choices)?;
        // Beside the folder, not in it: that holds only plugins.
        files::write(&self.folder.with_file_name("plugins.json"), &json)
    }

    /// What was removed, to be put back.
    pub fn removed(&self) -> Vec<PluginInfo> {
        let is_removed = |(manifest, _): &&(Manifest, Included)| self.choices.removed.contains(&manifest.id);
        let removed = self.included.iter().filter(is_removed);
        removed
            .map(|(manifest, _)| PluginInfo {
                is_included: true,
                ..about(manifest)
            })
            .collect()
    }

    pub fn put_back(&self, id: &str) -> Option<Offer> {
        let (manifest, _) = self
            .included
            .iter()
            .find(|(manifest, _)| manifest.id == id && self.choices.removed.contains(id))?;
        Some(Offer {
            manifest: manifest.clone(),
            sha256: format!("included:{id}"),
            bytes: None,
        })
    }

    pub fn market(&self) -> Option<String> {
        self.choices.market.clone().or_else(|| self.market.clone())
    }
}

/// `1.10` is newer than `1.9`.
pub fn is_newer(version: &str, than: &str) -> bool {
    let numbers = |version: &str| -> Vec<u64> {
        let plain = version.split(['-', '+']).next().unwrap_or_default();
        plain.split('.').map(|part| part.parse().unwrap_or(0)).collect()
    };
    numbers(version).cmp(&numbers(than)) == Ordering::Greater
}

pub fn manifest_of(file: &[u8]) -> Result<Manifest, String> {
    Manifest::read(&wasm::manifest(file)?)
}

pub fn offer(bytes: Vec<u8>) -> Result<Offer, String> {
    Ok(Offer {
        manifest: manifest_of(&bytes)?,
        sha256: sha256(&bytes),
        bytes: Some(bytes),
    })
}

/// A file the user chose.
pub fn offer_file(file: &Path) -> Result<Offer, String> {
    let about = fs::metadata(file).map_err(|error| error.to_string())?;
    if about.len() > LARGEST_PLUGIN {
        return Err("This file is too large to be a plugin.".into());
    }
    offer(fs::read(file).map_err(|error| error.to_string())?)
}

/// What a market lists for the file. `address` is where it will be: beside the list, or with https.
pub fn entry(file: &Path, address: &str) -> Result<serde_json::Value, String> {
    let Offer { manifest, sha256, .. } = offer_file(file)?;
    Ok(serde_json::json!({
        "id": manifest.id,
        "name": manifest.name,
        "version": manifest.version,
        "description": manifest.description,
        "needs": manifest.needs,
        "file": address,
        "sha256": sha256,
    }))
}

fn sha256(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

/// Reads the market's list. One of its plugins that this release cannot read is left out.
pub fn list(market: &str) -> Result<Vec<Listed>, String> {
    let bytes = fetch(market)?;
    let market: Market =
        serde_json::from_slice(&bytes).map_err(|_| "The market's list cannot be read.".to_owned())?;
    let plugins = market.plugins.into_iter();
    Ok(plugins
        .filter_map(|one| serde_json::from_value(one).ok())
        .collect())
}

/// Gets a plugin of the list, and makes sure it is the one that was listed.
pub fn offer_listed(market: &str, id: &str) -> Result<Offer, String> {
    let listed = list(market)?
        .into_iter()
        .find(|one| one.id == id)
        .ok_or("The market does not have this plugin any more.")?;
    let bytes = fetch(&beside(market, &listed.file))?;
    if !sha256(&bytes).eq_ignore_ascii_case(&listed.sha256) {
        return Err("What was downloaded is not what the market lists. Nothing was installed.".into());
    }
    let offer = offer(bytes)?;
    if offer.manifest.id != listed.id {
        return Err("The market lists another plugin under this name. Nothing was installed.".into());
    }
    Ok(offer)
}

fn beside(list: &str, file: &str) -> String {
    if file.starts_with("https://") {
        return file.to_owned();
    }
    let folder = list.rfind(['/', '\\']).map_or("", |end| &list[..=end]);
    format!("{folder}{file}")
}

/// With `curl`, which Windows, macOS and nearly every Linux have: the host needs no TLS of its own
/// for this. A list of one's own may be a file.
fn fetch(address: &str) -> Result<Vec<u8>, String> {
    if !address.contains("://") {
        return fs::read(address).map_err(|error| format!("The market cannot be read: {error}"));
    }
    if !address.starts_with("https://") {
        return Err("A market has to be reached with https.".into());
    }
    let part = std::env::temp_dir().join(format!("agentterm-{}.part", sha256(address.as_bytes())));
    let args = [
        "--fail",
        "--silent",
        "--show-error",
        "--location",
        "--proto",
        "=https",
        "--max-time",
        "60",
        "--max-filesize",
        &LARGEST_PLUGIN.to_string(),
        "--output",
        &part.to_string_lossy(),
        "--",
        address,
    ]
    .map(str::to_owned)
    .to_vec();
    let run = Run {
        program: "curl".into(),
        args,
        ..Run::default()
    };
    let output = runner::run(run)?;
    if !output.is_ok() {
        _ = fs::remove_file(&part);
        return Err(format!("The market cannot be reached. {}", output.stderr.trim()));
    }
    let bytes = fs::read(&part).map_err(|error| error.to_string());
    _ = fs::remove_file(&part);
    bytes
}

impl Listed {
    pub fn info(&self) -> PluginInfo {
        PluginInfo {
            id: self.id.clone(),
            name: self.name.clone(),
            version: self.version.clone(),
            description: self.description.clone(),
            may: in_words(&self.needs),
            sha256: self.sha256.clone(),
            ..PluginInfo::default()
        }
    }
}

pub fn about(manifest: &Manifest) -> PluginInfo {
    PluginInfo {
        id: manifest.id.clone(),
        name: manifest.name.clone(),
        version: manifest.version.clone(),
        description: manifest.description.clone(),
        may: in_words(&manifest.needs),
        ..PluginInfo::default()
    }
}

/// What a plugin may do, as the user is asked about it.
fn in_words(needs: &Needs) -> Vec<String> {
    let mut words = Vec::new();
    if !needs.run.is_empty() {
        words.push(format!(
            "Run {} on this computer, with all that can do",
            needs.run.join(", ")
        ));
    }
    match needs.files {
        Some(Files::Read) => words.push("Read your files".into()),
        Some(Files::Write) => words.push("Read and change your files".into()),
        None => {}
    }
    if needs.sessions {
        words.push("Start sessions, and type in all of them".into());
    }
    if !needs.commands.is_empty() {
        words.push(format!(
            "Set up sessions that run {}, see what you type there, and type there",
            needs.commands.join(", ")
        ));
    }
    if needs.network {
        words.push("Let paired devices reach this computer".into());
    }
    words
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn versions_are_numbers() {
        assert!(is_newer("1.10.0", "1.9"));
        assert!(is_newer("0.2", "0.1.9"));
        assert!(!is_newer("1.0", "1.0") && !is_newer("0.9", "1.0-beta"));
    }

    #[test]
    fn a_file_is_looked_for_beside_the_list() {
        assert_eq!(
            beside("https://a.b/c/index.json", "x-1.wasm"),
            "https://a.b/c/x-1.wasm"
        );
        assert_eq!(beside("https://a.b/i.json", "https://d.e/x"), "https://d.e/x");
    }

    #[test]
    fn what_is_not_a_plugin_is_said_to_be_none() {
        assert!(offer(b"MZ not one".to_vec()).is_err());
        // A module, but nobody's plugin.
        let reason = offer(b"\0asm\x01\0\0\0".to_vec()).err().unwrap();
        assert!(reason.contains("not an AgentTerm plugin"), "{reason}");
    }
}
