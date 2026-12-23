//! Who may talk to the host: this computer, and devices that were paired with it.

use std::{
    fs, io,
    path::PathBuf,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use agentterm_protocol::{DeviceInfo, DeviceKind};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::files;

const CODE_LIFETIME: Duration = Duration::from_secs(5 * 60);
const LONGEST_NAME: usize = 60;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Identity {
    /// This computer's own programs. Only these pair and remove devices.
    Local,
    Device(String),
}

/// Only the SHA-256 of a token is kept: the file cannot be used to connect.
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Record {
    id: String,
    name: String,
    token_hash: String,
    paired_at: f64,
    #[serde(default)]
    last_seen_at: Option<f64>,
    #[serde(default)]
    kind: Option<DeviceKind>,
}

struct Code {
    value: String,
    expires_at: SystemTime,
}

pub struct Devices {
    local_token: String,
    file: PathBuf,
    records: Vec<Record>,
    code: Option<Code>,
}

impl Devices {
    /// Reads the host's folder, making the computer's own token when there is none yet.
    pub fn load(folder: &std::path::Path) -> io::Result<Self> {
        let token_file = folder.join("token");
        let local_token = match fs::read_to_string(&token_file) {
            Ok(token) if !token.trim().is_empty() => token.trim().to_owned(),
            Ok(_) => new_local_token(&token_file)?,
            Err(error) if error.kind() == io::ErrorKind::NotFound => new_local_token(&token_file)?,
            Err(error) => return Err(error),
        };
        let file = folder.join("devices.json");
        let records = match fs::read(&file) {
            // A file that cannot be read is an error, not an empty list to be written over.
            Ok(json) => serde_json::from_slice(&json).map_err(|error| {
                io::Error::new(io::ErrorKind::InvalidData, format!("{}: {error}", file.display()))
            })?,
            Err(error) if error.kind() == io::ErrorKind::NotFound => Vec::new(),
            Err(error) => return Err(error),
        };
        Ok(Self {
            local_token,
            file,
            records,
            code: None,
        })
    }

    /// A new code, good once and for five minutes. Any earlier one is good no more.
    pub fn new_code(&mut self) -> io::Result<(String, f64)> {
        let value = random_token()?;
        let expires_at = SystemTime::now() + CODE_LIFETIME;
        self.code = Some(Code {
            value: value.clone(),
            expires_at,
        });
        Ok((value, seconds(expires_at)))
    }

    pub fn cancel_code(&mut self) {
        self.code = None;
    }

    /// Trades a code for a device of its own and its token.
    pub fn pair(
        &mut self,
        code: &str,
        name: &str,
        kind: Option<DeviceKind>,
    ) -> io::Result<Option<(String, String)>> {
        let valid = |known: &mut Code| SystemTime::now() < known.expires_at && same(code, &known.value);
        if self.code.take_if(valid).is_none() {
            return Ok(None);
        }
        let (id, token) = (random_token()?, random_token()?);
        let name: String = name
            .trim()
            .chars()
            .filter(|c| !c.is_control())
            .take(LONGEST_NAME)
            .collect();
        self.records.push(Record {
            id: id.clone(),
            name: if name.is_empty() { "A device".into() } else { name },
            token_hash: hash(&token),
            paired_at: seconds(SystemTime::now()),
            last_seen_at: None,
            kind,
        });
        self.save()?;
        Ok(Some((id, token)))
    }

    /// The computer's own token is good only from the computer itself.
    pub fn identify(&mut self, token: &str, is_local: bool, kind: Option<DeviceKind>) -> Option<Identity> {
        if is_local && same(token, &self.local_token) {
            return Some(Identity::Local);
        }
        let hash = hash(token);
        let record = self
            .records
            .iter_mut()
            .find(|record| same(&record.token_hash, &hash))?;
        record.last_seen_at = Some(seconds(SystemTime::now()));
        record.kind = kind.or(record.kind);
        let id = record.id.clone();
        // When it was last seen is only shown; a device is not turned away because of it.
        if let Err(error) = self.save() {
            eprintln!("agenttermd: the paired devices could not be saved: {error}");
        }
        Some(Identity::Device(id))
    }

    pub fn remove(&mut self, id: &str) -> io::Result<bool> {
        let before = self.records.len();
        self.records.retain(|record| record.id != id);
        if self.records.len() == before {
            return Ok(false);
        }
        self.save()?;
        Ok(true)
    }

    pub fn list(&self, is_connected: impl Fn(&str) -> bool) -> Vec<DeviceInfo> {
        let info = |record: &Record| DeviceInfo {
            id: record.id.clone(),
            name: record.name.clone(),
            paired_at: record.paired_at,
            last_seen_at: record.last_seen_at,
            is_connected: is_connected(&record.id),
            kind: record.kind,
        };
        self.records.iter().map(info).collect()
    }

    fn save(&self) -> io::Result<()> {
        files::write(&self.file, &serde_json::to_vec_pretty(&self.records)?)
    }
}

fn new_local_token(file: &std::path::Path) -> io::Result<String> {
    let token = random_token()?;
    files::write(file, token.as_bytes())?;
    Ok(token)
}

pub fn random_token() -> io::Result<String> {
    let mut bytes = [0; 32];
    getrandom::fill(&mut bytes).map_err(|error| io::Error::other(error.to_string()))?;
    Ok(URL_SAFE_NO_PAD.encode(bytes))
}

fn hash(token: &str) -> String {
    Sha256::digest(token)
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

/// Takes as long wherever the first difference is.
fn same(a: &str, b: &str) -> bool {
    a.len() == b.len()
        && a.bytes()
            .zip(b.bytes())
            .fold(0, |difference, (a, b)| difference | (a ^ b))
            == 0
}

pub fn seconds(time: SystemTime) -> f64 {
    time.duration_since(UNIX_EPOCH).unwrap_or_default().as_secs_f64()
}
