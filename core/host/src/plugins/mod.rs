//! What plugins say and are told. The hub does it all on its one thread; each plugin runs on its
//! own, and is reached with messages only.

mod runner;
mod store;
mod wasm;

use std::collections::{BTreeMap, HashMap, VecDeque};

use agentterm_plugin::{Event as Told, HookCommand, Manifest, Prepare, Prepared, ShellKind, wire::Call};
use agentterm_protocol::{
    SessionId, TERMINAL,
    ui::{FromClient, FromHost, LOOK, Launcher, Notice, PLUGINS, PluginInfo, View},
};
use serde_json::{Value, json};

pub use runner::{Asked, Code, Start};
use runner::{Place, Runner};
use store::{Found, Offer, Store};

use crate::{
    ClientId, Reach,
    files::{self, to_wire},
    hub::Hub,
};

const MOST_PANES: usize = 32;

/// A plugin AgentTerm comes with.
pub enum Included {
    /// As it would be installed.
    File(&'static [u8]),
    /// Compiled in, for tests: its manifest and what makes its code.
    Native(&'static str, fn() -> Code),
}

impl Included {
    pub fn native<P: agentterm_plugin::Plugin>(manifest: &'static str) -> Self {
        Self::Native(manifest, Code::native::<P>)
    }

    fn manifest(&self) -> Result<Manifest, String> {
        match self {
            Self::File(file) => store::manifest_of(file),
            Self::Native(manifest, _) => Manifest::read(manifest.as_bytes()),
        }
    }

    fn code(&self) -> Code {
        match self {
            Self::File(file) => Code::Wasm(file.to_vec()),
            Self::Native(_, code) => code(),
        }
    }
}

struct One {
    found: Found,
    /// `None` when it is off, or failed.
    runner: Option<Runner>,
    problem: Option<String>,
    launchers: Vec<Launcher>,
}

struct Pane {
    client: ClientId,
    number: u32,
    plugin: String,
    view: String,
    /// The one it is beside.
    session: Option<SessionId>,
}

pub struct Plugins {
    store: Store,
    all: Vec<One>,
    hook: Option<HookCommand>,
    /// Counts what is started or shown.
    next: u64,
    panes: HashMap<u64, Pane>,
    /// By plugin, then by the plugin's own id.
    notices: BTreeMap<(String, String), Notice>,
    hooks: HashMap<u64, (ClientId, String)>,
    /// What plugins said to each other, by subject and who said it.
    said: BTreeMap<(String, String), Value>,
    owners: HashMap<SessionId, String>,
    /// What the user was asked about last, which only then can be installed.
    offers: VecDeque<Offer>,
}

impl Plugins {
    pub fn load(
        folder: &std::path::Path,
        market: Option<String>,
        included: Vec<Included>,
        hook: Option<HookCommand>,
    ) -> std::io::Result<Self> {
        Ok(Self {
            store: Store::load(folder, market, included)?,
            all: Vec::new(),
            hook,
            next: 1,
            panes: HashMap::new(),
            notices: BTreeMap::new(),
            hooks: HashMap::new(),
            said: BTreeMap::new(),
            owners: HashMap::new(),
            offers: VecDeque::new(),
        })
    }

    fn next(&mut self) -> u64 {
        self.next += 1;
        self.next
    }

    fn one(&mut self, id: &str) -> Option<&mut One> {
        self.all.iter_mut().find(|one| one.found.manifest.id == id)
    }

    fn tell(&self, id: &str, event: Told) {
        let found = self.all.iter().find(|one| one.found.manifest.id == id);
        if let Some(runner) = found.and_then(|one| one.runner.as_ref()) {
            runner.tell(event);
        }
    }

    fn tell_all(&self, event: &Told) {
        for runner in self.all.iter().filter_map(|one| one.runner.as_ref()) {
            runner.tell(event.clone());
        }
    }

    fn owner_of(&self, command: &str) -> Option<&One> {
        let program = command.split_whitespace().next()?;
        self.all.iter().find(|one| {
            let own = &one.found.manifest.needs.commands;
            one.runner.is_some() && own.iter().any(|own| own == program)
        })
    }

    // What clients are told

    fn views(&self) -> FromHost {
        let views = self
            .all
            .iter()
            .filter(|one| one.runner.is_some())
            .flat_map(|one| {
                let id = &one.found.manifest.id;
                one.found.manifest.views.iter().map(move |view| View {
                    id: format!("{id}/{}", view.id),
                    ..view.clone()
                })
            });
        FromHost::Views {
            views: views.collect(),
        }
    }

    fn launchers(&self) -> FromHost {
        let launchers = self.all.iter().flat_map(|one| {
            let id = &one.found.manifest.id;
            one.launchers.iter().map(move |launcher| Launcher {
                id: format!("{id}/{}", launcher.id),
                ..launcher.clone()
            })
        });
        FromHost::Launchers {
            launchers: launchers.collect(),
        }
    }

    fn notices(&self) -> FromHost {
        let notices = self.notices.iter().map(|((plugin, id), notice)| Notice {
            id: format!("{plugin}/{id}"),
            ..notice.clone()
        });
        FromHost::Notices {
            notices: notices.collect(),
        }
    }

    fn list(&self) -> FromHost {
        let plugins = self.all.iter().map(|one| PluginInfo {
            is_on: one.found.is_on,
            is_included: one.found.is_included,
            problem: one.problem.clone(),
            ..store::about(&one.found.manifest)
        });
        FromHost::Plugins {
            plugins: plugins.collect(),
        }
    }

    /// The version that is there, for what is offered.
    fn version(&self, id: &str) -> Option<&str> {
        let found = self.all.iter().find(|one| one.found.manifest.id == id)?;
        Some(&found.found.manifest.version)
    }
}

impl Hub {
    pub(crate) fn start_plugins(&mut self) {
        for found in self.plugins.store.all() {
            self.start_plugin(found);
        }
    }

    fn start_plugin(&mut self, found: Found) {
        let mut one = One {
            found,
            runner: None,
            problem: None,
            launchers: Vec::new(),
        };
        if one.found.is_on {
            let id = one.found.manifest.id.clone();
            let start = self.plugins.next();
            let place = Place {
                events: self.events.clone(),
                folder: self.plugins.store.folder_of(&id),
                port: self.port,
                hook: self.plugins.hook.clone(),
            };
            let started = self.plugins.store.code(&one.found).and_then(|code| {
                Runner::run(start, one.found.manifest.clone(), code, place).map_err(|error| error.to_string())
            });
            match started {
                Ok(runner) => {
                    for ((subject, from), value) in &self.plugins.said {
                        if one.found.manifest.hears.contains(subject) {
                            runner.tell(Told::Heard {
                                subject: subject.clone(),
                                from: from.clone(),
                                value: Some(value.clone()),
                            });
                        }
                    }
                    one.runner = Some(runner);
                }
                Err(reason) => one.problem = Some(reason),
            }
        }
        let id = &one.found.manifest.id;
        match self
            .plugins
            .all
            .iter()
            .position(|known| known.found.manifest.id == *id)
        {
            Some(index) => self.plugins.all[index] = one,
            None => self.plugins.all.push(one),
        }
    }

    /// Ends it, and takes back all it said. Clients are to be told.
    fn stop_plugin(&mut self, id: &str, problem: Option<String>) {
        let Some(one) = self.plugins.one(id) else { return };
        if one.runner.take().is_none() {
            return;
        }
        one.problem = problem;
        one.launchers.clear();
        self.plugins.panes.retain(|_, pane| pane.plugin != id);
        self.plugins.notices.retain(|(plugin, _), _| plugin != id);
        let hooks: Vec<u64> = self
            .plugins
            .hooks
            .iter()
            .filter(|(_, (_, of))| of == id)
            .map(|(hook, _)| *hook)
            .collect();
        for hook in hooks {
            self.answer_hook(hook, None);
        }
        let said: Vec<String> = self
            .plugins
            .said
            .keys()
            .filter(|(_, from)| from == id)
            .map(|(subject, _)| subject.clone())
            .collect();
        for subject in said {
            self.say(id, subject, None);
        }
        self.network_gone(id);
        for session in self.launching_of(id) {
            self.prepared(session, None);
        }
    }

    fn tell_plugins_changed(&mut self) {
        self.tell_everyone(&self.plugins.views());
        self.tell_everyone(&self.plugins.launchers());
        self.tell_everyone(&self.plugins.notices());
        self.tell_everyone(&self.plugins.list());
    }

    fn tell_everyone(&mut self, message: &FromHost) {
        for client in self.clients() {
            self.tell_client(client, message.clone());
        }
    }

    fn tell_client(&mut self, client: ClientId, message: FromHost) {
        if self.client_has(client, PLUGINS) {
            let (name, body) = message.into_named();
            self.send_named(client, &name, body);
        }
    }

    pub(crate) fn plugins_welcome(&mut self, client: ClientId) {
        // A hook only wants its answer.
        if !self.client_has(client, TERMINAL) {
            return;
        }
        self.plugins.tell_all(&Told::DeviceCame {});
        self.tell_client(client, self.plugins.views());
        self.tell_client(client, self.plugins.launchers());
        self.tell_client(client, self.plugins.notices());
        self.tell_client(client, self.plugins.list());
    }

    pub(crate) fn plugins_client_left(&mut self, client: ClientId) {
        let panes = &self.plugins.panes;
        let left: Vec<u64> = panes
            .iter()
            .filter(|(_, pane)| pane.client == client)
            .map(|(pane, _)| *pane)
            .collect();
        for pane in left {
            self.hide(pane);
        }
        let hooks = &self.plugins.hooks;
        let left: Vec<u64> = hooks
            .iter()
            .filter(|(_, (of, _))| *of == client)
            .map(|(hook, _)| *hook)
            .collect();
        for hook in left {
            if let Some((_, plugin)) = self.plugins.hooks.remove(&hook) {
                self.plugins.tell(&plugin, Told::HookLeft { hook });
            }
        }
    }

    // Sessions

    /// Whether a plugin prepares the session first. The hub then hears of it with
    /// [`Event::Prepared`].
    pub(crate) fn prepare(&mut self, session: SessionId, command: &str, folder: &str) -> bool {
        let shell = match self.config.shells[0]
            .program
            .file_stem()
            .and_then(|name| name.to_str())
        {
            Some(name) if name.eq_ignore_ascii_case("pwsh") || name.eq_ignore_ascii_case("powershell") => {
                ShellKind::PowerShell
            }
            _ => ShellKind::Posix,
        };
        let Some(one) = self.plugins.owner_of(command) else {
            return false;
        };
        let id = one.found.manifest.id.clone();
        if let Some(runner) = &one.runner {
            runner.prepare(Prepare {
                session,
                command: command.to_owned(),
                folder: folder.to_owned(),
                shell,
            });
        }
        runner::hurry(session, self.events.clone());
        self.plugins.owners.insert(session, id);
        true
    }

    pub(crate) fn prepared(&mut self, session: SessionId, prepared: Option<Prepared>) {
        // What comes second is late.
        let Some(mut launching) = self.launching.remove(&session) else {
            return;
        };
        if let Some(prepared) = prepared {
            if let Some(command) = prepared.command {
                launching.launch.args = self.config.shells[0].to_run(&command);
            }
            let env = prepared.env.into_iter();
            launching
                .launch
                .env
                .extend(env.map(|(name, value)| (name.into(), Some(value.into()))));
            launching.info.extra.insert(LOOK.into(), json!(prepared.look));
        }
        self.start_session(launching);
    }

    fn launching_of(&self, plugin: &str) -> Vec<SessionId> {
        let is_its = |session: &&SessionId| self.plugins.owners.get(session).is_some_and(|of| of == plugin);
        self.launching.keys().filter(is_its).copied().collect()
    }

    pub(crate) fn plugins_hear_start(&mut self, session: SessionId) {
        if let Some(session) = self.sessions.get(&session) {
            let session = session.info.clone();
            self.plugins.tell_all(&Told::SessionStarted { session });
        }
    }

    pub(crate) fn plugins_hear_end(&mut self, session: SessionId, status: i32) {
        self.plugins.tell_all(&Told::SessionEnded { session, status });
        self.plugins.owners.remove(&session);
        let before = self.plugins.notices.len();
        self.plugins
            .notices
            .retain(|_, notice| notice.session != Some(session));
        if self.plugins.notices.len() != before {
            self.tell_everyone(&self.plugins.notices());
        }
    }

    pub(crate) fn plugins_hear_typed(&self, session: SessionId, bytes: &[u8]) {
        if let Some(plugin) = self.plugins.owners.get(&session) {
            let text = String::from_utf8_lossy(bytes).into_owned();
            self.plugins.tell(plugin, Told::Typed { session, text });
        }
    }

    pub(crate) fn plugins_hear_rang(&self, session: SessionId, rang: Vec<String>) {
        if let Some(plugin) = self.plugins.owners.get(&session) {
            for text in rang {
                self.plugins.tell(plugin, Told::Rang { session, text });
            }
        }
    }

    /// The session's shell is in another folder. To a plugin, the views beside it are new ones:
    /// each does what it does for a folder it has not seen, and none can forget to.
    pub(crate) fn plugins_hear_move(&self, id: SessionId) {
        let Some(session) = self.sessions.get(&id) else {
            return;
        };
        let beside = self
            .plugins
            .panes
            .iter()
            .filter(|(_, pane)| pane.session == Some(id));
        for (number, pane) in beside {
            let shown = agentterm_plugin::Shown {
                pane: *number,
                view: pane.view.clone(),
                window: pane.client,
                session: Some(session.info.clone()),
            };
            self.plugins.tell(&pane.plugin, Told::Hidden { pane: *number });
            self.plugins.tell(&pane.plugin, Told::Shown(shown));
        }
    }

    // What clients say

    /// False when the message is not one of the feature's.
    pub(crate) fn plugin_message(&mut self, client: ClientId, name: &str, body: Value) -> bool {
        match FromClient::read(name, body) {
            Some(message) => self.client_says(client, message),
            None if FromClient::is_name(name) => self.error(client, "malformed message", None),
            None => return false,
        }
        true
    }

    fn client_says(&mut self, client: ClientId, message: FromClient) {
        use FromClient as Say;
        let is_owners = matches!(
            message,
            Say::PluginHook { .. }
                | Say::PluginSwitch { .. }
                | Say::PluginRemove { .. }
                | Say::PluginMarket {}
                | Say::PluginLook { .. }
                | Say::PluginInstall { .. }
        );
        if is_owners && !self.is_owner(client) {
            return self.error(client, "Plugins are changed on the computer itself.", None);
        }
        match message {
            Say::ViewOpen { pane, view, session } => self.open_view(client, pane, &view, session),
            Say::ViewClose { pane } => {
                if let Some(pane) = self.pane_of(client, pane) {
                    self.hide(pane);
                }
            }
            Say::ViewAction {
                pane,
                action,
                is_on,
                inputs,
            } => {
                if let Some(pane) = self.pane_of(client, pane) {
                    let action = agentterm_plugin::Action {
                        pane,
                        action,
                        is_on,
                        inputs,
                    };
                    self.plugins
                        .tell(&self.plugins.panes[&pane].plugin, Told::Action(action));
                }
            }
            Say::NoticeAnswer { notice, action, text } => {
                let found = notice.split_once('/').and_then(|(plugin, id)| {
                    let key = (plugin.to_owned(), id.to_owned());
                    self.plugins.notices.contains_key(&key).then_some(key)
                });
                match found {
                    Some((plugin, notice)) => {
                        self.plugins
                            .tell(&plugin, Told::Answered { notice, action, text });
                    }
                    None => self.error(client, GONE, None),
                }
            }
            Say::PluginHook {
                plugin,
                session,
                args,
                input,
            } => {
                let hook = self.plugins.next();
                self.tell_client(client, FromHost::HookHeard {});
                if !self.has_plugin(&plugin) {
                    return self.tell_client(client, FromHost::HookAnswer { output: None });
                }
                self.plugins.hooks.insert(hook, (client, plugin.clone()));
                let session = session.filter(|session| self.sessions.contains_key(session));
                let told = agentterm_plugin::Hook {
                    hook,
                    session,
                    args,
                    input,
                };
                self.plugins.tell(&plugin, Told::Hook(told));
            }
            Say::PluginSwitch { id, is_on } => {
                if self.plugins.one(&id).is_none() {
                    return self.error(client, NO_PLUGIN, None);
                }
                let saved = self.plugins.store.switch(&id, is_on);
                self.plugins_changed(client, &id, saved);
            }
            Say::PluginRemove { id } => {
                if self.plugins.one(&id).is_none() {
                    return self.error(client, NO_PLUGIN, None);
                }
                let saved = self.plugins.store.remove(&id);
                self.plugins_changed(client, &id, saved);
            }
            Say::PluginMarket {} => self.show_market(client),
            Say::PluginLook { file, id } => self.look(client, file, id),
            Say::PluginInstall { sha256 } => {
                let Some(index) = self
                    .plugins
                    .offers
                    .iter()
                    .position(|offer| offer.sha256 == sha256)
                else {
                    return self.error(client, "Nobody was asked about this plugin.", None);
                };
                let Some(offer) = self.plugins.offers.remove(index) else {
                    return;
                };
                let saved = self.plugins.store.install(&offer);
                self.plugins_changed(client, &offer.manifest.id, saved);
            }
        }
    }

    /// Starts anew what is kept of a plugin now.
    fn plugins_changed(&mut self, by: ClientId, id: &str, saved: std::io::Result<()>) {
        if let Err(error) = saved {
            self.error(by, &format!("The plugins could not be saved: {error}"), None);
        }
        self.stop_plugin(id, None);
        let found = self
            .plugins
            .store
            .all()
            .into_iter()
            .find(|found| found.manifest.id == id);
        match found {
            Some(found) => self.start_plugin(found),
            None => self.plugins.all.retain(|one| one.found.manifest.id != id),
        }
        self.tell_plugins_changed();
    }

    fn show_market(&mut self, client: ClientId) {
        let removed = self.plugins.store.removed();
        let market = self.plugins.store.market();
        self.background(
            move || market.map(|market| store::list(&market)),
            move |hub, listed| {
                let (listed, problem) = match listed {
                    Some(Ok(listed)) => (listed, None),
                    Some(Err(problem)) => (Vec::new(), Some(problem)),
                    None => (Vec::new(), None),
                };
                let listed = listed.iter().map(store::Listed::info).filter_map(|info| {
                    let replaces = hub.plugins.version(&info.id).map(str::to_owned);
                    let is_new = |known: &String| store::is_newer(&info.version, known);
                    replaces
                        .as_ref()
                        .is_none_or(is_new)
                        .then_some(PluginInfo { replaces, ..info })
                });
                let mut plugins = removed;
                for info in listed {
                    // What came with AgentTerm is there already, unless the market's is newer.
                    match plugins.iter().position(|known| known.id == info.id) {
                        Some(index) if store::is_newer(&info.version, &plugins[index].version) => {
                            plugins[index] = info;
                        }
                        Some(_) => {}
                        None => plugins.push(info),
                    }
                }
                hub.tell_client(client, FromHost::PluginMarket { plugins, problem });
            },
        );
    }

    fn look(&mut self, client: ClientId, file: Option<String>, id: Option<String>) {
        let put_back = id.as_deref().and_then(|id| self.plugins.store.put_back(id));
        let market = self.plugins.store.market();
        let work = move || match (put_back, file, id) {
            (Some(offer), ..) => Ok(offer),
            (_, Some(file), _) => store::offer_file(&files::from_wire(&file)),
            (_, _, Some(id)) => store::offer_listed(&market.ok_or("There is no market.")?, &id),
            _ => Err("Nothing was chosen.".into()),
        };
        self.background(work, move |hub, offer| match offer {
            Ok(offer) => {
                let plugin = PluginInfo {
                    sha256: offer.sha256.clone(),
                    replaces: hub.plugins.version(&offer.manifest.id).map(str::to_owned),
                    ..store::about(&offer.manifest)
                };
                hub.plugins.offers.push_front(offer);
                hub.plugins.offers.truncate(2);
                hub.tell_client(client, FromHost::PluginLook { plugin });
            }
            Err(reason) => hub.error(client, &reason, None),
        });
    }

    fn pane_of(&self, client: ClientId, number: u32) -> Option<u64> {
        let panes = &self.plugins.panes;
        let is_it = |(_, pane): &(&u64, &Pane)| pane.client == client && pane.number == number;
        panes.iter().find(is_it).map(|(pane, _)| *pane)
    }

    fn open_view(&mut self, client: ClientId, number: u32, view: &str, session: Option<SessionId>) {
        if let Some(old) = self.pane_of(client, number) {
            self.hide(old);
        }
        let is_there = |plugin: &str, view: &str| {
            let one = self
                .plugins
                .all
                .iter()
                .find(|one| one.found.manifest.id == plugin);
            one.is_some_and(|one| {
                one.runner.is_some() && one.found.manifest.views.iter().any(|v| v.id == view)
            })
        };
        let Some((plugin, view)) = view
            .split_once('/')
            .filter(|(plugin, view)| is_there(plugin, view))
        else {
            return self.error(client, "That view is not there any more.", None);
        };
        if self
            .plugins
            .panes
            .values()
            .filter(|pane| pane.client == client)
            .count()
            >= MOST_PANES
        {
            return self.error(client, "Too many views are open.", None);
        }
        let pane = self.plugins.next();
        let plugin = plugin.to_owned();
        self.plugins.panes.insert(
            pane,
            Pane {
                client,
                number,
                plugin: plugin.clone(),
                view: view.to_owned(),
                session,
            },
        );
        let session = session.and_then(|id| Some(self.sessions.get(&id)?.info.clone()));
        let shown = agentterm_plugin::Shown {
            pane,
            view: view.to_owned(),
            window: client,
            session,
        };
        self.plugins.tell(&plugin, Told::Shown(shown));
    }

    fn hide(&mut self, pane: u64) {
        if let Some(Pane { plugin, .. }) = self.plugins.panes.remove(&pane) {
            self.plugins.tell(&plugin, Told::Hidden { pane });
        }
    }

    // What plugins ask for

    /// A plugin that hangs could still let devices in after it was stopped.
    pub(crate) fn has_plugin(&self, plugin: &str) -> bool {
        let one = self
            .plugins
            .all
            .iter()
            .find(|one| one.found.manifest.id == plugin);
        one.is_some_and(|one| one.runner.is_some())
    }

    fn is_running(&self, plugin: &str, start: Start) -> bool {
        let one = self
            .plugins
            .all
            .iter()
            .find(|one| one.found.manifest.id == plugin);
        one.is_some_and(|one| one.runner.as_ref().is_some_and(|runner| runner.start == start))
    }

    pub(crate) fn plugin_failed(&mut self, plugin: &str, start: Start, reason: String) {
        if self.is_running(plugin, start) {
            eprintln!("agenttermd: {plugin} stopped: {reason}");
            self.stop_plugin(plugin, Some(reason));
            self.tell_plugins_changed();
        }
    }

    pub(crate) fn plugin_asks(&mut self, asked: Asked) {
        let answer = if self.is_running(&asked.plugin, asked.start) {
            self.do_for_plugin(&asked.plugin, asked.call)
        } else {
            Err("The plugin was stopped.".into())
        };
        _ = asked.answer.send(answer);
    }

    fn do_for_plugin(&mut self, plugin: &str, call: Call) -> Result<Value, String> {
        let needs = match self.plugins.one(plugin) {
            Some(one) => one.found.manifest.needs.clone(),
            None => return Err(NO_PLUGIN.into()),
        };
        let owns =
            |hub: &Self, session: &SessionId| hub.plugins.owners.get(session).is_some_and(|of| of == plugin);
        match call {
            Call::Launchers { launchers } => {
                if let Some(one) = self.plugins.one(plugin)
                    && one.launchers != launchers
                {
                    one.launchers = launchers;
                    self.tell_everyone(&self.plugins.launchers());
                }
            }
            Call::Show { pane, content } => {
                // It may have been closed just now.
                if let Some(found) = self.plugins.panes.get(&pane).filter(|pane| pane.plugin == plugin) {
                    let (client, pane) = (found.client, found.number);
                    self.tell_client(client, FromHost::ViewContent { pane, content });
                }
            }
            Call::Reveal { pane, view } => {
                if let Some(found) = self.plugins.panes.get(&pane).filter(|pane| pane.plugin == plugin) {
                    let view = format!("{plugin}/{view}");
                    self.tell_client(found.client, FromHost::ViewReveal { view });
                }
            }
            Call::Notice { notice } => {
                let key = (plugin.to_owned(), notice.id.clone());
                if self.plugins.notices.insert(key, notice.clone()) != Some(notice) {
                    self.tell_everyone(&self.plugins.notices());
                }
            }
            Call::EndNotice { id } => {
                if self.plugins.notices.remove(&(plugin.to_owned(), id)).is_some() {
                    self.tell_everyone(&self.plugins.notices());
                }
            }
            Call::Look { session, look } => {
                if !owns(self, &session) {
                    return Err(NOT_ITS.into());
                }
                self.describe(session, LOOK, Some(json!(look)));
            }
            Call::Sessions {} => return Ok(json!(self.sessions().collect::<Vec<_>>())),
            Call::Paste { session, text } => {
                if !needs.sessions && !owns(self, &session) {
                    return Err(NOT_ITS.into());
                }
                self.sessions.get(&session).ok_or(NO_SESSION)?.paste(&text);
            }
            Call::Type { session, text } => {
                if !needs.sessions && !owns(self, &session) {
                    return Err(NOT_ITS.into());
                }
                self.sessions
                    .get(&session)
                    .ok_or(NO_SESSION)?
                    .write(text.as_bytes());
            }
            Call::StartSession {
                pane,
                command,
                title,
                folder,
            } => {
                let owner = command
                    .as_deref()
                    .and_then(|command| self.plugins.owner_of(command));
                if !needs.sessions && owner.is_none_or(|one| one.found.manifest.id != plugin) {
                    return Err("The plugin's manifest does not ask for sessions.".into());
                }
                let found = pane.and_then(|pane| self.plugins.panes.get(&pane));
                let client = found.filter(|pane| pane.plugin == plugin).map(|pane| pane.client);
                self.start_for(client, command, title, folder);
            }
            Call::AnswerHook { hook, output } => {
                if self.plugins.hooks.get(&hook).is_some_and(|(_, of)| of == plugin) {
                    self.answer_hook(hook, output);
                }
            }
            Call::Say { subject, value } => self.say(plugin, subject, value),
            Call::Reach { url, reason } => {
                let reach = match url {
                    Some(url) => Reach::Ready { url },
                    None => Reach::Unavailable {
                        reason: reason.unwrap_or_default(),
                    },
                };
                self.network_changed(plugin.to_owned(), reach);
            }
            _ => return Err("This AgentTerm cannot do that.".into()),
        }
        Ok(Value::Null)
    }

    fn answer_hook(&mut self, hook: u64, output: Option<String>) {
        if let Some((client, _)) = self.plugins.hooks.remove(&hook) {
            self.tell_client(client, FromHost::HookAnswer { output });
        }
    }

    fn say(&mut self, from: &str, subject: String, value: Option<Value>) {
        let key = (subject.clone(), from.to_owned());
        let before = match &value {
            Some(value) => self.plugins.said.insert(key, value.clone()),
            None => self.plugins.said.remove(&key),
        };
        if before == value {
            return;
        }
        for one in &self.plugins.all {
            let hears = one.found.manifest.hears.contains(&subject) && one.found.manifest.id != from;
            if let Some(runner) = one.runner.as_ref().filter(|_| hears) {
                runner.tell(Told::Heard {
                    subject: subject.clone(),
                    from: from.to_owned(),
                    value: value.clone(),
                });
            }
        }
    }

    /// Without a client nobody sees it yet: it is in everyone's list.
    fn start_for(
        &mut self,
        client: Option<ClientId>,
        command: Option<String>,
        title: Option<String>,
        folder: Option<String>,
    ) {
        let request = agentterm_protocol::CreateRequest {
            command,
            shell: None,
            cwd: folder.map(|folder| to_wire(&files::from_wire(&folder))),
            title,
            size: self.size_of(client),
            typed: None,
            request_id: None,
            extra: serde_json::Map::new(),
        };
        self.create(client, &request);
    }
}

const GONE: &str = "This does not wait for an answer any more. Open the session to see it.";
const NO_PLUGIN: &str = "That plugin is not there any more.";
const NO_SESSION: &str = "That session is not there any more.";
const NOT_ITS: &str = "That session is not the plugin's own.";
