//! Whether the host starts when the user signs in to Windows, so that a phone reaches the computer
//! after a restart: an entry among the user's own programs that do.

use std::{env, io};

use agentterm_protocol::Channel;
use windows::{
    Win32::{
        Foundation::{ERROR_FILE_NOT_FOUND, WIN32_ERROR},
        System::Registry::{
            HKEY_CURRENT_USER, REG_SZ, RRF_RT_REG_SZ, RegDeleteKeyValueW, RegGetValueW, RegSetKeyValueW,
        },
    },
    core::HSTRING,
};

use crate::host::CHANNEL;

const KEY: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Run";
/// Starts the host, and shows no window.
pub const ONLY_HOST: &str = "--host";

/// Each build has its own.
const NAME: &str = match CHANNEL {
    Channel::Release => "AgentTerm",
    Channel::Dev => "AgentTerm Dev",
};

/// Not on for an entry that starts another copy of the program.
pub fn is_on() -> bool {
    command().is_ok_and(|command| read(KEY, NAME).as_deref() == Some(&command))
}

pub fn set(is_on: bool) -> io::Result<()> {
    write(KEY, NAME, if is_on { Some(command()?) } else { None })
}

fn command() -> io::Result<String> {
    Ok(format!("\"{}\" {ONLY_HOST}", env::current_exe()?.display()))
}

fn read(key: &str, name: &str) -> Option<String> {
    let mut text = vec![0u16; 2048];
    let mut size = (text.len() * 2) as u32;
    // SAFETY: as much room as is said.
    let result = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            &HSTRING::from(key),
            &HSTRING::from(name),
            RRF_RT_REG_SZ,
            None,
            Some(text.as_mut_ptr().cast()),
            Some(&mut size),
        )
    };
    let end = (size as usize / 2).checked_sub(1)?;
    (result == WIN32_ERROR(0)).then(|| String::from_utf16_lossy(&text[..end]))
}

fn write(key: &str, name: &str, value: Option<String>) -> io::Result<()> {
    let (key, name) = (HSTRING::from(key), HSTRING::from(name));
    // SAFETY: the text ends with a 0, and is as long as is said.
    let result = unsafe {
        match value {
            Some(value) => {
                let text: Vec<u16> = value.encode_utf16().chain([0]).collect();
                let size = (text.len() * 2) as u32;
                let place = Some(text.as_ptr().cast());
                RegSetKeyValueW(HKEY_CURRENT_USER, &key, &name, REG_SZ.0, place, size)
            }
            None => RegDeleteKeyValueW(HKEY_CURRENT_USER, &key, &name),
        }
    };
    match result {
        WIN32_ERROR(0) | ERROR_FILE_NOT_FOUND => Ok(()),
        error => Err(io::Error::from_raw_os_error(error.0 as i32)),
    }
}

#[cfg(test)]
mod tests {
    use windows::Win32::System::Registry::RegDeleteKeyW;

    use super::*;

    #[test]
    fn an_entry_is_made_and_taken_away() {
        // Not among the programs that do start.
        let key = format!("Software\\AgentTerm Test {}", std::process::id());
        assert_eq!(read(&key, NAME), None);
        write(&key, NAME, None).unwrap();
        let command = command().unwrap();
        write(&key, NAME, Some(command.clone())).unwrap();
        assert_eq!(read(&key, NAME), Some(command));
        write(&key, NAME, None).unwrap();
        assert_eq!(read(&key, NAME), None);
        // SAFETY: the key this test has made, which is empty.
        let removed = unsafe { RegDeleteKeyW(HKEY_CURRENT_USER, &HSTRING::from(&key)) };
        assert_eq!(removed, WIN32_ERROR(0));
    }
}
