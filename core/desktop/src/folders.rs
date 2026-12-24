//! How folders are written and shown.

use agentterm_client::local;

/// As it is said to a host, and written the same however it was chosen.
pub fn written(folder: &str) -> String {
    let folder = folder.trim().replace('\\', "/");
    let short = folder.trim_end_matches('/');
    // `C:/`, of a Windows computer, and `/` are whole as they are.
    if short.is_empty() || short.ends_with(':') {
        format!("{short}/")
    } else {
        short.into()
    }
}

/// On a computer of any system: two folders that differ in case only are rare enough.
pub fn is_same(one: &str, other: &str) -> bool {
    written(one).to_lowercase() == written(other).to_lowercase()
}

/// The last part of a path, by which people know a folder.
pub fn name(path: &str) -> &str {
    path.trim_end_matches('/')
        .rsplit('/')
        .next()
        .filter(|name| !name.is_empty())
        .unwrap_or(path)
}

/// The user's own of this computer.
pub fn home() -> Option<String> {
    Some(written(&local::home().ok()?.to_string_lossy()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_folder_is_written_one_way() {
        for (chosen, meant) in [
            ("C:\\Users\\me\\", "C:/Users/me"),
            ("C:\\", "C:/"),
            ("C:", "C:/"),
            ("/", "/"),
            ("/home/me/ ", "/home/me"),
        ] {
            assert_eq!(written(chosen), meant);
        }
        assert!(is_same("c:\\users\\ME", "C:/Users/me/") && !is_same("C:/a", "C:/ab"));
    }

    #[test]
    fn a_folder_is_called_by_its_last_part() {
        assert_eq!(name("C:/Users/me/code"), "code");
        assert_eq!(name("/home/me/"), "me");
        assert_eq!(name("/"), "/");
    }
}
