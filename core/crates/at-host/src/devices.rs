//! The paired devices (DESIGN section 9): the host keeps only the SHA-256 of each device's token,
//! with its name, kind and when it last connected.
//!
//! Kept in a small text file, one device a line, fields separated by tabs, so it needs no
//! serializer and can be read by eye: `hash  kind  paired-at  last-seen  name`.

use std::fs;
use std::io::{self, Read};
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

use crate::sha256;

/// How many random bytes a token is made of.
const TOKEN_BYTES: usize = 32;
const PAIRING_CODE_DIGITS: u32 = 6;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Device {
    /// The SHA-256 of the device's token, in hex.
    pub token_hash: String,
    pub name: String,
    pub kind: String,
    /// Unix seconds.
    pub paired_at: u64,
    /// Unix seconds; 0 for never.
    pub last_seen: u64,
}

pub struct DeviceStore {
    path: PathBuf,
    devices: Vec<Device>,
}

pub fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|elapsed| elapsed.as_secs())
        .unwrap_or(0)
}

/// Random bytes from the system.
pub fn random_bytes(out: &mut [u8]) -> io::Result<()> {
    fs::File::open("/dev/urandom")?.read_exact(out)
}

/// A new device token, in hex.
pub fn new_token() -> io::Result<String> {
    let mut bytes = [0u8; TOKEN_BYTES];
    random_bytes(&mut bytes)?;
    Ok(sha256::hex(&bytes))
}

/// A pairing code of six digits.
pub fn new_pairing_code() -> io::Result<String> {
    let mut bytes = [0u8; 8];
    random_bytes(&mut bytes)?;
    let modulus = 10u64.pow(PAIRING_CODE_DIGITS);
    // The bias of u64 % 10^6 is below one in 10^13: nothing to correct.
    Ok(format!(
        "{:0width$}",
        u64::from_le_bytes(bytes) % modulus,
        width = PAIRING_CODE_DIGITS as usize
    ))
}

pub fn hash_token(token: &str) -> String {
    sha256::hex(&sha256::digest(token.as_bytes()))
}

/// Compares in time that does not depend on where the two differ.
pub fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

/// Tabs and line ends cannot be part of a field.
fn clean(field: &str) -> String {
    field
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect::<String>()
        .trim()
        .to_owned()
}

impl DeviceStore {
    /// Reads the file at `path`; a missing file is no devices.
    pub fn open(path: PathBuf) -> io::Result<Self> {
        let text = match fs::read_to_string(&path) {
            Ok(text) => text,
            Err(error) if error.kind() == io::ErrorKind::NotFound => String::new(),
            Err(error) => return Err(error),
        };
        let devices = text
            .lines()
            .filter_map(|line| {
                let mut fields = line.splitn(5, '\t');
                Some(Device {
                    token_hash: fields.next()?.to_owned(),
                    kind: fields.next()?.to_owned(),
                    paired_at: fields.next()?.parse().ok()?,
                    last_seen: fields.next()?.parse().ok()?,
                    name: fields.next()?.to_owned(),
                })
            })
            .collect();
        Ok(Self { path, devices })
    }

    pub fn devices(&self) -> &[Device] {
        &self.devices
    }

    fn save(&self) -> io::Result<()> {
        if let Some(folder) = self.path.parent() {
            fs::create_dir_all(folder)?;
        }
        let mut text = String::new();
        for device in &self.devices {
            text.push_str(&format!(
                "{}\t{}\t{}\t{}\t{}\n",
                device.token_hash, device.kind, device.paired_at, device.last_seen, device.name
            ));
        }
        // Written aside and renamed, so a crash never leaves half a file.
        let partial = self.path.with_extension("partial");
        fs::write(&partial, text)?;
        set_private(&partial)?;
        fs::rename(&partial, &self.path)
    }

    /// Adds a device and returns its token, which only the device keeps.
    pub fn pair(&mut self, name: &str, kind: &str) -> io::Result<String> {
        let token = new_token()?;
        let now = now();
        self.devices.push(Device {
            token_hash: hash_token(&token),
            name: clean(name),
            kind: clean(kind),
            paired_at: now,
            last_seen: now,
        });
        self.save()?;
        Ok(token)
    }

    /// The device a token belongs to, which is then marked seen now.
    pub fn sign_in(&mut self, token: &str) -> Option<Device> {
        let hash = hash_token(token);
        // Every stored hash is compared, whether or not one matched already.
        let mut found = None;
        for (index, device) in self.devices.iter().enumerate() {
            if constant_time_eq(device.token_hash.as_bytes(), hash.as_bytes()) {
                found = Some(index);
            }
        }
        let index = found?;
        self.devices[index].last_seen = now();
        if let Err(error) = self.save() {
            eprintln!("at-host: could not save when a device was last seen: {error}");
        }
        Some(self.devices[index].clone())
    }

    /// Removes a device by its token's hash; false when there is none.
    pub fn remove(&mut self, token_hash: &str) -> io::Result<bool> {
        let before = self.devices.len();
        self.devices
            .retain(|device| device.token_hash != token_hash);
        if self.devices.len() == before {
            return Ok(false);
        }
        self.save()?;
        Ok(true)
    }
}

/// Only the user may read the file: it says which devices can reach the shell.
fn set_private(path: &std::path::Path) -> io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    fs::set_permissions(path, fs::Permissions::from_mode(0o600))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_path(name: &str) -> PathBuf {
        let folder =
            std::env::temp_dir().join(format!("at-host-test-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&folder);
        folder.join("devices.tsv")
    }

    #[test]
    fn a_paired_device_signs_in_and_survives_a_restart() {
        let path = temp_path("pair");
        let mut store = DeviceStore::open(path.clone()).unwrap();
        let token = store.pair("iPhone của\tMạnh", "iphone").unwrap();
        assert_eq!(token.len(), 64);
        assert!(store.sign_in("not the token").is_none());

        let mut again = DeviceStore::open(path.clone()).unwrap();
        let device = again.sign_in(&token).expect("signs in after a restart");
        assert_eq!(device.name, "iPhone của Mạnh");
        assert_eq!(device.kind, "iphone");
        // The token itself is never written down.
        assert!(!fs::read_to_string(&path).unwrap().contains(&token));

        assert!(again.remove(&device.token_hash).unwrap());
        assert!(again.sign_in(&token).is_none());
    }

    #[test]
    fn pairing_codes_are_six_digits() {
        for _ in 0..20 {
            let code = new_pairing_code().unwrap();
            assert_eq!(code.len(), 6);
            assert!(code.bytes().all(|b| b.is_ascii_digit()));
        }
    }
}
