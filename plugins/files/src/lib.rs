//! The files of the open terminal's folder, to look at and to change a little.

use std::collections::{BTreeMap, BTreeSet};

use agentterm_plugin::{
    Action, Event, Host, Plugin, SessionId, Shown,
    ui::{Button, Color, Content, Input, Line, Part, Row},
};

/// In milliseconds.
const LOOK_AGAIN: u64 = 5000;
const MOST_LINES: usize = 20_000;
/// More than this is better changed in an editor.
const LONGEST_EDITED: usize = 30_000;
/// Those nobody looks for, of version control and systems.
const HIDDEN: [&str; 4] = [".git", ".DS_Store", "desktop.ini", "Thumbs.db"];

struct Tree {
    /// `None` without a terminal beside it.
    root: Option<String>,
    session: Option<SessionId>,
    window: u64,
    open: BTreeSet<String>,
    shown: Option<Content>,
}

/// The file a window shows.
#[derive(Clone)]
struct Opened {
    path: String,
    /// As it was read, which is what is changed.
    text: Result<String, String>,
    is_edited: bool,
    /// What the user wrote starts anew with each reading.
    revision: u32,
    problem: Option<String>,
}

pub struct Files {
    host: Host,
    trees: BTreeMap<u64, Tree>,
    /// The panes that show a file, with their windows.
    readers: BTreeMap<u64, u64>,
    opened: BTreeMap<u64, Opened>,
    /// The folders that are open, by the root, for when it comes back.
    remembered: BTreeMap<String, BTreeSet<String>>,
}

agentterm_plugin::export!(Files);

impl Plugin for Files {
    fn start(host: Host) -> Self {
        Self {
            host,
            trees: BTreeMap::new(),
            readers: BTreeMap::new(),
            opened: BTreeMap::new(),
            remembered: BTreeMap::new(),
        }
    }

    fn on_event(&mut self, event: Event) {
        match event {
            Event::Shown(shown) if shown.view == "file" => {
                self.readers.insert(shown.pane, shown.window);
                self.show_file(shown.window);
            }
            Event::Shown(shown) => self.open_tree(shown),
            Event::Hidden { pane } => {
                self.readers.remove(&pane);
                self.trees.remove(&pane);
            }
            Event::Action(action) => self.act(&action),
            Event::Time { .. } => {
                for pane in self.trees.keys().copied().collect::<Vec<_>>() {
                    self.show_tree(pane);
                }
                self.look_again();
            }
            _ => {}
        }
    }
}

impl Files {
    fn open_tree(&mut self, shown: Shown) {
        let root = shown.session.as_ref().map(|session| session.cwd.clone());
        let open = root.as_ref().and_then(|root| self.remembered.get(root)).cloned();
        let tree = Tree {
            root,
            session: shown.session.map(|session| session.id),
            window: shown.window,
            open: open.unwrap_or_default(),
            shown: None,
        };
        self.trees.insert(shown.pane, tree);
        self.show_tree(shown.pane);
        self.look_again();
    }

    fn look_again(&self) {
        if !self.trees.is_empty() {
            self.host.after("look", LOOK_AGAIN);
        }
    }

    fn show_tree(&mut self, pane: u64) {
        let Some(tree) = self.trees.get(&pane) else { return };
        let mut parts = Vec::new();
        match &tree.root {
            None => parts.push(text(
                "Open a terminal to see the files of its folder.",
                Color::Dim,
            )),
            Some(root) => {
                let chosen = self.opened.get(&tree.window).map(|opened| opened.path.as_str());
                self.list(root, 0, &tree.open, chosen, &mut parts);
            }
        }
        let content = Content(parts);
        if let Some(tree) = self.trees.get_mut(&pane)
            && tree.shown.as_ref() != Some(&content)
        {
            tree.shown = Some(content.clone());
            self.host.show(pane, content);
        }
    }

    fn list(
        &self,
        folder: &str,
        depth: u8,
        open: &BTreeSet<String>,
        chosen: Option<&str>,
        parts: &mut Vec<Part>,
    ) {
        let mut entries = match self.host.list_folder(folder) {
            Ok(entries) => entries,
            Err(reason) => return parts.push(text(&reason, Color::Orange)),
        };
        entries.retain(|entry| !HIDDEN.contains(&entry.name.as_str()));
        entries.sort_by_key(|entry| (!entry.is_folder, entry.name.to_lowercase()));
        if entries.is_empty() && depth == 0 {
            parts.push(text("Nothing is in this folder.", Color::Dim));
        }
        for entry in entries {
            let path = format!("{}/{}", folder.trim_end_matches('/'), entry.name);
            let is_open = entry.is_folder.then(|| open.contains(&path));
            let action = if entry.is_folder { "fold" } else { "open" };
            parts.push(Part::Row(Row {
                title: entry.name,
                icon: if entry.is_folder { "folder" } else { "file" }.into(),
                depth,
                is_open,
                is_chosen: chosen == Some(path.as_str()),
                action: Some(format!("{action} {path}")),
                buttons: vec![Button {
                    title: "Write its path in the terminal".into(),
                    icon: "terminal".into(),
                    action: format!("paste {path}"),
                    ..Button::default()
                }],
                ..Row::default()
            }));
            if is_open == Some(true) {
                self.list(&path, depth.saturating_add(1), open, chosen, parts);
            }
        }
    }

    fn act(&mut self, action: &Action) {
        let (what, path) = action.action.split_once(' ').unwrap_or((&action.action, ""));
        if let Some(tree) = self.trees.get_mut(&action.pane) {
            let window = tree.window;
            match what {
                "fold" => {
                    if !tree.open.remove(path) {
                        tree.open.insert(path.into());
                    }
                    if let Some(root) = &tree.root {
                        self.remembered.insert(root.clone(), tree.open.clone());
                    }
                }
                "open" => {
                    self.read(window, path);
                    self.show_file(window);
                    self.host.reveal(action.pane, "file");
                }
                "paste" => {
                    if let Some(session) = tree.session {
                        _ = self.host.paste(session, &quoted(path));
                    }
                }
                _ => {}
            }
            return self.show_tree(action.pane);
        }
        let Some(window) = self.readers.get(&action.pane).copied() else {
            return;
        };
        let Some(opened) = self.opened.get_mut(&window) else {
            return;
        };
        opened.problem = None;
        match what {
            "edit" => opened.is_edited = true,
            "leave" => opened.is_edited = false,
            "again" => {
                let path = opened.path.clone();
                self.read(window, &path);
            }
            "save" => {
                let written = action.input("text").to_owned();
                if let Err(reason) = self.save(window, &written)
                    && let Some(opened) = self.opened.get_mut(&window)
                {
                    opened.problem = Some(reason);
                }
            }
            _ => {}
        }
        self.show_file(window);
    }

    fn read(&mut self, window: u64, path: &str) {
        let revision = self.opened.get(&window).map_or(1, |opened| opened.revision + 1);
        let opened = Opened {
            path: path.into(),
            text: self.host.read_file(path),
            is_edited: false,
            revision,
            problem: None,
        };
        self.opened.insert(window, opened);
    }

    fn save(&mut self, window: u64, written: &str) -> Result<(), String> {
        let Some(opened) = self.opened.get(&window).cloned() else {
            return Ok(());
        };
        // An agent may have written it since.
        if self.host.read_file(&opened.path) != opened.text {
            return Err(
                "The file was changed meanwhile, and was not saved. Copy what you wrote, then read it again."
                    .into(),
            );
        }
        // The user's lines end as those of the file did.
        let has_returns = opened.text.is_ok_and(|text| text.contains("\r\n"));
        let text = if has_returns {
            written.replace('\n', "\r\n")
        } else {
            written.to_owned()
        };
        self.host.write_file(&opened.path, &text)?;
        self.read(window, &opened.path);
        Ok(())
    }

    fn show_file(&self, window: u64) {
        let content = Content(self.file(window));
        for (pane, of) in &self.readers {
            if *of == window {
                self.host.show(*pane, content.clone());
            }
        }
    }

    fn file(&self, window: u64) -> Vec<Part> {
        let Some(opened) = self.opened.get(&window) else {
            return vec![text("Choose a file under Files.", Color::Dim)];
        };
        let mut parts = vec![Part::Heading {
            text: opened.path.clone(),
        }];
        parts.extend(
            opened
                .problem
                .as_ref()
                .map(|problem| text(problem, Color::Orange)),
        );
        let button = |title: &str, action: &str, is_main| Button {
            title: title.into(),
            action: action.into(),
            is_main,
            ..Button::default()
        };
        let read = match &opened.text {
            Ok(read) => read,
            Err(reason) => {
                parts.push(text(reason, Color::Orange));
                return parts;
            }
        };
        if opened.is_edited {
            parts.push(Part::Buttons {
                buttons: vec![button("Save", "save", true), button("Leave", "leave", false)],
            });
            parts.push(Part::Input(Input {
                id: "text".into(),
                value: read.replace("\r\n", "\n"),
                revision: opened.revision,
                hint: String::new(),
                lines: 20,
            }));
            return parts;
        }
        let mut buttons = vec![button("Read again", "again", false)];
        // What could not be read as text would be lost.
        if read.len() <= LONGEST_EDITED && !read.contains('\u{fffd}') {
            buttons.insert(0, button("Edit", "edit", false));
        }
        parts.push(Part::Buttons { buttons });
        let lines = read.lines().take(MOST_LINES).zip(1..).map(|(line, number)| Line {
            text: line.into(),
            number: Some(number),
            ..Line::default()
        });
        parts.push(Part::Code {
            lines: lines.collect(),
        });
        parts
    }
}

fn text(text: &str, color: Color) -> Part {
    Part::Text {
        text: text.into(),
        color: Some(color),
    }
}

/// As one word of a command, in every shell there is.
fn quoted(path: &str) -> String {
    let is_plain = |c: char| c.is_alphanumeric() || "/:._-+~".contains(c);
    if path.chars().all(is_plain) {
        path.into()
    } else {
        format!("'{}'", path.replace('\'', "''"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_path_stays_one_word() {
        assert_eq!(quoted("C:/a/b.rs"), "C:/a/b.rs");
        assert_eq!(quoted("/a b/$(x)"), "'/a b/$(x)'");
    }
}
