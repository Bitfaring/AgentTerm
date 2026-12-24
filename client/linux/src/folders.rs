//! How folders are written and shown, on Linux too.

pub use agentterm_desktop::folders::*;

/// With `~` for the user's own.
pub fn shortened(path: &str) -> String {
    let rest = home().and_then(|home| {
        path.strip_prefix(&home)
            .filter(|rest| rest.is_empty() || rest.starts_with('/'))
            .map(str::to_owned)
    });
    rest.map_or_else(|| path.into(), |rest| format!("~{rest}"))
}

/// As a shell takes it for one word.
pub fn quoted(path: &str) -> String {
    let is_plain = |c: char| c.is_alphanumeric() || "/._-+,:@%".contains(c);
    if path.chars().all(is_plain) {
        path.into()
    } else {
        format!("'{}'", path.replace('\'', "'\\''"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_users_own_folder_is_short() {
        let home = home().unwrap();
        assert_eq!(shortened(&home), "~");
        assert_eq!(shortened(&format!("{home}/a")), "~/a");
        assert_eq!(shortened(&format!("{home}a")), format!("{home}a"));
    }

    #[test]
    fn a_dropped_path_is_one_word() {
        assert_eq!(quoted("/a/b-1.txt"), "/a/b-1.txt");
        assert_eq!(quoted("/a b/it's"), r"'/a b/it'\''s'");
        assert_eq!(quoted("/a/$(rm)"), "'/a/$(rm)'");
    }
}
