use std::{
    env,
    ffi::OsString,
    path::{Path, PathBuf},
};

/// The user's shell, and how it is given a command.
#[derive(Clone, Debug)]
pub struct Shell {
    pub program: PathBuf,
    /// For a shell to type in. [`MARK`] in it stands for the session's own mark.
    pub interactive: Vec<OsString>,
    /// Before a command it is to run.
    pub command: Vec<OsString>,
}

/// A shell says the folder it is in before each prompt: `ESC ] 7703 ; mark ; folder BEL`. The mark
/// is a secret of that shell and the host. Without it any text that is printed could move the
/// session to a folder of its choice, where plugins then run programs such as Git.
pub const MARK: &str = "<mark>";

/// The user's own prompt goes on as it was, and finds `$?` and `$LASTEXITCODE` as they were.
#[cfg(windows)]
const POWERSHELL_SAYS_ITS_FOLDER: &str = "\
    $Global:__AgentTermPrompt = $function:prompt; \
    function Global:prompt { \
        $isFine = $?; $code = $Global:LASTEXITCODE; \
        $folder = $ExecutionContext.SessionState.Path.CurrentFileSystemLocation.ProviderPath; \
        Write-Host -NoNewline ('{0}]7703;<mark>;{1}{2}' -f [char]27, $folder, [char]7); \
        $Global:LASTEXITCODE = $code; \
        if (-not $isFine) { Write-Error 'as it was' -ErrorAction Ignore } \
        & $Global:__AgentTermPrompt \
    }";

impl Shell {
    pub fn to_run(&self, command: &str) -> Vec<OsString> {
        self.command.iter().cloned().chain([command.into()]).collect()
    }

    pub fn to_type_in(&self, mark: &str) -> Vec<OsString> {
        let marked = |arg: &OsString| match arg.to_str() {
            Some(text) => text.replace(MARK, mark).into(),
            None => arg.clone(),
        };
        self.interactive.iter().map(marked).collect()
    }

    pub fn title(&self) -> String {
        self.program
            .file_stem()
            .unwrap_or(self.program.as_os_str())
            .to_string_lossy()
            .into_owned()
    }

    /// PowerShell 7 where it is installed, the Windows PowerShell every Windows has otherwise.
    #[cfg(windows)]
    pub fn of_the_user() -> Self {
        let system = PathBuf::from(env::var_os("SystemRoot").unwrap_or_else(|| "C:\\Windows".into()));
        let program = find_program("pwsh")
            .unwrap_or_else(|| system.join("System32\\WindowsPowerShell\\v1.0\\powershell.exe"));
        Self {
            program,
            interactive: vec![
                "-NoLogo".into(),
                "-NoExit".into(),
                "-Command".into(),
                POWERSHELL_SAYS_ITS_FOLDER.into(),
            ],
            command: vec!["-NoLogo".into(), "-Command".into()],
        }
    }

    #[cfg(not(windows))]
    pub fn of_the_user() -> Self {
        let program = env::var_os("SHELL").map_or_else(|| "/bin/sh".into(), PathBuf::from);
        let login = || OsString::from("-l");
        Self {
            program,
            interactive: vec![login()],
            command: vec![login(), "-i".into(), "-c".into()],
        }
    }
}

/// A program by its name, as a shell finds it.
pub fn find_program(name: &str) -> Option<PathBuf> {
    let path = env::var_os("PATH")?;
    let endings: Vec<String> = if cfg!(windows) {
        // Scripts of npm's come as both `x.cmd` and `x`, which only Git Bash can run.
        let known = env::var("PATHEXT").unwrap_or_else(|_| ".COM;.EXE;.BAT;.CMD".into());
        known
            .split(';')
            .filter(|ending| !ending.is_empty())
            .map(str::to_lowercase)
            .collect()
    } else {
        vec![String::new()]
    };
    env::split_paths(&path)
        .filter(|folder| folder.is_absolute())
        .flat_map(|folder| {
            endings
                .iter()
                .map(move |ending| folder.join(format!("{name}{ending}")))
                .collect::<Vec<_>>()
        })
        .find(|file| is_program(file))
}

fn is_program(file: &Path) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        file.metadata()
            .is_ok_and(|found| found.is_file() && found.permissions().mode() & 0o111 != 0)
    }
    // Programs from the Store are links that `metadata` cannot follow.
    #[cfg(not(unix))]
    file.symlink_metadata().is_ok_and(|found| !found.is_dir())
}
