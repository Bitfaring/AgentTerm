use std::{
    env,
    ffi::OsString,
    path::{Path, PathBuf},
};

/// The user's shell, and how it is given a command.
#[derive(Clone, Debug)]
pub struct Shell {
    /// For people to choose it by.
    pub name: String,
    pub program: PathBuf,
    /// For a shell to type in. [`MARK`] in it stands for the session's own mark.
    pub interactive: Vec<OsString>,
    /// Set for a shell to type in, with [`MARK`] in it too.
    pub env: Vec<(String, String)>,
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

    pub fn env_to_type_in(&self, mark: &str) -> impl Iterator<Item = (OsString, Option<OsString>)> {
        let marked = |(name, value): &(String, String)| {
            let value = value.replace(MARK, mark);
            (name.into(), Some(value.into()))
        };
        self.env.iter().map(marked).collect::<Vec<_>>().into_iter()
    }

    /// Whether it says its folder, which it does when it is about to take a command.
    pub fn says_its_folder(&self) -> bool {
        let args = self.interactive.iter().filter_map(|arg| arg.to_str());
        let mut said = args.chain(self.env.iter().map(|(_, value)| value.as_str()));
        said.any(|text| text.contains(MARK))
    }

    pub fn title(&self) -> String {
        self.program
            .file_stem()
            .unwrap_or(self.program.as_os_str())
            .to_string_lossy()
            .into_owned()
    }

    /// Those there are, the usual one first: PowerShell 7 where it is installed, and the Windows
    /// PowerShell every Windows has otherwise.
    #[cfg(windows)]
    pub fn of_the_user() -> Vec<Self> {
        let system = PathBuf::from(env::var_os("SystemRoot").unwrap_or_else(|| "C:\\Windows".into()));
        let power_shell = |name: &str, program| Self {
            name: name.into(),
            program,
            interactive: vec![
                "-NoLogo".into(),
                "-NoExit".into(),
                "-Command".into(),
                POWERSHELL_SAYS_ITS_FOLDER.into(),
            ],
            env: Vec::new(),
            command: vec!["-NoLogo".into(), "-Command".into()],
        };
        let own = system.join("System32\\WindowsPowerShell\\v1.0\\powershell.exe");
        // The user's own prompt goes on in it.
        let prompt = env::var("PROMPT").unwrap_or_else(|_| "$P$G".into());
        let command_prompt = Self {
            name: "Command Prompt".into(),
            program: system.join("System32\\cmd.exe"),
            interactive: Vec::new(),
            env: vec![("PROMPT".into(), format!("$E]7703;{MARK};$P$E\\{prompt}"))],
            command: vec!["/c".into()],
        };
        let git_bash = |program| Self {
            name: "Git Bash".into(),
            program,
            interactive: vec!["--login".into(), "-i".into()],
            // The mark goes to `printf` and never to the screen as text.
            env: vec![(
                "PROMPT_COMMAND".into(),
                format!("printf '\\033]7703;%s;%s\\007' '{MARK}' \"$(pwd -W)\""),
            )],
            command: vec!["--login".into(), "-c".into()],
        };
        let newer = find_program("pwsh").map(|program| power_shell("PowerShell 7", program));
        newer
            .into_iter()
            .chain([power_shell("Windows PowerShell", own), command_prompt])
            .chain(find_git_bash().map(git_bash))
            .collect()
    }

    #[cfg(not(windows))]
    pub fn of_the_user() -> Vec<Self> {
        let program = env::var_os("SHELL").map_or_else(|| "/bin/sh".into(), PathBuf::from);
        let login = || OsString::from("-l");
        vec![Self {
            name: "Login shell".into(),
            program,
            interactive: vec![login()],
            env: Vec::new(),
            command: vec![login(), "-i".into(), "-c".into()],
        }]
    }
}

/// Beside the `git` that is on the path, or where its installer puts it.
#[cfg(windows)]
fn find_git_bash() -> Option<PathBuf> {
    let beside = find_program("git").and_then(|git| Some(git.parent()?.parent()?.to_path_buf()));
    let usual = env::var_os("ProgramFiles").map(|folder| PathBuf::from(folder).join("Git"));
    let mut found = [beside, usual].into_iter().flatten();
    found.find_map(|folder| Some(folder.join("bin\\bash.exe")).filter(|file| file.is_file()))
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
