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

pub fn home() -> Option<String> {
    Some(written(&local::home().ok()?.to_string_lossy()))
}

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
    fn they_are_written_the_same() {
        assert_eq!(written("/a/b/ "), "/a/b");
        assert_eq!(written("/"), "/");
        assert_eq!(written("C:\\"), "C:/");
        assert_eq!((name("/a/b/"), name("/")), ("b", "/"));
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
