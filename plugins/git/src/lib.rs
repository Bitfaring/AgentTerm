//! What changed in the folder of the open terminal, and what is done with it. All is asked of the
//! user's own git, so that their settings and sign-ins are what they are in the terminal.

mod status;

use std::collections::BTreeMap;

use agentterm_plugin::{
    Action, Event, Host, Plugin, Run, Shown,
    ui::{Button, Color, Content, Input, Part, Row},
};
use status::{Change, Status};

/// Other programs change files too. In milliseconds.
const LOOK_AGAIN: u64 = 4000;
const COMMITS_SHOWN: &str = "--max-count=100";
/// Between the fields of a commit, and in no text.
const SEPARATOR: char = '\u{1f}';

/// What the diff view of a window shows.
#[derive(Clone, Debug, PartialEq)]
enum Subject {
    Staged(String),
    Unstaged(String),
    /// Git does not know the file yet.
    New(String),
    Commit(String),
}

struct Pane {
    view: String,
    window: u64,
    /// The top of the repository, or why there is none.
    root: Result<String, String>,
    /// What went wrong with what was asked for last.
    problem: Option<String>,
    /// How often was committed from here: the message starts anew each time.
    commits: u32,
    shown: Option<Content>,
}

pub struct Git {
    host: Host,
    panes: BTreeMap<u64, Pane>,
    /// By window.
    subjects: BTreeMap<u64, Subject>,
}

agentterm_plugin::export!(Git);

impl Plugin for Git {
    fn start(host: Host) -> Self {
        Self {
            host,
            panes: BTreeMap::new(),
            subjects: BTreeMap::new(),
        }
    }

    fn on_event(&mut self, event: Event) {
        match event {
            Event::Shown(shown) => self.open(shown),
            Event::Hidden { pane } => _ = self.panes.remove(&pane),
            Event::Action(action) => self.act(&action),
            Event::Time { .. } => {
                self.show_all();
                self.look_again();
            }
            _ => {}
        }
    }
}

impl Git {
    fn open(&mut self, shown: Shown) {
        let root = match &shown.session {
            None => Err("Open a terminal to see what changed in its folder.".into()),
            Some(session) => self
                .git(&session.cwd, &["rev-parse", "--show-toplevel"])
                .map(|root| root.trim().to_owned())
                .map_err(|reason| {
                    if reason.contains("not a git repository") {
                        "There is no Git repository in this folder.".into()
                    } else {
                        reason
                    }
                }),
        };
        let pane = Pane {
            view: shown.view,
            window: shown.window,
            root,
            problem: None,
            commits: 0,
            shown: None,
        };
        self.panes.insert(shown.pane, pane);
        self.show(shown.pane);
        self.look_again();
    }

    /// Only for as long as somebody looks.
    fn look_again(&self) {
        if !self.panes.is_empty() {
            self.host.after("look", LOOK_AGAIN);
        }
    }

    fn git(&self, folder: &str, args: &[&str]) -> Result<String, String> {
        self.git_reading(folder, args, "")
    }

    fn git_reading(&self, folder: &str, args: &[&str], input: &str) -> Result<String, String> {
        // Paths are what they say, whatever is in them. Nothing is locked only to look.
        let first = [
            "--literal-pathspecs",
            "--no-optional-locks",
            "-c",
            "core.quotePath=false",
        ];
        let output = self.host.run(Run {
            program: "git".into(),
            args: first.iter().chain(args).map(|arg| (*arg).to_owned()).collect(),
            folder: Some(folder.into()),
            input: input.into(),
            // There is no terminal to ask in.
            env: vec![("GIT_TERMINAL_PROMPT".into(), "0".into())],
        })?;
        if output.is_ok() {
            return Ok(output.stdout);
        }
        let said = [&output.stderr, &output.stdout]
            .into_iter()
            .find(|text| !text.trim().is_empty());
        let said = said.map_or("Git failed, and did not say why.", |text| text.trim());
        Err(said.trim_start_matches("fatal: ").to_owned())
    }

    fn show_all(&mut self) {
        for pane in self.panes.keys().copied().collect::<Vec<_>>() {
            self.show(pane);
        }
    }

    fn show(&mut self, id: u64) {
        let Some(pane) = self.panes.get(&id) else { return };
        let mut parts = match &pane.root {
            Err(reason) => vec![text(reason, Some(Color::Dim))],
            Ok(root) => {
                let content = match pane.view.as_str() {
                    "diff" => self.diff(root, pane.window),
                    "history" => self.history(root),
                    _ => self.changes(root, pane.commits),
                };
                content.unwrap_or_else(|reason| vec![text(&reason, Some(Color::Orange))])
            }
        };
        if let Some(problem) = &pane.problem {
            parts.insert(0, text(problem, Some(Color::Orange)));
        }
        let content = Content(parts);
        if let Some(pane) = self.panes.get_mut(&id)
            && pane.shown.as_ref() != Some(&content)
        {
            pane.shown = Some(content.clone());
            self.host.show(id, content);
        }
    }

    fn status(&self, root: &str) -> Result<Status, String> {
        let args = [
            "status",
            "--porcelain=v2",
            "--branch",
            "-z",
            "--untracked-files=all",
        ];
        Ok(status::read(&self.git(root, &args)?))
    }

    fn changes(&self, root: &str, commits: u32) -> Result<Vec<Part>, String> {
        let status = self.status(root)?;
        let mut counts = Vec::new();
        if status.ahead > 0 {
            counts.push(format!("↑{}", status.ahead));
        }
        if status.behind > 0 {
            counts.push(format!("↓{}", status.behind));
        }
        let mut parts = vec![Part::Row(Row {
            title: status.branch.clone().unwrap_or_else(|| "No branch".into()),
            detail: counts.join(" "),
            icon: "branch".into(),
            color: Some(Color::Blue),
            buttons: vec![icon_button("Look again", "refresh", "refresh")],
            ..Row::default()
        })];
        let is_clean = status.staged.is_empty() && status.unstaged.is_empty();
        let mut buttons = Vec::new();
        if !is_clean {
            parts.push(Part::Input(Input {
                id: "message".into(),
                value: String::new(),
                // Another repository's message is not this one's.
                revision: revision(root, commits),
                hint: "Message".into(),
                lines: 3,
            }));
            let title = if status.staged.is_empty() {
                "Commit all"
            } else {
                "Commit"
            };
            buttons.push(Button {
                is_main: true,
                ..button(title, "commit")
            });
        }
        if status.behind > 0 {
            buttons.push(button("Pull", "pull"));
        }
        let can_be_new =
            || !status.has_upstream && self.git(root, &["remote"]).is_ok_and(|all| !all.is_empty());
        if status.branch.is_some() && (status.ahead > 0 || can_be_new()) {
            buttons.push(button("Push", "push"));
        }
        if !buttons.is_empty() {
            parts.push(Part::Buttons { buttons });
        }
        if is_clean {
            parts.push(text("Nothing has changed.", Some(Color::Dim)));
        }
        if !status.staged.is_empty() {
            parts.push(heading(&format!("To be committed ({})", status.staged.len())));
            for change in &status.staged {
                let undo = icon_button("Leave out", "undo", &format!("unstage {}", change.path));
                parts.push(row(change, format!("show staged {}", change.path), vec![undo]));
            }
        }
        if !status.unstaged.is_empty() {
            parts.push(heading(&format!("Changed ({})", status.unstaged.len())));
            for change in &status.unstaged {
                let (is_new, path) = (change.kind == '?', &change.path);
                let question = if is_new {
                    format!("Delete {path}?")
                } else {
                    format!("Undo the changes in {path}?")
                };
                let how = if is_new { "delete" } else { "discard" };
                let discard = Button {
                    ask: Some(question),
                    ..icon_button("Undo", "undo", &format!("{how} {path}"))
                };
                let stage = icon_button("Commit this", "add", &format!("stage {path}"));
                let kind = if is_new { "new" } else { "unstaged" };
                parts.push(row(change, format!("show {kind} {path}"), vec![discard, stage]));
            }
        }
        Ok(parts)
    }

    fn history(&self, root: &str) -> Result<Vec<Part>, String> {
        let format = format!("--format=%h{SEPARATOR}%s{SEPARATOR}%an{SEPARATOR}%ar");
        let log = match self.git(root, &["log", COMMITS_SHOWN, &format]) {
            Err(reason) if reason.contains("does not have any commits") => String::new(),
            log => log?,
        };
        let commit = |line: &str| {
            let mut fields = line.split(SEPARATOR);
            let (hash, subject) = (fields.next()?, fields.next()?);
            let (author, when) = (fields.next()?, fields.next()?);
            Some(Part::Row(Row {
                title: subject.into(),
                detail: format!("{author}, {when}"),
                badge: hash.into(),
                action: Some(format!("show commit {hash}")),
                ..Row::default()
            }))
        };
        let commits: Vec<_> = log.lines().filter_map(commit).collect();
        if commits.is_empty() {
            return Ok(vec![text("Nothing was committed yet.", Some(Color::Dim))]);
        }
        Ok(commits)
    }

    fn diff(&self, root: &str, window: u64) -> Result<Vec<Part>, String> {
        let Some(subject) = self.subjects.get(&window) else {
            let hint = "Choose a file under Changes, or a commit under History.";
            return Ok(vec![text(hint, Some(Color::Dim))]);
        };
        let plain = ["--no-color", "--no-ext-diff"];
        let (title, diff) = match subject {
            Subject::Staged(path) => {
                let args = ["diff", plain[0], plain[1], "--cached", "--", path];
                (path.clone(), self.git(root, &args)?)
            }
            Subject::Unstaged(path) => {
                let args = ["diff", plain[0], plain[1], "--", path];
                (path.clone(), self.git(root, &args)?)
            }
            Subject::New(path) => {
                let args = ["diff", plain[0], plain[1], "--no-index", "--", "/dev/null", path];
                // It ends with 1 to say that they differ, which is known.
                let output = self.host.run(Run {
                    program: "git".into(),
                    args: args.map(Into::into).to_vec(),
                    folder: Some(root.into()),
                    ..Run::default()
                })?;
                (path.clone(), output.stdout)
            }
            Subject::Commit(hash) => {
                let about = self.git(root, &["show", "--no-patch", "--format=%B%n%an, %ad", hash])?;
                let args = ["show", plain[0], plain[1], "--format=", hash];
                let mut parts = vec![heading(hash), text(about.trim(), None)];
                parts.push(code(&self.git(root, &args)?));
                return Ok(parts);
            }
        };
        if diff.is_empty() {
            return Ok(vec![
                heading(&title),
                text("Nothing differs any more.", Some(Color::Dim)),
            ]);
        }
        Ok(vec![code(&diff)])
    }

    fn act(&mut self, action: &Action) {
        let Some(pane) = self.panes.get(&action.pane) else {
            return;
        };
        let (window, Ok(root)) = (pane.window, pane.root.clone()) else {
            return;
        };
        let (what, about) = action.action.split_once(' ').unwrap_or((&action.action, ""));
        let done = match what {
            "show" => {
                let (kind, about) = about.split_once(' ').unwrap_or_default();
                let about = about.to_owned();
                let subject = match kind {
                    "staged" => Subject::Staged(about),
                    "unstaged" => Subject::Unstaged(about),
                    "new" => Subject::New(about),
                    _ => Subject::Commit(about),
                };
                self.subjects.insert(window, subject);
                self.host.reveal(action.pane, "diff");
                Ok(String::new())
            }
            "stage" => self.git(&root, &["add", "--", about]),
            // Before the first commit there is nothing to go back to.
            "unstage" => self
                .git(&root, &["restore", "--staged", "--", about])
                .or_else(|_| self.git(&root, &["rm", "--cached", "--quiet", "--", about])),
            "discard" => self.git(&root, &["restore", "--", about]),
            "delete" => self.git(&root, &["clean", "--force", "--quiet", "--", about]),
            "commit" => self.commit(&root, action.input("message")),
            "pull" => self.git(&root, &["pull", "--ff-only"]),
            "push" => self.push(&root),
            _ => Ok(String::new()),
        };
        if let Some(pane) = self.panes.get_mut(&action.pane) {
            if what == "commit" && done.is_ok() {
                pane.commits += 1;
            }
            pane.problem = done.err();
        }
        self.show_all();
    }

    fn commit(&self, root: &str, message: &str) -> Result<String, String> {
        if message.trim().is_empty() {
            return Err("Write what was changed first.".into());
        }
        if self.status(root)?.staged.is_empty() {
            self.git(root, &["add", "--all"])?;
        }
        self.git_reading(root, &["commit", "--quiet", "--file=-"], message)
    }

    fn push(&self, root: &str) -> Result<String, String> {
        let status = self.status(root)?;
        if status.has_upstream {
            return self.git(root, &["push", "--quiet"]);
        }
        let remotes = self.git(root, &["remote"])?;
        let remote = remotes
            .lines()
            .find(|name| *name == "origin")
            .or(remotes.lines().next());
        let remote = remote.ok_or("This repository has no remote to push to.")?;
        self.git(root, &["push", "--quiet", "--set-upstream", remote, "HEAD"])
    }
}

/// The same for the same repository and count, and hardly ever for another.
fn revision(root: &str, commits: u32) -> u32 {
    let mix = |hash: u32, byte: u8| (hash ^ u32::from(byte)).wrapping_mul(0x0100_0193);
    root.bytes().fold(0x811c_9dc5, mix).wrapping_add(commits)
}

fn text(text: &str, color: Option<Color>) -> Part {
    Part::Text {
        text: text.into(),
        color,
    }
}

fn heading(text: &str) -> Part {
    Part::Heading { text: text.into() }
}

fn code(diff: &str) -> Part {
    Part::Code {
        lines: status::diff(diff),
    }
}

fn button(title: &str, action: &str) -> Button {
    Button {
        title: title.into(),
        action: action.into(),
        ..Button::default()
    }
}

fn icon_button(title: &str, icon: &str, action: &str) -> Button {
    Button {
        icon: icon.into(),
        ..button(title, action)
    }
}

fn row(change: &Change, action: String, buttons: Vec<Button>) -> Part {
    let (folder, name) = change.path.rsplit_once('/').unwrap_or(("", &change.path));
    let color = match change.kind {
        'A' | '?' => Color::Green,
        'D' | '!' => Color::Red,
        'R' | 'C' => Color::Blue,
        _ => Color::Yellow,
    };
    Part::Row(Row {
        title: name.into(),
        detail: folder.into(),
        color: Some(color),
        badge: change.kind.into(),
        action: Some(action),
        buttons,
        ..Row::default()
    })
}
