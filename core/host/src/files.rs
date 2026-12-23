//! The host's own small files, and paths as they are said to clients.

use std::{
    fs, io,
    path::{Path, PathBuf},
};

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

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(windows)]
    #[test]
    fn paths_are_the_same_there_and_back() {
        for (said, meant) in [("/C:", "C:/"), ("C:", "C:/"), ("C:/Windows", "C:/Windows")] {
            assert_eq!(to_wire(&from_wire(said)), meant);
        }
        assert_eq!(to_wire(Path::new("C:\\Windows")), "C:/Windows");
    }
}
