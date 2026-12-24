use std::{
    fmt, fs,
    io::{self, ErrorKind},
    path::{Path, PathBuf},
};

use serde::{Deserialize, Serialize};

/// A computer this device is paired with.
#[derive(Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Computer {
    pub id: String,
    pub name: String,
    pub url: String,
    /// Never said to the window.
    #[serde(skip)]
    pub token: String,
    /// The computer the window is on. It needs no pairing, and is not kept.
    pub is_here: bool,
}

/// How this computer's own host is reached: its address and secret. It may have to be started
/// first, so it is asked on a thread, and again before every try.
pub type Here = Box<dyn Fn() -> io::Result<(String, String)> + Send + Sync>;

impl fmt::Debug for Computer {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        // Without the token, which must reach no log.
        f.debug_struct("Computer")
            .field("id", &self.id)
            .field("name", &self.name)
            .field("url", &self.url)
            .finish_non_exhaustive()
    }
}

#[derive(Serialize, Deserialize)]
struct Kept {
    id: String,
    name: String,
    url: String,
    token: String,
}

fn read(file: &Path) -> io::Result<Vec<Computer>> {
    let computer = |kept: Kept| Computer {
        id: kept.id,
        name: kept.name,
        url: kept.url,
        token: kept.token,
        is_here: false,
    };
    let kept: Vec<Kept> = serde_json::from_slice(&fs::read(file)?)?;
    Ok(kept.into_iter().map(computer).collect())
}

pub struct Computers {
    file: PathBuf,
    list: Vec<Computer>,
    /// The file is there but could not be read: it is never written over.
    is_unreadable: bool,
}

impl Computers {
    pub fn load(file: PathBuf, here: Option<Computer>) -> (Self, Option<String>) {
        let (list, problem) = match read(&file) {
            Ok(kept) => (kept, None),
            Err(error) if error.kind() == ErrorKind::NotFound => (Vec::new(), None),
            Err(error) => (
                Vec::new(),
                Some(format!("The paired computers could not be read: {error}")),
            ),
        };
        let list = here.into_iter().chain(list).collect();
        (
            Self {
                file,
                list,
                is_unreadable: problem.is_some(),
            },
            problem,
        )
    }

    pub fn list(&self) -> &[Computer] {
        &self.list
    }

    /// As another window left them: what is written next is not to undo that.
    fn read_again(&mut self) {
        if let Ok(kept) = read(&self.file) {
            self.list.retain(|known| known.is_here);
            self.list.extend(kept);
        }
    }

    /// In the place of an earlier pairing with the same computer.
    pub fn add(&mut self, computer: Computer) -> io::Result<()> {
        self.read_again();
        self.list
            .retain(|known| known.is_here || known.url != computer.url);
        self.list.push(computer);
        self.save()
    }

    pub fn remove(&mut self, id: &str) -> io::Result<()> {
        self.read_again();
        self.list.retain(|known| known.is_here || known.id != id);
        self.save()
    }

    fn save(&self) -> io::Result<()> {
        if self.is_unreadable {
            return Err(io::Error::other(
                "The paired computers cannot be saved: the file there could not be read.",
            ));
        }
        let kept = |c: &Computer| Kept {
            id: c.id.clone(),
            name: c.name.clone(),
            url: c.url.clone(),
            token: c.token.clone(),
        };
        if let Some(folder) = self.file.parent() {
            fs::create_dir_all(folder)?;
        }
        let part = self.file.with_extension("part");
        fs::write(
            &part,
            serde_json::to_vec(
                &self
                    .list
                    .iter()
                    .filter(|c| !c.is_here)
                    .map(kept)
                    .collect::<Vec<_>>(),
            )?,
        )?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&part, fs::Permissions::from_mode(0o600))?;
        }
        fs::rename(part, &self.file)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn windows_do_not_undo_what_another_paired_or_forgot() {
        let folder = std::env::temp_dir().join(format!("agentterm-computers-{}", std::process::id()));
        let file = folder.join("computers.json");
        let computer = |id: &str| Computer {
            id: id.into(),
            name: id.into(),
            url: format!("ws://{id}"),
            token: String::new(),
            is_here: false,
        };
        let (mut first, _) = Computers::load(file.clone(), None);
        first.add(computer("a")).unwrap();
        let (mut second, _) = Computers::load(file.clone(), None);
        first.add(computer("b")).unwrap();
        first.remove("a").unwrap();
        second.add(computer("c")).unwrap();
        let (kept, problem) = Computers::load(file, None);
        assert_eq!(problem, None);
        let ids: Vec<_> = kept.list().iter().map(|one| one.id.as_str()).collect();
        assert_eq!(ids, ["b", "c"]);
        fs::remove_dir_all(folder).unwrap();
    }
}
