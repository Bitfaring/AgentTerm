//! The host's own small files, and paths as they are said to clients.

use std::{
    fs, io,
    path::{Path, PathBuf},
};

use agentterm_protocol::Listing;

/// Written whole or not at all.
pub fn write(file: &Path, contents: &[u8]) -> io::Result<()> {
    if let Some(folder) = file.parent() {
        create_private_folder(folder)?;
    }
    let part = file.with_extension("part");
    fs::write(&part, contents)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&part, fs::Permissions::from_mode(0o600))?;
    }
    fs::rename(part, file)
}

/// On Windows the folder is in the user's own profile, which others cannot read.
fn create_private_folder(folder: &Path) -> io::Result<()> {
    if folder.is_dir() {
        return Ok(());
    }
    fs::create_dir_all(folder)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(folder, fs::Permissions::from_mode(0o700))?;
    }
    Ok(())
}

/// With `/` between folders on every system: clients take paths apart by it.
pub fn to_wire(path: &Path) -> String {
    let text = path.to_string_lossy();
    if cfg!(windows) {
        text.replace('\\', "/")
    } else {
        text.into_owned()
    }
}

/// Windows takes `/` as well. `C:` alone would be the current folder of that drive, and a client
/// that goes down from the list of drives says `/C:`.
pub fn from_wire(path: &str) -> PathBuf {
    if !cfg!(windows) {
        return path.into();
    }
    let trimmed = path
        .strip_prefix('/')
        .filter(|rest| rest.as_bytes().get(1) == Some(&b':'))
        .unwrap_or(path);
    let is_drive = trimmed.len() == 2 && trimmed.ends_with(':');
    if is_drive {
        format!("{trimmed}/").into()
    } else {
        trimmed.into()
    }
}

/// What the user can go on to from a folder, but those the system hides.
pub fn list_folders(path: &str) -> io::Result<Listing> {
    if cfg!(windows) && path.is_empty() {
        return Ok(Listing {
            folders: drives(),
            ..Listing::default()
        });
    }
    let folder = from_wire(path);
    if !folder.is_absolute() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "its whole path is needed",
        ));
    }
    let is_shown = |entry: &fs::DirEntry| {
        // Links to folders are followed.
        fs::metadata(entry.path()).is_ok_and(|about| about.is_dir()) && !is_hidden(entry)
    };
    let mut folders: Vec<String> = fs::read_dir(&folder)?
        .filter_map(Result::ok)
        .filter(is_shown)
        .filter_map(|entry| entry.file_name().into_string().ok())
        .collect();
    // Those of programs, as `.cargo`, are many in the user's own folder, and seldom gone to.
    folders.sort_by_cached_key(|name| (name.starts_with('.'), name.to_lowercase()));
    let above = if cfg!(windows) { Some(String::new()) } else { None };
    Ok(Listing {
        path: to_wire(&folder),
        parent: folder.parent().map(to_wire).or(above),
        folders,
    })
}

#[cfg(windows)]
fn is_hidden(entry: &fs::DirEntry) -> bool {
    use std::os::windows::fs::MetadataExt;
    use windows_sys::Win32::Storage::FileSystem::{FILE_ATTRIBUTE_HIDDEN, FILE_ATTRIBUTE_SYSTEM};
    let hides = FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM;
    entry
        .metadata()
        .is_ok_and(|about| about.file_attributes() & hides != 0)
}

#[cfg(not(windows))]
fn is_hidden(entry: &fs::DirEntry) -> bool {
    entry.file_name().as_encoded_bytes().starts_with(b".")
}

#[cfg(windows)]
fn drives() -> Vec<String> {
    // SAFETY: a plain call.
    let there = unsafe { windows_sys::Win32::Storage::FileSystem::GetLogicalDrives() };
    let letters = (b'A'..=b'Z').enumerate();
    letters
        .filter(|(place, _)| there >> place & 1 == 1)
        .map(|(_, letter)| format!("{}:/", char::from(letter)))
        .collect()
}

#[cfg(not(windows))]
fn drives() -> Vec<String> {
    Vec::new()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(windows)]
    #[test]
    fn folders_are_gone_through_up_to_the_drives() {
        let windows = list_folders("C:/Windows").unwrap();
        assert_eq!(windows.parent.as_deref(), Some("C:/"));
        assert!(windows.folders.iter().any(|name| name == "System32"));
        assert!(!windows.folders.iter().any(|name| name == "explorer.exe"));
        assert_eq!(windows.path_of("System32"), "C:/Windows/System32");
        let drive = list_folders("C:/").unwrap();
        assert_eq!((drive.path.as_str(), drive.parent.as_deref()), ("C:/", Some("")));
        assert_eq!(drive.path_of("Windows"), "C:/Windows");
        assert!(!drive.folders.iter().any(|name| name == "$Recycle.Bin"));
        let drives = list_folders("").unwrap();
        assert!(drives.parent.is_none() && drives.folders.iter().any(|name| name == "C:/"));
        assert_eq!(drives.path_of("C:/"), "C:/");
        assert!(list_folders("Windows").is_err() && list_folders("C:/no such folder").is_err());
    }

    #[cfg(unix)]
    #[test]
    fn folders_are_gone_through_up_to_the_root() {
        let usr = list_folders("/usr").unwrap();
        assert_eq!((usr.path.as_str(), usr.parent.as_deref()), ("/usr", Some("/")));
        assert!(usr.folders.iter().any(|name| name == "bin"));
        assert_eq!(usr.path_of("bin"), "/usr/bin");
        let root = list_folders("/").unwrap();
        assert!(root.parent.is_none() && root.folders.iter().any(|name| name == "usr"));
        assert_eq!(root.path_of("usr"), "/usr");
        assert!(list_folders("usr").is_err() && list_folders("/no such folder").is_err());
    }

    #[cfg(windows)]
    #[test]
    fn paths_are_the_same_there_and_back() {
        for (said, meant) in [("/C:", "C:/"), ("C:", "C:/"), ("C:/Windows", "C:/Windows")] {
            assert_eq!(to_wire(&from_wire(said)), meant);
        }
        assert_eq!(to_wire(Path::new("C:\\Windows")), "C:/Windows");
    }
}
