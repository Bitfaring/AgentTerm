//! The host's own small files, and paths as they are said to clients.

use std::{
    fs, io,
    path::{Path, PathBuf},
};

use agentterm_protocol::DirectoryListing;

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

/// The folders inside one, or inside home. `/` holds the drives on Windows.
pub fn list_folder(path: Option<&str>, home: &Path) -> io::Result<DirectoryListing> {
    if cfg!(windows) && path == Some("/") {
        let drives = (b'A'..=b'Z').map(|letter| format!("{}:", letter as char));
        let folders = drives
            .filter(|drive| Path::new(&format!("{drive}/")).is_dir())
            .collect();
        return Ok(DirectoryListing {
            path: "/".into(),
            parent: None,
            folders,
            is_home: false,
        });
    }
    let folder = path.map_or_else(|| home.to_owned(), from_wire);
    let mut folders: Vec<String> = fs::read_dir(&folder)?
        .flatten()
        .filter(|entry| fs::metadata(entry.path()).is_ok_and(|found| found.is_dir()) && !is_hidden(entry))
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .collect();
    folders.sort_by_cached_key(|name| name.to_lowercase());
    let parent = match folder.parent() {
        Some(parent) => Some(to_wire(parent)),
        None if cfg!(windows) => Some("/".into()),
        None => None,
    };
    Ok(DirectoryListing {
        path: to_wire(&folder),
        parent,
        folders,
        is_home: folder == home,
    })
}

fn is_hidden(entry: &fs::DirEntry) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        const HIDDEN_OR_SYSTEM: u32 = 0x2 | 0x4;
        if entry
            .metadata()
            .is_ok_and(|found| found.file_attributes() & HIDDEN_OR_SYSTEM != 0)
        {
            return true;
        }
    }
    entry.file_name().to_string_lossy().starts_with('.')
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(windows)]
    #[test]
    fn a_client_can_go_from_home_to_any_drive_and_back() {
        let home = PathBuf::from(std::env::var_os("USERPROFILE").unwrap());
        let mut listing = list_folder(None, &home).unwrap();
        assert!(listing.is_home && !listing.path.contains('\\'), "{listing:?}");
        while let Some(parent) = listing.parent.clone() {
            listing = list_folder(Some(&parent), &home).unwrap();
        }
        assert_eq!(listing.path, "/");
        assert!(listing.folders.contains(&"C:".to_owned()));
        // As the iPhone joins a folder to the one it is in.
        let drive = list_folder(Some("/C:"), &home).unwrap();
        assert_eq!((drive.path.as_str(), drive.parent.as_deref()), ("C:/", Some("/")));
        assert!(drive.folders.contains(&"Windows".to_owned()));
        assert!(!drive.folders.contains(&"$Recycle.Bin".to_owned()));
        let inside = list_folder(Some("C:/Windows"), &home).unwrap();
        assert_eq!(inside.parent.as_deref(), Some("C:/"));
    }
}
