//! What git says, read: `status --porcelain=v2 --branch -z`, and diffs.

use agentterm_plugin::ui::{Line, LineKind};

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Status {
    /// `None` when no branch is checked out.
    pub branch: Option<String>,
    pub has_upstream: bool,
    pub ahead: u32,
    pub behind: u32,
    pub staged: Vec<Change>,
    pub unstaged: Vec<Change>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Change {
    /// `M`, `A`, `D`, `R`…, or `?` for a file git does not know, `!` for one in conflict.
    pub kind: char,
    /// From the top of the repository.
    pub path: String,
}

pub fn read(text: &str) -> Status {
    let mut status = Status::default();
    let mut parts = text.split('\0');
    while let Some(part) = parts.next() {
        let Some((kind, rest)) = part.split_once(' ') else {
            continue;
        };
        match kind {
            "#" => header(&mut status, rest),
            "?" => status.unstaged.push(Change {
                kind: '?',
                path: rest.into(),
            }),
            // XY sub mH mI mW hH hI path, and for a renamed one its score before the path.
            "1" | "2" => {
                let fields = if kind == "1" { 8 } else { 9 };
                if kind == "2" {
                    // Where it was.
                    parts.next();
                }
                let mut letters = rest.chars();
                let (index, tree) = (letters.next(), letters.next());
                let Some(path) = rest.splitn(fields, ' ').nth(fields - 1) else {
                    continue;
                };
                for (letter, list) in [(index, &mut status.staged), (tree, &mut status.unstaged)] {
                    if let Some(kind) = letter.filter(|letter| *letter != '.') {
                        list.push(Change {
                            kind,
                            path: path.into(),
                        });
                    }
                }
            }
            // XY sub m1 m2 m3 mW h1 h2 h3 path
            "u" => {
                if let Some(path) = rest.splitn(10, ' ').nth(9) {
                    status.unstaged.push(Change {
                        kind: '!',
                        path: path.into(),
                    });
                }
            }
            _ => {}
        }
    }
    status
}

fn header(status: &mut Status, line: &str) {
    match line.split_once(' ') {
        Some(("branch.head", name)) if name != "(detached)" => status.branch = Some(name.into()),
        Some(("branch.upstream", _)) => status.has_upstream = true,
        Some(("branch.ab", counts)) => {
            let mut counts = counts
                .split(' ')
                .map(|count| count.trim_start_matches(['+', '-']).parse().unwrap_or(0));
            status.ahead = counts.next().unwrap_or(0);
            status.behind = counts.next().unwrap_or(0);
        }
        _ => {}
    }
}

/// More than anybody reads here.
const MOST_LINES: usize = 5000;

pub fn diff(text: &str) -> Vec<Line> {
    let mut lines = Vec::new();
    let mut number = 0;
    // Before the first `@@` of a file git says what it compares.
    let mut is_before = true;
    for text in text.lines() {
        if lines.len() == MOST_LINES {
            lines.push(line("… and more", LineKind::Heading, None));
            break;
        }
        if let Some(names) = text.strip_prefix("diff --git ") {
            is_before = true;
            let name = names.rsplit_once(" b/").map_or(names, |(_, name)| name);
            lines.push(line(name, LineKind::Heading, None));
        } else if text.starts_with("@@") {
            is_before = false;
            number = starts_at(text);
            let place = text.splitn(3, "@@").nth(2).unwrap_or_default().trim();
            lines.push(line(&format!("⋯ {place}"), LineKind::Heading, None));
        } else if is_before {
            if text.starts_with("Binary files") || text.starts_with("rename ") {
                lines.push(line(text, LineKind::Plain, None));
            }
        } else if let Some(added) = text.strip_prefix('+') {
            lines.push(line(added, LineKind::Added, Some(number)));
            number += 1;
        } else if let Some(removed) = text.strip_prefix('-') {
            lines.push(line(removed, LineKind::Removed, None));
        } else if let Some(same) = text.strip_prefix(' ') {
            lines.push(line(same, LineKind::Plain, Some(number)));
            number += 1;
        }
    }
    lines
}

fn line(text: &str, kind: LineKind, number: Option<u32>) -> Line {
    Line {
        text: text.into(),
        kind,
        number,
    }
}

/// `@@ -1,2 +3,4 @@` is about the third line of the new file on.
fn starts_at(heading: &str) -> u32 {
    let new = heading.split('+').nth(1).unwrap_or_default();
    let digits: String = new.chars().take_while(char::is_ascii_digit).collect();
    digits.parse().unwrap_or(1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_status_is_read() {
        let text = "# branch.oid 1\0# branch.head main\0# branch.upstream origin/main\0# branch.ab +2 -1\0\
            1 M. N... 100644 100644 100644 a b src/a b.rs\0\
            1 .D N... 100644 100644 000000 a b gone\0\
            2 RM N... 100644 100644 100644 a b R100 new\0old\0\
            u UU N... 1 2 3 4 a b c both\0? new file\0";
        let change = |kind, path: &str| Change {
            kind,
            path: path.into(),
        };
        let status = read(text);
        assert_eq!(
            (status.branch.as_deref(), status.ahead, status.behind),
            (Some("main"), 2, 1)
        );
        assert!(status.has_upstream);
        assert_eq!(status.staged, [change('M', "src/a b.rs"), change('R', "new")]);
        assert_eq!(
            status.unstaged,
            [
                change('D', "gone"),
                change('M', "new"),
                change('!', "both"),
                change('?', "new file")
            ]
        );
        assert_eq!(read("# branch.head (detached)\0").branch, None);
    }

    #[test]
    fn a_diff_keeps_the_numbers_of_the_new_file() {
        let text = "diff --git a/x b/x\nindex 1..2\n--- a/x\n+++ b/x\n@@ -9,2 +9,3 @@ fn main() {\n same\n--- old\n+new\n+two\n";
        let lines = diff(text);
        let short: Vec<_> = lines
            .iter()
            .map(|line| (line.text.as_str(), line.kind, line.number))
            .collect();
        assert_eq!(
            short,
            [
                ("x", LineKind::Heading, None),
                ("⋯ fn main() {", LineKind::Heading, None),
                ("same", LineKind::Plain, Some(9)),
                ("-- old", LineKind::Removed, None),
                ("new", LineKind::Added, Some(10)),
                ("two", LineKind::Added, Some(11)),
            ]
        );
    }
}
