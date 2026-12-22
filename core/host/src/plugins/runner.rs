//! One plugin on a thread of its own. What it may do is checked here, before anything is done.

use std::{
    cell::RefCell,
    collections::BTreeMap,
    fs,
    io::{self, Read, Write},
    net::{IpAddr, SocketAddr, TcpListener, TcpStream},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, RecvTimeoutError, Sender},
    },
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

use agentterm_plugin::{
    Entry, Files, HookCommand, Manifest, Needs, Output, Prepare, Prepared, Run,
    wire::{Call, Message},
};
use agentterm_protocol::SessionId;
use serde::Serialize;
use serde_json::{Value, json};

use super::wasm::Instance;
use crate::{connection, files, find_program, hub::Event};

const LONGEST_RUN: Duration = Duration::from_secs(120);
const LARGEST_TEXT: u64 = 8 * 1024 * 1024;

/// Hands a message to the plugin's code, and brings its answer.
type Take = Box<dyn FnMut(&[u8]) -> Result<Value, String>>;

/// Counts the plugins started, so that what a stopped one still says is told apart.
pub type Start = u64;

pub enum Code {
    Wasm(Vec<u8>),
    /// Compiled in, for tests of the host itself.
    Native(fn(agentterm_plugin::Host) -> Native),
}

pub type Native = Box<dyn FnMut(&[u8]) -> Value>;

impl Code {
    pub fn native<P: agentterm_plugin::Plugin>() -> Self {
        Self::Native(|host| {
            let mut running = agentterm_plugin::Running::<P>::new(host);
            Box::new(move |message| running.take(message))
        })
    }
}

/// What a plugin says that is the host's to decide. It waits for the answer.
pub struct Asked {
    pub start: Start,
    pub plugin: String,
    pub call: Call,
    pub answer: Sender<Result<Value, String>>,
}

enum Told {
    Event(Box<agentterm_plugin::Event>),
    Prepare(Prepare),
}

/// The host's end. The plugin stops when this is dropped, once it is done with what it does now.
pub struct Runner {
    pub start: Start,
    to: Sender<Told>,
}

impl Runner {
    pub fn tell(&self, event: agentterm_plugin::Event) {
        _ = self.to.send(Told::Event(Box::new(event)));
    }

    /// Answered with [`Event::Prepared`].
    pub fn prepare(&self, prepare: Prepare) {
        _ = self.to.send(Told::Prepare(prepare));
    }

    pub fn run(start: Start, manifest: Manifest, code: Code, place: Place) -> io::Result<Self> {
        let (to, told) = mpsc::channel();
        let name = format!("plugin {}", manifest.id);
        thread::Builder::new().name(name).spawn(move || {
            let events = place.events.clone();
            let plugin = manifest.id.clone();
            if let Err(reason) = serve(start, manifest, code, place, &told) {
                _ = events.send(Event::PluginFailed {
                    start,
                    plugin,
                    reason,
                });
            }
        })?;
        Ok(Self { start, to })
    }
}

/// Where a plugin is.
pub struct Place {
    pub events: Sender<Event>,
    /// Of its own, for what it keeps.
    pub folder: PathBuf,
    pub port: u16,
    pub hook: Option<HookCommand>,
}

type Times = Rc<RefCell<BTreeMap<String, Instant>>>;

fn serve(
    start: Start,
    manifest: Manifest,
    code: Code,
    place: Place,
    told: &Receiver<Told>,
) -> Result<(), String> {
    let times = Times::default();
    let events = place.events.clone();
    let last_words = Rc::new(RefCell::new(None));
    let desk = Desk {
        start,
        last_words: last_words.clone(),
        plugin: manifest.id,
        needs: manifest.needs,
        place,
        times: times.clone(),
        listening: RefCell::default(),
    };
    let carry = move |call: Vec<u8>| desk.carry(&call);
    let mut take: Take = match code {
        Code::Wasm(file) => {
            let mut instance = Instance::new(&file, Box::new(carry))?;
            Box::new(move |message| {
                let answer = instance.take(message);
                // WebAssembly says of every panic the same, which tells nobody anything.
                answer.map_err(|reason| last_words.take().unwrap_or(reason))
            })
        }
        Code::Native(start) => {
            let mut take = start(agentterm_plugin::Host::new(carry));
            Box::new(move |message| Ok(take(message)))
        }
    };
    let mut say = |message: &Message| take(&serde_json::to_vec(message).unwrap_or_default());
    say(&Message::Start {})?;
    loop {
        let next = times
            .borrow()
            .iter()
            .min_by_key(|(_, at)| **at)
            .map(|(name, at)| (name.clone(), *at));
        let received = match &next {
            Some((_, at)) => told.recv_timeout(at.saturating_duration_since(Instant::now())),
            None => told.recv().map_err(|_| RecvTimeoutError::Disconnected),
        };
        match (received, next) {
            (Ok(Told::Event(event)), _) => _ = say(&Message::Event(*event))?,
            (Ok(Told::Prepare(prepare)), _) => {
                let session = prepare.session;
                let prepared = say(&Message::Prepare(prepare));
                let failed = prepared.as_ref().err().cloned();
                let prepared = prepared
                    .ok()
                    .and_then(|answer| serde_json::from_value::<Option<Prepared>>(answer).ok())
                    .flatten();
                _ = events.send(Event::Prepared(session, prepared));
                if let Some(reason) = failed {
                    return Err(reason);
                }
            }
            (Err(RecvTimeoutError::Timeout), Some((name, _))) => {
                times.borrow_mut().remove(&name);
                say(&Message::Event(agentterm_plugin::Event::Time { name }))?;
            }
            (Err(_), _) => return Ok(()),
        }
    }
}

/// Does what a plugin asks for, or has the host do it.
struct Desk {
    start: Start,
    plugin: String,
    needs: Needs,
    place: Place,
    times: Times,
    /// Why it panics, when it does.
    last_words: Rc<RefCell<Option<String>>>,
    listening: RefCell<Option<Listening>>,
}

type Answer = Result<Value, String>;

fn ok(value: impl Serialize) -> Answer {
    serde_json::to_value(value).map_err(|error| error.to_string())
}

impl Desk {
    fn carry(&self, call: &[u8]) -> Vec<u8> {
        let answer = match serde_json::from_slice(call) {
            Ok(call) => self.answer(call),
            Err(_) => Err("This AgentTerm cannot do that.".into()),
        };
        let answer = match answer {
            Ok(value) => json!({ "ok": value }),
            Err(reason) => json!({ "error": reason }),
        };
        answer.to_string().into_bytes()
    }

    fn answer(&self, call: Call) -> Answer {
        match call {
            Call::Find { program } => {
                self.may_run(&program)?;
                ok(find(&program).map(|file| files::to_wire(&file)))
            }
            Call::Run(wanted) => {
                self.may_run(&wanted.program)?;
                ok(run(wanted)?)
            }
            Call::ReadFile { path } => {
                self.may_use_files(Files::Read)?;
                ok(read_text(&files::from_wire(&path))?)
            }
            Call::WriteFile { path, text } => {
                self.may_use_files(Files::Write)?;
                let file = files::from_wire(&path);
                fs::write(&file, text).map_err(|error| error.to_string())?;
                ok(())
            }
            Call::ListFolder { path } => {
                self.may_use_files(Files::Read)?;
                ok(entries(&files::from_wire(&path)).map_err(|error| error.to_string())?)
            }
            Call::Keep { name, text } => {
                let file = self.own_file(&name)?;
                let done = match text {
                    Some(text) => files::write(&file, text.as_bytes()),
                    None => fs::remove_file(&file).or_else(|error| match error.kind() {
                        io::ErrorKind::NotFound => Ok(()),
                        _ => Err(error),
                    }),
                };
                done.map_err(|error| error.to_string())?;
                ok(files::to_wire(&file))
            }
            Call::Kept { name } => ok(fs::read_to_string(self.own_file(&name)?).ok()),
            Call::After { name, millis } => {
                let at = Instant::now() + Duration::from_millis(millis.min(24 * 60 * 60 * 1000));
                self.times.borrow_mut().insert(name, at);
                ok(())
            }
            Call::Now {} => {
                let since = SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .unwrap_or(Duration::ZERO);
                ok(since.as_millis() as f64 / 1000.0)
            }
            Call::Broke { reason } => {
                let reason = reason.chars().filter(|c| !c.is_control()).take(500).collect();
                *self.last_words.borrow_mut() = Some(reason);
                ok(())
            }
            Call::Log { text } => {
                let line: String = text.chars().filter(|c| !c.is_control()).take(500).collect();
                eprintln!("agenttermd: {}: {line}", self.plugin);
                ok(())
            }
            Call::HookCommand {} => {
                let mut hook = self
                    .place
                    .hook
                    .clone()
                    .ok_or("There is no program to run a hook with.")?;
                hook.args.push(self.plugin.clone());
                ok(hook)
            }
            Call::Listen { address } => {
                self.may(self.needs.network, "networks")?;
                ok(self.listen(&address)?)
            }
            Call::Reach { .. } => {
                self.may(self.needs.network, "networks")?;
                self.have_the_host_do(call)
            }
            call => self.have_the_host_do(call),
        }
    }

    fn have_the_host_do(&self, call: Call) -> Answer {
        let (answer, answered) = mpsc::channel();
        let asked = Asked {
            start: self.start,
            plugin: self.plugin.clone(),
            call,
            answer,
        };
        let gone = |_| "AgentTerm is stopping.".to_owned();
        self.place
            .events
            .send(Event::PluginAsks(asked))
            .map_err(|_| gone(()))?;
        answered.recv().map_err(|_| gone(()))?
    }

    fn may(&self, is_so: bool, what: &str) -> Result<(), String> {
        if is_so {
            return Ok(());
        }
        eprintln!(
            "agenttermd: {}: it did not ask in its manifest for {what}",
            self.plugin
        );
        Err(format!("The plugin's manifest does not ask for {what}."))
    }

    fn may_run(&self, program: &str) -> Result<(), String> {
        let is_so = self.needs.run.iter().any(|allowed| allowed == program);
        self.may(is_so, &format!("running {program:?}"))
    }

    fn may_use_files(&self, how: Files) -> Result<(), String> {
        self.may(self.needs.files >= Some(how), "files")
    }

    fn own_file(&self, name: &str) -> Result<PathBuf, String> {
        let is_fit = |c: char| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.');
        if name.is_empty() || name.len() > 100 || name.starts_with('.') || !name.chars().all(is_fit) {
            return Err("That is not a name for a file of the plugin's own.".into());
        }
        Ok(self.place.folder.join(name))
    }

    /// At an address, with the host's port when it says none. What was listened to at another
    /// address ends.
    fn listen(&self, wanted: &str) -> Result<u16, String> {
        let address: SocketAddr = wanted
            .parse()
            .or_else(|_| wanted.parse().map(|ip: IpAddr| (ip, self.place.port).into()))
            .map_err(|_| "That is not an address.")?;
        if address.ip().is_unspecified() {
            return Err("A network listens on its own address, never on all of them.".into());
        }
        let mut listening = self.listening.borrow_mut();
        if let Some(known) = listening.as_ref()
            && known.wanted == address
            && known.is_there()
        {
            return Ok(known.at.port());
        }
        *listening = None;
        let started = Listening::start(address, &self.plugin, &self.place.events)
            .map_err(|error| format!("Port {} of that address cannot be used: {error}", address.port()))?;
        Ok(listening.insert(started).at.port())
    }
}

/// Lets devices in for as long as it is there.
struct Listening {
    wanted: SocketAddr,
    at: SocketAddr,
    is_over: Arc<AtomicBool>,
}

impl Listening {
    fn start(wanted: SocketAddr, plugin: &str, events: &Sender<Event>) -> io::Result<Self> {
        let listener = TcpListener::bind(wanted)?;
        let at = listener.local_addr()?;
        let is_over = Arc::new(AtomicBool::new(false));
        connection::listen(listener, Some(plugin.into()), is_over.clone(), events.clone())?;
        Ok(Self { wanted, at, is_over })
    }

    /// An address that can be bound is this computer's.
    fn is_there(&self) -> bool {
        TcpListener::bind((self.at.ip(), 0)).is_ok()
    }
}

impl Drop for Listening {
    fn drop(&mut self) {
        self.is_over.store(true, Ordering::Release);
        // It waits for a connection, and sees at the next one that it is over.
        _ = TcpStream::connect_timeout(&self.at, Duration::from_secs(1));
    }
}

/// A program by its name, or by its whole path.
fn find(program: &str) -> Option<PathBuf> {
    let path = Path::new(program);
    if path.is_absolute() {
        return Some(path.to_owned()).filter(|file| file.is_file());
    }
    find_program(program)
}

pub fn run(wanted: Run) -> Result<Output, String> {
    let program = find(&wanted.program).ok_or_else(|| format!("{} is not installed.", wanted.program))?;
    let mut command = Command::new(program);
    command
        .args(&wanted.args)
        .envs(wanted.env)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(folder) = &wanted.folder {
        command.current_dir(files::from_wire(folder));
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        command.creation_flags(CREATE_NO_WINDOW);
    }
    let failed = |error: io::Error| format!("{} could not be run: {error}", wanted.program);
    let mut child = command.spawn().map_err(failed)?;
    let (stdin, stdout, stderr) = (child.stdin.take(), child.stdout.take(), child.stderr.take());
    let input = wanted.input;
    // Each on a thread of its own: a program may stop to have one read while it is given another.
    thread::spawn(move || stdin.map(|mut stdin| stdin.write_all(input.as_bytes())));
    let (stdout, stderr) = (read_all(stdout), read_all(stderr));
    let deadline = Instant::now() + LONGEST_RUN;
    let mut pause = Duration::from_millis(1);
    let status = loop {
        match child.try_wait().map_err(failed)? {
            Some(status) => break status.code(),
            None if Instant::now() > deadline => {
                _ = child.kill();
                _ = child.wait();
                return Err(format!("{} took too long, and was stopped.", wanted.program));
            }
            None => thread::sleep(pause),
        }
        pause = (pause * 2).min(Duration::from_millis(50));
    };
    // A program it left behind may still hold these; what was written until now is what counts.
    let text = |from: Receiver<Vec<u8>>| {
        let bytes = from.recv_timeout(Duration::from_secs(2)).unwrap_or_default();
        String::from_utf8_lossy(&bytes).into_owned()
    };
    Ok(Output {
        status,
        stdout: text(stdout),
        stderr: text(stderr),
    })
}

fn read_all(from: Option<impl Read + Send + 'static>) -> Receiver<Vec<u8>> {
    let (done, read) = mpsc::channel();
    thread::spawn(move || {
        let mut bytes = Vec::new();
        if let Some(mut from) = from {
            _ = from.by_ref().take(LARGEST_TEXT).read_to_end(&mut bytes);
            // Read on, so that the program is not left waiting.
            _ = io::copy(&mut from, &mut io::sink());
        }
        _ = done.send(bytes);
    });
    read
}

fn read_text(file: &Path) -> Result<String, String> {
    let said = |error: io::Error| error.to_string();
    let size = fs::metadata(file).map_err(said)?.len();
    if size > LARGEST_TEXT {
        return Err(format!(
            "The file is too large to show ({} MB).",
            size / 1024 / 1024
        ));
    }
    let bytes = fs::read(file).map_err(said)?;
    if bytes.contains(&0) {
        return Err("The file is not a text.".into());
    }
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}

fn entries(folder: &Path) -> io::Result<Vec<Entry>> {
    let entry = |entry: fs::DirEntry| {
        let about = fs::metadata(entry.path()).ok();
        Entry {
            name: entry.file_name().to_string_lossy().into_owned(),
            is_folder: about.as_ref().is_some_and(fs::Metadata::is_dir),
            size: about.map_or(0, |about| about.len()),
        }
    };
    let mut entries: Vec<Entry> = fs::read_dir(folder)?.flatten().map(entry).collect();
    entries.sort_by_cached_key(|entry| (!entry.is_folder, entry.name.to_lowercase()));
    Ok(entries)
}

/// A session that is about to start waits no longer than this for its plugin.
pub fn hurry(session: SessionId, events: Sender<Event>) {
    const PATIENCE: Duration = Duration::from_secs(5);
    thread::spawn(move || {
        thread::sleep(PATIENCE);
        _ = events.send(Event::Prepared(session, None));
    });
}
